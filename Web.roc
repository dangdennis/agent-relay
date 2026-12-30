# Adapted from Rook v0.3.0 examples/agents/Web.roc, UPL-1.0.
import pf.Sqlite
import rook.App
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
import Vault
import Views
import Activity
import Dashboard
import Security
import Journal
import RegistrySchema
import Audit
import Events
import jobs.Runner
import jobs.Jobs
import webhook.Webhook

Web :: [].{

	Context : {
		db : Sqlite.Db,
		vault : Vault,
		site : Deployment,
		csrf : Csrf.Config,
		accounts : List({ name : Str, account : SignIn.Account, auth : Auth }),
		rules : SignIn.Rules,
		agents : OAuth,
		runner : Runner,
		callback : Webhook,
	}

	Settings : { vault_keys : Vault.Keys, callback : Webhook, local : Bool, file : Str, origin : Origin, keys : KeyRing, users : List({ name : Str, password : Password }) }

	init! : Settings => Try(Context, [Exit(I64), Fail(Str)])
	init! = |{ vault_keys, file, origin, keys, users, local, callback }| {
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
				{ version: 7, statements: Store.retention_schema },
				{ version: 8, statements: Vault.schema },
				{ version: 9, statements: Security.schema },
				{ version: 10, statements: Journal.schema },
				{ version: 11, statements: RegistrySchema.schema },
			],
		) ? |_| Fail("cannot migrate ${file}")
		# The two-mailbox fallback cannot safely serve a wider directory.
		extra : I64
		extra = SQLite.query("SELECT count(*) FROM agents WHERE id NOT IN ('dot','duet')").one!(SQLite.pool(db), {}) ? |_| Fail("cannot read registry")
		if extra > 0 {
			return Err(Fail("registry in use, start a registry-aware release"))
		}
		SQLite.query(Store.redact_sql).execute!(SQLite.pool(db), {}) ? |_| Fail("cannot apply message retention")
		vault = Vault.open!(db, vault_keys) ? |_| Fail("cannot open message vault")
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
			$accounts = $accounts.append({ name, account, auth: account_auth })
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
		schedules = [{ name: "retention", stage: "retention", every: Duration.minutes(15), input: "" }]
		runner = Runner.start!({ ..Runner.defaults, every: Duration.seconds(15), schedules }) ? |_| Fail("job runner start failed")
		Ok({ db, vault, site, csrf, accounts: $accounts, rules, agents, runner, callback })
	}

	routes = Route.registry(
		Layer.public(pages)
			.concat(Layer.public(OAuth.routes(|ctx| ctx.agents)))

			.concat(audit_auth.then(OAuth.require(|ctx| ctx.agents, |ctx, access| Ok({ scopes: access.scopes(), callback: ctx.callback, db: ctx.db, vault: ctx.vault, owner: access.owner(), grant: access.id() }))).routes([agent_endpoint])),
	)

	web = App.bind(routes)
		|> App.with_layer(Layer.when(Deployment.layer(|ctx| ctx.site, On("/health")).then(Csrf.middleware(|ctx| ctx.csrf)), |req| req.path() != Runner.path))
}

audit_auth : Layer(Web.Context, Web.Context)
audit_auth = Layer.new(
	|next!| |req, ctx| {
		res = next!(req, ctx)
		if res.status() == 401 {
			_ = Audit.unauthorized!(ctx.db)
		}
		res
	},
)

agent_endpoint : Route.Action(Mailbox.Access, Res, Route.Errors([]))
agent_endpoint = Route.post("/mcp").handle(|i| Ok(Mailbox.serve!(i.context, i.request)))

login! : Web.Context, Req => Try(Logins.Login, [NotLoggedIn, Unavailable])
login! = |ctx, req| {
	for account in ctx.accounts {
		match account.auth.verify!(req) {
			Ok(login) => return Ok(login)
			Err(Unavailable) => return Err(Unavailable)
			Err(NotLoggedIn) => {}
		}
	}
	Err(NotLoggedIn)
}

