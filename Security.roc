import Identity
import Audit
import pf.Sqlite
import sql.SQLite

Security :: [].{
	schema : List(Str)
	schema = [
		"CREATE TABLE relay_policy(id INTEGER PRIMARY KEY CHECK(id=1), dot INTEGER NOT NULL, duet INTEGER NOT NULL, read_only INTEGER NOT NULL, paused INTEGER NOT NULL) STRICT",
		"INSERT INTO relay_policy VALUES(1,0,0,0,0)",
		# Use one snapshot of grant and policy when reserving, finishing or delivering a callback.
		"CREATE VIEW relay_grants AS SELECT c.id,c.owner,c.expires,p.read_only,p.paused,CASE c.owner WHEN 'dot' THEN p.dot WHEN 'duet' THEN p.duet ELSE 1 END AS suspended FROM rook_oauth_connections c JOIN relay_policy p ON p.id=1",
		"CREATE TABLE security_events(id INTEGER PRIMARY KEY, created INTEGER NOT NULL DEFAULT(unixepoch()), actor TEXT NOT NULL, action TEXT NOT NULL) STRICT",
		"CREATE INDEX failed_verification ON security_events(created) WHERE action='verification-failed'",
		"CREATE INDEX failed_delivery ON delivery_attempts(created) WHERE status NOT GLOB '2[0-9][0-9]'",
		"CREATE TRIGGER audit_grant AFTER INSERT ON rook_oauth_connections BEGIN INSERT INTO security_events(actor,action) VALUES(NEW.owner,'grant-created'); END",
		"CREATE TRIGGER audit_disconnect AFTER DELETE ON rook_oauth_connections BEGIN INSERT INTO security_events(actor,action) VALUES(OLD.owner,'grant-removed'); END",
		"CREATE TRIGGER audit_login AFTER INSERT ON rook_sessions BEGIN INSERT INTO security_events(actor,action) VALUES(NEW.owner,'signed-in'); END",
	]

	Policy : { dot : I64, duet : I64, read_only : I64, paused : I64 }
	Grant : { owner : Str, grant : Str }
	Event : { stamp : Str, actor : Str, action : Str }
	Alerts : { restricted : I64, failed_check : I64, failed_delivery : I64 }

	alerts! : SQLite.Connection => Try(Alerts, [Storage])
	alerts! = |conn| SQLite.query(alert_sql).one!(conn, {}).map_err(|_| Storage)

	policy! : SQLite.Connection => Try(Policy, [Storage])
	policy! = |conn| SQLite.query("SELECT dot,duet,read_only,paused FROM relay_policy WHERE id=1").one!(conn, {}).map_err(|_| Storage)

	suspended : Policy, Str -> Bool
	suspended = |policy, owner| match owner {
		"dot" => policy.dot != 0
		"duet" => policy.duet != 0
		_ => True
	}

	peer : Str -> Try(Str, [UnknownMailbox])
	peer = |owner| match owner {
		"dot" => Ok("duet")
		"duet" => Ok("dot")
		_ => Err(UnknownMailbox)
	}

	live = "id=:grant AND owner=:owner AND min(expires,access_expires)>unixepoch() AND suspended=0"

	Access : { status : Str, suspended : I64, read_only : I64, transport : Str, offer_related : I64 }

	lookup_access! : SQLite.Connection, Grant => Try([Some(Access), None], [Storage])
	lookup_access! = |conn, actor| Ok(SQLite.query(access_sql).optional!(conn, actor) ? |_| Storage)

	access! : Sqlite.Db, Grant => Try([Some(Access), None], [Storage])
	access! = |db, actor| SQLite.transaction_with!(
		db,
		|_| Storage,
		|tx| {
			conn = SQLite.within(tx)
			current = lookup_access!(conn, actor)?
			Audit.decision!(conn, actor.owner, "mcp", Authenticated)?
			if current != None {
				SQLite.query("UPDATE agents SET authenticated=coalesce(authenticated,unixepoch()),last_seen=unixepoch() WHERE id=:owner").execute!(conn, { owner: actor.owner }) ? |_| Storage
			}
			Ok(current)
		},
	)

	permitted! : SQLite.Connection, Str, Str => Try(Bool, [Storage])
	permitted! = |conn, sender, recipient| {
		count : I64
		count = SQLite.query("SELECT count(*) FROM active_routes WHERE sender=:sender AND recipient=:recipient").one!(conn, { sender, recipient }) ? |_| Storage
		Ok(count == 1)
	}

	# Recheck after taking the write lock. A policy change or revocation
	# can commit between OAuth authentication and the mailbox transaction.
	can_write! : Sqlite.Transaction, Grant => Try(Bool, [Storage])
	can_write! = |tx, actor| {
		active : I64
		active = SQLite.query("SELECT count(*) FROM agent_grants WHERE ${live} AND status='active' AND read_only=0 AND instr(' '||scope||' ',' mail:write ')>0").one!(SQLite.within(tx), actor) ? |_| Storage
		Ok(active == 1)
	}

	recent! : SQLite.Connection => Try(List(Event), [Storage])
	recent! = |conn| SQLite.query("SELECT datetime(created,'unixepoch') AS stamp,actor,action FROM security_events ORDER BY id DESC LIMIT 20").all!(conn, {}).map_err(|_| Storage)

	denied! : Sqlite.Db, Str => Try({}, [Storage])
	denied! = |db, actor| record!(SQLite.pool(db), actor, "verification-failed")

	change! : Sqlite.Db, Identity.Operator, Str => Try([PolicyChanged, SessionsRevoked], [Invalid, Storage, Denied])
	change! = |db, operator, action| {
		actor = operator.actor
		if Identity.human(actor) and !["pause-webhooks", "resume-webhooks", "read-only", "read-write", "revoke-all"].contains(action) {
			return Err(Invalid)
		}
		statements = match action {
			"suspend-dot" => ["UPDATE relay_policy SET dot=1"]
			"resume-dot" => ["UPDATE relay_policy SET dot=0"]
			"suspend-duet" => ["UPDATE relay_policy SET duet=1"]
			"resume-duet" => ["UPDATE relay_policy SET duet=0"]
			"pause-webhooks" => ["UPDATE relay_policy SET paused=1", "DELETE FROM subscriptions WHERE expires=0"]
			"resume-webhooks" => ["UPDATE relay_policy SET paused=0"]
			"read-only" => ["UPDATE relay_policy SET read_only=1"]
			"read-write" => ["UPDATE relay_policy SET read_only=0"]
			# Deleting connections also drops pending and active subscriptions.
			"revoke-all" => ["DELETE FROM rook_oauth_codes", "DELETE FROM rook_oauth_connections", "DELETE FROM rook_oauth_replaced", "DELETE FROM rook_sessions"]
			_ => return Err(Invalid)
		}
		SQLite.transaction_with!(
			db,
			|_| Storage,
			|tx| {
				match Identity.require!(SQLite.within(tx), operator, !["pause-webhooks", "read-only"].contains(action)) {
					Ok(_) => {}
					Err(Denied) => return Err(Denied)
					Err(Unavailable) => return Err(Storage)
				}
				for query in statements {
					tx.execute!({ query, params: {} }) ? |_| Storage
				}
				record!(SQLite.within(tx), actor, action)?
				Ok(if (action == "revoke-all") SessionsRevoked else PolicyChanged)
			},
		)
	}
}

