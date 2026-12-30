import Vault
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
		rows : List(History)
		rows = SQLite.query(history_sql).all!(SQLite.pool(db), { owner, cap: 50.I64 }) ? |_| Storage
		decrypt!(vault, rows)
	}

	history_sql =
		\\SELECT datetime(m.created,'unixepoch') AS at,m.id,m.thread,coalesce(m.parent,'') AS parent,m.sender,m.recipient,${visible_body},m.attempts,
		\\${effective_state},
		\\    coalesce((SELECT status FROM delivery_attempts
		\\        WHERE event = 'evt_' || m.id || '_' || sid ORDER BY rowid DESC LIMIT 1),
		\\        '') AS delivery
		\\FROM messages m WHERE m.sender=:owner OR m.recipient=:owner ORDER BY m.rowid DESC LIMIT :cap

	inbox! : Sqlite.Db, Vault, Str => Try(List(Message), [Storage])
	inbox! = |db, vault, owner| {
		rows : List(Message)
		rows = SQLite.query(inbox_sql).all!(SQLite.pool(db), { owner, cap: 10.I64 }) ? |_| Storage
		decrypt!(vault, rows)
	}

	thread! : Sqlite.Db, Vault, Str, Str => Try(List(Message), [Storage])
	thread! = |db, vault, owner, thread| {
		rows : List(Message)
		rows = SQLite.query(thread_sql).all!(SQLite.pool(db), { owner, thread }) ? |_| Storage
		decrypt!(vault, rows)
	}

	Error : [Storage, Refused(Str)]
	Mutation : [Send(Str), Claim(Str), Reply(Str, Str, Str), Acknowledge(Str, Str)]

	write! : Sqlite.Db, Vault, { owner : Str, grant : Str }, Str, Str, Mutation => Try(JsonValue, Error)
	write! = |db, vault, { owner, grant }, dest, key, mutation| {
		# Preserve the serialized v1 fingerprint, including unused fields, across upgrades.
		(op, recipient, body, id, lease) = match mutation {
			Send(text) => ("send_message", dest, text, "", "")
			Claim(message) => ("claim_message", "", "", message, "")
			Reply(message, token, text) => ("reply_message", "", text, message, token)
			Acknowledge(message, token) => ("acknowledge_message", "", "", message, token)
		}
		if key.count_utf8_bytes() > 128 {
			return Err(Refused("Supply a stable key of 1 to 128 bytes."))
		}
		if body.count_utf8_bytes() > 8192 {
			return Err(Refused("Body must contain 1 to 8192 bytes."))
		}
		fingerprint = Codec.sha256_hex(Json.to_str({ recipient, body, id, lease }).to_utf8())
		fresh = Token.new!() ? |_| Storage
		SQLite.transaction_with!(
			db,
			|_| Storage,
			|tx| {
				conn = SQLite.within(tx)
				# A policy change or revocation may have won the write lock since authentication.
				policy = Security.policy!(conn)?
				active : I64
				active = SQLite.query("SELECT count(*) FROM rook_oauth_connections WHERE id=:grant AND owner=:owner AND expires>unixepoch()").one!(conn, { grant, owner }) ? |_| Storage
				if active != 1 or policy.read_only != 0 or Security.suspended(policy, owner) {
					return Err(Refused("Mailbox write access disabled."))
				}
				saved : [Some({ fingerprint : Str, result : Str }), None]
				saved = SQLite.query("SELECT fingerprint,result FROM receipts WHERE actor=:owner AND op=:op AND key=:key").optional!(conn, { owner, op, key }) ? |_| Storage
				match saved {
					Some(row) => {
						if row.fingerprint != fingerprint {
							return Err(Refused("Key already used with different input."))
						}
						return JsonValue.parse(row.result).map_err(|_| Storage)
					}
					None => {}
				}
				result = apply!(tx, vault, owner, dest, fresh.to_str(), mutation)?
				SQLite.query("INSERT INTO receipts(actor,op,key,fingerprint,result) VALUES(:owner,:op,:key,:fingerprint,:result)").execute!(conn, { owner, op, key, fingerprint, result }) ? |_| Storage
				JsonValue.parse(result).map_err(|_| Storage)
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

inbox_sql =
	\\SELECT id,thread,coalesce(parent,'') AS parent,sender,recipient,body,created,'pending' AS state
	\\FROM messages WHERE recipient=:owner AND attempts<5
	\\  AND (state='pending' OR (state='claimed' AND until_at<=unixepoch()))
	\\ORDER BY rowid LIMIT :cap

thread_sql =
	\\SELECT id,thread,coalesce(parent,'') AS parent,sender,recipient,${visible_body},created,
	\\${effective_state}
	\\FROM messages m WHERE thread=:thread AND (recipient=:owner OR sender=:owner)
	\\ORDER BY rowid LIMIT 50

apply! : Sqlite.Transaction, Vault, Str, Str, Str, Store.Mutation => Try(Str, Store.Error)
apply! = |tx, vault, owner, dest, fresh, mutation| match mutation {
	Send(body) => insert!(tx, vault, { owner, dest, id: fresh, topic: fresh, parent: "", body })
	Claim(id) => {
		acquired : [Some(Str), None]
		acquired = SQLite.query(claim_sql).optional!(SQLite.within(tx), { owner, id, lease: fresh }) ? |_| Storage
		match acquired {
			None => Err(Refused("Message unavailable or already claimed."))
			Some(_) => Ok(Json.to_str({ id, lease: fresh }))
		}
	}
	Reply(id, lease, body) => {
		topic = complete!(tx, owner, id, lease)?
		insert!(tx, vault, { owner, dest, id: fresh, topic, parent: id, body })
	}
	Acknowledge(id, lease) => {
		_ = complete!(tx, owner, id, lease)?
		Ok(Json.to_str({ id, processed: True }))
	}
}

claim_sql =
	\\UPDATE messages SET state='claimed',lease=:lease,until_at=unixepoch()+600,attempts=attempts+1
	\\WHERE recipient=:owner AND id=:id AND attempts<5
	\\  AND (state='pending' OR (state='claimed' AND until_at<=unixepoch()))
	\\RETURNING id

complete_sql =
	\\UPDATE messages SET state='processed',processed_at=unixepoch(),lease=NULL,until_at=NULL
	\\WHERE id=:id AND recipient=:owner AND state='claimed' AND lease=:lease AND until_at>unixepoch()
	\\RETURNING thread

complete! : Sqlite.Transaction, Str, Str, Str => Try(Str, Store.Error)
complete! = |tx, owner, id, lease| {
	completed : [Some(Str), None]
	completed = SQLite.query(complete_sql).optional!(SQLite.within(tx), { owner, id, lease }) ? |_| Storage
	match completed {
		None => Err(Refused("Missing, expired or stale claim."))
		Some(topic) => Ok(topic)
	}
}

budget_sql =
	\\SELECT (SELECT count(*) FROM messages WHERE thread=:topic AND created>unixepoch()-86400)>=8
	\\    OR (SELECT count(*) FROM messages WHERE sender=:owner AND created>unixepoch()-3600)>=30
	\\    OR (:root=1 AND (SELECT count(*) FROM messages
	\\        WHERE sender=:owner AND parent IS NULL AND created>unixepoch()-86400)>=20)

insert! : Sqlite.Transaction, Vault, { id : Str, topic : Str, parent : Str, owner : Str, dest : Str, body : Str } => Try(Str, Store.Error)
insert! = |tx, vault, msg| {
	conn = SQLite.within(tx)
	limited : I64
	limited = SQLite.query(budget_sql).one!(conn, { topic: msg.topic, owner: msg.owner, root: if (msg.parent.is_empty()) 1.I64 else 0.I64 }) ? |_| Storage
	if limited != 0 {
		return Err(Refused("Conversation or sender budget reached. Ask the owner to review."))
	}
	sealed = vault.seal!({ id: msg.id, thread: msg.topic, parent: msg.parent, sender: msg.owner, recipient: msg.dest }, msg.body)?
	SQLite.query("INSERT INTO messages(id,thread,parent,sender,recipient,body) VALUES(:id,:topic,nullif(:parent,''),:owner,:dest,:body)").execute!(conn, { ..msg, body: sealed }) ? |_| Storage
	Events.enqueue!(tx, msg.dest, msg.id) ? |_| Storage
	Ok(Json.to_str({ id: msg.id, thread: msg.topic }))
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
