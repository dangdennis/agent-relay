# Adapted from Rook v0.3.0 examples/agents/Web.roc, UPL-1.0.
import "assets/htmx-2.0.11.min.js" as htmx_script : Str
import "assets/activity.js" as activity_script : Str
import "assets/relay.css" as relay_css : Str
import "assets/activity.css" as activity_css : Str
import "assets/relay-light.svg" as light_icon : List(U8)
import "assets/relay-dark.svg" as dark_icon : List(U8)
import "assets/favicon.svg" as favicon : List(U8)
import "assets/favicon.ico" as fallback_icon : List(U8)
import "assets/apple-touch-icon.png" as touch_icon : List(U8)
import "assets/relay-og.png" as social_card : List(U8)
import "assets/geist.woff2" as geist : List(U8)
import "assets/geist-mono.woff2" as mono : List(U8)
import pf.Sqlite
import rook.App
import rook.Attr
import rook.Body
import rook.Codec
import rook.Csp
import rook.Csrf
import rook.Duration
import rook.Html
import rook.Htmx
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
import Registry
import AgentsPage
import Enrollment
import Journal
import RegistrySchema
import IdentitySchema
import Identity
import OwnerPage
import auth.Throttle
import "assets/passkeys.js" as passkeys_script : Str
import Audit
import Events
import jobs.Runner
import jobs.Jobs
import webhook.Webhook

Web :: [].{

	Context : {
		db : Sqlite.Db,
		identity : Identity.Site,
		owner_store : Logins.Store,
		vault : Vault,
		site : Deployment,
		csrf : Csrf.Config,
		accounts : List({ name : Str, account : SignIn.Account, auth : Auth }),
		rules : SignIn.Rules,
		agents : OAuth,
		origin : Origin,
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
				{ version: 12, statements: IdentitySchema.schema },
			],
		) ? |_| Fail("cannot migrate ${file}")
		org = Identity.org!(SQLite.pool(db)) ? |_| Fail("cannot open organization")
		if org.mode != "active" and users.is_empty() {
			return Err(Fail("missing Dot and Duet passwords for initial setup"))
		}
		owner_store = Logins.Store.for_account(SqliteAuth.logins(db), org.owner) ? |_| Fail("invalid owner")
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
		for { name, password } in (if (org.mode == "active") [] else users) {
			stored = PasswordHash.hash!(password) ? |_| Fail("cannot hash the password of ${name}")
			account = SignIn.Account.new({ username: name, password: stored })
			account_auth = Auth.local({ storage: SqliteAuth.storage(db), owner: name, account, session: site.session(), rules }) ? |_| Fail("an account has no name")
			$accounts = $accounts.append({ name, account, auth: account_auth })
		}
		agents = oauth(origin, db, SqliteAuth.oauth(db)) ? |_| Fail("agents need an HTTPS origin")
		csrf = { ..Csrf.config(site.session()), exempt: OAuth.csrf_exempt.append("/mcp") }
		schedules = [{ name: "retention", stage: "retention", every: Duration.minutes(15), input: "" }]
		runner = Runner.start!({ ..Runner.defaults, every: Duration.seconds(15), schedules }) ? |_| Fail("job runner start failed")
		rp = if (local) (Origin.parse("https://localhost") ? |_| Fail("invalid test origin")) else origin
		identity = { db, origin: rp, session: site.session() }
		Ok({ db, identity, owner_store, vault, site, csrf, origin, accounts: $accounts, rules, agents, runner, callback })
	}

	routes = Route.registry(
		Layer.public(pages)
			.concat(Layer.public(OAuth.routes(|ctx| ctx.agents)))

			.concat(audit_auth.then(OAuth.require(|ctx| ctx.agents, |ctx, access| Ok({ scopes: access.scopes(), callback: ctx.callback, db: ctx.db, vault: ctx.vault, owner: access.owner(), grant: access.id() }))).routes([agent_endpoint])),
	)

	web = App.bind(routes)
		|> App.with_layer(Layer.when(Deployment.layer(|ctx| ctx.site, On("/health")).then(Csrf.middleware(|ctx| ctx.csrf)), |req| req.path() != Runner.path))
}

