const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:900}});const errs=[];p.on('pageerror',e=>errs.push(e.message));
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v21.html');await p.click('.rl[title="Floor plan"]');await p.waitForSelector('.lay-pal');
const types=['Round table','Square table','Rectangular table','Booth','Sofa / lounge','Bar counter','Reception desk','Entrance','Exit','Kitchen','Restrooms','Pillar / column','Wall / partition','Window'];
const c=p.locator('svg[style*="background:#0e0e0e"]');
let i=0;
for(const t of types){i++;
 try{
  const tile=p.locator('.lay-pal button[title="'+t+'"]');
  if((await tile.getAttribute('aria-pressed'))!=='true') await tile.click();
  await p.waitForTimeout(80);
  const pressed=await tile.getAttribute('aria-pressed');
  const bb=await c.boundingBox();
  await p.mouse.click(bb.x+40+ (i%7)*(bb.width-80)/7, bb.y+40+Math.floor(i/7)*(bb.height-80)/2 );
  await p.waitForTimeout(150);
  const modal=await p.locator('#overlay.on').count();
  console.log(t.padEnd(18),'pressed='+pressed,'modal='+modal);
  if(modal){await p.click('#overlay .btn:text-is("Save")');await p.waitForTimeout(100);}
  else{await p.waitForTimeout(50);}
 }catch(e){console.log(t,'ERR',e.message.split('\n')[0])}
}
console.log('errors:',errs.slice(0,3));await b.close();})();
