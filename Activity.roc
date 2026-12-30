import pf.Sqlite
import pf.Sse
import rook.Req
import rook.Res
import sql.SQLite

# Metadata only. Opening one message takes a separate, audited Store read.
Activity :: [].{
	Filters : { window : Str, kind : Str, search : Str, trace : Str, cursor : I64 }
	Entry : { seq : I64, at : Str, event_id : Str, trace : Str, parent : Str, message : Str, actor : Str, recipient : Str, kind : Str, operation : Str, outcome : Str, reason : Str, source : Str }
	Summary : { active : I64, sent : I64, failed : I64, denied : I64 }
	Link : { sender : Str, recipient : Str, total : I64 }
	Bin : { stamp : Str, finish : Str, total : I64, peak : I64, volume : I64, height : I64 }
	Page : { filters : Filters, bins : List(Bin), summary : Summary, edges : List(Link), rows : List(Entry), latest : I64, more : Bool }

	windows = [("hour", "Last hour"), ("day", "Last 24 hours"), ("week", "Last 7 days"), ("all", "All time")]
	kinds = [("all", "All activity"), ("sent", "Messages sent"), ("received", "Inbox retrievals"), ("delivery", "Webhooks"), ("problems", "Failures & denials"), ("access", "Access & policy")]

	filters : Req -> Filters
	filters = |req| {
		choose = |options, name, fallback| {
			value = req.query(name) ?? ""
			if (options.any(|(key, _)| value == key)) value else fallback
		}
		trace = req.query("trace") ?? ""
		{
			window: choose(windows, "window", if (trace.is_empty()) "day" else "all"),
			kind: choose(kinds, "kind", "all"),
			search: (req.query("q") ?? "").trim(),
			trace,
			cursor: I64.from_str(req.query("cursor") ?? "") ?? 0,
		}
	}

	load! : Sqlite.Db, Filters => Try(Page, Sqlite.QueryError)
	load! = |db, selected| SQLite.snapshot!(
		db,
		|tx| {
			conn = SQLite.within(tx)
			seconds : I64
			seconds = match selected.window {
				"hour" => 3600
				"day" => 86400
				"week" => 604800
				_ => 0
			}
			since : I64
			since = SQLite.query("SELECT CASE WHEN :seconds=0 THEN 0 ELSE unixepoch()-:seconds END").one!(
				conn,
				{ seconds: seconds },
			)?
			summary : Summary
			summary = SQLite.query(summary_sql).one!(
				conn,
				{ since: since },
			)?
			bins : List(Bin)
			bins = SQLite.query(histogram_sql).all!(conn, { since: since })?
			edges : List(Link)
			edges = SQLite.query(link_sql).all!(conn, { since, kind: selected.kind })?
			rows : List(Entry)
			rows = SQLite.query(timeline_sql).all!(conn, { since, kind: selected.kind, search: selected.search, trace: selected.trace, cursor: selected.cursor })?
			latest = latest!(conn)?
			Ok({ summary, bins, filters: selected, edges, latest, rows: rows.take_first(30), more: rows.len() > 30 })
		},
	)

	# A finite SSE response uses the normal signed-in route and all its layers.
	# EventSource reconnects with a cursor. Send no names, bodies or credentials.
	updates! : Sqlite.Db, Req => Try(Res, [Unavailable])
	updates! = |db, req| {
		latest = latest!(SQLite.pool(db)) ? |_| Unavailable
		cursor = I64.from_str(req.header("Last-Event-ID") ?? (req.query("after") ?? "")) ?? 0
		id = Sse.event_id(latest.to_str()) ? |_| Unavailable
		name = if (cursor == latest) "heartbeat" else "activity"
		frame = Sse.Event.named_with(name, [latest.to_str()], { id, retry: Sse.retry_after(5000) })
		Ok(Res.bytes("text/event-stream", frame.to_bytes()).no_store())
	}
}

latest! : SQLite.Connection => Try(I64, Sqlite.QueryError)
latest! = |conn| SQLite.query("SELECT coalesce(max(seq),0) FROM relay_events").one!(conn, {})