oauth : Origin, Sqlite.Db, OAuth.Storage -> Try(OAuth, [InsecureOrigin])
oauth = |origin, db, storage| OAuth.new({
	origin,
	endpoint: "/mcp",
	scopes: [
		{ scope: "mail:read", description: "Read your mailbox and history" },
		{ scope: "mail:write", description: "Send, claim, reply and acknowledge as this mailbox" },
	],
	storage,
	throttle: SqliteAuth.throttle(db),
})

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
	org = Identity.org!(SQLite.pool(ctx.db))?
	if org.mode == "active" {
		return Logins.active!(ctx.owner_store, ctx.site.session(), req)
	}
	if org.mode == "enrolled" {
		match Logins.active!(ctx.owner_store, ctx.site.session(), req) {
			Ok(_) => return Err(NotLoggedIn)
			Err(Unavailable) => return Err(Unavailable)
			Err(NotLoggedIn) => {}
		}
	}
	for account in ctx.accounts {
		match account.auth.verify!(req) {
			Ok(login) => return Ok(login)
			Err(Unavailable) => return Err(Unavailable)
			Err(NotLoggedIn) => {}
		}
	}
	Err(NotLoggedIn)
}

public_asset : Str, List(U8) -> Res
public_asset = |mime, bytes| Res.bytes(mime, bytes).add_header("Cache-Control", "public, max-age=86400")

pages : List(Route.Action(Web.Context, Res, Route.Errors([])))
pages = [
	Route.get("/activity.css").handle(|_| Ok(Res.text(activity_css).with_content_type("text/css; charset=utf-8"))),
	Route.get("/htmx-2.0.11.min.js").handle(|_| Ok(Res.text(htmx_script).with_content_type("text/javascript; charset=utf-8").add_header("Cache-Control", "public, max-age=31536000, immutable"))),
	Route.get("/activity.js").handle(|_| Ok(Res.text(activity_script).with_content_type("text/javascript; charset=utf-8"))),
	Route.get("/manage").handle(signed_in(manage!)),
	Route.get("/manage/agents").handle(signed_in(manage!)),
	Route.post("/manage/agents").handle(signed_in(manage!)),
	Route.get("/manage/events").handle(signed_in(manage!)),
	Route.get("/manage/message").handle(signed_in(manage!)),
	Route.get("/relay.svg").handle(|_| Ok(public_asset("image/svg+xml", favicon))),
	Route.get("/favicon.svg").handle(|_| Ok(public_asset("image/svg+xml", favicon))),
	Route.get("/relay-light.svg").handle(|_| Ok(public_asset("image/svg+xml", light_icon))),
	Route.get("/relay-dark.svg").handle(|_| Ok(public_asset("image/svg+xml", dark_icon))),
	Route.get("/favicon.ico").handle(|_| Ok(public_asset("image/x-icon", fallback_icon))),
	Route.get("/apple-touch-icon.png").handle(|_| Ok(public_asset("image/png", touch_icon))),
	Route.get("/relay-og.png").handle(|_| Ok(public_asset("image/png", social_card))),
	Route.get("/geist.woff2").handle(|_| Ok(public_asset("font/woff2", geist))),
	Route.get("/geist-mono.woff2").handle(|_| Ok(public_asset("font/woff2", mono))),
	Route.get("/relay.css").handle(|_| Ok(Res.text(relay_css).with_content_type("text/css; charset=utf-8"))),
	Route.post("/logout").handle(
		|i| {
			for account in i.context.accounts {
				if account.auth.verify!(i.request).is_ok() {
					return Ok(account.auth.sign_out!(i.request, Res.redirect("/login"))?)
				}
			}
			Ok(Logins.end!(i.context.owner_store, i.context.site.session(), i.request, Res.redirect("/account/login"))?)
		},
	),
	Runner.action(
		|ctx, job| match job.stage {
			"retention" => { next: Complete, writes: [Sql(Store.redact_sql), Sql("DELETE FROM owner_challenges WHERE expires<=unixepoch()*1000")] }
			"notify" => Events.step!(ctx.db, ctx.callback, job)
			_ => { next: Fail("unknown job stage"), writes: [] }
		},
	),
	Route.get("/passkeys.js").handle(|_| Ok(Res.text(passkeys_script).with_content_type("text/javascript; charset=utf-8").no_store())),
	Route.get("/account").handle(|i| account!(i.request, i.context)),
	Route.get("/account/login").handle(|i| account_login!(i.request, i.context)),
	Route.post("/account/begin").handle(|i| ceremony!(i.request, i.context)),
	Route.post("/account/challenge").handle(|i| ceremony!(i.request, i.context)),
	Route.post("/account/attest").handle(|i| ceremony!(i.request, i.context)),
	Route.post("/account/verify").handle(|i| ceremony!(i.request, i.context)),
	Route.post("/account/change").handle(|i| owner_change!(i.request, i.context)),
	Route.post("/manage/message").handle(signed_in(manage!)),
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
	Route.get("/login").handle(
		|i| {
			org = Identity.org!(SQLite.pool(i.context.db))?
			if org.mode == "active" {
				account_login!(i.request, i.context)
			} else {
				login_page(i.request, i.context, { status: 200, problem: "" })
			}
		},
	),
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
		if i.request.path() == "/" {
			return account!(i.request, i.context)
		}
		target = "/login?${Uri.build_query([("next", i.request.target())])}"
		url = LocalUrl.parse(target) ?? "/login"
		if i.request.is_htmx() and i.request.path().starts_with("/manage") {
			return Ok(Htmx.redirect(Res.no_content(), url).no_store())
		}
		Ok(Res.redirect(url).no_store())
	}
	Err(Unavailable) => Err(Unavailable)
}

