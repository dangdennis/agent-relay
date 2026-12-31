import webhook.Destination
import webhook.Webhook
import pf.Sqlite
import mcp.Mcp
import jobs.Jobs
import rook.Codec
import rook.JsonValue
import rook.Res
import sql.SQLite
import Security
import Audit
import rook.Duration

Events :: [].{
	schema : List(Str)
	schema = [
		"CREATE TABLE subscriptions(sid TEXT PRIMARY KEY, grant_id TEXT NOT NULL, sealed TEXT NOT NULL, expires INTEGER NOT NULL) STRICT",
		"CREATE TRIGGER drop_subscriptions AFTER DELETE ON rook_oauth_connections BEGIN DELETE FROM subscriptions WHERE grant_id=OLD.id; END",
		"CREATE TABLE delivery_attempts(event TEXT NOT NULL, sid TEXT NOT NULL, status TEXT NOT NULL, created INTEGER NOT NULL DEFAULT(unixepoch())) STRICT",
	]

	handle! : Sqlite.Db, Str, Str, Webhook, Mcp.EventRequest => Res
	handle! = |db, owner, grant, callback, call| {
		operation = match call.method() {
			ListEvents => "events/list"
			Subscribe => "events/subscribe"
			Unsubscribe => "events/unsubscribe"
		}
		answer = subscription!(db, grant, callback, call)
		decision = match answer {
			Ok(_) => Granted
			Err(Storage) => Failed
			Err(_) => Denied
		}
		_ = Audit.decision!(SQLite.pool(db), owner, operation, decision)
		match answer {
			Ok(value) => call.respond(value)
			Err(Invalid) => call.reject({ code: -32602, message: "Invalid event parameters", reason: "invalid_params" })
			Err(Paused) => call.reject({ code: -32015, message: "Subscriptions paused by owner", reason: "paused" })
			Err(Callback) => call.reject({ code: -32015, message: "Callback verification failed", reason: "challenge_failed" })
			Err(Storage) => call.reject({ code: -32603, message: "Cannot store subscription", reason: "unavailable" })
		}
	}

	Subscription : { sid : Str, expires : Str }

	active! : SQLite.Connection, Str => Try(List(Subscription), Sqlite.QueryError)
	active! = |conn, owner| SQLite.query(active_sql).all!(conn, { owner, now: Jobs.now!().to_unix_seconds() })

	enqueue! : Sqlite.Transaction, Str, Str => Try({}, [Storage])
	enqueue! = |tx, owner, message| {
		subscriptions = active!(SQLite.within(tx), owner) ? |_| Storage
		for row in subscriptions {
			id = Jobs.Id.parse("evt_${message}_${row.sid}") ? |_| Storage
			added = Jobs.enqueue!(tx, { id, stage: "notify", input: Json.to_str({ message, sid: row.sid }) }, Jobs.now!()) ? |_| Storage
			if added == Added {
				lifecycle!(tx, message, id.to_str(), Queued) ? |_| Storage
			}
		}
		Ok({})
	}

	step! : Sqlite.Db, Webhook, Jobs.Job => Jobs.Step
	step! = |db, callback, job| {
		{ sid, message } = match notification(job.input) {
			Ok(details) => details
			Err(_) => return { next: Fail("invalid notification"), writes: [] }
		}
		event = job.id.to_str()
		# Commit a durable attempt ID before touching the network. An attempt
		# without a fenced result has unknown outcome after a worker crash.
		start = SQLite.transaction!(db, |tx| prepare_delivery!(tx, sid, message, job))
		target = match start {
			Err(_) => return { next: Retry("storage"), writes: [] }
			Ok(Skip) => return { next: Complete, writes: [Exec(|tx| lifecycle!(tx, message, event, Skipped))] }
			Ok(Defer) => return { next: SleepFor("notify", Duration.minutes(1)), writes: [Exec(|tx| lifecycle!(tx, message, event, Deferred))] }
			Ok(Ready(row)) => row
		}
		sealed = target.sealed
		payload : JsonValue
		payload = Object([
			("name", String(event_name)),
			("timestamp", String(target.stamp)),
			("eventId", String(event)),
			("data", Object([("message_id", String(message))])),
		])
		delivery : Try(Webhook.Delivery, Webhook.Error)
		delivery = match Destination.from_storage(sealed) {
			Err(_) => Err(InvalidCredentials)
			Ok(destination) => callback.deliver!({ subscription_id: sid, event_id: event, destination, payload })
		}
		{ status, next } = outcome(delivery)
		writes : List(Jobs.Write)
		writes = [
			Exec(
				|tx| {
					tx.execute!({ query: "INSERT INTO delivery_attempts(event,sid,status) VALUES(:event,:sid,:status)", params: { event, sid, status } })?
					tx.execute!({ query: finish_sql, params: { event, status, attempt: target.attempt } })
				},
			),
		]
		if delivery == Ok(Gone) {
			# A renewal reuses the ID but always seals a new callback. A delayed
			# response must only retire the version that received this event.
			retire = Exec(|tx| tx.execute!({ query: "DELETE FROM subscriptions WHERE sid=:sid AND sealed=:sealed", params: { sid, sealed } }))
			return { next, writes: writes.append(retire) }
		}
		{ next, writes }
	}
}

