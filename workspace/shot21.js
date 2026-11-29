const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:860}});
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v21.html');await p.click('.rl[title="Floor plan"]');await p.waitForTimeout(200);
await p.click('.lay-pal button[title="Round table"]');const c=p.locator('svg[style*="background:#0e0e0e"]');const bb=await c.boundingBox();
await p.mouse.click(bb.x+bb.width*0.3,bb.y+bb.height*0.4);await p.waitForSelector('#overlay.on');await p.fill('#overlay input[aria-label="Minimum covers"]','2');await p.fill('#overlay input[aria-label="Maximum covers"]','6');await p.click('#overlay .btn:text-is("Save")');
await p.screenshot({path:'v21-layout.png'});await b.close();})();