disconnect! : Req, Web.Context, Logins.Login => Answer
disconnect! = |req, ctx, login| {
	if Identity.human(login.owner()) {
		return Ok(Res.forbidden())
	}
	OAuth.disconnect!(ctx.agents, login, req.form()?.get("id") ?? "")?
	Ok(Res.redirect("/"))
}

Page : { title : Str, status : Status, owner : Str }

page : Req, Web.Context, Page, (Html -> List(Html)) -> Answer
page = |req, ctx, info, body| form_page(req, ctx, info.status, |csrf| Html.document_response(Views.document(ctx.origin, req.path(), info.owner, info.title, body(csrf))))

# Called only after manage! has verified both the login and the elevation.
settings : Req, Web.Context, Page, (Html -> List(Html)) -> Answer
settings = |req, ctx, info, body| form_page(
	req,
	ctx,
	info.status,
	|csrf| {
		area = if (req.path() == "/manage/message") "/manage" else "/manage/agents"
		main = Html.main([Attr.class("settings"), Htmx.boost(True)], [Html.h1([], [Html.text(info.title)])].concat(body(csrf)))
		Views.console(req, ctx.origin, area, info.owner, info.title, main)
	},
)

form_page : Req, Web.Context, Status, (Html -> Res) -> Answer
form_page = |req, ctx, status, render| {
	session = ctx.site.session()
	(token, kept) = Csrf.token(req, Session.load(req, session), ctx.csrf) ? |_| Unavailable
	res = render(Csrf.hidden_input(token))
	bound = if req.path() == "/oauth/authorize" and req.method() == GET {
		kept.insert("consent", Codec.sha256_hex(req.target().to_utf8()))
	} else {
		kept
	}
	Session.save(res.with_status(status).no_store(), bound, session).map_err(|_| Unavailable)
}

login_page : Req, Web.Context, { status : Status, problem : Str } -> Answer
login_page = |req, ctx, { status, problem }| page(
	req,
	ctx,
	{ owner: "", title: "Sign in to a mailbox", status },
	|csrf| Views.login(csrf, problem),
)

sign_in! : Req, Web.Context, SignIn.Submitted => Answer
sign_in! = |req, ctx, submitted| {
	org = Identity.org!(SQLite.pool(ctx.db))?
	if org.mode == "active" {
		return Ok(Res.forbidden())
	}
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
	if Identity.human(login.owner()) {
		return account!(req, ctx)
	}
	rows = Store.history!(ctx.db, ctx.vault, login.owner()) ? |_| Unavailable
	subscriptions = Events.active!(SQLite.pool(ctx.db), login.owner()) ? |_| Unavailable
	alerts = Security.alerts!(SQLite.pool(ctx.db)) ? |_| Unavailable
	connections = OAuth.connections!(ctx.agents, login, req.time() ? |_| Unavailable)?
	page(
		req,
		ctx,
		{ owner: login.owner(), title: "${login.owner()} mailbox", status: 200 },
		|csrf| Views.home(csrf, rows, connections, subscriptions, alerts),
	)
}

