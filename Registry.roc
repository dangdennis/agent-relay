import auth.Token
import pf.Sqlite
import sql.SQLite

Registry :: [].{
	Agent : { id : Str, name : Str, provider : Str, transport : Str, status : Str, registered : Str, authenticated : Str, verified : Str, seen : Str, capabilities : Str, outbound : Str, inbound : Str, connections : I64, callbacks : I64, retrieved : I64, claimed : I64 }
	Error : [Invalid(Str), Storage]
	Operator : { actor : Str, session : Str }
	Action : [Register, Rename, Routes, Suspend, Resume, Activate, Rotate, Revoke]
	providers = ["Custom", "OpenAI", "Anthropic", "Google"]
	legacy = |id| id == "dot" or id == "duet"

	list! : Sqlite.Db => Try(List(Agent), [Storage])
	list! = |db| SQLite.query(directory).all!(SQLite.pool(db), {}).map_err(|_| Storage)

	change! : Sqlite.Db, Operator, Dict(Str, Str) => Try({ id : Str, secret : Str }, Error)
	change! = |db, operator, fields| {
		field = |key| (fields.get(key) ?? "").trim()
		id = field("id")
		if !slug(id) or legacy(id) {
			return Err(Invalid("Choose a new lowercase ID of up to 32 letters, digits or hyphens."))
		}
		action : Action
		action = match field("action") {
			"register" => Register
			"profile" => Rename
			"routes" => Routes
			"suspend" => Suspend
			"resume" => Resume
			"activate" => Activate
			"rotate" => Rotate
			"revoke" => Revoke
			_ => return Err(Invalid("Unknown change."))
		}
		name = field("name")
		provider = field("provider")
		transport = field("transport")
		caps = field("capabilities").split_on(",").map(Str.trim).keep_if(|c| !c.is_empty())
		if (action == Register or action == Rename) and (name.is_empty() or name.count_utf8_bytes() > 64 or caps.len() > 12 or !caps.all(slug)) {
			return Err(Invalid("Use a display name of 1–64 bytes and up to 12 lowercase capability IDs."))
		}
		if (action == Register or action == Rotate) and !["poll", "push"].contains(transport) {
			return Err(Invalid("Choose polling or signed notifications."))
		}
		if action == Register and !providers.contains(provider) {
			return Err(Invalid("Choose a provider or Custom."))
		}
		SQLite.transaction_with!(
			db,
			|_| Storage,
			|tx| {
				conn = SQLite.within(tx)
				valid : I64
				valid = SQLite.query("SELECT count(*) FROM rook_sessions WHERE owner=:actor AND digest=:session AND expires>unixepoch()").one!(conn, operator) ? |_| Storage
				if valid != 1 {
					return Err(Invalid("Sign in again."))
				}
				current : [Some(Str), None]
				current = SQLite.query("SELECT status FROM agents WHERE id=:id").optional!(conn, { id: id }) ? |_| Storage
				event = match (action, current) {
					(Register, None) => {
						SQLite.query("INSERT INTO agents(id,name,provider,transport,status) VALUES(:id,:name,:provider,:transport,'testing')").execute!(conn, { id, name, provider, transport }) ? |_| Storage
						capabilities!(conn, id, caps)?
						routes!(conn, operator.actor, id, field("peer"), field("direction"))?
						"agent.registered"
					}
					(Register, _) => return Err(Invalid("That ID is already reserved."))
					(_, None) | (_, Some("revoked")) => return Err(Invalid("That agent is unavailable."))
					(Rename, _) => {
						SQLite.query("UPDATE agents SET name=:name WHERE id=:id").execute!(conn, { id, name }) ? |_| Storage
						capabilities!(conn, id, caps)?
						"agent.updated"
					}
					(Routes, Some("active")) => {
						routes!(conn, operator.actor, id, field("peer"), field("direction"))?
						"agent.permissions"
					}
					(Activate, Some("testing")) => {
						updated : [Some(Str), None]
						updated = SQLite.query(activate_sql).optional!(conn, { id: id }) ? |_| Storage
						if updated == None {
							return Err(Invalid("Verify delivery with the current connection first. Push also requires a live signed subscription."))
						}
						SQLite.query("DELETE FROM agent_probes WHERE agent=:id").execute!(conn, { id: id }) ? |_| Storage
						"agent.activated"
					}
					(Suspend, Some("active")) => {
						SQLite.query("UPDATE agents SET status='suspended' WHERE id=:id").execute!(conn, { id: id }) ? |_| Storage
						"agent.suspended"
					}
					(Resume, Some("suspended")) => {
						SQLite.query("UPDATE agents SET status='active' WHERE id=:id").execute!(conn, { id: id }) ? |_| Storage
						"agent.resumed"
					}
					(Rotate, _) => {
						clear!(conn, id)?
						SQLite.query("UPDATE agents SET status='testing',transport=:transport,authenticated=NULL,verified=NULL WHERE id=:id").execute!(conn, { id, transport }) ? |_| Storage
						"agent.rotated"
					}
					(Revoke, _) => {
						clear!(conn, id)?
						SQLite.query("DELETE FROM agent_routes WHERE sender=:id OR recipient=:id").execute!(conn, { id: id }) ? |_| Storage
						SQLite.query("UPDATE agents SET status='revoked' WHERE id=:id").execute!(conn, { id: id }) ? |_| Storage
						"agent.revoked"
					}
					_ => return Err(Invalid("The agent state has changed. Refresh and try again."))
				}
				enroll = action == Register or action == Rotate
				secret = if enroll {
					token = Token.new!() ? |_| Storage
					SQLite.query("INSERT INTO agent_enrollments(agent,digest,session,expires) VALUES(:id,:digest,:session,unixepoch()+600)").execute!(conn, { id, digest: token.digest(), session: operator.session }) ? |_| Storage
					token.to_str()
				} else {
					""
				}
				SQLite.query("INSERT INTO relay_events(actor_kind,actor,recipient,event_type,outcome) VALUES('owner',:actor,:id,:event,'allowed')").execute!(conn, { actor: operator.actor, id, event }) ? |_| Storage
				Ok({ id, secret })
			},
		)
	}
}