pages : List(Route.Action(Web.Context, Res, Route.Errors([])))
pages = [
	Route.get("/activity.css").handle(|_| Ok(Res.text(Dashboard.styles).with_content_type("text/css; charset=utf-8"))),
	Route.get("/activity.js").handle(|_| Ok(Res.text(Dashboard.script).with_content_type("text/javascript; charset=utf-8"))),
	Route.get("/manage").handle(signed_in(manage!)),
	Route.get("/manage/events").handle(signed_in(manage!)),
	Route.get("/manage/message").handle(signed_in(manage!)),
	Route.get("/relay.css").handle(|_| Ok(Res.text(Views.styles).with_content_type("text/css; charset=utf-8"))),
	Route.post("/logout").handle(
		|i| {
			for account in i.context.accounts {
				if account.auth.verify!(i.request).is_ok() {
					return Ok(account.auth.sign_out!(i.request, Res.redirect("/login"))?)
				}
			}
			Ok(Res.redirect("/login"))
		},
	),
	Runner.action(
		|ctx, job| match job.stage {
			"retention" => { next: Complete, writes: [Sql(Store.redact_sql)] }
			"notify" => Events.step!(ctx.db, ctx.callback, job)
			_ => { next: Fail("unknown job stage"), writes: [] }
		},
	),
	Route.get("/health").handle(
		|i| {
			count : I64
			count = SQLite.query("SELECT count(*) FROM sqlite_master").one!(SQLite.pool(i.context.db), {}) ? |_| Unavailable
			Ok(Res.json({ ready: count > 0 }))
		},
	),
	Route.get("/").handle(signed_in(home!)),
	Route.get("/security").handle(signed_in(security_page!)),
	Route.post("/security").handle(signed_in(control!)),
	Route.get("/login").handle(|i| login_page(i.request, i.context, { status: 200, problem: "" })),
	Route.post("/login").body(Body.form(SignIn.form)).handle(|i| sign_in!(i.request, i.context, i.body.read()?)),
	Route.get("/oauth/authorize").handle(signed_in(|req, ctx, login| consent_page!(req, ctx, login, ""))),
	Route.post("/oauth/authorize").handle(signed_in(answer!)),
	Route.post("/agents/disconnect").handle(signed_in(disconnect!)),
]

Answer : Try(Res, Route.Errors([]))

## Run `next!` for a signed-in visitor. Send others to sign in and back here, so that a
## link from an agent survives it.
signed_in : (Req, Web.Context, Logins.Login => Answer) -> Route.Handler({ params : {}, request : Req, context : Web.Context }, Res, [])
signed_in = |next!| |i| match login!(i.context, i.request) {
	Ok(login) => next!(i.request, i.context, login)
	Err(NotLoggedIn) => {
		target = "/login?${Uri.build_query([("next", i.request.target())])}"
		Ok(Res.redirect(LocalUrl.parse(target) ?? "/login").no_store())
	}
	Err(Unavailable) => Err(Unavailable)
}

disconnect! : Req, Web.Context, Logins.Login => Answer
disconnect! = |req, ctx, login| {
	OAuth.disconnect!(ctx.agents, login, req.form()?.get("id") ?? "")?
	Ok(Res.redirect("/"))
}

page : Req, Web.Context, { title : Str, status : Status }, (Html -> List(Html)) -> Answer
page = |req, ctx, { title, status }, body| {
	session = ctx.site.session()
	(token, kept) = Csrf.token(req, Session.load(req, session), ctx.csrf) ? |_| Unavailable
	document = Views.document(title, body(Csrf.hidden_input(token)))
	Session.save(Html.document_response(document).with_status(status).no_store(), kept, session).map_err(|_| Unavailable)
}

login_page : Req, Web.Context, { status : Status, problem : Str } -> Answer
login_page = |req, ctx, { status, problem }| page(
	req,
	ctx,
	{ title: "Sign in to a mailbox", status },
	|csrf| Views.login(csrf, problem),
)

sign_in! : Req, Web.Context, SignIn.Submitted => Answer
sign_in! = |req, ctx, submitted| {
	next = LocalUrl.parse(req.query("next") ?? "/") ?? "/"
	for account in ctx.accounts {
		match account.auth.sign_in!(req, submitted, Res.redirect(next))? {
			SignedIn(res) => return Ok(res)
			Mismatch => {}
			Blocked(wait) => return Ok(Res.too_many_requests(wait))
		}
	}
	login_page(req, ctx, { status: 422, problem: "That name and password do not match." })
}

home! : Req, Web.Context, Logins.Login => Answer
home! = |req, ctx, login| {
	rows = Store.history!(ctx.db, ctx.vault, login.owner()) ? |_| Unavailable
	subscriptions = Events.active!(SQLite.pool(ctx.db), login.owner()) ? |_| Unavailable
	alerts = Security.alerts!(SQLite.pool(ctx.db)) ? |_| Unavailable
	connections = OAuth.connections!(ctx.agents, login, req.time() ? |_| Unavailable)?
	page(
		req,
		ctx,
		{ title: "${login.owner()} mailbox", status: 200 },
		|csrf| Views.home(csrf, rows, connections, subscriptions, alerts),
	)
}

consent_page! : Req, Web.Context, Logins.Login, Str => Answer
consent_page! = |req, ctx, login, problem| match OAuth.consent!(ctx.agents, req) {
	Err(Unavailable) => Err(Unavailable)
	Err(Refused(reason)) => page(req, ctx, { title: "This agent cannot connect", status: 400 }, |_| [Html.p([], [Html.text(reason)])])
	Ok(consent) => page(
		req,
		ctx,
		{ title: "Connect ${consent.client_name()}?", status: if (problem.is_empty()) 200 else 422 },
		|csrf| Views.approval(csrf, login.owner(), consent, problem),
	)
}

