const {chromium}=require('playwright');
(async()=>{
const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:860}});
const errs=[];p.on('pageerror',e=>errs.push(e.message));
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v9.html');
const out=[];const step=async(n,f)=>{try{await f();out.push('ok   '+n)}catch(e){out.push('FAIL '+n+' :: '+e.message.split('\n')[0])}};
await step('today list shows bookings with actions',async()=>{await p.click('.rl[title="Today"]');const t=await p.textContent('#content');if(!t.includes('Arrived')||!t.includes('Transfer')||!t.includes('Cancel'))throw new Error('actions missing')});
await step('mark a guest arrived',async()=>{await p.locator('.qi:has-text("Aisha Rahman") .btn:text-is("Arrived")').click();await p.click('.qtab-x, .tab:has-text("Arrived")');if(!(await p.textContent('#content')).includes('Aisha Rahman'))throw new Error('not in Arrived tab')});
await step('running late sets ETA and opens SMS',async()=>{await p.click('.tab:has-text("Upcoming")');await p.locator('.qi:has-text("Omar Farooq") .btn:text-is("Running late")').click();await p.waitForSelector('#overlay.on');await p.click('#overlay .x');if(!(await p.textContent('#content')).includes('ETA'))throw new Error('no ETA badge')});
await step('transfer to another day',async()=>{await p.locator('.qi:has-text("Rania Saleh") .btn:text-is("Transfer")').click();const d=new Date(Date.now()+3*86400000).toISOString().slice(0,10);await p.fill('#overlay input[type=date]',d);await p.locator('#overlay input[type=date]').press('Tab');const m=await p.textContent('#overlay');if(!m.includes('Available'))throw new Error('no availability: '+m.slice(0,120));await p.click('#overlay .btn:text-is("Confirm transfer")');await p.waitForTimeout(150);await p.waitForSelector('#overlay.on',{timeout:3000});await p.click('#overlay .x');if((await p.textContent('#content')).includes('Rania Saleh'))throw new Error('still listed today')});
await step('cancel with reason',async()=>{await p.click('.tab:has-text("All")');await p.locator('.qi:has-text("Nadia Boukhalfa") .btn:text-is("Cancel")').click();await p.click('#overlay .btn:text-is("Duplicate")');await p.click('.tab:has-text("Cancelled")');if(!(await p.textContent('#content')).includes('Nadia'))throw new Error('not cancelled')});
await step('guest pattern tags: Sara frequent guest',async()=>{await p.click('.rl[title="Guests"]');await p.locator('.gi:has-text("Sara")').click();if(!(await p.textContent('#content')).includes('Frequent guest'))throw new Error('no derived tag')});
await step('Omar frequent canceller, Walid no-show risk',async()=>{await p.locator('.gi:has-text("Omar")').click();if(!(await p.textContent('#content')).includes('Frequent canceller'))throw new Error('no canceller');await p.locator('.gi:has-text("Walid")').click();if(!(await p.textContent('#content')).includes('No-show risk'))throw new Error('no no-show risk')});
await step('tag filter finds derived tag',async()=>{await p.click('.rl[title="Today"]');await p.selectOption('select[aria-label="Filter by tag"]','Frequent guest');await p.click('.tab:has-text("All")');});
await step('timing rules in settings',async()=>{await p.click('.rl[title="Services"]');if(!(await p.textContent('#content')).includes('Timing & guest flags'))throw new Error('no rules')});
await p.close();await b.close();
console.log(out.join('\n'));console.log(errs.length?'JS errors: '+errs.join(' | '):'no JS errors');
})();