lifecycle! : Sqlite.Transaction, Str, Str, [Queued, Skipped, Deferred] => Try({}, Sqlite.QueryError)
lifecycle! = |tx, message, event, phase| {
	outcome_code = match phase {
		Queued => "queued"
		Skipped => "skipped"
		Deferred => "deferred"
	}
	tx.execute!({ query: lifecycle_sql, params: { message, event, outcome_code } })
}

lifecycle_sql =
	\\INSERT INTO relay_events(trace_id,message_id,notification_id,actor_kind,recipient,event_type,outcome)
	\\SELECT trace_id,message_id,:event,'system',recipient,'delivery.'||:outcome_code,:outcome_code FROM message_context WHERE message_id=:message

prepare_delivery! : Sqlite.Transaction, Str, Str, Jobs.Job => Try([Skip, Defer, Ready({ sealed : Str, stamp : Str, attempt : Str })], Sqlite.QueryError)
prepare_delivery! = |tx, sid, message, job| {
	conn = SQLite.within(tx)
	found : [Some({ sealed : Str, stamp : Str, deferred : I64 }), None]
	found = SQLite.query(delivery_sql).optional!(conn, { sid, message })?
	match found {
		None => Ok(Skip)
		Some(row) if row.deferred != 0 => Ok(Defer)
		Some(row) => {
			kind = if job.attempt > 1 {
				"delivery.retried"
			} else {
				"delivery.started"
			}
			attempt : Str
			attempt = SQLite.query(start_sql).one!(conn, { message, event: job.id.to_str(), kind })?
			Ok(Ready({ sealed: row.sealed, stamp: row.stamp, attempt }))
		}
	}
}

start_sql =
	\\INSERT INTO relay_events(trace_id,message_id,notification_id,actor_kind,recipient,event_type,outcome)
	\\SELECT trace_id,message_id,:event,'system',recipient,:kind,'started'
	\\FROM message_context WHERE message_id=:message RETURNING event_id

# Jobs.commit! updates state before running Exec. Use the actual transition,
# including retry exhaustion, rather than copying Rook's backoff policy.
finish_sql =
	\\INSERT INTO relay_events(trace_id,message_id,notification_id,parent_event_id,actor_kind,recipient,event_type,outcome,reason)
	\\SELECT e.trace_id,e.message_id,:event,e.event_id,'system',e.recipient,
	\\  CASE j.state WHEN 'complete' THEN 'delivery.accepted' WHEN 'pending' THEN 'delivery.retry_scheduled' ELSE 'delivery.failed' END,
	\\  CASE j.state WHEN 'complete' THEN 'accepted' WHEN 'pending' THEN 'retry' ELSE 'failed' END,:status
	\\FROM relay_events e JOIN rook_jobs j ON j.id=:event WHERE e.event_id=:attempt

notification : Str -> Try({ sid : Str, message : Str }, [Invalid])
notification = |input| {
	data : { sid : Str, message : Str }
	data = JsonValue.parse_typed(input) ? |_| Invalid
	if data.sid.is_empty() or data.message.is_empty() {
		return Err(Invalid)
	}
	Ok(data)
}

expect notification(Json.to_str({ message: "m", sid: "s" })) == Ok({ message: "m", sid: "s" })
expect notification("{}") == Err(Invalid)
expect notification("{\"sid\":\"s\",\"message\":42}") == Err(Invalid)

active_sql =
	\\SELECT s.sid,datetime(min(s.expires,c.expires),'unixepoch') AS expires
	\\FROM subscriptions s JOIN agent_grants c ON s.grant_id=c.id
	\\WHERE c.owner=:owner AND (c.status='active' OR (c.status='suspended'
	\\ AND EXISTS(SELECT 1 FROM connections a WHERE a.id=c.owner AND a.queue_suspended)))
	\\ AND c.transport='push' AND min(s.expires,c.expires)>:now
	\\ORDER BY expires

