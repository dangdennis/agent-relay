app [Context, program] {
	auth: "https://github.com/dangdennis/rook/releases/download/rook-auth-0.3.1/Cg4C7a6vZjcCfyG78qPC8BRto1YNk7um5Hb2cDytF47J.tar.zst",
	authdb: "https://github.com/dangdennis/rook/releases/download/rook-auth-sqlite-0.3.1/4oYVLHFwMeHKDTtzwf2hkMbQ2FZMj5GGH2qVoLkKDBJH.tar.zst",
	jobs: "https://github.com/dangdennis/rook/releases/download/rook-jobs-0.3.1/68waNpUeVap3Qx5rKsqxkHd5aCECDbZyf3twryshWgr.tar.zst",
	mcp: "https://github.com/dangdennis/rook/releases/download/rook-mcp-0.3.1/2w8wBmiAktVs2hFyZKE6BcMASHMShbVQQwLt6yy1AX5C.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "https://github.com/dangdennis/rook/releases/download/rook-0.3.0/9fKELTHaLBRqZQWRidEmswTueNToFs6r4sJnC4yapwc.tar.zst",
	serve: "https://github.com/dangdennis/rook/releases/download/rook-server-0.3.1/Dzm4dRq8dUGLcjbSBk6G9z5oDACNLJiEcYEhxcuU67kY.tar.zst",
	sql: "https://github.com/dangdennis/rook/releases/download/rook-sql-0.3.1/G6xAcsmPRiELA1qxURNQQhuiNnxK9gHt94McG8sZxBqf.tar.zst",
	webhook: "https://github.com/dangdennis/rook/releases/download/rook-webhook-0.3.1/HCx62jrSR1zgexLSW3RmNTsPtDLAiHch2wyov9MrpeUP.tar.zst",
}

import pf.Env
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
		worker_path = if local {
			Env.var_str!("ROOK_WEBHOOK_BIN") ? |_| Fail("missing ROOK_WEBHOOK_BIN")
		} else {
			"/usr/local/bin/rook-webhook"
		}
		callback = Webhook.new({ worker_path, encryption_key }) ? |_| Fail("invalid callback key or worker path")
		Web.init!({ file, origin, keys, users, local, callback })
	},
})