slug : Str -> Bool
slug = |id| {
	letter = |c| c >= 'a' and c <= 'z'
	bytes = id.to_utf8()
	letter(bytes.first() ?? 0) and bytes.len() <= 32 and bytes.all(|c| letter(c) or (c >= '0' and c <= '9') or c == '-')
}

expect slug("sample-3") and !slug("Dot") and !slug("") and !slug("id/../") and !slug("a b")

capabilities! : SQLite.Connection, Str, List(Str) => Try({}, [Storage])
capabilities! = |conn, id, caps| {
	SQLite.query("DELETE FROM agent_capabilities WHERE agent=:id").execute!(conn, { id: id }) ? |_| Storage
	for cap in caps {
		SQLite.query("INSERT INTO agent_capabilities VALUES(:id,:cap) ON CONFLICT DO NOTHING").execute!(conn, { id, cap }) ? |_| Storage
	}
	Ok({})
}

routes! : SQLite.Connection, Str, Str, Str, Str => Try({}, Registry.Error)
routes! = |conn, actor, id, peer, direction| {
	if peer.is_empty() and direction == "none" {
		return Ok({})
	}
	active : I64
	active = SQLite.query("SELECT count(*) FROM agents WHERE id=:peer AND status='active'").one!(conn, { peer: peer }) ? |_| Storage
	if active != 1 or peer == id or !["send", "receive", "both", "none"].contains(direction) {
		return Err(Invalid("Choose a different active peer and a direction."))
	}
	SQLite.query("INSERT INTO relay_events(actor_kind,actor,recipient,event_type,operation,outcome,reason) VALUES('owner',:actor,:id,'route.configured',:peer,'allowed',:direction)").execute!(conn, { actor, id, peer, direction }) ? |_| Storage
	SQLite.query("DELETE FROM agent_routes WHERE (sender=:id AND recipient=:peer) OR (sender=:peer AND recipient=:id)").execute!(conn, { id, peer }) ? |_| Storage
	if direction == "send" or direction == "both" {
		SQLite.query("INSERT INTO agent_routes VALUES(:id,:peer)").execute!(conn, { id, peer }) ? |_| Storage
	}
	if direction == "receive" or direction == "both" {
		SQLite.query("INSERT INTO agent_routes VALUES(:peer,:id)").execute!(conn, { id, peer }) ? |_| Storage
	}
	Ok({})
}

clear! : SQLite.Connection, Str => Try({}, [Storage])
clear! = |conn, id| {
	for query in [
		"DELETE FROM agent_enrollments WHERE agent=:id",
		"DELETE FROM rook_oauth_codes WHERE owner=:id",
		"DELETE FROM rook_oauth_replaced WHERE connection IN (SELECT id FROM rook_oauth_connections WHERE owner=:id)",
		"DELETE FROM rook_oauth_connections WHERE owner=:id",
	] {
		SQLite.query(query).execute!(conn, { id: id }) ? |_| Storage
	}
	Ok({})
}

activate_sql =
	\\UPDATE agents SET status='active' WHERE id=:id AND authenticated IS NOT NULL AND verified IS NOT NULL
	\\ AND EXISTS(SELECT 1 FROM agent_probes p JOIN agent_grants g ON g.id=p.grant_id AND g.owner=p.agent
	\\ WHERE p.agent=:id AND p.acknowledged IS NOT NULL AND g.expires>unixepoch()
	\\ AND (g.transport='poll' OR EXISTS(SELECT 1 FROM subscriptions s WHERE s.grant_id=g.id AND s.expires>unixepoch())))
	\\RETURNING id

directory =
	\\SELECT a.id,a.name,a.provider,a.transport,
	\\ CASE WHEN (a.id='dot' AND policy.dot) OR (a.id='duet' AND policy.duet) THEN 'suspended' ELSE a.status END AS status,
	\\ datetime(a.registered,'unixepoch') AS registered,coalesce(datetime(a.authenticated,'unixepoch'),'') AS authenticated,
	\\ coalesce(datetime(a.verified,'unixepoch'),'') AS verified,coalesce(datetime(a.last_seen,'unixepoch'),'') AS seen,
	\\ coalesce((SELECT group_concat(capability,', ') FROM agent_capabilities WHERE agent=a.id),'') AS capabilities,
	\\ coalesce((SELECT group_concat(recipient,', ') FROM agent_routes WHERE sender=a.id),'') AS outbound,
	\\ coalesce((SELECT group_concat(sender,', ') FROM agent_routes WHERE recipient=a.id),'') AS inbound,
	\\ (SELECT count(*) FROM agent_grants g WHERE g.owner=a.id AND g.expires>unixepoch()) AS connections,
	\\ (SELECT count(*) FROM agent_grants g JOIN subscriptions s ON s.grant_id=g.id WHERE g.owner=a.id AND min(g.expires,s.expires)>unixepoch()) AS callbacks,
	\\ p.retrieved IS NOT NULL AS retrieved,p.lease IS NOT NULL AS claimed
	\\ FROM agents a CROSS JOIN relay_policy policy LEFT JOIN agent_probes p ON p.agent=a.id
	\\ ORDER BY a.registered,a.id