# Recheck the grant and pending state after queueing, before calling the network.
delivery_sql =
	\\SELECT s.sealed,(c.paused OR c.suspended) AS deferred,strftime('%Y-%m-%dT%H:%M:%SZ',m.created,'unixepoch') AS stamp
	\\FROM subscriptions s JOIN agent_grants c ON s.grant_id=c.id
	\\JOIN messages m ON m.recipient=c.owner
	\\WHERE s.sid=:sid AND m.id=:message AND m.state='pending' AND c.transport='push' AND c.status IN ('active','suspended')
	\\  AND min(c.expires,s.expires)>unixepoch()

outcome : Try(Webhook.Delivery, Webhook.Error) -> { status : Str, next : Jobs.Next }
outcome = |delivery| match delivery {
	Ok(Accepted(code)) => { status: code.to_str(), next: Complete }
	Ok(Gone) => { status: "410", next: Fail("gone") }
	Ok(Retryable(code)) => { status: code.to_str(), next: Retry("temporary failure") }
	Ok(Rejected(code)) => { status: code.to_str(), next: Fail("callback rejected") }
	Err(Timeout) => { status: "timeout", next: Retry("callback timeout") }
	Err(Transport) | Err(Unavailable) => { status: "transport", next: Retry("temporary failure") }
	Err(InvalidCredentials) => { status: "invalid_credentials", next: Fail("cannot open destination") }
	Err(InvalidDestination) => { status: "invalid_destination", next: Fail("blocked destination") }
	Err(ResponseTooLarge) => { status: "response_too_large", next: Fail("oversized response") }
	Err(InvalidRequest) | Err(ChallengeFailed) => { status: "invalid_request", next: Fail("invalid request") }
}

expect outcome(Ok(Accepted(204))).next == Complete
expect outcome(Ok(Retryable(429))).next == Retry("temporary failure")
expect outcome(Err(Timeout)).next == Retry("callback timeout")
expect outcome(Err(InvalidCredentials)).next == Fail("cannot open destination")
expect outcome(Ok(Rejected(302))).next == Fail("callback rejected")

string : JsonValue, Str -> Str
string = |obj, name| (obj.get(name) ?? Null).as_str() ?? ""

event_name = "inbox.message_created"

catalog : JsonValue
catalog = {
	schema = |properties, required| Object([("type", String("object")), ("properties", Object(properties)), ("required", Array(required)), ("additionalProperties", Bool(False))])
	event = Object([
		("name", String(event_name)),
		("description", String("New message for this mailbox. Check list_inbox and claim pending items.")),
		("delivery", Array([String("webhook")])),
		("inputSchema", schema([], [])),
		("payloadSchema", schema([("message_id", Object([("type", String("string"))]))], [String("message_id")])),
	])
	Object([("events", Array([event]))])
}

Change : [ListEvents, Unsubscribe(Str), Subscribe({ sid : Str, url : Str, secret : Str, seconds : I64 })]

parse_change : Str, Mcp.EventMethod, JsonValue -> Try(Change, [Invalid])
parse_change = |grant, method, params| {
	if method == ListEvents {
		return Ok(ListEvents)
	}
	delivery = params.get("delivery") ?? Null
	url = string(delivery, "url")
	args = params.get("arguments") ?? Object([])
	if string(params, "name") != event_name or args != Object([]) or string(delivery, "mode") != "webhook" {
		return Err(Invalid)
	}
	if !url.starts_with("https://") or url.count_utf8_bytes() > 4096 {
		return Err(Invalid)
	}
	# Preserve the grant-bound ID across renewals, key rotations and upgrades.
	sid = Codec.sha256_hex(Json.to_str({ name: event_name, grant, url }).to_utf8())
	if method == Unsubscribe {
		return Ok(Unsubscribe(sid))
	}
	seconds = lifetime(params.get("ttlMs") ?? Null)?
	secret = string(delivery, "secret")
	if !secret.starts_with("whsec_") {
		return Err(Invalid)
	}
	Ok(Subscribe({ sid, url, secret, seconds }))
}

