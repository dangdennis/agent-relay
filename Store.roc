import Identity
import Vault
import Audit
import Security
import auth.Token
import pf.Sqlite
import rook.Codec
import rook.JsonValue
import sql.SQLite
import Events

Store :: [].{
	# Applied migrations are immutable. Append new migrations in Web.init!.
	schema : List(Str)
	schema = [
		"CREATE TABLE messages(id TEXT PRIMARY KEY, thread TEXT NOT NULL, parent TEXT UNIQUE, sender TEXT NOT NULL, recipient TEXT NOT NULL, body TEXT NOT NULL, created INTEGER NOT NULL DEFAULT(unixepoch()), state TEXT NOT NULL DEFAULT 'pending', lease TEXT, until_at INTEGER, attempts INTEGER NOT NULL DEFAULT 0, CHECK(sender<>recipient), CHECK(state IN ('pending','claimed','processed','review'))) STRICT",
		"CREATE INDEX inbox ON messages(recipient,state,created)",
		"CREATE INDEX conversation ON messages(thread,created)",
		"CREATE TABLE receipts(actor TEXT NOT NULL, op TEXT NOT NULL, key TEXT NOT NULL, fingerprint TEXT NOT NULL, result TEXT NOT NULL, created INTEGER NOT NULL DEFAULT(unixepoch()), PRIMARY KEY(actor,op,key)) STRICT",
	]

	# A reply creates a child in the completion transaction. A terminal ack
	# records the completed ID in its receipt. Never age a body from send time.
	retention_schema : List(Str)
	retention_schema = [
		"ALTER TABLE messages ADD COLUMN processed_at INTEGER",
		"ALTER TABLE messages ADD COLUMN retention_fallback_at INTEGER",
		"ALTER TABLE messages ADD COLUMN redacted_at INTEGER",
		backfill_replies,
		backfill_acks,
		# Preserve an unknown completion time while granting a full window from upgrade.
		"UPDATE messages SET retention_fallback_at=unixepoch() WHERE state='processed' AND processed_at IS NULL",
		"CREATE INDEX retention_due ON messages(coalesce(processed_at,retention_fallback_at)) WHERE state='processed' AND redacted_at IS NULL",
	]

	# Leave the envelope, claim count and all receipts intact for audit and replay.
	redact_sql =
		\\UPDATE messages SET body='',redacted_at=unixepoch()
		\\WHERE redacted_at IS NULL AND ${expired}

	Message : { id : Str, thread : Str, parent : Str, sender : Str, recipient : Str, body : Str, created : I64, state : Str }

	History : { id : Str, thread : Str, parent : Str, at : Str, recipient : Str, sender : Str, state : Str, attempts : I64, body : Str, delivery : Str }

	history! : Sqlite.Db, Vault, Str => Try(List(History), [Storage])
	history! = |db, vault, owner| {
		SQLite.transaction_with!(
			db,
			|_| Storage,
			|tx| {
				conn = SQLite.within(tx)
				rows : List(History)
				rows = SQLite.query(history_sql).all!(conn, { owner, cap: 50.I64 }) ? |_| Storage
				clear = decrypt!(vault, rows)?
				Audit.disclose!(conn, owner, "console", rows.map(|row| row.id))?
				Ok(clear)
			},
		)
	}

	history_sql =
		\\SELECT datetime(m.created,'unixepoch') AS at,m.id,m.thread,coalesce(m.parent,'') AS parent,m.sender,m.recipient,${visible_body},m.attempts,
		\\${effective_state},
		\\    coalesce((SELECT status FROM delivery_attempts
		\\        WHERE event = 'evt_' || m.id || '_' || sid ORDER BY rowid DESC LIMIT 1),
		\\        '') AS delivery
		\\FROM messages m WHERE m.sender=:owner OR m.recipient=:owner ORDER BY m.rowid DESC LIMIT :cap

	read! : Sqlite.Db, Vault, Security.Grant, [Inbox, Thread(Str)] => Try(List(Message), Error)
	read! = |db, vault, actor, what| SQLite.transaction_with!(
		db,
		|_| Storage,
		|tx| {
			owner = actor.owner
			conn = SQLite.within(tx)
			active : I64
			active = SQLite.query("SELECT count(*) FROM agent_grants WHERE ${Security.live} AND status='active'").one!(conn, actor) ? |_| Storage
			if active != 1 {
				return Err(Refused("disabled", "Mailbox access disabled."))
			}
			output : (Str, List(Message))
			output = match what {
				Inbox => ("list_inbox", SQLite.query(inbox_sql).all!(conn, { owner, cap: 10.I64 }) ? |_| Storage)
				Thread(thread) => ("get_thread", SQLite.query(thread_sql).all!(conn, { owner, thread }) ? |_| Storage)
			}
			(operation, rows) = output
			clear = decrypt!(vault, rows)?

			Audit.decision!(conn, owner, operation, Granted)?
			Audit.disclose!(conn, owner, operation, rows.map(|row| row.id))?
			Ok(clear)
		},
	)

	Inspection : { message : Message, delivery : Str, policy : Str }

	inspect! : Sqlite.Db, Vault, Identity.Operator, Str, Str => Try([Some(Inspection), None], [Storage, Denied])
	inspect! = |db, vault, operator, id, trace| SQLite.transaction_with!(
		db,
		|_| Storage,
		|tx| {
			conn = SQLite.within(tx)
			owner = operator.actor
			match Identity.require!(conn, operator, True) {
				Ok(_) => {}
				Err(Denied) => return Err(Denied)
				Err(Unavailable) => return Err(Storage)
			}
			rows : List(Message)
			rows = SQLite.query(inspect_sql).all!(conn, { id, trace }) ? |_| Storage
			match decrypt!(vault, rows)?.first() {
				Err(_) => Ok(None)
				Ok(msg) => {
					Audit.inspect!(conn, owner, msg.id)?
					evidence : { delivery : Str, policy : Str }
					evidence = SQLite.query(evidence_sql).one!(conn, { id: id }) ? |_| Storage
					Ok(Some({ message: msg, delivery: evidence.delivery, policy: evidence.policy }))
				}
			}
		},
	)

	Error : [Storage, Refused(Str, Str)]
	Mutation : [Send(Str, Str), Related(Str, Str, Str, Str), Claim(Str), Reply(Str, Str, Str), Acknowledge(Str, Str)]

	write! : Sqlite.Db, Vault, Security.Grant, Str, Mutation => Try(JsonValue, Error)
	write! = |db, vault, actor, key, mutation| {
		owner = actor.owner
		# Preserve the serialized v1 fingerprint, including unused fields, across upgrades.
		(op, recipient, body, id, lease) = match mutation {
			Related(message, token, dest, text) => ("send_related", dest, text, message, token)
			Send(dest, text) => ("send_message", dest, text, "", "")
			Claim(message) => ("claim_message", "", "", message, "")
			Reply(message, token, text) => ("reply_message", "", text, message, token)
			Acknowledge(message, token) => ("acknowledge_message", "", "", message, token)
		}
		if key.count_utf8_bytes() > 128 {
			return Err(Refused("key_size", "Supply a stable key of 1 to 128 bytes."))
		}
		if body.count_utf8_bytes() > 8192 {
			return Err(Refused("body_size", "Body must contain 1 to 8192 bytes."))
		}
		fingerprint = Codec.sha256_hex(Json.to_str({ recipient, body, id, lease }).to_utf8())
		fresh = Token.new!() ? |_| Storage
		SQLite.transaction_with!(
			db,
			|_| Storage,
			|tx| {
				conn = SQLite.within(tx)
				if !Security.can_write!(tx, actor)? {
					return Err(Refused("writes_disabled", "Mailbox write access disabled."))
				}
				saved : [Some({ fingerprint : Str, result : Str }), None]
				saved = SQLite.query("SELECT fingerprint,result FROM receipts WHERE actor=:owner AND op=:op AND key=:key").optional!(conn, { owner, op, key }) ? |_| Storage
				(result, replay) = match saved {
					Some(row) if row.fingerprint == fingerprint => (row.result, True)
					Some(_) => return Err(Refused("key_conflict", "Key already used with different input."))
					None => {
						created = apply!(tx, vault, owner, fresh.to_str(), mutation)?
						SQLite.query("INSERT INTO receipts(actor,op,key,fingerprint,result) VALUES(:owner,:op,:key,:fingerprint,:result)").execute!(conn, { owner, op, key, fingerprint, result: created }) ? |_| Storage
						(created, False)
					}
				}
				value = JsonValue.parse(result) ? |_| Storage
				message = (value.get("id") ?? Null).as_str() ? |_| Storage
				# A saved send or reply is still subject to its original route.
				if replay and (op == "send_message" or op == "send_related" or op == "reply_message") {
					target : Str
					target = SQLite.query("SELECT recipient FROM messages WHERE id=:message AND sender=:owner").one!(conn, { message, owner }) ? |_| Storage
					allowed!(conn, owner, target)?
				}
				Audit.mutation!(conn, owner, op, message, replay)?
				Ok(value)
			},
		)
	}
}

