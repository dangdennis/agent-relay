// Browser WebAuthn bridge. Rook verifies the challenge and the operation.
(() => {
  "use strict";
  async function options(path, data) {
    const response = await fetch(path, {method: "POST", body: data, redirect: "error"});
    if (!response.ok) throw new Error(response.status === 429
      ? "Too many attempts. Try again later."
      : "Could not verify this request. Check your details and try again.");
    return response.json();
  }

  async function answer({ceremony, publicKey}, create = false) {
    const key = create
      ? await navigator.credentials.create({publicKey: PublicKeyCredential.parseCreationOptionsFromJSON(publicKey)})
      : await navigator.credentials.get({publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(publicKey)});
    return {_ceremony: ceremony, _assertion: JSON.stringify(key.toJSON())};
  }

  function post(url, values) {
    const form = document.createElement("form");
    form.method = "post";
    form.action = url;
    for (const [name, value] of values) {
      const field = document.createElement("input");
      field.type = "hidden";
      field.name = name;
      field.value = value;
      form.append(field);
    }
    document.body.append(form);
    form.submit();
    form.remove();
  }

  async function run(url, data) {
    if (!window.PublicKeyCredential?.parseCreationOptionsFromJSON)
      throw new Error("Use a current browser with passkey support over HTTPS.");
    const kind = data.get("_kind");
    const csrf = data.get("_csrf");
    if (!kind || kind === "add") {
      const original = new URLSearchParams(data);
      original.set("_target", url.pathname + url.search);
      const proof = await answer(await options("/account/challenge", original));
      for (const [k, v] of Object.entries(proof)) data.set(k,v);
      if (!kind) return post(url, data);
    }
    let challenge = await options("/account/begin", data);
    if (kind !== "login") {
      const registration = await answer(challenge, true);
      challenge = await options("/account/attest", new URLSearchParams({_csrf:csrf, ...registration}));
    }
    const assertion = await answer(challenge);
    const target = new URL("/account/verify",location.origin);
    if (kind === "login") target.search = location.search;
    post(target, new URLSearchParams({_csrf:csrf,...assertion}));
  }

  document.addEventListener("submit", async event => {
    const form = event.target;
    if (form.method !== "post") return;
    const url = new URL(form.getAttribute("action") || location.href, location.href);
    const data = new URLSearchParams(new FormData(form, event.submitter));
    const owner = document.querySelector("[data-owner]") || form.hasAttribute("data-confirm");
    if (url.pathname !== "/account/begin" &&
        (!owner || url.pathname === "/logout" || data.get("answer") === "deny" ||
         ["suspend", "profile", "pause-webhooks", "read-only"].includes(data.get("action")))) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    if (form.getAttribute("aria-busy") === "true") return;
    form.setAttribute("aria-busy","true");
    form.querySelector("[data-error]")?.remove();
    try { await run(url, data); }
    catch (error) {
      const message = document.createElement("p");
      message.dataset.error = "";
      message.setAttribute("role","alert");
      message.textContent = error.name === "Error" ? error.message : "Passkey request cancelled or unavailable. Try again.";
      form.append(message);
    } finally { form.removeAttribute("aria-busy"); }
  }, true);
})();
