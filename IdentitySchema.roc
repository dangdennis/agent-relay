# A single personal organization. The random subject is outside the agent ID
# alphabet. Authorization code owners and existing grants keep their agent IDs.
IdentitySchema :: [].{
	schema : List(Str)
	schema = [
		"CREATE TABLE organization(slot INTEGER PRIMARY KEY CHECK(slot=1),id TEXT NOT NULL UNIQUE,owner TEXT NOT NULL UNIQUE,mode TEXT NOT NULL CHECK(mode IN ('setup','enrolled','active')),revision INTEGER NOT NULL DEFAULT 0) STRICT",
		"INSERT INTO organization(slot,id,owner,mode) VALUES(1,lower(hex(randomblob(16))),'user:'||lower(hex(randomblob(16))),'setup')",
		"CREATE TABLE organization_agents(agent TEXT PRIMARY KEY REFERENCES agents(id),org TEXT NOT NULL REFERENCES organization(id),peer TEXT NOT NULL DEFAULT '',multiple INTEGER NOT NULL DEFAULT 0,queue_suspended INTEGER NOT NULL DEFAULT 0) STRICT",
		"INSERT INTO organization_agents SELECT a.id,o.id,CASE a.id WHEN 'dot' THEN 'duet' WHEN 'duet' THEN 'dot' ELSE '' END,a.id IN ('dot','duet'),a.id IN ('dot','duet') FROM agents a CROSS JOIN organization o",
		"CREATE TRIGGER assign_agent AFTER INSERT ON agents BEGIN INSERT INTO organization_agents(agent,org) VALUES(NEW.id,(SELECT id FROM organization WHERE slot=1)); END",
		"CREATE TABLE owner_passkeys(id TEXT PRIMARY KEY,owner TEXT NOT NULL REFERENCES organization(owner),credential TEXT NOT NULL,created INTEGER NOT NULL DEFAULT(unixepoch()),used INTEGER) STRICT",
		"CREATE TABLE owner_recovery(digest TEXT PRIMARY KEY,owner TEXT NOT NULL REFERENCES organization(owner)) STRICT",
		"CREATE TABLE owner_challenges(id TEXT PRIMARY KEY,purpose TEXT NOT NULL,binding TEXT NOT NULL,challenge TEXT NOT NULL,state TEXT NOT NULL,expires INTEGER NOT NULL,revision INTEGER NOT NULL,credential TEXT NOT NULL,reference TEXT NOT NULL) STRICT",
		"CREATE INDEX challenge_expiry ON owner_challenges(expires)",
		"CREATE TABLE grant_continuity(grant_id TEXT PRIMARY KEY,refreshed INTEGER) STRICT",
		"INSERT INTO grant_continuity(grant_id) SELECT id FROM rook_oauth_connections",
		"CREATE TRIGGER observe_refresh AFTER UPDATE OF access ON rook_oauth_connections BEGIN UPDATE grant_continuity SET refreshed=unixepoch() WHERE grant_id=NEW.id; END",
		"CREATE TRIGGER prevent_downgrade BEFORE UPDATE OF mode ON organization WHEN OLD.mode='active' AND NEW.mode!='active' BEGIN SELECT RAISE(ABORT,'passkey required'); END",
		"CREATE TRIGGER require_owner BEFORE INSERT ON rook_sessions WHEN EXISTS(SELECT 1 FROM organization WHERE mode='active' AND NEW.owner<>owner) BEGIN SELECT RAISE(ABORT,'passkey required'); END",
		"CREATE TRIGGER agent_revision AFTER UPDATE OF status,transport ON agents BEGIN UPDATE organization SET revision=revision+1; END",
		"CREATE TRIGGER policy_revision AFTER UPDATE ON relay_policy BEGIN UPDATE organization SET revision=revision+1; END",
		"CREATE TRIGGER route_added AFTER INSERT ON agent_routes BEGIN UPDATE organization SET revision=revision+1; END",
		"CREATE TRIGGER route_removed AFTER DELETE ON agent_routes BEGIN UPDATE organization SET revision=revision+1; END",
		"CREATE TRIGGER key_removed AFTER DELETE ON owner_passkeys BEGIN UPDATE organization SET revision=revision+1; END",
		"CREATE TRIGGER key_added AFTER INSERT ON owner_passkeys BEGIN UPDATE organization SET revision=revision+1; END",
		# The previous probe trigger chose by name. Keep all rows, change only
		# the conditions for future probes and the read-only policy views.
		"DROP TRIGGER create_probe",
		"CREATE TRIGGER create_probe AFTER INSERT ON rook_oauth_connections WHEN EXISTS(SELECT 1 FROM agents WHERE id=NEW.owner AND status='testing') BEGIN INSERT INTO agent_probes(grant_id,agent) VALUES(NEW.id,NEW.owner); END",
		"DROP VIEW agent_grants",
		"DROP VIEW active_routes",
		connections,
		grants,
		routes,
	]
}

connections =
	\\CREATE VIEW connections AS SELECT a.*,l.org,l.peer,l.multiple,l.queue_suspended,o.mode,
	\\ CASE WHEN o.mode!='active' AND ((a.id='dot' AND p.dot) OR (a.id='duet' AND p.duet))
	\\ THEN 'suspended' ELSE a.status END AS effective
	\\ FROM agents a JOIN organization_agents l ON l.agent=a.id
	\\ JOIN organization o ON l.org=o.id CROSS JOIN relay_policy p

grants =
	\\CREATE VIEW agent_grants AS SELECT c.id,c.owner,c.expires,c.access_expires,c.scope,
	\\ p.read_only,p.paused,a.transport,a.status,a.peer,a.multiple,a.effective IN ('suspended','revoked') AS suspended
	\\ FROM rook_oauth_connections c JOIN connections a ON a.id=c.owner JOIN relay_policy p ON p.id=1

routes =
	\\CREATE VIEW active_routes AS SELECT r.sender,r.recipient FROM agent_routes r
	\\ JOIN connections s ON s.id=r.sender AND s.status='active'
	\\ JOIN connections d ON d.id=r.recipient AND d.org=s.org
	\\ WHERE d.status='active' OR (d.status='suspended' AND d.queue_suspended)