backfill_replies =
	\\UPDATE messages AS m SET processed_at=child.created
	\\FROM messages AS child WHERE m.state='processed' AND m.id=child.parent
	\\  AND child.thread=m.thread AND child.sender=m.recipient AND child.created>=m.created

# The original Roc receipt encodes True as a string. Accept JSON true as well.
backfill_acks =
	\\UPDATE messages AS m SET processed_at=r.created FROM receipts AS r
	\\WHERE m.state='processed' AND m.processed_at IS NULL
	\\  AND r.op='acknowledge_message' AND r.actor=m.recipient AND r.created>=m.created
	\\  AND m.id=CASE
	\\    WHEN NOT json_valid(r.result) THEN NULL
	\\    WHEN json_extract(r.result,'$.processed')='True' OR json_type(r.result,'$.processed')='true'
	\\      THEN json_extract(r.result,'$.id')
	\\  END

# Enforce the cutoff even between sweeps. Empty bodies are invalid on send.
expired = "state='processed' AND coalesce(processed_at,retention_fallback_at)<=unixepoch('now','-30 days')"

visible_body = "CASE WHEN ${expired} THEN '' ELSE body END AS body"

# Claim expiry is computed on read.
effective_state =
	\\    CASE WHEN m.state='claimed' AND until_at<=unixepoch() THEN
	\\        CASE WHEN attempts>=5 THEN 'review' ELSE 'pending' END
	\\        ELSE m.state END AS state

