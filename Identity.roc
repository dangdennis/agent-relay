import auth.Passkeys
import auth.Token
import pf.Sqlite
import rook.Codec
import rook.Instant
import rook.LocalUrl
import rook.JsonValue
import rook.Origin
import rook.Req
import rook.Res
import rook.Session
import sql.SQLite

# Only a live browser session may administer the personal organization.
# Never use the human subject as an OAuth grant owner.
Identity :: [].{
	Site : { db : Sqlite.Db, origin : Origin, session : Session.Config }
	Org : { owner : Str, mode : Str, revision : I64 }
	Error : [Denied, Unavailable]
	Operator : { actor : Str, session : Str, intent : Str, proof : Proof }
	Proof : { origin : Origin, binding : Str, now : Instant, ceremony : Str, response : Str }
	Key : { number : I64, created : Str, used : Str }
	Outcome : [SignedIn(Res), Codes(List(Str)), Added]
	human = |actor| actor.starts_with("user:")

	org! : SQLite.Connection => Try(Org, [Unavailable])
	org! = |conn| SQLite.query("SELECT owner,mode,revision FROM organization WHERE slot=1").one!(conn, {}).map_err(|_| Unavailable)

	keys! : SQLite.Connection => Try(List(Key), [Unavailable])
	keys! = |conn| SQLite.query("SELECT rowid AS number,datetime(created,'unixepoch') AS created,coalesce(datetime(used,'unixepoch'),'') AS used FROM owner_passkeys ORDER BY rowid").all!(conn, {}).map_err(|_| Unavailable)

	operator : Site, Req, Str -> Try(Operator, [Unavailable])
	operator = |site, req, actor| {
		session = Session.load(req, site.session)
		fields = req.form() ?? Dict.empty()
		now = req.time() ? |_| Unavailable
		binding = session.get("_csrf") ?? ""
		proof = { origin: site.origin, binding, now, ceremony: fields.get("_ceremony") ?? "", response: fields.get("_assertion") ?? "" }
		target = if (req.path() == "/account/challenge") (fields.get("_target") ?? "") else req.target()
		params = (req.form_list() ?? []).keep_if(|(key, _)| !["_csrf", "_target", "_ceremony", "_assertion"].contains(key))
		digest = Codec.sha256_hex((session.get("id") ?? "").to_utf8())
		intent = Codec.sha256_hex(Json.to_str({ target, params, actor, digest }).to_utf8())
		Ok({ actor, session: digest, intent, proof })
	}

	# Called inside the effect transaction. Confirmation covers the original
	# route including query, ordered form fields, actor and policy revision.
	require! : SQLite.Connection, Operator, Bool => Try({}, Error)
	require! = |conn, op, sensitive| {
		org = org!(conn)?
		live!(conn, op)?
		if !human(op.actor) {
			if org.mode == "active" {
				return Err(Denied)
			}
			return Ok({})
		}
		if org.mode != "active" or org.owner != op.actor {
			return Err(Denied)
		}
		if sensitive {
			confirmed!(conn, org, op)?
		}
		Ok({})
	}

	confirm! : Site, Req, Str => Try(Str, Error)
	confirm! = |site, req, actor| {
		op = operator(site, req, actor)?
		SQLite.transaction_with!(
			site.db,
			|_| Unavailable,
			|tx| {
				conn = SQLite.within(tx)
				org = org!(conn)?
				live!(conn, op)?
				if org.owner != actor {
					return Err(Denied)
				}
				start!(conn, org, op.proof, "confirm", op.intent, "", False)
			},
		)
	}

	# Web checks both existing passwords before allowing setup.
	begin! : Site, Req, Str, Str, Str => Try(Str, Error)
	begin! = |site, req, purpose, actor, code| {
		op = operator(site, req, actor)?
		SQLite.transaction_with!(
			site.db,
			|_| Unavailable,
			|tx| {
				conn = SQLite.within(tx)
				org = org!(conn)?
				reference = match purpose {
					"setup" if org.mode == "setup" => ""
					"login" if org.mode != "setup" => ""
					"recover" if org.mode != "setup" => {
						digest = (Token.parse(code.trim()) ? |_| Denied).digest()
						valid_code!(conn, digest)?
						digest
					}
					"add" if org.mode == "active" => {
						require!(conn, op, True)?
						op.session
					}
					_ => return Err(Denied)
				}
				start!(conn, org, op.proof, purpose, reference, "", purpose != "login")
			},
		)
	}

	# Keep the new key provisional until it proves possession in a second,
	# discoverable assertion. A cancelled prompt cannot displace working keys.
	attest! : Site, Req => Try(Str, Error)
	attest! = |site, req| {
		op = operator(site, req, "")?
		SQLite.transaction_with!(
			site.db,
			|_| Unavailable,
			|tx| {
				conn = SQLite.within(tx)
				org = org!(conn)?
				challenge = take!(conn, op.proof, org)?
				if !["setup", "add", "recover"].contains(challenge.purpose) or !challenge.credential.is_empty() {
					return Err(Denied)
				}
				rp = relying_party(site.origin)?
				key = rp.finish_registration!(answer(op.proof, challenge)) ? |_| Denied
				start!(conn, org, op.proof, challenge.purpose, challenge.reference, key.serialized, False)
			},
		)
	}

	finish! : Site, Req => Try(Outcome, Error)
	finish! = |site, req| {
		op = operator(site, req, "")?
		SQLite.transaction_with!(
			site.db,
			|_| Unavailable,
			|tx| {
				conn = SQLite.within(tx)
				org = org!(conn)?
				challenge = take!(conn, op.proof, org)?
				if challenge.purpose == "login" {
					verify!(conn, org, op.proof, challenge)?
					return Ok(SignedIn(establish!(conn, site, req, org.owner, op)?))
				}
				if challenge.credential.is_empty() {
					return Err(Denied)
				}
				rp = relying_party(site.origin)?
				key = rp.finish_login!(answer(op.proof, challenge), { user: org.owner, credential: challenge.credential }) ? |_| Denied
				match challenge.purpose {
					"setup" if org.mode == "setup" => {
						SQLite.query("UPDATE organization SET mode='enrolled' WHERE slot=1").execute!(conn, {}) ? |_| Unavailable
					}
					"recover" if org.mode != "setup" => {
						valid_code!(conn, challenge.reference)?
						SQLite.query("DELETE FROM owner_passkeys").execute!(conn, {}) ? |_| Unavailable
						SQLite.query("DELETE FROM rook_sessions").execute!(conn, {}) ? |_| Unavailable
					}
					"add" if org.mode == "active" and op.session == challenge.reference => live!(conn, { ..op, actor: org.owner })?
					_ => return Err(Denied)
				}
				SQLite.query("INSERT INTO owner_passkeys(id,owner,credential,used) VALUES(:id,:owner,:credential,unixepoch())").execute!(conn, { id: key.id, owner: org.owner, credential: key.serialized }) ? |_| Unavailable
				audit!(conn, org.owner, "passkey.${challenge.purpose}")?
				if challenge.purpose == "add" {
					return Ok(Added)
				}
				Ok(Codes(codes!(conn, org.owner)?))
			},
		)
	}

	change! : Sqlite.Db, Operator, Str, Str, Str => Try([Done, Codes(List(Str))], Error)
	change! = |db, op, action, target, agent| SQLite.transaction_with!(
		db,
		|_| Unavailable,
		|tx| {
			conn = SQLite.within(tx)
			org = org!(conn)?
			if org.owner != op.actor {
				return Err(Denied)
			}
			if action == "switch" {
				live!(conn, op)?
				if org.mode != "enrolled" {
					return Err(Denied)
				}
				confirmed!(conn, org, op)?
				ready : I64
				ready = SQLite.query(ready_sql).one!(conn, {}) ? |_| Unavailable
				if ready != 1 {
					return Err(Denied)
				}
				SQLite.query("UPDATE agents SET status='suspended' WHERE status='active' AND id IN (SELECT id FROM connections WHERE effective='suspended')").execute!(conn, {}) ? |_| Unavailable
				SQLite.query("UPDATE organization SET mode='active',revision=revision+1 WHERE slot=1").execute!(conn, {}) ? |_| Unavailable
				SQLite.query("DELETE FROM rook_sessions WHERE digest<>:session").execute!(conn, { session: op.session }) ? |_| Unavailable
				SQLite.query("DELETE FROM owner_challenges").execute!(conn, {}) ? |_| Unavailable
				audit!(conn, op.actor, "owner.activated")?
				return Ok(Done)
			}
			require!(conn, op, True)?
			match action {
				"codes" => {
					audit!(conn, op.actor, "recovery.replaced")?
					SQLite.query("UPDATE organization SET revision=revision+1").execute!(conn, {}) ? |_| Unavailable
					Ok(Codes(codes!(conn, op.actor)?))
				}
				"remove" => {
					number = I64.from_str(target) ? |_| Denied
					removed : [Some(I64), None]
					removed = SQLite.query("DELETE FROM owner_passkeys WHERE rowid=:number AND owner=:owner AND (SELECT count(*) FROM owner_passkeys)>1 RETURNING rowid").optional!(conn, { number, owner: op.actor }) ? |_| Unavailable
					if removed == None {
						return Err(Denied)
					}
					SQLite.query("DELETE FROM rook_sessions WHERE digest<>:session").execute!(conn, { session: op.session }) ? |_| Unavailable
					audit!(conn, op.actor, "passkey.removed")?
					Ok(Done)
				}
				"disconnect" => {
					deleted : [Some(Str), None]
					deleted = SQLite.query("DELETE FROM rook_oauth_connections WHERE id=:id AND owner=:agent AND owner IN (SELECT id FROM connections) RETURNING owner").optional!(conn, { id: target, agent }) ? |_| Unavailable
					if deleted == None {
						return Err(Denied)
					}
					SQLite.query("INSERT INTO relay_events(actor_kind,actor,recipient,event_type,outcome) VALUES('owner',:actor,:agent,'grant.disconnected','allowed')").execute!(conn, { actor: op.actor, agent }) ? |_| Unavailable
					Ok(Done)
				}
				_ => Err(Denied)
			}
		},
	)
}

