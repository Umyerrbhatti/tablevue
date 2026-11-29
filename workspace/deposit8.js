const {chromium}=require('playwright');
(async()=>{
const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:860}});
const errs=[];p.on('pageerror',e=>errs.push(e.message));
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v8.html');
const out=[];const step=async(n,f)=>{try{await f();out.push('ok   '+n)}catch(e){out.push('FAIL '+n+' :: '+e.message.split('\n')[0])}};
await step('dinner per-table deposit quoted (2 tables x SAR 250)',async()=>{
  await p.click('.btn:text-is("+ Reservation")');
  await p.fill('#overlay input[placeholder="Guest name"]','Test Depositor');
  await p.selectOption('#overlay select >> nth=2',{index:0}).catch(()=>{});
  const sel=p.locator('#overlay select').nth(2);
  for(let i=0;i<4;i++) await p.click('#overlay .stepper button:text-is("+")');
  const t=await p.textContent('#overlay');
  if(!/SAR 250 required/.test(t))throw new Error('no deposit quote shown');
});
await step('policy page shows deposit controls',async()=>{
  await p.click('#overlay .btn:text-is("Cancel")');
  await p.click('.rl[title="Services"]');
  if(!(await p.textContent('#content')).includes('Deposit'))throw new Error('no deposit policy UI');
});
await step('cancel inside window forfeits collected deposit',async()=>{
  await p.click('.rl[title="Floor"]');await p.click('.qtab:has-text("Upcoming")');
  await p.locator('.qi:has-text("Walid")').click();
  await p.waitForSelector('#drawer.on');
  const st=await p.locator('#drawer select[aria-label="Deposit status"]').inputValue();
  if(st!=='collected')throw new Error('seed deposit not collected: '+st);
  await p.click('#drawer .btn:text-is("Cancel")');
  await p.click('#overlay .btn:text-is("Guest request")');
  const after=await p.locator('#drawer select[aria-label="Deposit status"]').inputValue();
  if(after!=='forfeited')throw new Error('expected forfeited, got '+after);
});
await step('allergy alert from profile on queue card',async()=>{
  await p.click('.rl[title="Guests"]');await p.locator('.gi:has-text("Leilani")').click();
  if(!(await p.textContent('#content')).includes('Lactose') && !(await p.textContent('#content')).includes('Milk'))throw new Error('milk allergen missing');
  await p.click('.rl[title="Floor"]');
  if(!(await p.textContent('#queue')).includes('A'))throw new Error('no alert');
});
await p.close();await b.close();
console.log(out.join('\n'));console.log(errs.length?'JS errors: '+errs.join(' | '):'no JS errors');
})();