claimable =
	\\recipient=:owner AND attempts<5
	\\  AND (state='pending' OR (state='claimed' AND until_at<=unixepoch()))

inbox_sql =
	\\SELECT id,thread,coalesce(parent,'') AS parent,sender,recipient,body,created,'pending' AS state
	\\FROM messages WHERE ${claimable}
	\\ORDER BY rowid LIMIT :cap

evidence_sql =
	\\SELECT coalesce((SELECT outcome || coalesce(' · ' || reason,'') FROM relay_events
	\\  WHERE message_id=:id AND event_type GLOB 'delivery.*' ORDER BY seq DESC LIMIT 1),'No callback evidence') AS delivery,
	\\ coalesce((SELECT operation || ' · ' || outcome || coalesce(' · ' || reason,'') FROM relay_events
	\\  WHERE message_id=:id AND event_type GLOB 'permission.*' ORDER BY seq DESC LIMIT 1),'No recorded decision') AS policy

inspect_sql =
	\\SELECT id,thread,coalesce(parent,'') AS parent,sender,recipient,${visible_body},created,
	\\${effective_state}
	\\FROM messages m WHERE id=:id
	\\AND thread=(SELECT thread FROM relay_threads WHERE trace_id=:trace)

thread_sql =
	\\SELECT id,thread,coalesce(parent,'') AS parent,sender,recipient,${visible_body},created,
	\\${effective_state}
	\\FROM messages m WHERE thread=:thread AND (recipient=:owner OR sender=:owner)
	\\ORDER BY rowid LIMIT 50

apply! : Sqlite.Transaction, Vault, Str, Str, Store.Mutation => Try(Str, Store.Error)
apply! = |tx, vault, owner, fresh, mutation| match mutation {
	Send(dest, body) => insert!(tx, vault, { sender: owner, recipient: dest, id: fresh, thread: fresh, parent: "" }, body)
	Related(id, lease, dest, body) => {
		# Each recipient gets its own envelope and trace. Only the owner journal
		# connects the two. A handoff never closes or exposes the source claim.
		conn = SQLite.within(tx)
		source : [Some(Str), None]
		source = SQLite.query(source_sql).optional!(conn, { id, owner, lease, dest }) ? |_| Storage
		cause = match source {
			None => return Err(Refused("unavailable", "A fresh claimed root without a prior handoff is required."))
			Some(event) => event
		}
		result = insert!(tx, vault, { sender: owner, recipient: dest, id: fresh, thread: fresh, parent: "" }, body)?
		handoff : Str
		handoff = SQLite.query(handoff_sql).one!(conn, { cause, id, dest }) ? |_| Storage
		_seq : I64
		_seq = SQLite.query(link_sql).one!(conn, { handoff, id, fresh }) ? |_| Storage
		Ok(result)
	}
	Claim(id) => {
		acquired : [Some(Str), None]
		acquired = SQLite.query(claim_sql).optional!(SQLite.within(tx), { owner, id, lease: fresh }) ? |_| Storage
		match acquired {
			None => Err(Refused("unavailable", "Message unavailable or already claimed."))
			Some(_) => Ok(Json.to_str({ id, lease: fresh }))
		}
	}
	Reply(id, lease, body) => {
		parent = complete!(tx, owner, id, lease)?
		insert!(tx, vault, { sender: owner, recipient: parent.sender, id: fresh, thread: parent.thread, parent: id }, body)
	}
	Acknowledge(id, lease) => {
		_ = complete!(tx, owner, id, lease)?
		Ok(Json.to_str({ id, processed: True }))
	}
}

