// Browser-only rehearsal. Route the secure localhost origin to the disposable
// Rook instance and intercept the synthetic provider before it can leave the host.
const { chromium } = require("playwright");
const assert = require("node:assert/strict");
const { base, dot, duet, oauth } = JSON.parse(require("node:fs").readFileSync(0, "utf8"));
const origin = "https://localhost";

async function localRelay(route) {
  const req = route.request();
  const url = new URL(req.url());
  if (url.origin === "https://agent.example") {
    assert.ok(url.searchParams.has("code"));
    return route.fulfill({ status: 200, contentType: "text/html", body: "<h1>Approved</h1>" });
  }
  assert.equal(url.origin, origin);
  const headers = await req.allHeaders();
  delete headers.host;
  if (headers.origin) headers.origin = base;
  if (headers.referer) headers.referer = base + "/";
  const request = { url: base + url.pathname + url.search, headers, maxRedirects: 0 };
  const response = await route.fetch(request);
  if (response.status() !== 303) return route.fulfill({ response });
  if (url.pathname === "/account/change") {
    assert.equal((await route.fetch(request)).status(), 403);
  }
  // Keep redirect navigation intercepted and carry through Rook's rotated cookie.
  const h = response.headers();
  const next = new URL(h.location, origin);
  assert.equal(next.origin, origin);
  await route.fulfill({
    status: 200,
    headers: { "content-type": "text/html", ...(h["set-cookie"] ? { "set-cookie": h["set-cookie"] } : {}) },
    body: '<meta http-equiv="refresh" content="0;url=' + next.pathname + next.search + '">'
  });
}

async function exercise(page) {
  page.setDefaultTimeout(20000);
  await page.route("**/*", localRelay);
  const cdp = await page.context().newCDPSession(page);
  await cdp.send("WebAuthn.enable");
  const addKey = () => cdp.send("WebAuthn.addVirtualAuthenticator", {
    options: {
      protocol: "ctap2", transport: "internal", hasResidentKey: true,
      hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true
    }
  });
  const first = await addKey();
  const button = name => page.getByRole("button", { name, exact: true });
  const click = name => button(name).click();
  const wait = name => page.getByRole("heading", { name, exact: true }).first().waitFor();
  const post = (path, values) => page.evaluate(async ({ path, values }) => {
    const _csrf = document.querySelector("[name=_csrf]").value;
    return (await fetch(path, { method: "POST", body: new URLSearchParams({ _csrf, ...values }) })).status;
  }, { path, values });
  const login = async () => {
    await page.getByText("I saved my codes").click();
    await click("Sign in with passkey");
    await wait("My agents");
  };

  await page.goto(origin + "/account/login");
  await page.fill("[name=dot]", dot);
  await page.fill("[name=duet]", duet);
  await click("Create passkey");
  await wait("Save your recovery codes");
  const codes = await page.locator(".codes code").allTextContents();
  assert.equal(codes.length, 4);
  await login();
  assert.equal(await post("/account/change", { action: "switch", saved: "yes" }), 403);
  await page.check("[name=saved]");
  await click("Confirm and switch");
  const install = page.getByRole("link", { name: "Install agent" });
  await install.waitFor();
  assert.equal(await page.locator("nav a[aria-current=page]").innerText(), "My agents");
  assert.equal(await page.locator(".agents a").count(), 2);
  assert.equal(await page.locator("nav").getByText("Agents", { exact: true }).count(), 0);
  assert.doesNotMatch(await page.locator("main").innerText(), /Migration checks|switching|recovery codes/i);
  await page.getByRole("link", { name: "My account" }).click();
  await wait("My account");
  await button("Add passkey").waitFor();
  await button("Replace recovery codes").waitFor();
  assert.equal(await button("Remove passkey").count(), 0);
  await page.getByRole("link", { name: "My agents" }).click();
  await install.waitFor();
  await page.setViewportSize({ width: 375, height: 810 });
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await page.locator(".agents a[href*=dot]").click();
  await wait("Dot");
  await wait("Connected apps");
  await button("Disconnect app").waitFor();
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await click("Suspend agent");
  await click("Resume agent");
  await button("Suspend agent").waitFor();

  // A proof covers one action and cannot be consumed twice.
  await page.goto(origin + "/security");
  const proof = await page.evaluate(async () => {
    const _csrf = document.querySelector("[name=_csrf]").value;
    const body = new URLSearchParams({ _csrf, _target: "/security", action: "resume-webhooks" });
    const res = await fetch("/account/challenge", { method: "POST", body });
    const { publicKey, ceremony } = await res.json();
    const key = await navigator.credentials.get({
      publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(publicKey)
    });
    return { _assertion: JSON.stringify(key.toJSON()), _ceremony: ceremony };
  });
  assert.equal(await post("/security", { action: "revoke-all", ...proof }), 403);
  assert.equal(await post("/security", { action: "resume-webhooks", ...proof }), 200);
  assert.equal(await post("/security", { action: "resume-webhooks", ...proof }), 403);
  await page.goto(origin + oauth);
  await page.selectOption("[name=agent]", "duet");
  await click("Authorize connection");
  await wait("Approved");

  await cdp.send("WebAuthn.removeVirtualAuthenticator", { authenticatorId: first.authenticatorId });
  await addKey();
  await page.goto(origin + "/account/login");
  await page.getByText("Lost your passkey?").click();
  await page.fill("[name=code]", codes[0]);
  await click("Recover account");
  await wait("Save your recovery codes");
  const replacements = await page.locator(".codes code").allTextContents();
  assert.equal(replacements.length, 4);
  assert.ok(replacements.every(code => !codes.includes(code)));
  await login();
  await page.getByRole("link", { name: "My account" }).click();
  await wait("My account");
  assert.equal(await post("/account/begin", { _kind: "recover", code: codes[0] }), 403);
  await click("Sign out");
  await button("Sign in with passkey").waitFor();
}

(async () => {
  const browser = await chromium.launch({ executablePath: process.env.CHROME || "/usr/bin/chromium" });
  try {
    await exercise(await browser.newPage());
  } finally {
    await browser.close();
  }
})().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
