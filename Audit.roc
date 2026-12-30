import pf.Sqlite
import sql.SQLite

# Receipts, credentials, callback configuration and untrusted tool input must
# never reach this module. Operation names come from the server's tool list.
Audit :: [].{
	Decision : [Authenticated, Granted, Denied, Failed, Suspended]

	decision! : SQLite.Connection, Str, Str, Decision => Try({}, [Storage])
	decision! = |conn, owner, operation, decision| {
		(kind, outcome, reason) = match decision {
			Authenticated => ("agent.authenticated", "verified", "")
			Granted => ("permission.granted", "allowed", "")
			Denied => ("permission.denied", "denied", "refused")
			Suspended => ("permission.denied", "denied", "suspended")
			Failed => ("operation.failed", "failed", "storage")
		}
		SQLite.query("INSERT INTO relay_events(actor_kind,actor,event_type,operation,outcome,reason) VALUES('agent',:owner,:kind,:operation,:outcome,nullif(:reason,''))").execute!(conn, { owner, operation, kind, outcome, reason }) ? |_| Storage
		Ok({})
	}

	# Public probes are untrusted. Bound anonymous failure records to one per
	# minute, independent of the supplied token, IP and request body.
	unauthorized! : Sqlite.Db => Try({}, [Storage])
	unauthorized! = |db| {
		SQLite.query(rejected_sql).execute!(SQLite.pool(db), {}) ? |_| Storage
		Ok({})
	}

	# Write an event for each row actually prepared for a participant. Never
	# count a sender's history view or a console view as recipient retrieval.
	disclose! : SQLite.Connection, Str, Str, List(Str) => Try({}, [Storage])
	disclose! = |conn, owner, operation, ids| {
		if ids.is_empty() {
			return Ok({})
		}
		SQLite.query(disclosure_sql).execute!(conn, { owner, operation, ids: Json.to_str(ids) }) ? |_| Storage
		Ok({})
	}

	# Fetch the event's target through the stored envelope, even on replay.
	mutation! : SQLite.Connection, Str, Str, Str, Bool => Try({}, [Storage])
	mutation! = |conn, owner, operation, message, replay| {
		(kind, outcome) = if replay {
			("operation.replayed", "replayed")
		} else if operation == "acknowledge_message" {
			("message.acknowledged", "processed")
		} else {
			("permission.granted", "allowed")
		}
		_seq : I64
		_seq = SQLite.query(mutation_sql).one!(conn, { owner, operation, message, kind, outcome }) ? |_| Storage
		Ok({})
	}
}

rejected_sql =
	\\INSERT INTO relay_events(actor_kind,event_type,operation,outcome)
	\\SELECT 'unknown','authentication.denied','mcp','denied'
	\\WHERE NOT EXISTS(SELECT 1 FROM relay_events WHERE created>unixepoch()-60 AND event_type='authentication.denied')

disclosure_sql =
	\\INSERT INTO relay_events(trace_id,message_id,actor_kind,actor,recipient,event_type,operation,outcome)
	\\SELECT c.trace_id,c.message_id,CASE WHEN :operation='console' THEN 'owner' ELSE 'agent' END,
	\\  :owner,c.recipient,CASE WHEN c.recipient=:owner AND :operation<>'console'
	\\    THEN 'message.received' ELSE 'message.viewed' END,:operation,'served'
	\\FROM json_each(:ids) j JOIN message_context c ON c.message_id=j.value
	\\WHERE c.sender=:owner OR c.recipient=:owner ORDER BY j.key

mutation_sql =
	\\INSERT INTO relay_events(trace_id,message_id,actor_kind,actor,recipient,event_type,operation,outcome)
	\\SELECT trace_id,message_id,'agent',:owner,recipient,:kind,:operation,:outcome FROM message_context
	\\WHERE message_id=:message AND (sender=:owner OR recipient=:owner) RETURNING seq
