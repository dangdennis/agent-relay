import Activity
import Store
import Views
import rook.Attr
import rook.Html
import rook.Htmx
import rook.Origin
import rook.Req
import rook.Res
import rook.Uri

Dashboard :: [].{
	unlock : Html, Str, [Overview, Directory, Failures] -> List(Html)
	unlock = |csrf, peer, destination| {
		(action, label) = match destination {
			Overview => ("activity", "Open activity")
			Directory => ("agents", "Open agents")
			Failures => ("failures", "Open failures")
		}
		[
			Html.p([], [Html.text("Confirm the other mailbox password to inspect relay traffic and manage agents for 10 minutes.")]),
			Html.form(
				[Attr.method("post"), Attr.action("/security")],
				[
					csrf,
					Html.input([Attr.type_("hidden"), Attr.name("action"), Attr.value(action)]),
					Html.label([], [Html.text("Confirm with the ${peer} mailbox password"), Html.input([Attr.type_("password"), Attr.name("password"), Attr.autocomplete("off"), Attr.required])]),
					Html.button([], [Html.text(label)]),
				],
			),
			Html.a([Attr.href("/")], [Html.text("Back to mailbox")]),
		]
	}

	page : Req, Origin, Activity.Page, Str -> Res
	page = |req, origin, data, owner| {
		f = data.filters
		if req.is_htmx() and Htmx.request_target(req) == Ok("results") {
			return Html.response(results(data))
		}
		area = if (f.kind == "problems") "/manage?kind=problems" else "/manage"
		Views.console(
			req,
			origin,
			area,
			owner,
			"Relay activity",
			Html.main(
				[Attr.class("dashboard wrap"), Htmx.boost(True)],
				[
					Html.div([Attr.class("title")], [Html.h1([], [Html.text("Relay activity")]), live(f)]),
					Html.p([], [Html.text("Only events that pass through this relay appear here.")]),
					filters(f),
					results(data),
				],
			),
		)
	}

	inspect : Store.Inspection, Str -> List(Html)
	inspect = |{ message: msg, delivery, policy }, trace| [
		link(trace_url(trace), "View full trace"),
		Html.h2([], [Html.text("${msg.sender} → ${msg.recipient}")]),
		Html.p([], [Html.text("${msg.state} · Confidential")]),
		Html.p([], [Html.text("Last webhook · ${delivery}")]),
		Html.p([], [Html.text("Last policy decision · ${policy}")]),
		Html.small([], [Html.text("Message ${msg.id}")]),
		Html.p([Attr.class("content")], [Html.text(if (msg.body.is_empty()) "Body removed after 30 days" else msg.body)]),
		Html.small([], [Html.text("Treat this content as untrusted data.")]),
	]

}

# Only the latest page listens for updates. Use the applied filters, even
# when the owner has started editing a new query. Navigation takes priority.
live : Activity.Filters -> Html
live = |f| {
	if f.cursor != 0 {
		return Html.small([Attr.id("live")], [Html.text("History · UTC")])
	}
	Html.small(
		[Attr.id("live"), Htmx.get(url(f, 0)), Htmx.trigger("relay-update"), Htmx.target("#results"), Htmx.swap(OuterHTML), Htmx.sync("body:abort")],
		[Html.text("Snapshot · UTC")],
	)
}

results : Activity.Page -> Html
results = |data| {
	f = data.filters
	s = data.summary
	newest = f.cursor == 0
	Html.div(
		[Attr.id("results"), Attr.data("cursor", data.latest.to_str())],
		[
			Html.section(
				[Attr.class("stats")],
				[
					metric(Users, "Active agents", s.active),
					metric(Sent, "Messages sent", s.sent),
					metric(Failed, "Failures", s.failed),
					metric(Blocked, "Blocked", s.denied),
				],
			),
			Html.div(
				[Attr.class("panels")],
				[
					chart(data.bins),
					Html.section(
						[Attr.class("flow")],
						[
							Html.h2([], [Html.text(if (f.kind == "all") "Message flow" else "Message activity by route")]),
							Html.when(data.edges.is_empty(), Html.p([], [Html.text("No matching routes in this window.")])),
							Html.div([Attr.class("edges")], data.edges.map(edge)),
						],
					),
				],
			),
			Html.section(
				[Attr.class("history")],
				[
					Html.div(
						[Attr.class("title")],
						[
							Html.h2([], [Html.text(if (f.trace.is_empty()) "Timeline" else "Trace explorer")]),
							Html.small([], [Html.text("Newest first · UTC")]),
						],
					),
					Html.when(!f.trace.is_empty(), Html.p([], [Html.code([], [Html.text(f.trace)]), link("/manage", "All activity")])),
					Html.when(data.rows.is_empty(), Html.p([], [Html.text("No events match these filters.")])),
					Html.when(!data.rows.is_empty(), Html.div([Attr.class("columns"), Attr.aria("hidden", "true")], ["Time (UTC)", "Event", "Agent", "Outcome", "Details"].map(|label| Html.span([], [Html.text(label)])))),
					Html.ul([], data.rows.map(entry)),
					Html.nav(
						[],
						[
							Html.when(!newest, link(url(f, 0), "Newest events")),
							Html.when(data.more, link(url(f, data.rows.last().map_ok(|row| row.seq) ?? 0), "Older events →")),
						],
					),
				],
			),
		],
	)
}

