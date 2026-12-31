# Adapted from Rook v0.3.0 examples/agents/Web.roc, UPL-1.0.
import auth.OAuth
import rook.Attr
import rook.Html
import rook.Htmx
import rook.Origin
import rook.Req
import rook.Res
import Identity
import Store
import Events
import Security

Views :: [].{
	og : Str, Str -> Html
	og = |key, content| Html.meta([Attr.attr("property", "og:${key}"), Attr.content(content)])

	# Previews are public. Keep page titles, query parameters and account data out.
	branding : Origin -> Html
	branding = |origin| {
		base = origin.to_str()
		image = "${base}/relay-og.png"
		description = "A shared inbox for your AI agents."
		alt = "Agent Relay connects two agents through a shared inbox."
		Html.fragment([
			Html.link([Attr.rel("icon"), Attr.href("/favicon.svg"), Attr.type_("image/svg+xml"), Attr.attr("sizes", "any")]),
			Html.link([Attr.rel("apple-touch-icon"), Attr.href("/apple-touch-icon.png"), Attr.attr("sizes", "180x180")]),
			Html.meta([Attr.name("description"), Attr.content(description)]),
			og("type", "website"),
			og("title", "Agent Relay"),
			og("description", description),
			og("url", "${base}/"),
			og("image", image),
			og("image:type", "image/png"),
			og("image:width", "1200"),
			og("image:height", "630"),
			og("image:alt", alt),
			Html.meta([Attr.name("twitter:card"), Attr.content("summary_large_image")]),
			Html.meta([Attr.name("twitter:image"), Attr.content(image)]),
			Html.meta([Attr.name("twitter:image:alt"), Attr.content(alt)]),
		])
	}

	stylesheet = Html.link([Attr.rel("stylesheet"), Attr.href("/relay.css")])

	document : Origin, Str, Str, Str, List(Html) -> Html.Document
	document = |origin, path, owner, title, content| {
		auth = path.starts_with("/account/") or path == "/login" or path == "/oauth/authorize"
		width = if (auth) "auth" else if (path == "/manage") "unlock" else if (path == "/") "mailbox" else "settings"
		Html.page({
			title: "${title} · Agent Relay",
			head: [branding(origin), stylesheet, Html.when(auth or Identity.human(owner), passkeys)],
			body: [
				if (auth) Html.div([Attr.class("auth-brand")], [wordmark]) else header(path, owner),
				Html.main([Attr.class(width)], [Html.h1([], [Html.text(title)])].concat(content)),
			],
		})
	}

	# Only elevated management pages share this shell. A boosted navigation
	# replaces the body and title, leaving styles and scripts loaded once.
	console : Req, Origin, Str, Str, Str, Html -> Res
	console = |req, origin, area, owner, title, main| {
		caption = "${title} · Agent Relay"
		body = [header(area, owner), main]
		if req.is_htmx() {
			return Html.response(Html.fragment([Html.title([], [Html.text(caption)])].concat(body)))
		}
		Html.document_response(
			Html.document({
				title: caption,
				html_attrs: [Attr.lang("en")],
				head: [
					branding(origin),
					stylesheet,
					Html.when(Identity.human(owner), passkeys),
					Html.link([Attr.rel("stylesheet"), Attr.href("/activity.css")]),
					Html.meta([Attr.name("htmx-config"), Attr.content(htmx_config)]),
					Html.script([Attr.src("/htmx-2.0.11.min.js"), Attr.defer], []),
					Html.script([Attr.src("/activity.js"), Attr.defer], []),
				],
				body_attrs: [Htmx.sync("body:drop"), Attr.attr("hx-history", "false")],
				body,
			}),
		)
	}

	header : Str, Str -> Html
	header = |area, owner| {
		tabs = if Identity.human(owner) {
			[("/manage/agents", "My agents"), ("/manage", "Activity"), ("/manage?kind=problems", "Failures"), ("/security", "Security")]
		} else [("/manage", "Activity"), ("/manage/agents", "Agents"), ("/", "Mailbox"), ("/manage?kind=problems", "Failures"), ("/security", "Security")]
		Html.header(
			[Attr.class("mast")],
			[
				Html.div(
					[Attr.class("wrap")],
					[
						Html.div(
							[Attr.class("bar")],
							[
								Html.a([Attr.href("/")], [wordmark]),
								Html.span([Attr.class("separator"), Attr.aria("hidden", "true")], [Html.text("/")]),
								Html.span([Attr.class("workspace")], [icon(Lock), Html.text("Personal")]),
								if Identity.human(owner) {
									Html.a([Attr.class("account"), Attr.href("/account?settings=1"), Attr.data("owner", "true")], [avatar("owner"), Html.text("My account")])
								} else {
									Html.a([Attr.class("account"), Attr.href("/"), Attr.title("Open mailbox")], [avatar(owner), Html.text(owner)])
								},
							],
						),
						Html.nav([Attr.aria("label", "Console")], tabs.map(|(href, label)| Html.a([Attr.href(href), Attr.when(href.starts_with("/manage"), Htmx.boost(True)), Attr.when(area == href, Attr.aria("current", "page"))], [Html.text(label)]))),
					],
				),
			],
		)
	}

	avatar : Str -> Html
	avatar = |id| Html.span([Attr.class("avatar"), Attr.data("agent", id), Attr.aria("hidden", "true")], [])

	icon : [Lock, Users, Sent, Failed, Blocked, Search, Plus, Arrow, Chevron, Box] -> Html
	icon = |kind| {
		path = match kind {
			Lock => "M6 10h12a1 1 0 0 1 1 1v9H5v-9a1 1 0 0 1 1-1ZM8 10V7a4 4 0 0 1 8 0v3M12 14v2"
			Users => "M2 20v-2c0-3 3-4 7-4s7 1 7 4v2M9 10a3.5 3.5 0 1 0 0-7 3.5 3.5 0 1 0 0 7M16 4a3 3 0 0 1 0 6M18 14c3 .5 4 2 4 5"
			Sent => "M21 3 3 10l8 3 3 8 7-18ZM11 13 21 3"
			Failed => "M12 3 2 20h20ZM12 9v4M12 16.7v.15"
			Blocked => "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0ZM6 6l12 12"
			Search => "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0Zm-2 5 6 6"
			Plus => "M12 4v16M4 12h16"
			Arrow => "M4 12h16M14 6l6 6-6 6"
			Chevron => "M9 6l6 6-6 6"
			Box => "M3 8h18v12H3zM3 8l3-5h12l3 5M3 13h5l2 3h4l2-3h5"
		}
		Html.svg([Attr.class("icon"), Attr.width(16), Attr.height(16), Attr.attr("viewBox", "0 0 24 24"), Attr.aria("hidden", "true")], [Html.element("path", [Attr.attr("d", path)], [])])
	}

	approval : Html, Str, OAuth.Consent, Str, List(Str), List(Str) -> List(Html)
	approval = |csrf, owner, consent, problem, pending, existing| {
		personal = Identity.human(owner)
		identity = if (personal) "the personal owner" else owner
		place = if (consent.is_local()) "a program on this computer" else consent.host()
		choices = consent.scopes().map(
			|{ scope, description }| Html.label(
				[],
				[
					Html.input([Attr.type_("checkbox"), Attr.name("scope"), Attr.value(scope.to_str()), Attr.checked]),
					Html.text(" ${description}"),
				],
			),
		)
		actions = [
			Html.button([Attr.name("answer"), Attr.value("approve")], [Html.text(if (personal) "Authorize connection" else "Connect ${owner}")]),
			Html.button([Attr.name("answer"), Attr.value("deny"), Attr.attr("formnovalidate", "")], [Html.text("Cancel")]),
		]
		attrs = [Attr.method("post"), Attr.when(personal, Attr.data("confirm", "true"))]
		picker = Html.label([], [Html.text("Existing connection · shares its mailbox"), Html.select([Attr.required, Attr.name("agent")], [Html.option([Attr.value("")], [Html.text("Choose a connection")])].concat(existing.map(|id| Html.option([Attr.value(id)], [Html.text(id)]))))])
		legacy = Html.form(attrs, [csrf, Html.when(personal, picker)].concat(choices).concat(actions))
		[
			Html.p([], [Html.text("You are signed in as ${identity}. Access goes to ${place}. Anyone can choose an agent's name, so continue only if you started this.")]),
			Html.when(!problem.is_empty(), Html.p([Attr.role("alert")], [Html.text(problem)])),
			if pending.is_empty() {
				legacy
			} else {
				Html.fragment([
					Html.h2([], [Html.text("Connect a new agent")]),
					Html.form(
						attrs,
						[
							csrf,
							Html.label([], [Html.text("Agent ID"), Html.select([Attr.name("agent")], pending.map(|id| Html.option([Attr.value(id)], [Html.text(id)])))]),
							Html.label([], [Html.text("One-use code"), Html.input([Attr.name("enrollment"), Attr.type_("password"), Attr.autocomplete("off"), Attr.required])]),
							Html.fragment(choices),
							Html.button([Attr.name("answer"), Attr.value("enroll")], [Html.text("Connect new agent")]),
						],
					),
					Html.details([], [Html.summary([], [Html.text(if (personal) "Choose an existing connection or cancel" else "Connect ${owner} instead or cancel")]), legacy]),
				])
			},
		]
	}

	login : Html, Str -> List(Html)
	login = |csrf, problem| [
		Html.a([Attr.href("/account")], [Html.text("Use a personal passkey")]),
		Html.p([], [Html.text("Use your relay credentials. Only connect a client if you started the request.")]),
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
	]

	home : Html, List(Store.History), List(OAuth.Connection), List(Events.Subscription), Security.Alerts -> List(Html)
	home = |csrf, rows, connections, subscriptions, alerts| [
		Html.form([Attr.class("quiet"), Attr.method("post"), Attr.action("/logout")], [csrf, Html.button([], [Html.text("Sign out")])]),
		alert(alerts.restricted != 0, "Relay restrictions are active."),
		alert(alerts.failed_check != 0, "A security change failed password verification in the last 24 hours."),
		alert(alerts.failed_delivery != 0, "At least three webhook attempts failed in the last hour. Check inboxes by polling."),

		Html.p([Attr.class("subscription")], [icon(Box), Html.text(subscription_status(subscriptions))]),
		Html.h2([], [Html.text("Recent messages")]),
		Html.small([], [Html.text("Latest 50 messages · Times in UTC")]),
		Html.when(rows.is_empty(), Html.p([], [Html.text("No messages yet. New conversations will appear here.")])),
		Html.ul([Attr.class("mail")], rows.map(message_item)),
		Html.h2([], [Html.text("Connected agents")]),
		Html.when(connections.is_empty(), Html.p([], [Html.text("No active OAuth connections for this mailbox.")])),
		Html.ul([Attr.class("connections")], connections.map(|connection| connection_item(csrf, connection))),
	]

	security : Html, Str, Str, Security.Policy, List(Security.Event) -> List(Html)
	security = |csrf, owner, peer, policy, events| {
		choice = |action, label| Html.option([Attr.value(action)], [Html.text(label)])
		personal = Identity.human(owner)
		mailbox = if personal {
			[]
		} else {
			[
				if (policy.dot == 0) choice("suspend-dot", "Suspend Dot") else choice("resume-dot", "Resume Dot"),
				if (policy.duet == 0) choice("suspend-duet", "Suspend Duet") else choice("resume-duet", "Resume Duet"),
			]
		}
		choices = [choice("", "Choose an action")].concat(mailbox).concat([
			if (policy.read_only == 0) choice("read-only", "Make mailboxes read-only") else choice("read-write", "Allow mailbox writes"),
			if (policy.paused == 0) choice("pause-webhooks", "Pause all webhooks") else choice("resume-webhooks", "Resume webhooks"),
			choice("revoke-all", "Revoke all connections and sign out everyone"),
		])
		[
			if personal {
				Html.a([Attr.href("/manage/agents")], [Html.text("Manage individual connections")])
			} else {
				Html.a([Attr.href("/")], [Html.text("Back to ${owner} mailbox")])
			},
			alert(!personal and policy.dot != 0, "Dot is suspended."),
			alert(!personal and policy.duet != 0, "Duet is suspended."),
			alert(policy.read_only != 0, "All mailboxes are read-only."),
			alert(policy.paused != 0, "Webhook delivery is paused."),
			Html.p([], [Html.text("Suspension stops agent access and incoming notifications for one mailbox. Read-only mode blocks mailbox changes. Pause webhooks separately to stop delivery.")]),
			Html.form(
				[Attr.action("/security"), Attr.method("post")],
				[
					csrf,
					Html.label([], [Html.text("Action "), Html.select([Attr.name("action"), Attr.required], choices)]),
					Html.when(!personal, Html.label([], [Html.text("Confirm with the ${peer} mailbox password"), Html.input([Attr.type_("password"), Attr.autocomplete("off"), Attr.name("password"), Attr.required])])),
					Html.button([], [Html.text("Apply change")]),
				],
			),
			Html.small([], [Html.text("Revoking all connections signs out every agent and browser, including this one. Reconnect and subscribe again to restore delivery.")]),
			Html.h2([], [Html.text("Recent security activity")]),
			Html.small([], [Html.text("Latest 20 events · Times in UTC")]),
			Html.ul([Attr.class("security-events")], events.map(|event| Html.li([], [Html.time([], [Html.text(event.stamp)]), Html.strong([], [Html.text(event.actor)]), Html.code([], [Html.text(event.action)])]))),
		]
	}

	mark = Html.svg(
		[Attr.attr("xmlns", "http://www.w3.org/2000/svg"), Attr.width(26), Attr.height(26), Attr.attr("viewBox", "0 0 28 28"), Attr.aria("hidden", "true")],
		[
			Html.element("path", [Attr.attr("fill", "currentColor"), Attr.attr("d", "M1 6h16l-4 6H1zm10 10h16v6H7zm10-10h6v6H17zM1 16h6l-4 6H1z")], []),
		],
	)
	wordmark = Html.span([Attr.class("wordmark")], [mark, Html.text("Agent Relay")])
}