Challenge : { id : Str, purpose : Str, binding : Str, challenge : Str, state : Str, expires : I64, credential : Str, reference : Str }

relying_party = |origin| Passkeys.new(origin, "Agent Relay").map_err(|_| Unavailable)

start! : SQLite.Connection, Identity.Org, Identity.Proof, Str, Str, Str, Bool => Try(Str, Identity.Error)
start! = |conn, org, proof, purpose, reference, credential, register| {
	if proof.binding.is_empty() {
		return Err(Denied)
	}
	rp = relying_party(proof.origin)?
	started = if register {
		exclude : List(Str)
		exclude = SQLite.query("SELECT id FROM owner_passkeys").all!(conn, {}) ? |_| Unavailable
		if exclude.len() >= 16 and purpose == "add" {
			return Err(Denied)
		}
		rp.begin_registration!({ user: org.owner, username: "Relay owner", exclude }, proof.binding, proof.now) ? |_| Unavailable
	} else {
		rp.begin_login!(proof.binding, proof.now) ? |_| Unavailable
	}
	p = started.pending
	SQLite.query("DELETE FROM owner_challenges WHERE expires<=:now OR binding=:binding").execute!(conn, { now: proof.now.to_unix_millis(), binding: p.binding_digest }) ? |_| Unavailable
	SQLite.query("INSERT INTO owner_challenges(id,purpose,binding,challenge,state,expires,revision,credential,reference) VALUES(:id,:purpose,:binding,:challenge,:state,:expires,:revision,:credential,:reference)").execute!(conn, { id: p.id, purpose, binding: p.binding_digest, challenge: p.challenge_digest, state: p.state, expires: p.expires_ms, revision: org.revision, credential, reference }) ? |_| Unavailable
	Ok(started.public_json)
}