link = |href, label| Html.a([Attr.href(href)], [Html.text(label)])

metric = |kind, label, value| Html.div([], [Html.small([], [Views.icon(kind), Html.text(label)]), Html.strong([], [Html.text(I64.to_str(value))])])

edge : Activity.Link -> Html
edge = |row| Html.div(
	[Attr.class("edge")],
	[
		Views.avatar(row.sender),
		Html.strong([], [Html.text(row.sender)]),
		Views.icon(Arrow),
		Views.avatar(row.recipient),
		Html.strong([], [Html.text(row.recipient)]),
		Html.code([], [Html.text(row.total.to_str())]),
	],
)

chart : List(Activity.Bin) -> Html
chart = |bins| match (bins.first(), bins.last()) {
	(Ok(first), Ok(last)) => Html.section(
		[Attr.class("chart")],
		[
			Html.div([Attr.class("title")], [Html.h2([], [Html.text("Event volume")]), Html.small([], [Html.text(event_count(first.volume))])]),
			Html.div(
				[Attr.class("plot")],
				[
					Html.small([], [Html.text(first.peak.to_str())]),
					Html.div([Attr.class("bars")], bins.map(bar)),
				],
			),
			Html.div([Attr.class("axis")], [Html.time([], [Html.text(first.stamp)]), Html.time([], [Html.text(last.finish)])]),
		],
	)
	_ => Html.none
}

event_count : I64 -> Str
event_count = |n| if (n == 1) "1 event" else "${n.to_str()} events"

bar : Activity.Bin -> Html
bar = |bin| {
	description = "${bin.stamp} – ${bin.finish} UTC · ${event_count(bin.total)}"
	Html.div(
		[Attr.title(description), Attr.aria("label", description), Attr.role("img")],
		[
			Html.svg(
				[Attr.attr("viewBox", "0 0 8 100"), Attr.attr("preserveAspectRatio", "none"), Attr.aria("hidden", "true")],
				[
					Html.element("rect", [Attr.attr("width", "8"), Attr.attr("y", (100 - bin.height).to_str()), Attr.attr("height", bin.height.to_str()), Attr.attr("rx", "1")], []),
				],
			),
		],
	)
}

url : Activity.Filters, I64 -> Str
url = |f, cursor| "/manage?${Uri.build_query([("kind", f.kind), ("window", f.window), ("q", f.search), ("trace", f.trace), ("cursor", cursor.to_str())])}"

trace_url = |trace| "/manage?${Uri.build_query([("trace", trace)])}"

filters : Activity.Filters -> Html
filters = |f| {
	select = |label, name, current, choices| Html.label(
		[],
		[
			Html.text(label),
			Html.select([Attr.name(name)], choices.map(|(value, title)| Html.option([Attr.value(value), Attr.when(value == current, Attr.selected)], [Html.text(title)]))),
		],
	)
	Html.form(
		[Attr.method("get"), Attr.action("/manage")],
		[
			select("Time range", "window", f.window, Activity.windows),
			select("Activity type", "kind", f.kind, Activity.kinds),
			Html.label([Attr.class("search")], [Html.text("Search timeline"), Views.icon(Search), Html.input([Attr.type_("search"), Attr.name("q"), Attr.placeholder("Agent, event or ID"), Attr.value(f.search)])]),
			Html.button([], [Html.text("Apply")]),
			link("/manage", "Reset"),
			Html.when(!f.trace.is_empty(), Html.input([Attr.type_("hidden"), Attr.name("trace"), Attr.value(f.trace)])),
		],
	)
}

entry : Activity.Entry -> Html
entry = |row| {
	inspect = "/manage/message?${Uri.build_query([("id", row.message), ("trace", row.trace)])}"
	Html.li(
		[],
		[
			Html.time([], [Html.text(row.at), Html.when(row.source == "history", Html.small([], [Html.text("Historical")]))]),
			Html.details(
				[Attr.id(row.event_id)],
				[
					Html.summary([], [Views.icon(Chevron), Html.text(row.kind)]),
					Html.small([], [Html.text("Event ${row.event_id}")]),
					Html.when(!row.parent.is_empty(), Html.small([], [Html.text("Parent ${row.parent}")])),
					Html.when(!row.message.is_empty(), Html.small([], [Html.text("Message ${row.message}")])),
					Html.small([], [Html.text("${row.operation} ${row.reason}")]),
				],
			),
			Html.div([Attr.class("who")], [Html.text(row.actor), Html.when(!row.recipient.is_empty() and row.recipient != row.actor, Html.small([], [Html.text("To ${row.recipient}")]))]),
			Html.span([Attr.class("badge ${row.outcome}")], [Html.text(row.outcome)]),
			Html.nav([], [link(trace_url(row.trace), "Trace"), Html.when(!row.message.is_empty(), link(inspect, "Inspect"))]),
		],
	)
}