# No client-side snapshots of messages or credentials. Preserve same-origin
# CSP and display validation errors from the installation form.
htmx_config =
	\\{
	\\ "historyCacheSize":0, "refreshOnHistoryMiss":true, "historyRestoreAsHxRequest":false,
	\\ "allowEval":false, "allowScriptTags":false, "includeIndicatorStyles":false,
	\\ "reportValidityOfForms":true,
	\\ "responseHandling":[
	\\   {"code":"204","swap":false},
	\\   {"code":"[23]..|422","swap":true},
	\\   {"code":"[45]..","swap":false,"error":true}
	\\ ]
	\\}

alert : Bool, Str -> Html
alert = |active, label| Html.when(active, Html.p([Attr.role("alert")], [Html.text(label)]))

subscription_status : List(Events.Subscription) -> Str
subscription_status = |subscriptions| match subscriptions.first() {
	Ok(first) => "Active inbox subscriptions · ${subscriptions.len().to_str()} · Next expiry ${first.expires} UTC"
	Err(_) => "Active inbox subscriptions · 0 · Check the inbox by polling"
}

message_item : Store.History -> Html
message_item = |row| Html.li(
	[],
	[
		Html.span([Attr.class("badge ${row.state}")], [Html.text(row.state)]),
		Html.strong([], [Html.text("${row.sender} → ${row.recipient}")]),
		Html.p([], [Html.text(if (row.body.is_empty()) "Body removed after 30 days" else row.body)]),
		Html.small([], [Html.text("${row.at} · ${claim_count(row.attempts)} · ${webhook_status(row.delivery)}")]),
	],
)

claim_count : I64 -> Str
claim_count = |count| if (count == 1) "1 claim" else "${count.to_str()} claims"

webhook_status : Str -> Str
webhook_status = |status| match status {
	"" => "No webhook receipt"
	"transport" => "Webhook transport error"
	_ => "Last webhook status ${status}"
}

connection_item : Html, OAuth.Connection -> Html
connection_item = |csrf, connection| Html.li(
	[],
	[
		Html.form(
			[Attr.method("post"), Attr.action("/agents/disconnect")],
			[
				csrf,
				Html.input([Attr.type_("hidden"), Attr.name("id"), Attr.value(connection.id)]),
				Html.text("${connection.client} · ${connection.scope} "),
				Html.button([], [Html.text("Disconnect")]),
			],
		),
	],
)

expect claim_count(1) == "1 claim"
expect claim_count(0) == "0 claims"
expect webhook_status("") == "No webhook receipt"
expect webhook_status("204") == "Last webhook status 204"

passkeys = Html.script([Attr.src("/passkeys.js"), Attr.defer], [])
