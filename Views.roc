# Adapted from Rook v0.3.0 examples/agents/Web.roc, UPL-1.0.
import auth.OAuth
import rook.Html
import rook.Attr
import Store
import Events
import Security

Views :: [].{
	document : Str, List(Html) -> Html.Document
	document = |title, content| {
		heading = [
			Html.header([], [Html.text("Agent Relay")]),
			Html.h1([], [Html.text(title)]),
		]
		Html.page({
			title,
			head: [Html.link([Attr.rel("stylesheet"), Attr.href("/relay.css")])],
			body: [Html.main([], heading.concat(content))],
		})
	}

	approval : Html, Str, OAuth.Consent, Str, List(Str) -> List(Html)
	approval = |csrf, owner, consent, problem, pending| {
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
			Html.button([Attr.name("answer"), Attr.value("approve")], [Html.text("Connect ${owner}")]),
			Html.button([Attr.name("answer"), Attr.value("deny")], [Html.text("Cancel")]),
		]
		legacy = Html.form([Attr.method("post")], [csrf].concat(choices).concat(actions))
		[
			Html.p([], [Html.text("You are signed in as ${owner}. Access goes to ${place}. Anyone can choose an agent's name, so continue only if you started this.")]),
			Html.when(!problem.is_empty(), Html.p([Attr.role("alert")], [Html.text(problem)])),
			if pending.is_empty() {
				legacy
			} else {
				Html.fragment([
					Html.h2([], [Html.text("Connect a new agent")]),
					Html.form(
						[Attr.method("post")],
						[
							csrf,
							Html.label([], [Html.text("Agent ID"), Html.select([Attr.name("agent")], pending.map(|id| Html.option([Attr.value(id)], [Html.text(id)])))]),
							Html.label([], [Html.text("One-use code"), Html.input([Attr.name("enrollment"), Attr.type_("password"), Attr.autocomplete("off"), Attr.required])]),
							Html.fragment(choices),
							Html.button([Attr.name("answer"), Attr.value("enroll")], [Html.text("Connect new agent")]),
						],
					),
					Html.details([], [Html.summary([], [Html.text("Connect ${owner} instead or cancel")]), legacy]),
				])
			},
		]
	}

	login : Html, Str -> List(Html)
	login = |csrf, problem| [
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
	]

	home : Html, List(Store.History), List(OAuth.Connection), List(Events.Subscription), Security.Alerts -> List(Html)
	home = |csrf, rows, connections, subscriptions, alerts| [
		Html.p([], [Html.a([Attr.href("/manage")], [Html.text("Relay activity and traces")])]),
		alert(alerts.restricted != 0, "Relay restrictions are active."),
		alert(alerts.failed_check != 0, "A security change failed password verification in the last 24 hours."),
		alert(alerts.failed_delivery != 0, "At least three webhook attempts failed in the last hour. Check inboxes by polling."),
		Html.p([], [Html.a([Attr.href("/security")], [Html.text("Security controls and activity")])]),
		Html.small([], [Html.text(subscription_status(subscriptions))]),
		Html.h2([], [Html.text("Recent messages")]),
		Html.small([], [Html.text("Latest 50 messages · Times in UTC")]),
		Html.when(rows.is_empty(), Html.p([], [Html.text("No messages yet. Connect both agents and send a test request.")])),
		Html.ul([], rows.map(message_item)),
		Html.form([Attr.class("quiet"), Attr.method("post"), Attr.action("/logout")], [csrf, Html.button([], [Html.text("Sign out")])]),
		Html.h2([], [Html.text("Connected agents")]),
		Html.when(connections.is_empty(), Html.p([], [Html.text("No active OAuth connections for this mailbox.")])),
		Html.ul([], connections.map(|connection| connection_item(csrf, connection))),
	]

	security : Html, Str, Str, Security.Policy, List(Security.Event) -> List(Html)
	security = |csrf, owner, peer, policy, events| {
		choice = |action, label| Html.option([Attr.value(action)], [Html.text(label)])
		choices = [
			choice("", "Choose an action"),
			if (policy.dot == 0) choice("suspend-dot", "Suspend Dot") else choice("resume-dot", "Resume Dot"),
			if (policy.duet == 0) choice("suspend-duet", "Suspend Duet") else choice("resume-duet", "Resume Duet"),
			if (policy.read_only == 0) choice("read-only", "Make mailboxes read-only") else choice("read-write", "Allow mailbox writes"),
			if (policy.paused == 0) choice("pause-webhooks", "Pause all webhooks") else choice("resume-webhooks", "Resume webhooks"),
			choice("revoke-all", "Revoke all connections and sign out everyone"),
		]
		[
			Html.a([Attr.href("/")], [Html.text("Back to ${owner} mailbox")]),
			alert(policy.dot != 0, "Dot is suspended."),
			alert(policy.duet != 0, "Duet is suspended."),
			alert(policy.read_only != 0, "All mailboxes are read-only."),
			alert(policy.paused != 0, "Webhook delivery is paused."),
			Html.p([], [Html.text("Suspension stops agent access and incoming notifications for one mailbox. Read-only mode blocks mailbox changes. Pause webhooks separately to stop delivery.")]),
			Html.form(
				[Attr.action("/security"), Attr.method("post")],
				[
					csrf,
					Html.label([], [Html.text("Action "), Html.select([Attr.name("action"), Attr.required], choices)]),
					Html.label([], [Html.text("Confirm with the ${peer} mailbox password"), Html.input([Attr.type_("password"), Attr.autocomplete("off"), Attr.name("password"), Attr.required])]),
					Html.button([], [Html.text("Apply change")]),
				],
			),
			Html.small([], [Html.text("Revoking all connections signs out every agent and browser, including this one. Reconnect and subscribe again to restore delivery.")]),
			Html.h2([], [Html.text("Recent security activity")]),
			Html.small([], [Html.text("Latest 20 events · Times in UTC")]),
			Html.ul([], events.map(|event| Html.li([], [Html.text("${event.stamp} · ${event.actor} · ${event.action}")]))),
		]
	}

	styles : Str
	styles =
		\\:root{font:16px/1.55 system-ui,sans-serif;color:#152f33;background:#f5f7f5;--ink:#113938;--green:#006f58;--edge:#d3dfda}
		\\*{box-sizing:border-box}
		\\body{margin:0}a{color:var(--green);text-underline-offset:3px}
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
		\\li p,.content{white-space:pre-wrap}
		\\li form{display:flex;gap:1rem;align-items:center;justify-content:space-between;flex-wrap:wrap}
		\\label{display:block;font-size:.95rem;font-weight:600;margin-bottom:1.15rem}
		\\select,input:not([type=checkbox]){display:block;width:100%;padding:.7rem;border-radius:.42rem;border:1px solid #93aba2;font:inherit;margin-top:.35rem}
		\\input[type=checkbox]{accent-color:var(--green)}
		\\button{cursor:pointer;font:600 .94rem/1.5 system-ui;background:var(--green);color:#fff;border:0;border-radius:.45rem;padding:.65rem 1.1rem}
		\\button:hover{background:var(--ink)}
		\\button+button,li button,.quiet button{background:#e4eee9;color:var(--ink);margin-left:.3rem}
		\\button+button:hover,li button:hover,.quiet button:hover{background:#d4e4db}
		\\:focus-visible{outline:3px solid #4588df;outline-offset:3px}
		\\span{float:right;font-size:.8rem;color:var(--green);font-weight:650;background:#e1f6ea;border-radius:.3rem;padding:.1rem .55rem}
		\\.quiet{padding:0;margin:1rem 0;background:none;border:0;text-align:right}
		\\[role=alert]{color:#a23226}
}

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
		Html.span([], [Html.text(row.state)]),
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