expect Security.peer("dot") == Ok("duet")
expect Security.peer("duet") == Ok("dot")
expect Security.peer("other") == Err(UnknownMailbox)

alert_sql =
	\\SELECT (dot OR duet OR read_only OR paused) AS restricted,
	\\ EXISTS(SELECT 1 FROM security_events WHERE action='verification-failed'
	\\   AND created>unixepoch('now','-1 day')) AS failed_check,
	\\ EXISTS(SELECT 1 FROM delivery_attempts WHERE status NOT GLOB '2[0-9][0-9]'
	\\   AND created>unixepoch('now','-1 hour') LIMIT 1 OFFSET 2) AS failed_delivery
	\\FROM relay_policy WHERE id=1

record! : SQLite.Connection, Str, Str => Try({}, [Storage])
record! = |conn, actor, action| {
	SQLite.query("INSERT INTO security_events(actor,action) VALUES(:actor,:action)").execute!(conn, { actor, action }) ? |_| Storage
	Ok({})
}

# Keep the existing send_related tool policy separate from recipient discovery.
access_sql =
	\\SELECT status,suspended,read_only,transport,
	\\ peer='' OR EXISTS(SELECT 1 FROM active_routes WHERE sender=:owner AND recipient<>agent_grants.peer) AS offer_related
	\\FROM agent_grants WHERE id=:grant AND owner=:owner AND min(expires,access_expires)>unixepoch()
