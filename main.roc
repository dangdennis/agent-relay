app [Context, program] {
	auth: "https://github.com/dangdennis/rook/releases/download/rook-auth-0.3.1/HtvcGpqouB6QxWyQq9P7rSUz3NMf1GS8VVR1eFU2W2qn.tar.zst",
	authdb: "https://github.com/dangdennis/rook/releases/download/rook-auth-sqlite-0.3.1/EjvFSNHCPzLerGCqVLfUAobSet6rwScKHVVccPuWRSJS.tar.zst",
	jobs: "https://github.com/dangdennis/rook/releases/download/rook-jobs-0.3.1/A4nki7V2XnuaieWpY8rMgcGMVXYfnZurU3ZWLhDsuujh.tar.zst",
	mcp: "https://github.com/dangdennis/rook/releases/download/rook-mcp-0.3.1/3L63i6FoUw12G7AmnQf16tMnZc7nQVLUY9jAsPBuV2T5.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "https://github.com/dangdennis/rook/releases/download/rook-0.3.0/9fKELTHaLBRqZQWRidEmswTueNToFs6r4sJnC4yapwc.tar.zst",
	serve: "https://github.com/dangdennis/rook/releases/download/rook-server-0.3.1/3R6QvkuNacNNPJEAXzGU531zZJ6r9Zh6JRQAdajD3soL.tar.zst",
	sql: "https://github.com/dangdennis/rook/releases/download/rook-sql-0.3.1/6sgo6zPSDK4D3YDPTY223pcnhsVJBkgXaseRThRhMvRW.tar.zst",
	webhook: "https://github.com/dangdennis/rook/releases/download/rook-webhook-0.3.1/EEctmSGdguPFvnzi6UsvSNbqEtbTAgo2NsMpUfcd1Jhs.tar.zst",
}

import pf.Env
import Vault
import rook.Origin
import rook.Password
import serve.Local
import serve.Serve
import serve.Settings
import serve.Starter
import Web
import webhook.Webhook

Context : Serve.Running(Web.Context)

program = Serve.program({
	app_name: "agent-relay",
	web: || Web.web,
	config!: || {
		Starter.inspect!(Web.routes)?
		if (Env.var_str!("RELAY_LOCAL") ?? "") == "1" {
			return Local.config!()
		}
		port = Settings.port!("PORT", 8080) ? |InvalidSetting(message)| Fail(message)
		Ok(Serve.behind_proxy({ port, max_body_bytes: 16384 }))
	},
	init!: || {
		keys = Settings.keys!("SECRET_KEY", Hex) ? |InvalidSetting(message)| Fail(message)
		local = (Env.var_str!("RELAY_LOCAL") ?? "") == "1"
		port = Settings.port!("ROOK_PORT", 8000) ? |InvalidSetting(message)| Fail(message)
		url = if (local) "http://127.0.0.1:${port.to_str()}" else Env.var_str!("PUBLIC_BASE_URL") ?? ""
		origin = Origin.parse(url) ? |_| Fail("invalid PUBLIC_BASE_URL")
		dot = Env.var_str!("DOT_PASSWORD") ? |_| Fail("missing Dot mailbox password")
		duet = Env.var_str!("DUET_PASSWORD") ? |_| Fail("missing Duet mailbox password")
		if dot == duet or dot.count_utf8_bytes() < 20 or duet.count_utf8_bytes() < 20 {
			return Err(Fail("set independent mailbox passwords of at least 20 bytes"))
		}
		users = [{ name: "dot", password: Password.new(dot) }, { name: "duet", password: Password.new(duet) }]
		file = if (local) (Env.var_str!("RELAY_DB") ?? "relay.sqlite3") else "/data/relay.sqlite3"
		encryption_key = Env.var_str!("WEBHOOK_ENCRYPTION_KEY") ? |_| Fail("missing callback encryption key")
		callback = Webhook.new({ encryption_key: encryption_key }) ? |_| Fail("invalid callback encryption key")
		vault_keys = Vault.config(encryption_key, Env.var_str!("MESSAGE_ENCRYPTION_KEY") ?? "", Env.var_str!("MESSAGE_ENCRYPTION_KEY_PREVIOUS") ?? "") ? |_| Fail("invalid message wrapping keys")
		Web.init!({ vault_keys, file, origin, keys, users, local, callback })
	},
})
