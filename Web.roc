# Adapted from Rook v0.3.0 examples/agents/Web.roc, UPL-1.0.
import pf.Sqlite
import rook.App
import rook.Attr
import rook.Body
import rook.Csp
import rook.Csrf
import rook.Duration
import rook.Html
import rook.KeyRing
import rook.Layer
import rook.LocalUrl
import rook.Origin
import rook.Password
import rook.Req
import rook.Res
import rook.Route
import rook.Scope
import rook.Session
import rook.Status
import rook.Uri
import auth.Auth
import auth.Logins
import auth.OAuth
import auth.PasswordHash
import auth.SignIn
import authdb.SqliteAuth
import serve.Deployment
import sql.Migrate
import sql.SQLite
import Mailbox
import Events
import jobs.Runner
import jobs.Jobs

Web :: [].{

	Context : {
		db : Sqlite.Db,
		site : Deployment,
		csrf : Csrf.Config,
		accounts : List(Auth),
		agents : OAuth,
		runner : Runner,
	}

	## Derived from the approved connection.
	Reader : { db : Sqlite.Db, owner : Str, grant : Str }

	Settings : { local : Bool, file : Str, origin : Origin, keys : KeyRing, users : List({ name : Str, password : Password }) }

	init! : Settings => Try(Context, [Exit(I64), Fail(Str)])
	init! = |{ file, origin, keys, users, local }| {
		db = SQLite.open!(file, Wal) ? |_| Fail("cannot open ${file}")
		Migrate.apply!(
			db,
			[
				{ version: 1, statements: Mailbox.schema },
				{ version: 2, statements: SqliteAuth.schema },
				{ version: 3, statements: SqliteAuth.oauth_schema },
				{ version: 4, statements: SqliteAuth.oauth_index },
				{ version: 5, statements: Jobs.schema },
				{ version: 6, statements: Events.schema },
			],
		) ? |_| Fail("cannot migrate ${file}")
		site = if local {
			Deployment.local({ keys, csp: Csp.same_origin })
		} else {
			Deployment.production({ keys, origins: [origin], proxy: XRealIp, csp: Csp.same_origin }) ? Fail
		}
		window = Duration.minutes(15)
		rules = { global: { max_failures: 50, window }, per_client: On({ max_failures: 10, window }) }
		var $accounts = []
		for { name, password } in users {
			stored = PasswordHash.hash!(password) ? |_| Fail("cannot hash the password of ${name}")
			account = SignIn.Account.new({ username: name, password: stored })
			account_auth = Auth.local({ storage: SqliteAuth.storage(db), owner: name, account, session: site.session(), rules }) ? |_| Fail("an account has no name")
			$accounts = $accounts.append(account_auth)
		}
		agents = OAuth.new({
			origin,
			endpoint: "/mcp",
			scopes: [
				{ scope: "mail:read", description: "Read your mailbox and history" },
				{ scope: "mail:write", description: "Send, claim, reply and acknowledge as this mailbox" },
			],
			storage: SqliteAuth.oauth(db),
			throttle: SqliteAuth.throttle(db),
		}) ? |_| Fail("agents need an HTTPS origin")
		csrf = { ..Csrf.config(site.session()), exempt: OAuth.csrf_exempt.append("/mcp") }
		runner = Runner.start!({ ..Runner.defaults, every: Duration.seconds(15) }) ? |_| Fail("job runner start failed")
		Ok({ db, site, csrf, accounts: $accounts, agents, runner })
	}

	routes = Route.registry(
		Layer.public(pages)
			.concat(Layer.public(OAuth.routes(|ctx| ctx.agents)))

			.concat(OAuth.require(|ctx| ctx.agents, |ctx, access| Ok({ scopes: access.scopes(), reader: { db: ctx.db, owner: access.owner(), grant: access.id() } })).routes([agent_endpoint])),
	)

	web = App.bind(routes)
		|> App.with_layer(Layer.when(Deployment.layer(|ctx| ctx.site, On("/health")).then(Csrf.middleware(|ctx| ctx.csrf)), |req| req.path() != Runner.path))
}

