import Identity
import auth.OAuth
import auth.Token
import authdb.SqliteAuth
import pf.Sqlite
import sql.SQLite

# Rook verifies the operator, client, redirect, resource, PKCE and scopes.
# Only this consent request may substitute the subject. Resolve the one-use
# enrollment and insert Rook's authorization code in the same write lock.
Enrollment :: [].{
	Proof : { agent : Str, digest : Str, session : Str }

	pending! : Sqlite.Db, Str => Try(List(Str), [Unavailable])
	pending! = |db, session| SQLite.query("SELECT agent FROM agent_enrollments WHERE session=:session AND expires>unixepoch() ORDER BY agent").all!(SQLite.pool(db), { session: session }).map_err(|_| Unavailable)

	check! : Sqlite.Db, Str, Str, Str => Try(Proof, [Invalid, Unavailable])
	check! = |db, agent, raw, session| {
		token = Token.parse(raw) ? |_| Invalid
		proof = { agent, digest: token.digest(), session }
		count : I64
		count = SQLite.query("SELECT count(*) FROM agent_enrollments WHERE ${eligible}").one!(SQLite.pool(db), proof) ? |_| Unavailable
		if (count == 1) Ok(proof) else Err(Invalid)
	}

	Selection : [Enrolled(Proof), Existing(Str)]
	storage : Sqlite.Db, Identity.Operator, Selection -> OAuth.Storage
	storage = |db, operator, selection| {
		base = SqliteAuth.oauth(db)
		{ ..base, add_code!: |code| issue!(db, operator, selection, code) }
	}
}

eligible =
	\\agent=:agent AND digest=:digest AND session=:session AND expires>unixepoch()
	\\ AND EXISTS(SELECT 1 FROM connections WHERE id=:agent AND status='testing')
	\\ AND EXISTS(SELECT 1 FROM rook_sessions WHERE digest=:session AND expires>unixepoch())

issue! : Sqlite.Db, Identity.Operator, Enrollment.Selection, OAuth.NewCode => Try({}, [Unavailable])
issue! = |db, operator, selection, code| SQLite.transaction_with!(
	db,
	|_| Unavailable,
	|tx| {
		conn = SQLite.within(tx)
		{ client, redirect, challenge, resource, scope, expires, owner, .. } = code
		if owner != operator.actor {
			return Err(Unavailable)
		}
		Identity.require!(conn, operator, True) ? |_| Unavailable
		subject : Str
		subject = match selection {
			Enrolled(proof) => {
				if scope != "mail:read mail:write" {
					return Err(Unavailable)
				}
				SQLite.query("DELETE FROM agent_enrollments WHERE ${eligible} RETURNING agent").one!(conn, proof) ? |_| Unavailable
			}
			Existing(agent) => {
				if !Identity.human(owner) and owner != agent {
					return Err(Unavailable)
				}
				SQLite.query("SELECT id FROM connections WHERE id=:id AND effective='active'").one!(conn, { id: agent }) ? |_| Unavailable
			}
		}
		SQLite.query("DELETE FROM rook_oauth_codes WHERE expires<=unixepoch()").execute!(conn, {}) ? |_| Unavailable
		SQLite.query(insert_code).execute!(conn, { digest: code.code, client, subject, redirect, challenge, resource, scope, expires }) ? |_| Unavailable
		SQLite.query("INSERT INTO relay_events(actor_kind,actor,recipient,event_type,outcome) VALUES('owner',:owner,:subject,'agent.consent','allowed')").execute!(conn, { owner, subject }) ? |_| Unavailable
		Ok({})
	},
)

insert_code =
	\\INSERT INTO rook_oauth_codes(digest,client,owner,redirect,challenge,resource,scope,expires)
	\\VALUES(:digest,:client,:subject,:redirect,:challenge,:resource,:scope,:expires)
