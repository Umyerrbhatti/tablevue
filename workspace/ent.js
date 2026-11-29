const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:900}});const errs=[];p.on('pageerror',e=>errs.push(e.message));
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v22.html');await p.click('.rl[title="Floor plan"]');await p.waitForSelector('.lay-pal');
await p.click('.lay-pal button[title="Entrance"]');console.log('pressed',await p.getAttribute('.lay-pal button[title="Entrance"]','aria-pressed'));
const c=p.locator('svg[style*="background:#0e0e0e"]');const bb=await c.boundingBox();console.log('bb',JSON.stringify(bb));
await p.mouse.click(bb.x+bb.width*0.9,bb.y+bb.height*0.9);await p.waitForTimeout(200);
console.log('modal',await p.locator('#overlay.on').count(),'groups',await p.locator('svg g[data-id]').count());
const hit=await p.evaluate(([x,y])=>{const e=document.elementFromPoint(x,y);return e?e.tagName+' '+(e.getAttribute('class')||'')+' '+(e.getAttribute('style')||'').slice(0,40):'none'},[bb.x+bb.width*0.9,bb.y+bb.height*0.9]);console.log('hit',hit);
console.log(errs);await b.close();})();