take! : SQLite.Connection, Identity.Proof, Identity.Org => Try(Challenge, Identity.Error)
take! = |conn, proof, org| {
	row : [Some(Challenge), None]
	row = SQLite.query("DELETE FROM owner_challenges WHERE id=:id AND revision=:revision AND expires>:now AND binding=:binding RETURNING id,purpose,binding,challenge,state,expires,credential,reference").optional!(conn, { id: proof.ceremony, revision: org.revision, now: proof.now.to_unix_millis(), binding: Codec.sha256_hex(proof.binding.to_utf8()) }) ? |_| Unavailable
	match row {
		Some(value) => Ok(value)
		None => Err(Denied)
	}
}

answer : Identity.Proof, Challenge -> Passkeys.Answer
answer = |proof, c| { pending: { id: c.id, binding_digest: c.binding, challenge_digest: c.challenge, state: c.state, expires_ms: c.expires }, binding: proof.binding, now: proof.now, response: proof.response }

confirmed! : SQLite.Connection, Identity.Org, Identity.Operator => Try({}, Identity.Error)
confirmed! = |conn, org, op| {
	challenge = take!(conn, op.proof, org)?
	if challenge.purpose != "confirm" or challenge.reference != op.intent {
		return Err(Denied)
	}
	verify!(conn, org, op.proof, challenge)?
	audit!(conn, org.owner, "passkey.confirmed")?
	Ok({})
}