agent_endpoint : Route.Action({ scopes : List(Scope), reader : Web.Reader }, Res, Route.Errors([]))
agent_endpoint = Route.post("/mcp").handle(|i| Ok(Mailbox.serve!(i.context.reader.db, i.context.reader.owner, i.context.reader.grant, i.context.scopes, i.request)))

login! : Web.Context, Req => Try(Logins.Login, [NotLoggedIn, Unavailable])
login! = |ctx, req| {
	for account in ctx.accounts {
		match account.verify!(req) {
			Ok(login) => return Ok(login)
			Err(Unavailable) => return Err(Unavailable)
			Err(NotLoggedIn) => {}
		}
	}
	Err(NotLoggedIn)
}

pages : List(Route.Action(Web.Context, Res, Route.Errors([])))
pages = [
	Runner.action(|ctx, job| Events.step!(ctx.db, job)),
	Route.get("/health").handle(
		|i| {
			count : I64
			count = SQLite.query("SELECT count(*) FROM sqlite_master").one!(SQLite.pool(i.context.db), {}) ? |_| Unavailable
			Ok(Res.json({ ready: count > 0 }))
		},
	),
	Route.get("/").handle(|i| with_login!(i.request, i.context, |login| home!(i.request, i.context, login))),
	Route.get("/login").handle(|i| login_page(i.request, i.context, { status: 200, problem: "" })),
	Route.post("/login").body(Body.form(SignIn.form)).handle(|i| sign_in!(i.request, i.context, i.body.read()?)),
	Route.get("/oauth/authorize").handle(|i| with_login!(i.request, i.context, |login| consent_page!(i.request, i.context, login, ""))),
	Route.post("/oauth/authorize").handle(|i| with_login!(i.request, i.context, |login| answer!(i.request, i.context, login))),
	Route.post("/agents/disconnect").handle(
		|i| with_login!(
			i.request,
			i.context,
			|login| {
				OAuth.disconnect!(i.context.agents, login, i.request.form()?.get("id") ?? "")?
				Ok(Res.redirect("/"))
			},
		),
	),
]

Answer : Try(Res, Route.Errors([]))

## Run `next!` for a signed-in visitor. Send others to sign in and back here, so that a
## link from an agent survives it.
with_login! : Req, Web.Context, (Logins.Login => Answer) => Answer
with_login! = |req, ctx, next!| match login!(ctx, req) {
	Ok(login) => next!(login)
	Err(NotLoggedIn) => {
		target = "/login?${Uri.build_query([("next", req.target())])}"
		Ok(Res.redirect(LocalUrl.parse(target) ?? "/login").no_store())
	}
	Err(Unavailable) => Err(Unavailable)
}

page : Req, Web.Context, { title : Str, status : Status }, (Html -> List(Html)) -> Answer
page = |req, ctx, { title, status }, body| {
	session = ctx.site.session()
	(token, kept) = Csrf.token(req, Session.load(req, session), ctx.csrf) ? |_| Unavailable
	document = Html.page({ title, head: [], body: [Html.main([], [Html.h1([], [Html.text(title)])].concat(body(Csrf.hidden_input(token))))] })
	Session.save(Html.document_response(document).with_status(status).no_store(), kept, session).map_err(|_| Unavailable)
}

login_page : Req, Web.Context, { status : Status, problem : Str } -> Answer
login_page = |req, ctx, { status, problem }| page(
	req,
	ctx,
	{ title: "Agent Relay · Sign in", status },
	|csrf| [
		Html.when(!problem.is_empty(), Html.p([Attr.role("alert")], [Html.text(problem)])),
		Html.form(
			[Attr.method("post")],
			[
				csrf,
				Html.label([], [Html.text("Name "), Html.input([Attr.name("username"), Attr.autocomplete("username"), Attr.required])]),
				Html.label([], [Html.text("Password "), Html.input([Attr.name("password"), Attr.type_("password"), Attr.autocomplete("current-password"), Attr.required])]),
				Html.button([], [Html.text("Sign in")]),
			],
		),
	],
)

