const {chromium} = require("playwright");
const assert = require("node:assert/strict");
const {base,dot,duet,oauth} = JSON.parse(require("node:fs").readFileSync(0,"utf8"));
(async () => {
 const browser = await chromium.launch({executablePath:process.env.CHROME || "/usr/bin/chromium",headless:true});
 try {
 const page=await browser.newPage();
 page.setDefaultTimeout(10000);
 const cdp=await page.context().newCDPSession(page);
 await cdp.send("WebAuthn.enable");
 const addKey = () => cdp.send("WebAuthn.addVirtualAuthenticator",{options:{
   protocol:"ctap2",transport:"internal",hasResidentKey:true,hasUserVerification:true,
   isUserVerified:true,automaticPresenceSimulation:true
 }});
 const first=await addKey();
 const origin="https://localhost";
 await page.route("**/*",async route=>{
   const r=route.request(), u=new URL(r.url());
   if (u.origin === "https://agent.example") {
     assert.ok(u.searchParams.has("code"));
     return route.fulfill({status:200,contentType:"text/html",body:"<h1>Approved</h1>"});
   }
   assert.equal(u.origin,origin);
   const headers=await r.allHeaders();
   delete headers.host;
   if(headers.origin)headers.origin=base;
   if(headers.referer)headers.referer=base+"/";
   const request={url:base+u.pathname+u.search,headers,maxRedirects:0};
   const res=await route.fetch(request);
   if (u.pathname==="/account/change" && res.status()===303) {
     // A successful confirmation cannot be replayed.
     assert.equal((await route.fetch(request)).status(),403);
   }
   if (res.status() >= 400) console.log(r.method(),u.pathname,res.status());
   if(res.status()===303){
     const h=res.headers();
     const dst=new URL(h.location,origin);
     assert.equal(dst.origin,origin);
     await route.fulfill({status:200,headers:{"content-type":"text/html",...(h["set-cookie"]?{"set-cookie":h["set-cookie"]}:{})},body:'<meta http-equiv="refresh" content="0;url='+dst.pathname+dst.search+'">'});
   }else await route.fulfill({response:res});
 });
 page.on("pageerror",e=>console.error(e.message));
 const click = name=>page.getByRole("button",{name,exact:true}).click();
 const wait = name=>page.getByRole("heading",{name,exact:true}).first().waitFor();
 await page.goto(origin+"/account/login");
 await page.fill("[name=dot]",dot);
 await page.fill("[name=duet]",duet);
 await click("Create passkey");
 await wait("Save your recovery codes");
 const codes=await page.locator(".codes code").allTextContents();
 assert.equal(codes.length,4);
 await page.getByText("I saved my codes").click();
 await click("Sign in with passkey");
 await wait("My agents");
 const post = (path,values) => page.evaluate(async ({path,values})=>{
   const _csrf=document.querySelector("[name=_csrf]").value;
   return (await fetch(path,{method:"POST",body:new URLSearchParams({_csrf,...values})})).status;
 },{path,values});
 assert.equal(await post("/account/change",{action:"switch",saved:"yes"}),403);
 await page.check("[name=saved]");
 await click("Confirm and switch");
 await page.getByText("Manage agents",{exact:true}).waitFor();
 await page.setViewportSize({width:375,height:810});
 assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
 await page.goto(origin+"/manage/agents?id=dot");
 await wait("Dot");
 await click("Suspend agent");
 await click("Resume agent");
 await page.getByRole("button",{name:"Suspend agent"}).waitFor();
 await page.goto(origin+"/security");
 // The same proof cannot authorize a different operation.
 const proof = await page.evaluate(async ()=>{
   const _csrf=document.querySelector("[name=_csrf]").value;
   const body=new URLSearchParams({_csrf,_target:"/security",action:"resume-webhooks"});
   const res=await fetch("/account/challenge",{method:"POST",body});
   const {publicKey,ceremony}=await res.json();
   const key=await navigator.credentials.get({publicKey:PublicKeyCredential.parseRequestOptionsFromJSON(publicKey)});
   return {_assertion:JSON.stringify(key.toJSON()),_ceremony:ceremony};
 });
 assert.equal(await post("/security",{action:"revoke-all",...proof}),403);
 assert.equal(await post("/security",{action:"resume-webhooks",...proof}),200);
 assert.equal(await post("/security",{action:"resume-webhooks",...proof}),403);
 await page.goto(origin+oauth);
 await page.selectOption("[name=agent]","duet");
 await click("Authorize connection");
 await wait("Approved");

 await cdp.send("WebAuthn.removeVirtualAuthenticator",{authenticatorId:first.authenticatorId});
 await addKey();
 await page.goto(origin+"/account/login");
 await page.getByText("Lost your passkey?").click();
 await page.fill("[name=code]",codes[0]);
 await click("Recover account");
 await wait("Save your recovery codes");
 const replacements = await page.locator(".codes code").allTextContents();
 assert.equal(replacements.length,4);
 assert.ok(replacements.every(code=>!codes.includes(code)));
 await page.getByText("I saved my codes").click();
 await click("Sign in with passkey");
 await page.getByText("Manage agents",{exact:true}).waitFor();
 assert.equal(await post("/account/begin",{_kind:"recover",code:codes[0]}),403);
 }finally{await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1});
