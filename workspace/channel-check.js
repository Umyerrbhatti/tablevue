const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:860}});const errs=[];p.on('pageerror',e=>errs.push(e.message));
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v16.html');const out=[];
try{
await p.click('.rl[title="Today"]');await p.locator('#content .qi:has-text("Ahmed")').first().click();await p.waitForSelector('#drawer.on');
await p.click('#drawer .btn:text-is("Message")');await p.waitForSelector('#overlay.on');
await p.selectOption('#overlay select[aria-label="Channel"]','email');
await p.click('#overlay .btn:text-is("Send by email")');await p.waitForTimeout(200);
await p.click('.btn.bell');await p.waitForSelector('#overlay.on');const log=await p.textContent('#overlay');
out.push(log.includes('by email')?'ok   activity log names the channel':'FAIL activity log: '+log.slice(0,200));
}catch(e){out.push('FAIL '+e.message.split('\n')[0])}
await b.close();console.log(out.join('\n'));console.log(errs.length?'JS errors: '+errs.join(' | '):'no JS errors');})();
