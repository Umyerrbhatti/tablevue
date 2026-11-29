const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:900}});const errs=[];p.on('pageerror',e=>errs.push(e.message));
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v21.html');await p.click('.rl[title="Floor plan"]');await p.waitForSelector('.lay-pal');
const types=['Round table','Square table','Rectangular table','Booth','Sofa / lounge','Bar counter','Reception desk','Entrance','Exit','Kitchen','Restrooms','Pillar / column','Wall / partition','Window'];
const c=p.locator('svg[style*="background:#0e0e0e"]');const out=[];
for(let i=0;i<types.length;i++){const t=types[i];
 try{
  const tile=p.locator('.lay-pal button[title="'+t+'"]');
  await tile.click();await p.waitForTimeout(60);
  const bb=await c.boundingBox();
  const x=bb.x+bb.width*(0.1+0.8*((i%7)/6)), y=bb.y+bb.height*(0.12+0.8*(Math.floor(i/7)*0.55));
  const before=await p.locator('svg g[data-id]').count();
  await p.mouse.click(x,y);await p.waitForSelector('#overlay.on',{timeout:3000});
  await p.click('#overlay .btn:text-is("Save")');await p.waitForTimeout(120);
  const after=await p.locator('svg g[data-id]').count();
  out.push(t.padEnd(18)+' added='+(after-before));
 }catch(e){out.push(t.padEnd(18)+' FAILED: '+e.message.split('\n')[0].slice(0,100));await p.keyboard.press('Escape').catch(()=>{})}
}
console.log(out.join('\n'));console.log('errors',errs.slice(0,3));await b.close();})();
