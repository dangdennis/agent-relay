# Migration 11. Keep the original grants, encrypted envelopes, subscriptions,
# receipts, operator accounts and suspension flags in place.
RegistrySchema :: [].{
	schema : List(Str)
	schema = [
		agents,
		"INSERT INTO agents(id,name,provider,transport,status) VALUES('dot','Dot','OpenAI','push','active'),('duet','Duet','Anthropic','push','active')",
		"UPDATE agents SET authenticated=(SELECT min(created) FROM relay_events WHERE actor=agents.id AND event_type='agent.authenticated'),last_seen=(SELECT max(created) FROM relay_events WHERE actor=agents.id AND event_type='agent.authenticated')",
		"CREATE TABLE agent_capabilities(agent TEXT NOT NULL REFERENCES agents(id), capability TEXT NOT NULL, PRIMARY KEY(agent,capability)) STRICT",
		"CREATE TABLE agent_routes(sender TEXT NOT NULL REFERENCES agents(id), recipient TEXT NOT NULL REFERENCES agents(id), CHECK(sender<>recipient), PRIMARY KEY(sender,recipient)) STRICT",
		"INSERT INTO agent_routes VALUES('dot','duet'),('duet','dot')",
		enrollments,
		probes,
		grants,
		routes,
		check_reply,
		"CREATE TRIGGER clear_enrollment AFTER DELETE ON rook_sessions BEGIN DELETE FROM agent_enrollments WHERE session=OLD.digest; END",
		"CREATE TRIGGER clear_probe AFTER DELETE ON rook_oauth_connections BEGIN DELETE FROM agent_probes WHERE grant_id=OLD.id; END",
		"CREATE TRIGGER create_probe AFTER INSERT ON rook_oauth_connections WHEN NEW.owner NOT IN ('dot','duet') BEGIN INSERT INTO agent_probes(grant_id,agent) VALUES(NEW.id,NEW.owner); END",
	]
}

agents =
	\\CREATE TABLE agents(
	\\ id TEXT PRIMARY KEY, name TEXT NOT NULL, provider TEXT NOT NULL,
	\\ transport TEXT NOT NULL CHECK(transport IN ('poll','push')),
	\\ status TEXT NOT NULL CHECK(status IN ('testing','active','suspended','revoked')),
	\\ registered INTEGER NOT NULL DEFAULT(unixepoch()), authenticated INTEGER, verified INTEGER, last_seen INTEGER
	\\) STRICT

enrollments =
	\\CREATE TABLE agent_enrollments(
	\\ agent TEXT PRIMARY KEY REFERENCES agents(id), digest TEXT NOT NULL UNIQUE,
	\\ session TEXT NOT NULL, expires INTEGER NOT NULL
	\\) STRICT

# A test inbox belongs to one connection and never joins real messages or jobs.
probes =
	\\CREATE TABLE agent_probes(
	\\ grant_id TEXT PRIMARY KEY, agent TEXT NOT NULL UNIQUE REFERENCES agents(id),
	\\ id TEXT NOT NULL UNIQUE DEFAULT(lower(hex(randomblob(16)))),
	\\ retrieved INTEGER, lease TEXT, claim_key TEXT, ack_key TEXT, acknowledged INTEGER
	\\) STRICT

grants =
	\\CREATE VIEW agent_grants AS SELECT c.id,c.owner,c.expires,c.access_expires,c.scope,
	\\ p.read_only,p.paused,a.transport,a.status,CASE a.id WHEN 'dot' THEN p.dot WHEN 'duet' THEN p.duet
	\\ ELSE a.status IN ('suspended','revoked') END AS suspended
	\\ FROM rook_oauth_connections c JOIN agents a ON a.id=c.owner JOIN relay_policy p ON p.id=1

# As before, a suspended legacy mailbox may still receive queued work.
routes =
	\\CREATE VIEW active_routes AS SELECT r.sender,r.recipient FROM agent_routes r
	\\ JOIN agents s ON s.id=r.sender AND s.status='active'
	\\ JOIN agents d ON d.id=r.recipient AND d.status='active'

check_reply =
	\\CREATE TRIGGER guard_reply BEFORE INSERT ON messages WHEN NEW.parent IS NOT NULL
	\\ AND NOT EXISTS(SELECT 1 FROM messages m WHERE m.id=NEW.parent AND m.thread=NEW.thread
	\\ AND m.sender=NEW.recipient AND m.recipient=NEW.sender)
	\\ BEGIN SELECT RAISE(ABORT,'invalid reply envelope'); END