verify! : SQLite.Connection, Identity.Org, Identity.Proof, Challenge => Try({}, Identity.Error)
verify! = |conn, org, proof, c| {
	json = JsonValue.parse(proof.response) ? |_| Denied
	id = (json.get("id") ? |_| Denied).as_str() ? |_| Denied
	row : [Some(Str), None]
	row = SQLite.query("SELECT credential FROM owner_passkeys WHERE id=:id AND owner=:owner").optional!(conn, { id, owner: org.owner }) ? |_| Unavailable
	credential = match row {
		Some(value) => value
		None => return Err(Denied)
	}
	rp = relying_party(proof.origin)?
	key = rp.finish_login!(answer(proof, c), { user: org.owner, credential }) ? |_| Denied
	SQLite.query("UPDATE owner_passkeys SET credential=:credential,used=unixepoch() WHERE id=:id").execute!(conn, { id, credential: key.serialized }) ? |_| Unavailable
	Ok({})
}

# Rook Logins.start! in 0.3.1 requires a password proof. Commit its session
# format with the verified assertion, key counter and audit in one write.
establish! : SQLite.Connection, Identity.Site, Req, Str, Identity.Operator => Try(Res, Identity.Error)
establish! = |conn, site, req, owner, op| {
	token = Token.new!()?
	expires = op.proof.now.plus(Session.server_lifetime(site.session)).to_unix_seconds()
	session = Session.load(req, site.session).clear().insert("id", token.to_str())
	SQLite.query("DELETE FROM rook_sessions WHERE digest=:old OR expires<=unixepoch()").execute!(conn, { old: op.session }) ? |_| Unavailable
	SQLite.query("INSERT INTO rook_sessions(owner,digest,expires) VALUES(:owner,:digest,:expires)").execute!(conn, { owner, digest: token.digest(), expires }) ? |_| Unavailable
	next = LocalUrl.parse(req.query("next") ?? "/account") ?? "/account"
	Session.save(Res.redirect(next).no_store(), session, site.session).map_err(|_| Unavailable)
}

live! : SQLite.Connection, Identity.Operator => Try({}, Identity.Error)
live! = |conn, op| {
	valid : I64
	valid = SQLite.query("SELECT count(*) FROM rook_sessions WHERE owner=:actor AND digest=:session AND expires>unixepoch()").one!(conn, { actor: op.actor, session: op.session }) ? |_| Unavailable
	if valid == 1 {
		Ok({})
	} else {
		Err(Denied)
	}
}

valid_code! : SQLite.Connection, Str => Try({}, Identity.Error)
valid_code! = |conn, digest| {
	valid : I64
	valid = SQLite.query("SELECT count(*) FROM owner_recovery WHERE digest=:digest").one!(conn, { digest: digest }) ? |_| Unavailable
	if valid == 1 {
		Ok({})
	} else {
		Err(Denied)
	}
}

codes! : SQLite.Connection, Str => Try(List(Str), Identity.Error)
codes! = |conn, owner| {
	SQLite.query("DELETE FROM owner_recovery").execute!(conn, {}) ? |_| Unavailable
	var $result = []
	for _ in [1, 2, 3, 4] {
		token = Token.new!()?
		SQLite.query("INSERT INTO owner_recovery(owner,digest) VALUES(:owner,:digest)").execute!(conn, { owner, digest: token.digest() }) ? |_| Unavailable
		$result = $result.append(token.to_str())
	}
	Ok($result)
}

audit! : SQLite.Connection, Str, Str => Try({}, Identity.Error)
audit! = |conn, actor, action| {
	SQLite.query("INSERT INTO security_events(actor,action) VALUES(:actor,:action)").execute!(conn, { actor, action }) ? |_| Unavailable
	Ok({})
}

ready_sql =
	\\SELECT EXISTS(SELECT 1 FROM owner_recovery) AND EXISTS(SELECT 1 FROM owner_passkeys)
	\\ AND NOT EXISTS(SELECT id FROM agents EXCEPT SELECT id FROM connections)
	\\ AND NOT EXISTS(SELECT owner FROM rook_oauth_connections EXCEPT SELECT id FROM connections)
	\\ AND NOT EXISTS(SELECT grant_id FROM subscriptions EXCEPT SELECT id FROM rook_oauth_connections)
