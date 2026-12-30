import pf.Sqlite
import sql.SQLite

Security :: [].{
	schema : List(Str)
	schema = [
		"CREATE TABLE relay_policy(id INTEGER PRIMARY KEY CHECK(id=1), dot INTEGER NOT NULL, duet INTEGER NOT NULL, read_only INTEGER NOT NULL, paused INTEGER NOT NULL) STRICT",
		"INSERT INTO relay_policy VALUES(1,0,0,0,0)",
		"CREATE TABLE security_events(id INTEGER PRIMARY KEY, created INTEGER NOT NULL DEFAULT(unixepoch()), actor TEXT NOT NULL, action TEXT NOT NULL) STRICT",
		"CREATE TRIGGER audit_grant AFTER INSERT ON rook_oauth_connections BEGIN INSERT INTO security_events(actor,action) VALUES(NEW.owner,'grant-created'); END",
		"CREATE TRIGGER audit_disconnect AFTER DELETE ON rook_oauth_connections BEGIN INSERT INTO security_events(actor,action) VALUES(OLD.owner,'grant-removed'); END",
		"CREATE TRIGGER audit_login AFTER INSERT ON rook_sessions BEGIN INSERT INTO security_events(actor,action) VALUES(NEW.owner,'signed-in'); END",
	]

	Policy : { dot : I64, duet : I64, read_only : I64, paused : I64 }
	Event : { stamp : Str, actor : Str, action : Str }

	policy! : SQLite.Connection => Try(Policy, [Storage])
	policy! = |conn| SQLite.query("SELECT dot,duet,read_only,paused FROM relay_policy WHERE id=1").one!(conn, {}).map_err(|_| Storage)

	suspended : Policy, Str -> Bool
	suspended = |policy, owner| match owner {
		"dot" => policy.dot != 0
		"duet" => policy.duet != 0
		_ => True
	}

	recent! : SQLite.Connection => Try(List(Event), [Storage])
	recent! = |conn| SQLite.query("SELECT datetime(created,'unixepoch') AS stamp,actor,action FROM security_events ORDER BY id DESC LIMIT 20").all!(conn, {}).map_err(|_| Storage)

	denied! : Sqlite.Db, Str => Try({}, [Storage])
	denied! = |db, actor| record!(SQLite.pool(db), actor, "verification-failed")

	change! : Sqlite.Db, Str, Str => Try({}, [Invalid, Storage])
	change! = |db, actor, action| {
		statements = match action {
			"suspend-dot" => ["UPDATE relay_policy SET dot=1"]
			"resume-dot" => ["UPDATE relay_policy SET dot=0"]
			"suspend-duet" => ["UPDATE relay_policy SET duet=1"]
			"resume-duet" => ["UPDATE relay_policy SET duet=0"]
			"pause-webhooks" => ["UPDATE relay_policy SET paused=1"]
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
				for query in statements {
					tx.execute!({ query, params: {} }) ? |_| Storage
				}
				record!(SQLite.within(tx), actor, action)?
				Ok({})
			},
		)
	}
}

record! : SQLite.Connection, Str, Str => Try({}, [Storage])
record! = |conn, actor, action| {
	SQLite.query("INSERT INTO security_events(actor,action) VALUES(:actor,:action)").execute!(conn, { actor, action }) ? |_| Storage
	Ok({})
}
