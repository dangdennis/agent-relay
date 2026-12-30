import Activity
import Store
import rook.Attr
import rook.Html
import rook.Uri

Dashboard :: [].{
	unlock : Html, Str -> List(Html)
	unlock = |csrf, peer| [
		Html.p([], [Html.text("Confirm the other mailbox password to inspect relay traffic and manage agents for 10 minutes.")]),
		Html.form(
			[Attr.method("post"), Attr.action("/security")],
			[
				csrf,
				Html.input([Attr.type_("hidden"), Attr.name("action"), Attr.value("activity")]),
				Html.label([], [Html.text("Confirm with the ${peer} mailbox password"), Html.input([Attr.type_("password"), Attr.name("password"), Attr.autocomplete("off"), Attr.required])]),
				Html.button([], [Html.text("Open activity")]),
			],
		),
		Html.a([Attr.href("/")], [Html.text("Back to mailbox")]),
	]

	page : Activity.Page -> Html.Document
	page = |data| {
		f = data.filters
		s = data.summary
		newest = f.cursor == 0
		Html.page({
			title: "Relay activity",
			head: [Html.link([Attr.rel("stylesheet"), Attr.href("/activity.css")])],
			body: [
				Html.header(
					[],
					[
						Html.a([Attr.href("/manage")], [Html.strong([], [Html.text("⇄  Agent Relay")])]),
						Html.nav([], [link("/manage/agents", "Agents"), link("/", "Mailbox"), link("/security", "Security"), link("/manage?kind=problems", "Failures")]),
					],
				),
				Html.main(
					[Attr.data("cursor", data.latest.to_str())],
					[
						Html.div(
							[Attr.class("title")],
							[
								Html.h1([], [Html.text("Relay activity")]),
								Html.small([Attr.id("live")], [Html.text("Snapshot · UTC")]),
							],
						),
						Html.p([], [Html.text("Only activity through this relay is visible. A webhook receipt confirms transport acceptance.")]),
						filters(f),
						Html.div(
							[Attr.id("results")],
							[
								Html.section(
									[Attr.class("stats")],
									[
										metric("Active agents", s.active),
										metric("Messages sent", s.sent),
										metric("Failures", s.failed),
										metric("Blocked", s.denied),
									],
								),
								Html.section(
									[Attr.class("flow")],
									[
										Html.h2([], [Html.text(if (f.kind == "all") "Message flow" else "Message activity by route")]),
										Html.when(data.edges.is_empty(), Html.p([], [Html.text("No matching routes in this window.")])),
										Html.div([Attr.class("edges")], data.edges.map(edge)),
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
						),
						Html.when(newest, Html.script([Attr.src("/activity.js"), Attr.defer], [])),
					],
				),
			],
		})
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

	styles =
		\\:root{color:#163430;background:#f4f7f6;font:15px/1.5 system-ui,sans-serif;--muted:#526864;--edge:#d7e1de;--green:#006e55}
		\\*{box-sizing:border-box}body{margin:0}a{color:var(--green);text-underline-offset:3px}a:hover{text-decoration-thickness:2px}
		\\header,main{max-width:71rem;padding:0 clamp(1rem,4vw,3rem);margin:auto}
		\\header,.title,nav,.edge{display:flex;align-items:center;justify-content:space-between;gap:1rem;flex-wrap:wrap}
		\\header{padding-block:1.2rem;border-bottom:1px solid var(--edge)}header strong{font-size:1.2rem}header a{text-decoration:none;font-weight:600}
		\\main{padding-block:2rem 4rem}h1,h2{margin:0;font-weight:650;letter-spacing:-.04em}h1{font-size:clamp(2rem,5vw,2.6rem)}h2{font-size:1.18rem}
		\\small,p,label{color:var(--muted)}small,label{font-size:.85rem}p{margin:.45rem 0 1.3rem;overflow-wrap:anywhere}
		\\form{display:grid;grid-template-columns:1fr 1fr 1.65fr auto auto;align-items:end;gap:.8rem}label{font-weight:600;min-width:0}
		\\input,select,button{display:block;min-width:0;width:100%;font:inherit;font-size:.95rem;padding:.65rem .8rem;height:2.8rem;background:white;border-radius:.55rem;color:inherit;border:1px solid #a3b7b1;margin-top:.25rem}
		\\button{background:var(--green);color:white;cursor:pointer;border-color:transparent;font-weight:600}button:hover{background:#06493f}form a{padding:.65rem}
		\\.stats,.edges{display:grid;gap:.8rem;grid-template-columns:repeat(4,1fr)}.stats,.flow,.history{margin-top:1.2rem}
		\\.stats div,.flow,.history{border:1px solid var(--edge);border-radius:.9rem;padding:1.2rem;background:white}
		\\.stats strong{display:block;font-size:2rem;font-weight:600;letter-spacing:-.04em}.stats div:first-child{background:#103e36;color:white}.stats div:first-child small{color:#a9e9d3}
		\\.edges{grid-template-columns:repeat(auto-fit,minmax(min(100%,18rem),1fr))}.edge{margin-top:.85rem;background:#f4f8f7;padding:.85rem 1.1rem;border-radius:.65rem;gap:.65rem}
		\\.edge strong{overflow-wrap:anywhere;min-width:0}.arrow{flex:1;text-align:center;color:var(--green);border-bottom:2px solid #78b7a6;line-height:1.8}.arrow:after{content:'→';float:right}
		\\ul{list-style:none;padding:0;margin:1rem 0}li{display:grid;grid-template-columns:10.5rem 1.4fr 1fr 1fr auto;align-items:center;gap:.75rem;border-top:1px solid var(--edge);padding:.9rem 0}
		\\li>*{min-width:0;overflow-wrap:anywhere}li small{display:block}time,code{font: .8rem/1.6 ui-monospace,monospace;color:var(--muted)}code{margin-right:1rem}
		\\summary{cursor:pointer;font-weight:600}details small{margin-top:.4rem}.badge{justify-self:start;font-size:.8rem;font-weight:650;padding:.23rem .6rem;border-radius:.45rem;background:#e0f4eb;color:#096046}
		\\.denied,.failed,.unsuccessful{background:#fce7df;color:#9f3915}.retry,.started,.deferred{background:#fff0c9;color:#734606}
		\\li nav{justify-content:end;gap:.7rem;font-size:.9rem}#live{font-variant-numeric:tabular-nums}#live:before{content:'●';color:var(--green);margin-right:.45rem}
		\\@media(max-width:790px){form,.stats{grid-template-columns:repeat(2,minmax(0,1fr))}label:nth-child(3){grid-column:1/-1}li{grid-template-columns:1fr auto;gap:.5rem}li time{grid-column:1/-1}li nav{justify-content:start}header nav{gap:.85rem}li>div{text-align:right}.stats div,.history,.flow{padding:.95rem}select,input{font-size:1rem}}

	script =
		\\const root = document.querySelector('main'), statusLine = document.getElementById('live');
		\\let events, busy = false;
		\\async function refresh() {
		\\  if (busy || document.hidden) return;
		\\  busy = true;
		\\  try {
		\\    const page = await fetch(location.href, {cache:'no-store'});
		\\    if (!page.ok) throw Error();
		\\    const next = new DOMParser().parseFromString(await page.text(), 'text/html');
		\\    if (!next.getElementById('results')) return location.reload();
		\\    if (document.querySelector('details[open], #results :focus')) return;
		\\    document.getElementById('results').replaceWith(next.getElementById('results'));
		\\    root.dataset.cursor = next.querySelector('main').dataset.cursor;
		\\  } catch { statusLine.textContent = 'Refresh unavailable'; }
		\\  finally { busy = false; }
		\\}
		\\function connect() {
		\\  events?.close();
		\\  if (document.hidden) return;
		\\  events = new EventSource('/manage/events?after=' + root.dataset.cursor);
		\\  for (const name of ['activity','heartbeat']) events.addEventListener(name, event => {
		\\    statusLine.textContent = 'Updated ' + new Date().toISOString().slice(11,19) + ' UTC';
		\\    if (event.data !== root.dataset.cursor) refresh();
		\\  });
		\\  events.onerror = () => { if (events.readyState === EventSource.CLOSED) refresh(); };
		\\}
		\\if (window.EventSource) { document.addEventListener('visibilitychange', connect); connect(); }
		\\else setInterval(refresh, 15000);
}

link = |href, label| Html.a([Attr.href(href)], [Html.text(label)])

metric = |label, value| Html.div([], [Html.small([], [Html.text(label)]), Html.strong([], [Html.text(I64.to_str(value))])])

edge : Activity.Link -> Html
edge = |row| Html.div(
	[Attr.class("edge")],
	[
		Html.strong([], [Html.text(row.sender)]),
		Html.span([Attr.class("arrow")], [Html.text(row.total.to_str())]),
		Html.strong([], [Html.text(row.recipient)]),
	],
)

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
			Html.label([], [Html.text("Search timeline"), Html.input([Attr.type_("search"), Attr.name("q"), Attr.placeholder("Agent, event or ID"), Attr.value(f.search)])]),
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
					Html.summary([], [Html.text(row.kind)]),
					Html.small([], [Html.text("Event ${row.event_id}")]),
					Html.when(!row.parent.is_empty(), Html.small([], [Html.text("Parent ${row.parent}")])),
					Html.when(!row.message.is_empty(), Html.small([], [Html.text("Message ${row.message}")])),
					Html.small([], [Html.text("${row.operation} ${row.reason}")]),
				],
			),
			Html.div([], [Html.text(row.actor), Html.when(!row.recipient.is_empty() and row.recipient != row.actor, Html.small([], [Html.text("To ${row.recipient}")]))]),
			Html.span([Attr.class("badge ${row.outcome}")], [Html.text(row.outcome)]),
			Html.nav([], [link(trace_url(row.trace), "Trace"), Html.when(!row.message.is_empty(), link(inspect, "Inspect"))]),
		],
	)
}
