# Migration 10. Keep these statements immutable once released. Triggers observe
# state transitions in the writer's transaction, including startup cleanup.
Journal :: [].{
	schema : List(Str)
	schema = [
		events_table,
		"CREATE INDEX events_trace ON relay_events(trace_id,seq)",
		"CREATE INDEX events_message ON relay_events(message_id,seq) WHERE message_id IS NOT NULL",
		"CREATE INDEX events_time ON relay_events(created,seq)",
		"CREATE INDEX events_actor ON relay_events(actor,created)",
		"CREATE INDEX events_recipient ON relay_events(recipient,created)",
		"CREATE INDEX events_problem ON relay_events(created) WHERE outcome IN ('denied','failed','retry')",
		"CREATE TABLE relay_threads(thread TEXT PRIMARY KEY, trace_id TEXT NOT NULL UNIQUE DEFAULT(lower(hex(randomblob(16))))) STRICT",
		context_view,
		# One mapping per existing thread. Import only facts the old schema proves.
		"INSERT INTO relay_threads(thread) SELECT DISTINCT thread FROM messages",
		old_messages,
		old_completions,
		old_redactions,
		old_deliveries,
		old_security,
		on_message,
		on_claim,
		on_completion,
		on_redaction,
		on_security,
		on_registration,
		on_refresh,
		on_subscription,
		on_removal,
	]
}

events_table =
	\\CREATE TABLE relay_events(
	\\  seq INTEGER PRIMARY KEY AUTOINCREMENT,
	\\  event_id TEXT NOT NULL UNIQUE DEFAULT(lower(hex(randomblob(16)))),
	\\  trace_id TEXT NOT NULL DEFAULT(lower(hex(randomblob(16)))),
	\\  parent_event_id TEXT, message_id TEXT, parent_message_id TEXT, notification_id TEXT,
	\\  actor_kind TEXT NOT NULL CHECK(actor_kind IN ('agent','owner','system','unknown')),
	\\  actor TEXT, recipient TEXT,
	\\  created INTEGER NOT NULL DEFAULT(unixepoch()),
	\\  event_type TEXT NOT NULL, operation TEXT, outcome TEXT NOT NULL, reason TEXT,
	\\  classification TEXT NOT NULL DEFAULT 'confidential',
	\\  source TEXT NOT NULL DEFAULT 'live' CHECK(source IN ('live','history'))
	\\) STRICT

# Only server-issued identifiers and identities. No bodies, keys or grants.
context_view =
	\\CREATE VIEW message_context AS
	\\SELECT m.id AS message_id,t.trace_id,m.parent AS parent_message_id,m.sender,m.recipient
	\\FROM messages m JOIN relay_threads t ON t.thread=m.thread

old_messages =
	\\INSERT INTO relay_events(trace_id,message_id,parent_message_id,actor_kind,actor,recipient,created,event_type,outcome,source)
	\\SELECT t.trace_id,m.id,m.parent,'agent',m.sender,m.recipient,m.created,'message.sent','stored','history'
	\\FROM messages m JOIN relay_threads t ON t.thread=m.thread ORDER BY m.rowid

old_completions =
	\\INSERT INTO relay_events(trace_id,message_id,actor_kind,actor,recipient,created,event_type,outcome,source)
	\\SELECT t.trace_id,m.id,'agent',m.recipient,m.recipient,m.processed_at,'message.completed','processed','history'
	\\FROM messages m JOIN relay_threads t ON t.thread=m.thread WHERE m.processed_at IS NOT NULL ORDER BY m.processed_at,m.rowid

old_redactions =
	\\INSERT INTO relay_events(trace_id,message_id,actor_kind,recipient,created,event_type,outcome,source)
	\\SELECT t.trace_id,m.id,'system',m.recipient,m.redacted_at,'message.redacted','cleared','history'
	\\FROM messages m JOIN relay_threads t ON t.thread=m.thread WHERE m.redacted_at IS NOT NULL ORDER BY m.redacted_at,m.rowid

old_deliveries =
	\\INSERT INTO relay_events(trace_id,message_id,notification_id,actor_kind,recipient,created,event_type,outcome,reason,source)
	\\SELECT c.trace_id,c.message_id,a.event,'system',c.recipient,a.created,'delivery.attempt',
	\\  CASE WHEN a.status GLOB '2[0-9][0-9]' THEN 'accepted' ELSE 'unsuccessful' END,
	\\  CASE WHEN a.status GLOB '[1-5][0-9][0-9]' THEN a.status END,'history'
	\\FROM delivery_attempts a JOIN message_context c ON c.message_id=substr(a.event,5,length(a.event)-length(a.sid)-5)
	\\WHERE a.event='evt_'||c.message_id||'_'||a.sid ORDER BY a.rowid

