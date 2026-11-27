// UI/UX audit: automated a11y (axe), layout/overflow, touch targets, task flows, screenshots.
const {chromium}=require('playwright');const fs=require('fs');
const AXE=fs.readFileSync(process.cwd()+'/axe/node_modules/axe-core/axe.min.js','utf8');
const SCR=process.cwd()+'/uiux-shots';fs.mkdirSync(SCR,{recursive:true});
const findings=[];const add=(sev,surface,area,msg)=>findings.push({sev,surface,area,msg});
async function audit(p,surface){
  await p.addScriptTag({content:AXE});
  const r=await p.evaluate(async()=>{const res=await axe.run(document,{resultTypes:['violations']});return res.violations.map(v=>({id:v.id,impact:v.impact,n:v.nodes.length,help:v.help,ex:(v.nodes[0]||{}).target}))});
  for(const v of r)add(v.impact==='critical'||v.impact==='serious'?'Major':'Minor',surface,'a11y',`${v.id} (${v.n}) – ${v.help}; e.g. ${JSON.stringify(v.ex)}`);
  const o=await p.evaluate(()=>({sw:document.documentElement.scrollWidth,cw:document.documentElement.clientWidth}));
  if(o.sw>o.cw+1)add('Major',surface,'layout',`horizontal scroll: page ${o.sw}px > viewport ${o.cw}px`);
  const small=await p.evaluate(()=>{const out=[];document.querySelectorAll('button,a[href],input,select,[role=button]').forEach(el=>{const b=el.getBoundingClientRect();if(b.width===0||b.height===0)return;const cs=getComputedStyle(el);if(cs.visibility==='hidden'||cs.display==='none')return;if(b.width<44||b.height<44){out.push(((el.innerText||el.getAttribute('aria-label')||el.title||el.id||el.tagName)+'').trim().slice(0,30)+' '+Math.round(b.width)+'x'+Math.round(b.height))}});return out});
  if(small.length)add('Minor',surface,'touch',`${small.length} controls under 44px: ${[...new Set(small)].slice(0,8).join('; ')}`);
  return r.length;
}
(async()=>{const b=await chromium.launch();const errs=[];
 const dir=process.cwd();
 // 1. Host app – iPad landscape
 {const p=await b.newPage({viewport:{width:1180,height:820}});p.on('pageerror',e=>errs.push('host:'+e.message));
  await p.goto('file://'+dir+'/tablevue-ipad-v23.html');await p.waitForTimeout(400);
  await p.screenshot({path:SCR+'/host-ipad-landscape.png'});
  await audit(p,'Host app (iPad landscape)');
  // flow: arrival – mark arrived on first confirmed guest
  const mark=p.locator('button:text-is("Mark arrived")').first();
  if(await mark.count()){await mark.click();await p.waitForTimeout(150);const seat=p.locator('button:text-is("Seat")').first();if(await seat.count())add('Info','Host app','flow','Mark arrived → Seat is reachable in one tap after arrival');else add('Major','Host app','flow','After Mark arrived no Seat action appears in queue')}
  else add('Minor','Host app','flow','No Mark arrived control found on first queue item');
  // flow: floor plan – icon, place, name/cover popup
  await p.click('.rl[title="Floor plan"]');await p.waitForSelector('.lay-pal');
  const icons=await p.locator('.lay-pal button').evaluateAll(bs=>bs.map(b=>!!(b.getAttribute('title')||b.innerText.trim())));
  if(icons.some(x=>!x))add('Major','Floor plan','a11y','Some palette icons have no name');
  const hint=await p.textContent('#content');if(!/Choose an icon/.test(hint))add('Minor','Floor plan','copy','Instruction text not visible');
  await p.click('.lay-pal button[title="Round table"]');const c=p.locator('svg[style*="background:#0e0e0e"]');await c.scrollIntoViewIfNeeded();const bb=await c.boundingBox();
  await p.mouse.click(bb.x+bb.width*0.6,bb.y+bb.height*0.7);await p.waitForSelector('#overlay.on');
  await p.screenshot({path:SCR+'/host-placement-popup.png'});
  const ov=await p.textContent('#overlay');if(!/Minimum covers/.test(ov)||!/Maximum covers/.test(ov))add('Major','Floor plan','flow','Placement popup missing min/max covers');
  await p.keyboard.press('Escape');await p.waitForTimeout(100);
  const stillOpen=await p.locator('#overlay.on').count();if(stillOpen)add('Minor','Floor plan','flow','Escape does not close placement popup (keyboard users)');
  await p.click('#overlay .btn:text-is("Cancel")').catch(()=>{});
  // focus visibility on a tab press
  await p.keyboard.press('Tab');const fo=await p.evaluate(()=>{const el=document.activeElement;const cs=getComputedStyle(el);return {tag:el.tagName,outline:cs.outlineStyle+' '+cs.outlineWidth,shadow:cs.boxShadow}});
  if(fo.outline.startsWith('none 0px')&&fo.shadow==='none')add('Major','Host app','a11y',`no visible focus indicator on Tab (${fo.tag})`);
  await p.close();}
 // 2. Host app – phone width check (staff often on phones)
 {const p=await b.newPage({viewport:{width:400,height:860}});await p.goto('file://'+dir+'/tablevue-ipad-v23.html');await p.waitForTimeout(300);await p.screenshot({path:SCR+'/host-phone.png'});const o=await p.evaluate(()=>document.documentElement.scrollWidth-document.documentElement.clientWidth);if(o>1)add('Minor','Host app (phone)','layout',`horizontal overflow ${o}px at 400px width (not a stated target; tablet-first app)`);await p.close();}
 // 3. Guest confirmation page – phone
 for(const [w,h,label] of [[390,844,'Guest page (phone)']]){const p=await b.newPage({viewport:{width:w,height:h}});p.on('pageerror',e=>errs.push('guest:'+e.message));
  await p.goto('file://'+dir+'/guest-v5.html');await p.waitForTimeout(400);await p.screenshot({path:SCR+'/guest-phone.png',fullPage:true});await audit(p,label);
  const btns=await p.locator('button,a').allTextContents();add('Info',label,'copy','Visible actions: '+btns.map(s=>s.trim()).filter(Boolean).slice(0,8).join(' | '));
  await p.close();}
 // 4. Booking page – desktop and phone
 for(const [w,h,label] of [[1280,900,'Booking page (desktop)'],[390,844,'Booking page (phone)']]){const p=await b.newPage({viewport:{width:w,height:h}});p.on('pageerror',e=>errs.push('booking:'+e.message));
  await p.goto('file://'+dir+'/booking.html');await p.waitForTimeout(400);await p.screenshot({path:SCR+'/'+label.replace(/[^a-z]+/gi,'-').toLowerCase()+'.png',fullPage:true});await audit(p,label);
  const unl=await p.evaluate(()=>[...document.querySelectorAll('input,select,textarea')].filter(el=>{const id=el.id;return !(id&&document.querySelector('label[for="'+id+'"]'))&&!el.closest('label')&&!el.getAttribute('aria-label')}).length);
  if(unl)add('Major',label,'forms',`${unl} form field(s) with no label`);
  await p.close();}
 await b.close();
 const order={Major:1,Minor:2,Info:3};findings.sort((a,b)=>order[a.sev]-order[b.sev]);
 console.log(JSON.stringify({findings,errs},null,1));
})().catch(e=>{console.error('RUN FAILED',e);process.exit(1)});
