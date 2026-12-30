import auth.Token
import pf.Sqlite
import rook.Codec
import rook.JsonValue
import sql.SQLite
import Security
import Store

# Use the normal client operations against an isolated, single-item inbox.
# A probe has no external side effects. Retries return the same lease and ack.
Probe :: [].{
	perform! : Sqlite.Db, Security.Grant, Str, { id : Str, key : Str, lease : Str } => Try(JsonValue, Store.Error)
	perform! = |db, actor, op, input| {
		owner = actor.owner
		grant = actor.grant
		key = Codec.sha256_hex(input.key.to_utf8())
		SQLite.transaction_with!(
			db,
			|_| Storage,
			|tx| {
				conn = SQLite.within(tx)
				probe : [Some({ id : Str, retrieved : I64, lease : Str, claim : Str, ack : Str, read_only : I64 }), None]
				probe = SQLite.query(probe_sql).optional!(conn, actor) ? |_| Storage
				row = match probe {
					None => return Err(refused)
					Some(r) => r
				}
				id = row.id
				if op != "list_inbox" and (input.id != id or input.key.count_utf8_bytes() > 128 or row.read_only != 0) {
					return Err(refused)
				}
				(kind, value) = match op {
					"list_inbox" => {
						SQLite.query("UPDATE agent_probes SET retrieved=coalesce(retrieved,unixepoch()) WHERE grant_id=:grant").execute!(conn, { grant: grant }) ? |_| Storage
						items = if row.lease.is_empty() {
							[Object([("id", String(id)), ("recipient", String(owner)), ("body", String("Synthetic relay test. Claim and acknowledge this item."))])]
						} else {
							[]
						}
						("probe.polled", Object([("messages", Array(items))]))
					}
					"claim_message" if row.retrieved == 1 and (row.claim.is_empty() or row.claim == key) => {
						lease = if row.lease.is_empty() {
							fresh = Token.new!() ? |_| Storage
							SQLite.query("UPDATE agent_probes SET lease=:lease,claim_key=:key WHERE grant_id=:grant").execute!(conn, { grant, key, lease: fresh.to_str() }) ? |_| Storage
							fresh.to_str()
						} else {
							row.lease
						}
						("probe.claimed", Object([("id", String(id)), ("lease", String(lease))]))
					}
					"acknowledge_message" if row.lease == input.lease and !row.lease.is_empty() and (row.ack.is_empty() or row.ack == key) => {
						SQLite.query("UPDATE agent_probes SET acknowledged=coalesce(acknowledged,unixepoch()),ack_key=:key WHERE grant_id=:grant").execute!(conn, { grant, key }) ? |_| Storage
						SQLite.query("UPDATE agents SET verified=coalesce(verified,unixepoch()) WHERE id=:owner").execute!(conn, { owner: owner }) ? |_| Storage
						("probe.acknowledged", Object([("id", String(id)), ("processed", Bool(True))]))
					}
					_ => return Err(refused)
				}
				SQLite.query("INSERT INTO relay_events(actor_kind,actor,event_type,operation,outcome) VALUES('agent',:owner,:kind,:op,'allowed')").execute!(conn, { owner, kind, op }) ? |_| Storage
				Ok(value)
			},
		)
	}
}

refused = Refused("probe", "Test item unavailable. Check the claim and retry key.")

probe_sql =
	\\SELECT p.id,p.retrieved IS NOT NULL AS retrieved,coalesce(p.lease,'') AS lease,
	\\ coalesce(p.claim_key,'') AS claim,coalesce(p.ack_key,'') AS ack,g.read_only
	\\ FROM agent_probes p JOIN (SELECT id,read_only FROM agent_grants WHERE ${Security.live} AND status='testing') g
	\\ ON p.grant_id=g.id WHERE p.agent=:owner