old_security =
	\\INSERT INTO relay_events(actor_kind,actor,created,event_type,outcome,source)
	\\SELECT 'owner',actor,created,action,CASE WHEN action='verification-failed' THEN 'denied' ELSE 'recorded' END,'history'
	\\FROM security_events ORDER BY id

on_message =
	\\CREATE TRIGGER trace_send AFTER INSERT ON messages BEGIN
	\\  INSERT INTO relay_threads(thread) VALUES(NEW.thread) ON CONFLICT(thread) DO NOTHING;
	\\  INSERT INTO relay_events(trace_id,message_id,parent_message_id,parent_event_id,actor_kind,actor,recipient,event_type,operation,outcome)
	\\  SELECT trace_id,NEW.id,NEW.parent,
	\\    (SELECT event_id FROM relay_events WHERE message_id=NEW.parent AND event_type='message.completed' ORDER BY seq DESC LIMIT 1),
	\\    'agent',NEW.sender,NEW.recipient,'message.sent',CASE WHEN NEW.parent IS NULL THEN 'send_message' ELSE 'reply_message' END,'stored'
	\\  FROM relay_threads WHERE thread=NEW.thread;
	\\END

on_claim =
	\\CREATE TRIGGER trace_claim AFTER UPDATE OF attempts ON messages
	\\WHEN NEW.attempts>OLD.attempts AND NEW.state='claimed' BEGIN
	\\  INSERT INTO relay_events(trace_id,message_id,actor_kind,actor,recipient,event_type,operation,outcome)
	\\  SELECT trace_id,NEW.id,'agent',NEW.recipient,NEW.recipient,'message.claimed','claim_message','leased'
	\\  FROM relay_threads WHERE thread=NEW.thread;
	\\END

on_completion =
	\\CREATE TRIGGER trace_complete AFTER UPDATE OF state ON messages
	\\WHEN NEW.state='processed' AND OLD.state='claimed' BEGIN
	\\  INSERT INTO relay_events(trace_id,message_id,parent_event_id,actor_kind,actor,recipient,event_type,outcome)
	\\  SELECT trace_id,NEW.id,
	\\    (SELECT event_id FROM relay_events WHERE message_id=NEW.id AND event_type='message.claimed' ORDER BY seq DESC LIMIT 1),
	\\    'agent',NEW.recipient,NEW.recipient,'message.completed','processed'
	\\  FROM relay_threads WHERE thread=NEW.thread;
	\\END

on_redaction =
	\\CREATE TRIGGER trace_redaction AFTER UPDATE OF redacted_at ON messages
	\\WHEN OLD.redacted_at IS NULL AND NEW.redacted_at IS NOT NULL BEGIN
	\\  INSERT INTO relay_events(trace_id,message_id,actor_kind,recipient,event_type,outcome)
	\\  SELECT trace_id,NEW.id,'system',NEW.recipient,'message.redacted','cleared'
	\\  FROM relay_threads WHERE thread=NEW.thread;
	\\END

on_security =
	\\CREATE TRIGGER trace_security AFTER INSERT ON security_events BEGIN
	\\  INSERT INTO relay_events(actor_kind,actor,event_type,outcome)
	\\  VALUES('owner',NEW.actor,NEW.action,CASE WHEN NEW.action='verification-failed' THEN 'denied' ELSE 'recorded' END);
	\\END

# Public DCR does not establish an agent identity.
on_registration =
	\\CREATE TRIGGER trace_registration AFTER INSERT ON rook_oauth_clients BEGIN
	\\  INSERT INTO relay_events(actor_kind,event_type,outcome) VALUES('unknown','client.registered','registered');
	\\END

on_refresh =
	\\CREATE TRIGGER trace_refresh AFTER UPDATE OF access ON rook_oauth_connections BEGIN
	\\  INSERT INTO relay_events(actor_kind,actor,event_type,outcome) VALUES('agent',NEW.owner,'grant.refreshed','rotated');
	\\END

on_subscription =
	\\CREATE TRIGGER trace_subscription AFTER UPDATE OF sealed ON subscriptions WHEN NEW.expires>0 AND NEW.sealed<>OLD.sealed BEGIN
	\\  INSERT INTO relay_events(actor_kind,actor,event_type,outcome)
	\\  SELECT 'agent',owner,'subscription.verified',CASE WHEN OLD.expires=0 THEN 'created' ELSE 'renewed' END
	\\  FROM rook_oauth_connections WHERE id=NEW.grant_id;
	\\END

on_removal =
	\\CREATE TRIGGER trace_unsubscribe AFTER DELETE ON subscriptions WHEN OLD.expires>0 BEGIN
	\\  INSERT INTO relay_events(actor_kind,recipient,event_type,outcome)
	\\  VALUES('system',(SELECT owner FROM rook_oauth_connections WHERE id=OLD.grant_id),'subscription.removed','removed');
	\\END