subscription! : Sqlite.Db, Str, Webhook, Mcp.EventRequest => Try(JsonValue, [Storage, Invalid, Callback, Paused])
subscription! = |db, grant, callback, call| {
	change = parse_change(grant, call.method(), call.params()) ? |_| Invalid
	conn = SQLite.pool(db)
	{ sid, url, secret, seconds } = match change {
		ListEvents => return Ok(catalog)
		Unsubscribe(id) => {
			SQLite.query("DELETE FROM subscriptions WHERE sid=:sid AND grant_id=:grant").execute!(conn, { sid: id, grant }) ? |_| Storage
			return Ok(Object([]))
		}
		Subscribe(request) => request
	}
	reservation : [Some({ sealed : Str, expires : I64 }), None]
	reservation = SQLite.query(prepare_sql).optional!(conn, { sid, grant }) ? |_| Storage
	prior = match reservation {
		Some(row) => row
		None => {
			policy = Security.policy!(conn)?
			if policy.paused != 0 or policy.read_only != 0 {
				return Err(Paused)
			}
			return Err(Storage)
		}
	}
	expected = prior.sealed
	destination = if prior.expires == 0 {
		match callback.register!({ subscription_id: sid, url, signing_secret: secret }) {
			Ok(verified) => verified
			Err(_) => {
				SQLite.query(cancel_sql).execute!(conn, { sid, grant, expected }) ? |_| Storage
				return Err(Callback)
			}
		}
	} else {
		existing = Destination.from_storage(expected) ? |_| Storage
		callback.renew!({ subscription_id: sid, destination: existing, signing_secret: secret }) ? |_| Callback
	}
	sealed = destination.to_storage()
	refresh : Str
	refresh = SQLite.query(renew_sql).one!(conn, { sid, grant, sealed, seconds, expected }) ? |_| Storage
	Ok(Object([("id", String(sid)), ("refreshBefore", String(refresh)), ("cursor", Null), ("truncated", Bool(False))]))
}

# The same grant must authorize both sides of the network call.
can_subscribe = "c.id=:grant AND c.transport='push' AND min(c.expires,c.access_expires)>unixepoch() AND c.paused=0 AND c.suspended=0 AND c.read_only=0"

# Dynamic agents verify one destination during testing. Only the same
# grant-bound destination can renew after activation. A different URL needs
# another enrollment and probe. Keep existing clients' multi-subscription API.
permitted_destination =
	\\(c.multiple OR
	\\ (c.status='testing' AND NOT EXISTS(SELECT 1 FROM subscriptions s WHERE s.grant_id=c.id AND s.sid<>:sid AND s.expires>0)) OR
	\\ EXISTS(SELECT 1 FROM subscriptions s WHERE s.grant_id=c.id AND s.sid=:sid AND s.expires>0))

# Reserve new registrations before the challenge, without storing credentials.
# An expiry of zero excludes pending rows from the console and delivery.
# A renewal keeps its active destination until the replacement is verified.
prepare_sql =
	\\INSERT INTO subscriptions(sid,grant_id,sealed,expires)
	\\SELECT :sid,c.id,hex(randomblob(16)),0 FROM agent_grants c
	\\WHERE ${can_subscribe} AND ${permitted_destination}
	\\ON CONFLICT(sid) DO UPDATE SET
	\\  sealed=iif(subscriptions.expires>unixepoch(),subscriptions.sealed,excluded.sealed),
	\\  expires=iif(subscriptions.expires>unixepoch(),subscriptions.expires,0)
	\\WHERE subscriptions.grant_id=:grant
	\\RETURNING sealed,expires

cancel_sql = "DELETE FROM subscriptions WHERE sid=:sid AND grant_id=:grant AND expires=0 AND sealed=:expected"

# Only finish the exact reservation or renewal that started the challenge.
# Unsubscribe deletes the row, and a newer registration changes the token.
renew_sql =
	\\UPDATE subscriptions SET sealed=:sealed,expires=min(unixepoch()+:seconds,c.expires)
	\\FROM agent_grants c
	\\WHERE subscriptions.sid=:sid AND subscriptions.grant_id=:grant
	\\  AND ${can_subscribe} AND ${permitted_destination} AND subscriptions.sealed=:expected
	\\  AND (subscriptions.expires=0 OR subscriptions.expires>unixepoch())
	\\RETURNING strftime('%Y-%m-%dT%H:%M:%SZ',expires,'unixepoch')

lifetime : JsonValue -> Try(I64, [Invalid])
lifetime = |value| match value {
	Null => Ok(86400.I64)
	Number(text) => {
		ttl = I64.from_str(text) ? |_| Invalid
		if ttl < 1000 {
			return Err(Invalid)
		}
		Ok(if (ttl > 86400000) 86400 else ttl // 1000)
	}
	_ => Err(Invalid)
}

expect lifetime(Null) == Ok(86400)
expect lifetime(Number("999")) == Err(Invalid)
expect lifetime(Number("1500")) == Ok(1)
expect lifetime(Number("86400001")) == Ok(86400)