sign_in! : Req, Web.Context, SignIn.Submitted => Answer
sign_in! = |req, ctx, submitted| {
	next = LocalUrl.parse(req.query("next") ?? "/") ?? "/"
	for account in ctx.accounts {
		match account.sign_in!(req, submitted, Res.redirect(next))? {
			SignedIn(res) => return Ok(res)
			Mismatch => {}
			Blocked(wait) => return Ok(Res.too_many_requests(wait))
		}
	}
	login_page(req, ctx, { status: 422, problem: "That name and password do not match." })
}

home! : Req, Web.Context, Logins.Login => Answer
home! = |req, ctx, login| {
	rows = Mailbox.history!(ctx.db, login.owner()) ? |_| Unavailable
	connections = OAuth.connections!(ctx.agents, login, req.time() ? |_| Unavailable)?
	page(
		req,
		ctx,
		{ title: "Agent Relay · ${login.owner()}", status: 200 },
		|csrf| [
			Html.ul([], rows.map(|row| Html.li([], [Html.text("${row.created.to_str()} · ${row.sender} → ${row.recipient} · ${row.state} · ${row.body}")]))),
			Html.h2([], [Html.text("Connected agents")]),
			Html.ul(
				[],
				connections.map(
					|connection| Html.li(
						[],
						[
							Html.form(
								[Attr.method("post"), Attr.action("/agents/disconnect")],
								[
									csrf,
									Html.input([Attr.type_("hidden"), Attr.name("id"), Attr.value(connection.id)]),
									Html.text("${connection.client}: ${connection.scope} "),
									Html.button([], [Html.text("Disconnect")]),
								],
							),
						],
					),
				),
			),
		],
	)
}

consent_page! : Req, Web.Context, Logins.Login, Str => Answer
consent_page! = |req, ctx, login, problem| match OAuth.consent!(ctx.agents, req) {
	Err(Unavailable) => Err(Unavailable)
	Err(Refused(reason)) => page(req, ctx, { title: "This agent cannot connect", status: 400 }, |_| [Html.p([], [Html.text(reason)])])
	Ok(consent) => {
		place = if (consent.is_local()) "a program on this computer" else consent.host()
		page(
			req,
			ctx,
			{ title: "Connect ${consent.client_name()}?", status: if (problem.is_empty()) 200 else 422 },
			|csrf| [
				Html.p([], [Html.text("You are signed in as ${login.owner()}. Access goes to ${place}. Anyone can choose an agent's name, so continue only if you started this.")]),
				Html.when(!problem.is_empty(), Html.p([Attr.role("alert")], [Html.text(problem)])),
				Html.form(
					[Attr.method("post")],
					[csrf]
						.concat(
							consent.scopes().map(
								|{ scope, description }| Html.label([], [Html.input([Attr.type_("checkbox"), Attr.name("scope"), Attr.value(scope.to_str()), Attr.checked]), Html.text(" ${description}")]),
							),
						)
						.concat([
							Html.button([Attr.name("answer"), Attr.value("approve")], [Html.text("Connect")]),
							Html.button([Attr.name("answer"), Attr.value("deny")], [Html.text("Cancel")]),
						]),
				),
			],
		)
	}
}

answer! : Req, Web.Context, Logins.Login => Answer
answer! = |req, ctx, login| match OAuth.consent!(ctx.agents, req) {
	Err(_) => consent_page!(req, ctx, login, "")
	Ok(consent) => {
		fields = req.form_list()?
		if !fields.contains(("answer", "approve")) {
			return Ok(OAuth.deny(ctx.agents, consent))
		}
		chosen = fields.keep_if(|(name, _)| name == "scope").keep_oks(|(_, value)| Scope.parse(value))
		match OAuth.approve!(ctx.agents, consent, login, chosen, req) {
			Ok(res) => Ok(res)
			Err(NoScopes) => consent_page!(req, ctx, login, "Choose at least one permission, or cancel.")
			Err(Unavailable) => Err(Unavailable)
		}
	}
}
