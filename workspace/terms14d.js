const {chromium}=require('playwright');
(async()=>{
const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:860}});
const errs=[];p.on('pageerror',e=>errs.push(e.message));
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v17.html');
const out=[];const step=async(n,f)=>{try{await f();out.push('ok   '+n)}catch(e){out.push('FAIL '+n+' :: '+e.message.split('\n')[0])}};
await step('restaurant writes deposit terms',async()=>{
  await p.click('.rl[title="Services"]');
  await p.fill('textarea[aria-label="Deposit terms"]','Deposit is deducted from your bill. Cancel 48 h before for a full refund.');
  await p.locator('textarea[aria-label="Deposit terms"]').blur();
});
await step('booking blocked until terms accepted',async()=>{
  await p.click('.rl[title="Floor"]');
  await p.click('.btn:text-is("+ Reservation")');
  await p.fill('#overlay input[placeholder="Guest name"]','Terms Tester');
  for(let i=0;i<4;i++) await p.click('#overlay .stepper button:text-is("+")');
  await p.click('#overlay .btn.p:text-is("Create reservation")');
  const t=await p.textContent('#overlay');
  if(!t.includes('must accept the deposit terms')) throw new Error('no terms gate: '+t.replace(/\s+/g,' ').slice(0,400));
});
await step('accepting terms saves the version on the booking',async()=>{
  await p.check('#overlay input[type=checkbox]:near(:text("accepts the deposit terms"))');
  await p.click('#overlay .btn.p:text-is("Create reservation")');
  await p.waitForSelector('#drawer.on');
  if(!(await p.textContent('#drawer')).includes('Terms v1 accepted')) throw new Error('version not recorded');
});
await p.close();await b.close();
console.log(out.join('\n'));console.log(errs.length?'JS errors: '+errs.join(' | '):'no JS errors');
})();