summary_sql =
	\\SELECT count(DISTINCT actor) FILTER(WHERE event_type='agent.authenticated') AS active,
	\\ count(*) FILTER(WHERE event_type='message.sent') AS sent,
	\\ count(*) FILTER(WHERE outcome IN ('failed','unsuccessful')) AS failed,
	\\ count(*) FILTER(WHERE outcome='denied') AS denied
	\\FROM relay_events WHERE created>=:since

category =
	\\CASE :kind WHEN 'sent' THEN event_type='message.sent'
	\\ WHEN 'received' THEN event_type='message.received'
	\\ WHEN 'delivery' THEN event_type GLOB 'delivery.*'
	\\ WHEN 'problems' THEN outcome IN ('denied','failed','retry','unsuccessful')
	\\ WHEN 'access' THEN message_id IS NULL ELSE 1 END

link_sql =
	\\SELECT m.sender,m.recipient,count(*) AS total
	\\FROM relay_events e JOIN messages m ON m.id=e.message_id
	\\WHERE e.created>=:since AND ( (:kind='all' AND event_type='message.sent')
	\\ OR (:kind<>'all' AND (${category})) )
	\\GROUP BY m.sender,m.recipient ORDER BY total DESC,m.sender LIMIT 20

# Use the timestamp plus the unique sequence as a stable key for tied seconds,
# including historical records imported out of chronological order.
# A handoff joins two independent, participant-private threads. Expand both
# directions only in the elevated owner's timeline.
timeline_sql =
	\\WITH related AS (
	\\ SELECT h.trace_id AS child,c.trace_id AS parent FROM relay_events h
	\\ JOIN relay_events c ON c.event_id=h.parent_event_id AND c.event_type='message.handoff'
	\\ WHERE h.event_type='message.linked' AND :trace<>''
	\\), selected AS (
	\\ SELECT :trace UNION SELECT child FROM related WHERE parent=:trace
	\\ UNION SELECT parent FROM related WHERE child=:trace
	\\)
	\\SELECT seq,datetime(created,'unixepoch') AS at,event_id,trace_id AS trace,
	\\ coalesce(parent_event_id,parent_message_id,'') AS parent,coalesce(message_id,'') AS message,
	\\ coalesce(actor,actor_kind) AS actor,coalesce(recipient,'') AS recipient,event_type AS kind,
	\\ coalesce(operation,'') AS operation,outcome,coalesce(reason,'') AS reason,source
	\\FROM relay_events
	\\WHERE created>=:since AND (:trace='' OR trace_id IN (SELECT * FROM selected)) AND (${category})
	\\ AND (:cursor=0 OR (created,seq)<(SELECT created,seq FROM relay_events WHERE seq=:cursor))
	\\ AND (:search='' OR instr(lower(event_type),lower(:search))>0 OR instr(lower(actor),lower(:search))>0
	\\   OR instr(lower(recipient),lower(:search))>0 OR instr(trace_id,:search)>0 OR instr(message_id,:search)>0
	\\   OR instr(event_id,:search)>0 OR instr(operation,:search)>0 OR instr(outcome,:search)>0)
	\\ORDER BY created DESC,seq DESC LIMIT 31

# Equal UTC intervals across the same time window as the summary.
# Index range counts include quiet intervals, even on an empty relay.
histogram_sql =
	\\WITH RECURSIVE ticks(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM ticks WHERE i<35),
	\\ bounds AS (SELECT CASE WHEN :since=0 THEN min(coalesce((SELECT min(created) FROM relay_events),unixepoch()),unixepoch()-35)
	\\   ELSE :since END AS start, unixepoch()+1 AS stop),
	\\ intervals AS (SELECT i,start+i*(stop-start)/36 AS lo,start+(i+1)*(stop-start)/36 AS hi FROM ticks CROSS JOIN bounds),
	\\ bins AS (SELECT i,lo,hi,(SELECT count(*) FROM relay_events WHERE created>=lo AND created<hi) AS total FROM intervals),
	\\ totals AS (SELECT *,max(total) OVER () AS peak,sum(total) OVER () AS volume FROM bins)
	\\ SELECT strftime('%m/%d %H:%M:%S',lo,'unixepoch') AS stamp,strftime('%m/%d %H:%M:%S',hi-1,'unixepoch') AS finish,
	\\ total,peak,volume,CASE WHEN total=0 THEN 0 ELSE max(2,100*total/peak) END AS height FROM totals ORDER BY i
