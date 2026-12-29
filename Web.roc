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
import Store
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
				{ version: 1, statements: Store.schema },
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
	Route.get("/relay.css").handle(|_| Ok(Res.text(styles).with_content_type("text/css; charset=utf-8"))),
	Route.post("/logout").handle(
		|i| {
			for account in i.context.accounts {
				if account.verify!(i.request).is_ok() {
					return Ok(account.sign_out!(i.request, Res.redirect("/login"))?)
				}
			}
			Ok(Res.redirect("/login"))
		},
	),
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
	document = Html.page({ title, head: [Html.link([Attr.rel("stylesheet"), Attr.href("/relay.css")])], body: [Html.main([], [Html.header([], [Html.text("Agent Relay")]), Html.h1([], [Html.text(title)])].concat(body(Csrf.hidden_input(token))))] })
	Session.save(Html.document_response(document).with_status(status).no_store(), kept, session).map_err(|_| Unavailable)
}

login_page : Req, Web.Context, { status : Status, problem : Str } -> Answer
login_page = |req, ctx, { status, problem }| page(
	req,
	ctx,
	{ title: "Sign in to a mailbox", status },
	|csrf| [
		Html.p([], [Html.text("Use the mailbox credentials from your deployment. Only sign in to a connector you set up yourself.")]),
		Html.when(!problem.is_empty(), Html.p([Attr.role("alert")], [Html.text(problem)])),
		Html.form(
			[Attr.method("post")],
			[
				csrf,
				Html.label([], [Html.text("Mailbox name "), Html.input([Attr.name("username"), Attr.autocomplete("username"), Attr.required])]),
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
	rows = Store.history!(ctx.db, login.owner()) ? |_| Unavailable
	connections = OAuth.connections!(ctx.agents, login, req.time() ? |_| Unavailable)?
	page(
		req,
		ctx,
		{ title: "${login.owner()} mailbox", status: 200 },
		|csrf| [
			Html.small([], [Html.text("Latest 50 messages · Times in UTC")]),
			Html.when(rows.is_empty(), Html.p([], [Html.text("No messages yet. Connect both agents and send a test request.")])),
			Html.ul(
				[],
				rows.map(
					|row| Html.li(
						[],
						[
							Html.span([], [Html.text(row.state)]),
							Html.strong([], [Html.text("${row.sender} → ${row.recipient}")]),
							Html.p([], [Html.text(row.body)]),
							Html.small([], [Html.text("${row.at} · ${row.attempts.to_str()} claims · ${row.delivery}")]),
						],
					),
				),
			),
			Html.form([Attr.class("quiet"), Attr.method("post"), Attr.action("/logout")], [csrf, Html.button([], [Html.text("Sign out")])]),
			Html.when(connections.is_empty(), Html.p([], [Html.text("No active OAuth connections for this mailbox.")])),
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

styles : Str
styles =
	\\:root{font:16px/1.55 system-ui,sans-serif;color:#152f33;background:#f5f7f5;--ink:#113938;--green:#006f58;--edge:#d3dfda}
	\\*{box-sizing:border-box}
	\\body{margin:0}
	\\main{max-width:48rem;margin:0 auto;padding:clamp(1rem,5vw,3rem)}
	\\header{display:flex;align-items:center;gap:.65rem;font-weight:700;letter-spacing:-.04em;font-size:1.2rem;border-bottom:1px solid var(--edge);padding-bottom:1.35rem}
	\\header:before{content:'⇄';font:700 1.45rem/2.1rem system-ui;text-align:center;background:var(--ink);color:#bdfdcd;width:2.1rem;border-radius:.5rem}
	\\h1,h2{font-weight:650;letter-spacing:-.04em;line-height:1.15;overflow-wrap:anywhere}
	\\h1{font-size:clamp(1.8rem,6vw,2.5rem);margin:2.3rem 0 1rem}
	\\h2{font-size:1.3rem;margin-top:2.3rem}
	\\p{margin:.6rem 0 1rem;overflow-wrap:anywhere}
	\\small{color:#526965;font-size:.84rem}
	\\ul{padding:0;list-style:none}
	\\li,main>form{padding:1.15rem;background:white;border:1px solid var(--edge);border-radius:.8rem;margin:.6rem 0}
	\\li p{white-space:pre-wrap}
	\\li form{display:flex;gap:1rem;align-items:center;justify-content:space-between;flex-wrap:wrap}
	\\label{display:block;font-size:.95rem;font-weight:600;margin-bottom:1.15rem}
	\\input:not([type=checkbox]){display:block;width:100%;padding:.7rem;border-radius:.42rem;border:1px solid #93aba2;font:inherit;margin-top:.35rem}
	\\input[type=checkbox]{accent-color:var(--green)}
	\\button{cursor:pointer;font:600 .94rem/1.5 system-ui;background:var(--green);color:#fff;border:0;border-radius:.45rem;padding:.65rem 1.1rem}
	\\button:hover{background:var(--ink)}
	\\button+button,li button,.quiet button{background:#e4eee9;color:var(--ink);margin-left:.3rem}
	\\button+button:hover,li button:hover,.quiet button:hover{background:#d4e4db}
	\\:focus-visible{outline:3px solid #4588df;outline-offset:3px}
	\\span{float:right;font-size:.8rem;color:var(--green);font-weight:650;background:#e1f6ea;border-radius:.3rem;padding:.1rem .55rem}
	\\.quiet{padding:0;margin:1rem 0;background:none;border:0;text-align:right}
	\\[role=alert]{color:#a23226}