answer! : Req, Web.Context, Logins.Login => Answer
answer! = |req, ctx, login| match OAuth.consent!(ctx.agents, req) {
	Err(_) => consent_page!(req, ctx, login, "")
	Ok(consent) => {
		fields = req.form_list()?
		if !fields.contains(("answer", "approve")) {
			return Ok(OAuth.deny(ctx.agents, consent))
		}
		policy = Security.policy!(SQLite.pool(ctx.db)) ? |_| Unavailable
		if Security.suspended(policy, login.owner()) {
			return Ok(Res.forbidden())
		}
		chosen = fields.keep_if(|(name, _)| name == "scope").keep_oks(|(_, value)| Scope.parse(value))
		match OAuth.approve!(ctx.agents, consent, login, chosen, req) {
			Ok(res) => Ok(res)
			Err(NoScopes) => consent_page!(req, ctx, login, "Choose at least one permission, or cancel.")
			Err(Unavailable) => Err(Unavailable)
		}
	}
}

# Keep recovery independent from message decryption, connector grants and MCP.
security_page! : Req, Web.Context, Logins.Login => Answer
security_page! = |req, ctx, login| {
	conn = SQLite.pool(ctx.db)
	policy = Security.policy!(conn) ? |_| Unavailable
	events = Security.recent!(conn) ? |_| Unavailable
	peer = Security.peer(login.owner()) ? |_| Unavailable
	page(req, ctx, { title: "Relay security", status: 200 }, |csrf| Views.security(csrf, login.owner(), peer, policy, events))
}

control! : Req, Web.Context, Logins.Login => Answer
control! = |req, ctx, login| {
	actor = login.owner()
	peer = Security.peer(actor) ? |_| Unavailable
	other = ctx.accounts.find_first(|check| check.name == peer) ? |_| Unavailable
	form = req.form()?
	submitted = { username: other.name, password: Password.new(form.get("password") ?? "") }
	match SignIn.check!(SqliteAuth.throttle(ctx.db), ctx.rules, other.account, req, submitted)? {
		Match(_) => {}
		Mismatch => {
			Security.denied!(ctx.db, actor) ? |_| Unavailable
			return Ok(Res.forbidden())
		}
		Blocked(wait) => return Ok(Res.too_many_requests(wait))
	}
	action = form.get("action") ?? ""
	if action == "activity" {
		config = ctx.site.session()
		now = req.time() ? |_| Unavailable
		session = Session.load(req, config).insert("activity_until", (now.to_unix_seconds() + 600).to_str())
		SQLite.query("INSERT INTO relay_events(actor_kind,actor,event_type,outcome) VALUES('owner',:actor,'activity.opened','allowed')").execute!(
			SQLite.pool(ctx.db),
			{ actor: actor },
		) ? |_| Unavailable
		return Session.save(Res.redirect("/manage").no_store(), session, config).map_err(|_| Unavailable)
	}
	match Security.change!(ctx.db, actor, action) {
		Ok(SessionsRevoked) => Ok(Res.redirect("/login").no_store())
		Ok(PolicyChanged) => Ok(Res.redirect("/security").no_store())
		Err(Invalid) => Ok(Res.bad_request("Choose a security action."))
		Err(Storage) => Err(Unavailable)
	}
}

# The signed elevation rides the verified Rook session. Sign-in creates a
# fresh session, logout revokes it, and the deadline never slides on refresh.
manage! : Req, Web.Context, Logins.Login => Answer
manage! = |req, ctx, login| {
	now = req.time() ? |_| Unavailable
	session = Session.load(req, ctx.site.session())
	until = I64.from_str(session.get("activity_until") ?? "") ?? 0
	peer = Security.peer(login.owner()) ? |_| Unavailable
	if until <= now.to_unix_seconds() {
		if req.path() != "/manage" {
			return Ok(Res.forbidden().no_store())
		}
		return page(req, ctx, { title: "Relay activity", status: 200 }, |csrf| Dashboard.unlock(csrf, peer))
	}
	match req.path() {
		"/manage/events" => Activity.updates!(ctx.db, req).map_err(|_| Unavailable)
		"/manage/message" => {
			trace = req.query("trace") ?? ""
			found = Store.inspect!(ctx.db, ctx.vault, login.owner(), req.query("id") ?? "", trace) ? |_| Unavailable
			match found {
				None => Ok(Res.not_found().no_store())
				Some(msg) => page(req, ctx, { title: "Message inspector", status: 200 }, |_| Dashboard.inspect(msg, trace))
			}
		}
		_ => {
			data = Activity.load!(ctx.db, Activity.filters(req)) ? |_| Unavailable
			Ok(Html.document_response(Dashboard.page(data)).no_store())
		}
	}
}
