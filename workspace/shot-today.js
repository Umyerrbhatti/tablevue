const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1180,height:820}});
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v8.html');await p.click('.rl[title="Today"]');await p.waitForTimeout(200);
await p.screenshot({path:'v8-today.png'});await b.close();})();
