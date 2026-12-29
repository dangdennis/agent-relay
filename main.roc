app [Context, program] {
	auth: "build/libraries/rook-auth/main.roc",
	authdb: "build/libraries/rook-auth-sqlite/main.roc",
	jobs: "build/libraries/rook-jobs/main.roc",
	mcp: "build/libraries/rook-mcp/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "https://github.com/dangdennis/rook/releases/download/rook-0.3.0/9fKELTHaLBRqZQWRidEmswTueNToFs6r4sJnC4yapwc.tar.zst",
	serve: "build/libraries/rook-server/main.roc",
	sql: "build/libraries/rook-sql/main.roc",
}

import pf.Env
import rook.Origin
import rook.Password
import serve.Local
import serve.Serve
import serve.Settings
import serve.Starter
import Web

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
		Web.init!({ file, origin, keys, users, local })
	},
})
