import pf.Aead
import rook.Codec
import pf.Random
import pf.Sqlite
import sql.SQLite

# Only the wrapped data key is stored on the volume. Rotation rewraps it
# without rewriting messages or changing their operation receipts.
Vault :: { key : Aead.Key }.{
	to_inspect : Vault -> Str
	to_inspect = |_| "Vault(<redacted>)"

	schema : List(Str)
	schema = [
		"CREATE TABLE message_key(id INTEGER PRIMARY KEY CHECK(id=1), mode TEXT NOT NULL, wrapped TEXT NOT NULL) STRICT",
		"INSERT INTO message_key VALUES(1,'new','')",
	]

	Keys : { current : Aead.Key, mode : Str, previous : [None, Some(Aead.Key)], bootstrap : Aead.Key }

	config : Str, Str, Str -> Try(Keys, [Invalid])
	config = |webhook, current, previous| {
		bootstrap = Aead.Key.from_hex(webhook) ? |_| Invalid
		if current.is_empty() {
			if !previous.is_empty() {
				return Err(Invalid)
			}
			return Ok({ current: bootstrap, mode: "bootstrap", previous: None, bootstrap })
		}
		active = Aead.Key.from_hex(current) ? |_| Invalid
		if Codec.hex_decode(current) == Codec.hex_decode(webhook) {
			return Err(Invalid)
		}
		old = if (previous.is_empty()) None else Some(Aead.Key.from_hex(previous) ? |_| Invalid)
		Ok({ current: active, mode: "dedicated", previous: old, bootstrap })
	}

	open! : Sqlite.Db, Keys => Try(Vault, [Storage])
	open! = |db, keys| SQLite.transaction_with!(
		db,
		|_| Storage,
		|tx| {
			conn = SQLite.within(tx)
			row : { mode : Str, wrapped : Str }
			row = SQLite.query("SELECT mode,wrapped FROM message_key WHERE id=1").one!(conn, {}) ? |_| Storage
			bytes = match row.mode {
				"new" if row.wrapped.is_empty() => Random.bytes!(32) ? |_| Storage
				"bootstrap" => {
					original = unwrap!(keys.bootstrap, row.mode, row.wrapped)?
					if keys.mode == "bootstrap" {
						return from_bytes(original)
					}
					original
				}
				"dedicated" if keys.mode == "dedicated" => match unwrap!(keys.current, row.mode, row.wrapped) {
					Ok(key) => return from_bytes(key)
					Err(_) => match keys.previous {
						Some(old) => unwrap!(old, row.mode, row.wrapped)?
						None => return Err(Storage)
					}
				}
				_ => return Err(Storage)
			}
			vault = from_bytes(bytes)?
			if row.mode == "new" {
				migrate!(conn, vault)?
			}
			sealed = keys.current.seal!({ plaintext: bytes, associated_data: key_context(keys.mode) }) ? |_| Storage
			SQLite.query("UPDATE message_key SET mode=:mode,wrapped=:wrapped WHERE id=1").execute!(conn, { mode: keys.mode, wrapped: sealed.to_base64() }) ? |_| Storage
			Ok(vault)
		},
	)

	Envelope : { id : Str, thread : Str, parent : Str, sender : Str, recipient : Str }

	seal! : Vault, Envelope, Str => Try(Str, [Storage])
	seal! = |vault, envelope, body| {
		sealed = vault.key.seal!({ plaintext: body.to_utf8(), associated_data: context(envelope) }) ? |_| Storage
		Ok(sealed.to_base64())
	}

	read! : Vault, Envelope, Str => Try(Str, [Storage])
	read! = |vault, envelope, body| {
		ciphertext = Aead.Ciphertext.from_base64(body) ? |_| Storage
		bytes = vault.key.open!({ ciphertext, associated_data: context(envelope) }) ? |_| Storage
		Str.from_utf8(bytes).map_err(|_| Storage)
	}
}

# This ordered JSON representation is part of the storage
# format. Field names and record ordering can change without invalidating it.
context : Vault.Envelope -> List(U8)
context = |msg| {
	fields = [msg.id, msg.thread, msg.parent, msg.sender, msg.recipient]
	"relay.body.v1/${Json.to_str(fields)}".to_utf8()
}
expect context({ id: "m", thread: "t", parent: "", sender: "dot", recipient: "duet" }) == "relay.body.v1/[\"m\",\"t\",\"\",\"dot\",\"duet\"]".to_utf8()

key_context : Str -> List(U8)
key_context = |mode| "relay.key.v1/${mode}".to_utf8()

unwrap! : Aead.Key, Str, Str => Try(List(U8), [Storage])
unwrap! = |key, mode, wrapped| {
	ciphertext = Aead.Ciphertext.from_base64(wrapped) ? |_| Storage
	key.open!({ ciphertext, associated_data: key_context(mode) }).map_err(|_| Storage)
}

from_bytes : List(U8) -> Try(Vault, [Storage])
from_bytes = |bytes| {
	key = Aead.Key.from_bytes(bytes) ? |_| Storage
	Ok(Vault.{ key })
}

# The cursor bounds memory. The ciphertext and the singleton commit together.
migrate! : SQLite.Connection, Vault => Try({}, [Storage])
migrate! = |conn, vault| {
	var $cursor = ""
	while True {
		rows : List({ id : Str, thread : Str, parent : Str, sender : Str, recipient : Str, body : Str })
		rows = SQLite.query("SELECT id,thread,coalesce(parent,'') AS parent,sender,recipient,body FROM messages WHERE id>:cursor AND body<>'' ORDER BY id LIMIT 64").all!(conn, { cursor: $cursor }) ? |_| Storage
		if rows.is_empty() {
			break
		}
		for { id, thread, parent, sender, recipient, body } in rows {
			sealed = vault.seal!({ id, thread, parent, sender, recipient }, body)?
			SQLite.query("UPDATE messages SET body=:sealed WHERE id=:id").execute!(conn, { sealed, id }) ? |_| Storage
			$cursor = id
		}
	}
	Ok({})
}
