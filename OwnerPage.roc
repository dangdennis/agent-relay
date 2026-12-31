import Identity
import Registry
import AgentsPage
import rook.Html
import rook.Attr

OwnerPage :: [].{
	Continuity : { total : I64, refreshed : I64, present : I64 }
	login : Html, Bool, Bool -> List(Html)
	login = |csrf, setup, active| [
		if setup {
			form(
				csrf,
				"/account/begin",
				[
					p("Verify both mailbox passwords once to claim your personal organization. Your agents keep their existing connections."),
					secret("Dot password", "dot"),
					secret("Duet password", "duet"),
					hidden("_kind", "setup"),
					p("Create a passkey, then use it again to verify it."),
					button("Create passkey"),
				],
			)
		} else {
			Html.fragment([
				form(csrf, "/account/begin", [hidden("_kind", "login"), button("Sign in with passkey")]),
				Html.details(
					[],
					[
						Html.summary([], [t("Lost your passkey?")]),
						form(
							csrf,
							"/account/begin",
							[
								p("A recovery code lets you register a replacement. Verification signs out all browsers and replaces all previous passkeys and recovery codes."),
								hidden("_kind", "recover"),
								secret("Recovery code", "code"),
								button("Recover account"),
							],
						),
					],
				),
			])
		},
		Html.when(!active, Html.a([Attr.class("auth-switch"), Attr.href("/login")], [t("Sign in to a mailbox")])),
		Html.element("noscript", [], [p("Enable JavaScript to use a passkey.")]),
	]

	codes : List(Str) -> List(Html)
	codes = |items| [
		p("Save these four codes in a password manager. They appear only once. Using any one replaces the entire set. Never send them to an agent."),
		Html.ul([Attr.class("codes")], items.map(|value| Html.li([], [Html.code([], [t(value)])]))),
		Html.a([Attr.class("primary"), Attr.href("/account")], [t("I saved my codes · Continue")]),
	]

	account : Html, Bool, List(Registry.Agent), List(Identity.Key), Continuity, List(Registry.Grant) -> List(Html)
	account = |csrf, active, agents, keys, continuity, grants| [
		Html.form([Attr.class("quiet"), Attr.method("post"), Attr.action("/logout")], [csrf, Html.button([], [t("Sign out")])]),
		p("Your personal organization · ${agents.len().to_str()} connections"),
		p("Chats and apps sharing a connection also share its inbox and permissions. Last use is the latest authenticated request in UTC."),
		Html.ul([Attr.class("agents")], agents.map(|a| AgentsPage.card(a, active))),
		Html.when(
			!grants.is_empty(),
			Html.details(
				[],
				[
					Html.summary([], [t("Review permissions and grant expiry")]),
					Html.ul(
						[],
						grants.map(
							|g| Html.li(
								[],
								[
									Html.strong([], [t("${g.agent} · ${g.name}")]),
									p("${g.scope} · Expires ${g.expires} UTC"),
									Html.when(!g.refreshed.is_empty(), p("Last refresh ${g.refreshed} UTC")),
								],
							),
						),
					),
				],
			),
		),
		if active {
			Html.a([Attr.class("primary"), Attr.href("/manage/agents")], [t("Manage agents")])
		} else {
			form(
				csrf,
				"/account/change",
				[
					Html.h2([], [t("Finish switching to passkeys")]),
					p("Check your agents above. This signs out other browsers and disables mailbox passwords permanently. Your agents keep their grants and subscriptions."),
					Html.label([], [Html.input([Attr.type_("checkbox"), Attr.name("saved"), Attr.value("yes"), Attr.required]), t(" I saved my recovery codes and checked my connections.")]),
					hidden("action", "switch"),
					button("Confirm and switch"),
				],
			)
		},
		Html.h2([], [t("Migration checks")]),
		p("${continuity.present.to_str()} of ${continuity.total.to_str()} original grants remain. ${continuity.refreshed.to_str()} have refreshed since the migration."),
		Html.h2([], [t("Passkeys")]),
		Html.ul([], keys.map(|key| Html.li([], [Html.strong([], [t("Passkey ${key.number.to_str()}")]), p("Added ${key.created} UTC"), Html.when(active and keys.len() > 1, form(csrf, "/account/change", [hidden("action", "remove"), hidden("target", key.number.to_str()), button("Remove passkey")]))]))),
		Html.when(active, form(csrf, "/account/begin", [hidden("_kind", "add"), p("Confirm with an existing passkey. Then create a new one and choose it again to verify it."), button("Add passkey")])),
		Html.when(active, form(csrf, "/account/change", [hidden("action", "codes"), p("Replacing recovery codes invalidates all older codes."), button("Replace recovery codes")])),
	]

	inspect : Html -> List(Html)
	inspect = |csrf| [Html.form([Attr.method("post")], [csrf, p("Confirm with your passkey to reveal this message. This read is recorded."), button("Reveal message")])]
}

t = Html.text

p = |text| Html.p([], [t(text)])

hidden = |key, value| Html.input([Attr.type_("hidden"), Attr.name(key), Attr.value(value)])

button = |label| Html.button([], [t(label)])

secret = |label, name| Html.label([], [t(label), Html.input([Attr.type_("password"), Attr.name(name), Attr.autocomplete("off"), Attr.required])])

form = |csrf, path, items| Html.form([Attr.method("post"), Attr.action(path)], [csrf].concat(items))