claim_sql =
	\\UPDATE messages SET state='claimed',lease=:lease,until_at=unixepoch()+600,attempts=attempts+1
	\\WHERE id=:id AND ${claimable}
	\\RETURNING id

complete_sql =
	\\UPDATE messages SET state='processed',processed_at=unixepoch(),lease=NULL,until_at=NULL
	\\WHERE id=:id AND recipient=:owner AND state='claimed' AND lease=:lease AND until_at>unixepoch()
	\\RETURNING thread,sender

complete! : Sqlite.Transaction, Str, Str, Str => Try({ thread : Str, sender : Str }, Store.Error)
complete! = |tx, owner, id, lease| {
	completed : [Some({ thread : Str, sender : Str }), None]
	completed = SQLite.query(complete_sql).optional!(SQLite.within(tx), { owner, id, lease }) ? |_| Storage
	match completed {
		None => Err(Refused("lease", "Missing, expired or stale claim."))
		Some(parent) => Ok(parent)
	}
}

budget_sql =
	\\SELECT (SELECT count(*) FROM messages WHERE thread=:thread AND created>unixepoch()-86400)>=8
	\\    OR (SELECT count(*) FROM messages WHERE sender=:sender AND created>unixepoch()-3600)>=30
	\\    OR (:root=1 AND (SELECT count(*) FROM messages
	\\        WHERE sender=:sender AND parent IS NULL AND created>unixepoch()-86400)>=20)

insert! : Sqlite.Transaction, Vault, Vault.Envelope, Str => Try(Str, Store.Error)
insert! = |tx, vault, envelope, body| {
	{ id, thread, parent, sender, recipient } = envelope
	conn = SQLite.within(tx)
	allowed!(conn, sender, recipient)?
	limited : I64
	limited = SQLite.query(budget_sql).one!(conn, { thread, sender, root: if (parent.is_empty()) 1.I64 else 0.I64 }) ? |_| Storage
	if limited != 0 {
		return Err(Refused("budget", "Conversation or sender budget reached. Ask the owner to review."))
	}
	sealed = vault.seal!(envelope, body)?
	SQLite.query("INSERT INTO messages(id,thread,parent,sender,recipient,body) VALUES(:id,:thread,nullif(:parent,''),:sender,:recipient,:sealed)").execute!(conn, { id, thread, parent, sender, recipient, sealed }) ? |_| Storage
	Events.enqueue!(tx, recipient, id) ? |_| Storage
	Ok(Json.to_str({ id, thread }))
}

decrypt! = |vault, rows| {
	var $result = []
	for row in rows {
		body = if row.body.is_empty() and row.state == "processed" {
			""
		} else {
			Vault.read!(vault, { id: row.id, thread: row.thread, parent: row.parent, sender: row.sender, recipient: row.recipient }, row.body)?
		}
		$result = $result.append({ ..row, body })
	}
	Ok($result)
}

allowed! : SQLite.Connection, Str, Str => Try({}, Store.Error)
allowed! = |conn, sender, recipient| {
	if Security.permitted!(conn, sender, recipient)? {
		Ok({})
	} else {
		Err(Refused("recipient", "Recipient is not permitted."))
	}
}

# Limit related sends to one hop and one branch per root. Check both sides of the link
# in the same immediate transaction as the insert.
source_sql =
	\\SELECT e.event_id FROM messages m JOIN relay_events e ON e.message_id=m.id AND e.event_type='message.claimed'
	\\WHERE m.id=:id AND m.recipient=:owner AND m.lease=:lease AND m.state='claimed' AND m.until_at>unixepoch()
	\\ AND m.parent IS NULL AND m.sender<>:dest
	\\ AND NOT EXISTS(SELECT 1 FROM relay_events h WHERE h.message_id=m.id AND h.event_type IN ('message.linked','message.handoff'))
	\\ORDER BY e.seq DESC LIMIT 1

link_sql =
	\\INSERT INTO relay_events(trace_id,message_id,parent_event_id,parent_message_id,actor_kind,actor,recipient,event_type,operation,outcome)
	\\SELECT trace_id,message_id,:handoff,:id,'agent',sender,recipient,'message.linked','send_related','linked'
	\\FROM message_context WHERE message_id=:fresh RETURNING seq

handoff_sql =
	\\INSERT INTO relay_events(trace_id,message_id,parent_event_id,actor_kind,actor,recipient,event_type,operation,outcome)
	\\SELECT trace_id,message_id,:cause,'agent',recipient,:dest,'message.handoff','send_related','linked'
	\\FROM message_context WHERE message_id=:id RETURNING event_id