consent_page! : Req, Web.Context, Logins.Login, Str => Answer
consent_page! = |req, ctx, login, problem| match OAuth.consent!(ctx.agents, req) {
	Err(Unavailable) => Err(Unavailable)
	Err(Refused(reason)) => page(req, ctx, { owner: login.owner(), title: "This agent cannot connect", status: 400 }, |_| [Html.p([], [Html.text(reason)])])
	Ok(consent) => {
		pending = Enrollment.pending!(ctx.db, session_digest(req, ctx))?
		existing : List(Str)
		existing = if Identity.human(login.owner()) {
			SQLite.query("SELECT id FROM connections WHERE effective='active' ORDER BY id").all!(SQLite.pool(ctx.db), {}) ? |_| Unavailable
		} else {
			[]
		}
		page(
			req,
			ctx,
			{ owner: login.owner(), title: "Connect ${consent.client_name()}?", status: if (problem.is_empty()) 200 else 422 },
			|csrf| Views.approval(csrf, login.owner(), consent, problem, pending, existing),
		)
	}
}

answer! : Req, Web.Context, Logins.Login => Answer
answer! = |req, ctx, login| match OAuth.consent!(ctx.agents, req) {
	Err(_) => consent_page!(req, ctx, login, "")
	Ok(consent) => {
		fields = req.form_list()?
		enroll = fields.contains(("answer", "enroll"))
		if !enroll and !fields.contains(("answer", "approve")) {
			return Ok(OAuth.deny(ctx.agents, consent))
		}
		policy = Security.policy!(SQLite.pool(ctx.db)) ? |_| Unavailable
		personal = Identity.human(login.owner())
		if !personal and Security.suspended(policy, login.owner()) {
			return Ok(Res.forbidden())
		}
		chosen = fields.keep_if(|(name, _)| name == "scope").keep_oks(|(_, value)| Scope.parse(value))
		form = req.form()?
		raw = form.get("enrollment") ?? ""
		agent = form.get("agent") ?? ""
		operator = Identity.operator(ctx.identity, req, login.owner())?
		selection = if enroll {
			session = Session.load(req, ctx.site.session())
			if session.get("consent") != Ok(Codec.sha256_hex(req.target().to_utf8())) or !chosen.contains("mail:read") or !chosen.contains("mail:write") or consent.scopes().len() != 2 {
				return Ok(Res.forbidden())
			}
			proof = match Enrollment.check!(ctx.db, agent, raw, session_digest(req, ctx)) {
				Ok(valid) => valid
				Err(Invalid) => return Ok(Res.forbidden())
				Err(Unavailable) => return Err(Unavailable)
			}
			Enrolled(proof)
		} else if personal {
			if !raw.is_empty() or agent.is_empty() or Session.load(req, ctx.site.session()).get("consent") != Ok(Codec.sha256_hex(req.target().to_utf8())) {
				return Ok(Res.forbidden())
			}
			Existing(agent)
		} else if !raw.is_empty() or !agent.is_empty() {
			return Ok(Res.forbidden())
		} else {
			Existing(login.owner())
		}
		server = oauth(ctx.origin, ctx.db, Enrollment.storage(ctx.db, operator, selection)) ? |_| Unavailable
		match OAuth.approve!(server, consent, login, chosen, req) {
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
	peer = if (Identity.human(login.owner())) "" else (Security.peer(login.owner()) ? |_| Unavailable)
	page(req, ctx, { owner: login.owner(), title: "Relay security", status: 200 }, |csrf| Views.security(csrf, login.owner(), peer, policy, events))
}

control! : Req, Web.Context, Logins.Login => Answer
control! = |req, ctx, login| {
	actor = login.owner()
	form = req.form()?
	action = form.get("action") ?? ""
	if !Identity.human(actor) {
		peer = Security.peer(actor) ? |_| Unavailable
		other = ctx.accounts.find_first(|check| check.name == peer) ? |_| Unavailable
		submitted = { username: other.name, password: Password.new(form.get("password") ?? "") }
		match SignIn.check!(SqliteAuth.throttle(ctx.db), ctx.rules, other.account, req, submitted)? {
			Match(_) => {}
			Mismatch => {
				Security.denied!(ctx.db, actor) ? |_| Unavailable
				return Ok(Res.forbidden())
			}
			Blocked(wait) => return Ok(Res.too_many_requests(wait))
		}
		if action == "activity" or action == "agents" or action == "failures" {
			config = ctx.site.session()
			now = req.time() ? |_| Unavailable
			session = Session.load(req, config).insert("activity_until", (now.to_unix_seconds() + 600).to_str())
			SQLite.query("INSERT INTO relay_events(actor_kind,actor,event_type,outcome) VALUES('owner',:actor,'activity.opened','allowed')").execute!(
				SQLite.pool(ctx.db),
				{ actor: actor },
			) ? |_| Unavailable
			redirect = match action {
				"agents" => Res.redirect("/manage/agents")
				"failures" => Res.redirect("/manage?kind=problems")
				_ => Res.redirect("/manage")
			}
			return Session.save(redirect.no_store(), session, config).map_err(|_| Unavailable)
		}
	}
	op = Identity.operator(ctx.identity, req, actor)?
	match Security.change!(ctx.db, op, action) {
		Err(Denied) => Ok(Res.forbidden().no_store())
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
	if !Identity.human(login.owner()) and until <= now.to_unix_seconds() {
		peer = Security.peer(login.owner()) ? |_| Unavailable
		if req.is_htmx() {
			return Ok(Htmx.redirect(Res.no_content(), "/manage").no_store())
		}
		return match req.path() {
			"/manage/agents" if req.method() == GET => page(req, ctx, { owner: login.owner(), title: "Manage agents", status: 403 }, |csrf| Dashboard.unlock(csrf, peer, Directory))
			"/manage" => page(req, ctx, { owner: login.owner(), title: "Relay activity", status: 200 }, |csrf| Dashboard.unlock(csrf, peer, if (req.query("kind") == Ok("problems")) Failures else Overview))
			_ => Ok(Res.forbidden().no_store())
		}
	}
	if req.path() == "/manage/events" {
		return Activity.updates!(ctx.db, req).map_err(|_| Unavailable)
	}
	response = match req.path() {
		"/manage/agents" => directory!(req, ctx, login)
		"/manage/message" => {
			trace = req.query("trace") ?? ""
			if Identity.human(login.owner()) and req.method() == GET {
				return settings(req, ctx, { owner: login.owner(), title: "Message inspector", status: 200 }, OwnerPage.inspect)
			}
			operator = Identity.operator(ctx.identity, req, login.owner())?
			found = match Store.inspect!(ctx.db, ctx.vault, operator, req.query("id") ?? "", trace) {
				Err(Denied) => return Ok(Res.forbidden().no_store())
				Err(Storage) => return Err(Unavailable)
				Ok(value) => value
			}
			match found {
				None => Ok(Res.not_found().no_store())
				Some(msg) => settings(req, ctx, { owner: login.owner(), title: "Message inspector", status: 200 }, |_| Dashboard.inspect(msg, trace))
			}
		}
		_ => {
			data = Activity.load!(ctx.db, Activity.filters(req)) ? |_| Unavailable
			Ok(Dashboard.page(req, ctx.origin, data, login.owner()))
		}
	}?
	Ok(Htmx.vary(response).add_vary("HX-Target").no_store())
}

session_digest : Req, Web.Context -> Str
session_digest = |req, ctx| Codec.sha256_hex((Session.load(req, ctx.site.session()).get("id") ?? "").to_utf8())

directory! : Req, Web.Context, Logins.Login => Answer
directory! = |req, ctx, login| {
	selection = if req.method() == POST {
		operator = Identity.operator(ctx.identity, req, login.owner())?
		match Registry.change!(ctx.db, operator, req.form()?) {
			Ok(change) if change.secret.is_empty() and !req.is_htmx() => return Ok(Res.redirect(LocalUrl.parse("/manage/agents?id=${change.id}") ?? "/manage/agents").no_store())
			Ok(change) => change
			Err(Invalid(reason)) => return settings(req, ctx, { owner: login.owner(), title: "Check agent settings", status: 422 }, |_| [Html.p([], [Html.text(reason)]), Html.a([Attr.href("/manage/agents")], [Html.text("Return to agents")])])
			Err(Storage) => return Err(Unavailable)
		}
	} else {
		{ id: req.query("id") ?? "", secret: "" }
	}
	agents = Registry.list!(ctx.db) ? |_| Unavailable
	if !selection.id.is_empty() {
		match agents.find_first(|a| a.id == selection.id) {
			Err(_) => Ok(Res.not_found().no_store())
			Ok(a) => {
				personal = Identity.human(login.owner())
				grants = if personal {
					Registry.grants!(ctx.db, a.id)?
				} else {
					[]
				}
				res = settings(req, ctx, { owner: login.owner(), title: a.name, status: 200 }, |csrf| AgentsPage.detail(csrf, agents, a, ctx.origin.to_str(), selection.secret, personal, grants))?
				if req.is_htmx() and req.method() == POST {
					return Ok(Htmx.replace_url_header(res, "/manage/agents?id=${a.id}"))
				}
				Ok(res)
			}
		}
	} else if req.query("install") == Ok("1") {
		settings(req, ctx, { owner: login.owner(), title: "Install agent", status: 200 }, |csrf| AgentsPage.install(csrf, agents))
	} else {
		agent_index(req, ctx, login.owner(), agents)
	}
}

agent_index : Req, Web.Context, Str, List(Registry.Agent) -> Answer
agent_index = |req, ctx, owner, agents| settings(req, ctx, { owner, title: if (Identity.human(owner)) "My agents" else "Agents", status: 200 }, |_| AgentsPage.index(agents))

account_login! : Req, Web.Context => Answer
account_login! = |req, ctx| {
	org = Identity.org!(SQLite.pool(ctx.db))?
	setup = org.mode == "setup"
	page(req, ctx, { owner: "", title: if (setup) "Set up your passkey" else "Sign in to Agent Relay", status: 200 }, |csrf| OwnerPage.login(csrf, setup, org.mode == "active"))
}

account! : Req, Web.Context => Answer
account! = |req, ctx| {
	login = match Logins.active!(ctx.owner_store, ctx.site.session(), req) {
		Ok(verified) => verified
		Err(Unavailable) => return Err(Unavailable)
		Err(NotLoggedIn) => return Ok(Res.redirect("/account/login").no_store())
	}
	conn = SQLite.pool(ctx.db)
	org = Identity.org!(conn)?
	owner = login.owner()
	if org.mode == "active" and req.query("settings") == Ok("1") {
		keys = Identity.keys!(conn)?
		return page(req, ctx, { owner, title: "My account", status: 200 }, |csrf| OwnerPage.settings(csrf, keys))
	}
	agents = Registry.list!(ctx.db) ? |_| Unavailable
	if org.mode == "active" {
		res = agent_index(req, ctx, owner, agents)?
		return Ok(Htmx.vary(res).no_store())
	}
	grants = Registry.grants!(ctx.db, "")?
	page(req, ctx, { owner, title: "My agents", status: 200 }, |csrf| OwnerPage.review(csrf, agents, grants))
}

owner_change! : Req, Web.Context => Answer
owner_change! = |req, ctx| {
	login = match Logins.active!(ctx.owner_store, ctx.site.session(), req) {
		Ok(value) => value
		Err(NotLoggedIn) => return Ok(Res.forbidden().no_store())
		Err(Unavailable) => return Err(Unavailable)
	}
	fields = req.form()?
	if fields.get("action") == Ok("switch") and fields.get("saved") != Ok("yes") {
		return Ok(Res.forbidden().no_store())
	}
	op = Identity.operator(ctx.identity, req, login.owner())?
	match Identity.change!(ctx.db, op, fields.get("action") ?? "", fields.get("target") ?? "", fields.get("agent") ?? "") {
		Ok(Done) => Ok(if (fields.get("action") == Ok("remove")) Res.redirect("/account?settings=1").no_store() else Res.redirect("/account").no_store())
		Ok(Codes(codes)) => show_codes(req, ctx, codes)
		Err(Denied) => Ok(Res.forbidden().no_store())
		Err(Unavailable) => Err(Unavailable)
	}
}

show_codes : Req, Web.Context, List(Str) -> Answer
show_codes = |req, ctx, codes| page(req, ctx, { owner: "", title: "Save your recovery codes", status: 200 }, |_| OwnerPage.codes(codes))

# All ceremony routes remain CSRF protected. Limit unauthenticated challenge
# creation separately from mailbox password guesses.
ceremony! : Req, Web.Context => Answer
ceremony! = |req, ctx| {
	fields = req.form()?
	purpose = fields.get("_kind") ?? ""
	if req.path() == "/account/begin" and purpose == "setup" {
		org = Identity.org!(SQLite.pool(ctx.db))?
		if org.mode != "setup" {
			return Ok(Res.forbidden().no_store())
		}
		var $valid = True
		for name in ["dot", "duet"] {
			mailbox = ctx.accounts.find_first(|a| a.name == name) ? |_| Unavailable
			submitted = { username: name, password: Password.new(fields.get(name) ?? "") }
			match SignIn.check!(SqliteAuth.throttle(ctx.db), ctx.rules, mailbox.account, req, submitted)? {
				Mismatch => {
					$valid = False
				}
				Blocked(wait) => return Ok(Res.too_many_requests(wait))
				Match(_) => {}
			}
		}
		if !$valid {
			Security.denied!(ctx.db, "unknown") ? |_| Unavailable
			return Ok(Res.forbidden().no_store())
		}
	}
	store = SqliteAuth.throttle(ctx.db)
	if req.path() == "/account/begin" {
		starts = Throttle.Limits.new(Throttle.per_account("passkey-starts", { max_failures: 120, window: Duration.minutes(15) }), [])
		match Throttle.begin!(store, starts, req.time() ? |_| Unavailable)? {
			Blocked(wait) => return Ok(Res.too_many_requests(wait))
			Allowed(slot) => Throttle.finish!(store, slot, Charged)?
		}
	}
	limits = Throttle.Limits.new(Throttle.per_account("passkey-attempts", { max_failures: 50, window: Duration.minutes(15) }), [])
	attempt = match Throttle.begin!(store, limits, req.time() ? |_| Unavailable)? {
		Blocked(wait) => return Ok(Res.too_many_requests(wait))
		Allowed(value) => value
	}
	result = ceremony_response!(req, ctx, purpose, fields)
	match result {
		Err(Denied) => {
			Throttle.finish!(store, attempt, Charged)?
			Ok(Res.forbidden().no_store())
		}
		Err(Unavailable) => {
			Throttle.finish!(store, attempt, Cancelled)?
			Err(Unavailable)
		}
		Ok(Codes(codes)) => {
			Throttle.finish!(store, attempt, Succeeded)?
			show_codes(req, ctx, codes)
		}
		Ok(SignedIn(res)) => {
			Throttle.finish!(store, attempt, Succeeded)?
			Ok(res)
		}
		Ok(Added) => {
			Throttle.finish!(store, attempt, Succeeded)?
			Ok(Res.redirect("/account?settings=1").no_store())
		}
		Ok(Pending(data)) => {
			Throttle.finish!(store, attempt, Cancelled)?
			Ok(Res.text(data).with_content_type("application/json").no_store())
		}
	}
}

ceremony_response! : Req, Web.Context, Str, Dict(Str, Str) => Try([Pending(Str), SignedIn(Res), Added, Codes(List(Str))], Identity.Error)
ceremony_response! = |req, ctx, purpose, fields| {
	if req.path() == "/account/verify" {
		return match Identity.finish!(ctx.identity, req)? {
			SignedIn(r) => Ok(SignedIn(r))
			Added => Ok(Added)
			Codes(codes) => Ok(Codes(codes))
		}
	}
	if req.path() == "/account/attest" {
		return Ok(Pending(Identity.attest!(ctx.identity, req)?))
	}
	actor = if req.path() == "/account/challenge" or purpose == "add" {
		user = Logins.active!(ctx.owner_store, ctx.site.session(), req) ? |_| Denied
		user.owner()
	} else {
		""
	}
	if req.path() == "/account/challenge" {
		return Ok(Pending(Identity.confirm!(ctx.identity, req, actor)?))
	}
	Ok(Pending(Identity.begin!(ctx.identity, req, purpose, actor, fields.get("code") ?? "")?))
}
