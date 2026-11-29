const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1180,height:820}});
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v5.html');
await p.click('.rl[title="Guests"]');await p.locator('.gi:has-text("Leilani")').click();await p.waitForTimeout(200);
await p.screenshot({path:'v5-guests.png'});
await p.click('.btn:text-is("☰ Menu")');await p.click('.btn:text-is("☰ Menu")');await p.click('.rl[title="Floor"]');await p.waitForTimeout(200);
await p.screenshot({path:'v5-floor-full-rail.png'});
await b.close();})();
