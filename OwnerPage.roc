import Identity
import Registry
import AgentsPage
import Views
import rook.Html
import rook.Attr

OwnerPage :: [].{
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

	# Only the enrolled owner sees the transition. Activated owners go straight
	# to the same directory used by the management console.
	review : Html, List(Registry.Agent), List(Registry.Grant) -> List(Html)
	review = |csrf, agents, grants| [
		p("Check your agents and their permissions before switching to passkeys."),
		Html.ul([Attr.class("agents")], agents.map(|a| AgentsPage.card(a, False))),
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
		form(
			csrf,
			"/account/change",
			[
				Html.h2([], [t("Finish switching to passkeys")]),
				p("Switching signs out other browsers and permanently disables mailbox passwords. Your agents stay connected."),
				Html.label([], [Html.input([Attr.type_("checkbox"), Attr.name("saved"), Attr.value("yes"), Attr.required]), t(" I saved my recovery codes and checked my connections.")]),
				hidden("action", "switch"),
				button("Confirm and switch"),
			],
		),
		sign_out(csrf),
	]

	settings : Html, List(Identity.Key) -> List(Html)
	settings = |csrf, keys| [
		Html.div([Attr.class("directory-title")], [p("Manage how you sign in to Agent Relay."), sign_out(csrf)]),
		Html.h2([], [t("Passkeys")]),
		Html.ul(
			[Attr.class("account-rows")],
			keys.map(
				|key| Html.li(
					[],
					[
						Views.icon(Lock),
						Html.div(
							[],
							[
								Html.strong([], [t("Passkey ${key.number.to_str()}")]),
								Html.small([], [t("Added ${key.created} UTC")]),
								Html.when(!key.used.is_empty(), Html.small([], [t("Last used ${key.used} UTC")])),
							],
						),
						Html.when(keys.len() > 1, Html.form([Attr.class("quiet"), Attr.method("post"), Attr.action("/account/change")], [csrf, hidden("action", "remove"), hidden("target", key.number.to_str()), button("Remove passkey")])),
					],
				),
			),
		),
		Html.form(
			[Attr.method("post"), Attr.action("/account/begin"), Attr.class("key-action")],
			[
				csrf,
				hidden("_kind", "add"),
				p("Add a backup passkey on another device. Confirm with an existing passkey first."),
				Html.button([], [Views.icon(Plus), t("Add passkey")]),
			],
		),
		Html.h2([], [t("Recovery codes")]),
		Html.form([Attr.method("post"), Attr.action("/account/change"), Attr.class("key-action quiet")], [csrf, hidden("action", "codes"), p("Keep your codes somewhere safe. Replacing them invalidates all previous codes."), button("Replace recovery codes")]),
	]

	inspect : Html -> List(Html)
	inspect = |csrf| [Html.form([Attr.method("post")], [csrf, p("Confirm with your passkey to reveal this message. This read is recorded."), button("Reveal message")])]
}

t = Html.text

p = |text| Html.p([], [t(text)])

hidden = |key, value| Html.input([Attr.type_("hidden"), Attr.name(key), Attr.value(value)])

button = |label| Html.button([], [t(label)])

sign_out = |csrf| Html.form([Attr.class("quiet"), Attr.method("post"), Attr.action("/logout")], [csrf, button("Sign out")])

secret = |label, name| Html.label([], [t(label), Html.input([Attr.type_("password"), Attr.name(name), Attr.autocomplete("off"), Attr.required])])

form = |csrf, path, items| Html.form([Attr.method("post"), Attr.action(path)], [csrf].concat(items))
