const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:900}});
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v22.html');await p.click('.rl[title="Floor plan"]');await p.waitForSelector('.lay-pal');
const types=['Booth','Sofa / lounge','Bar counter','Reception desk','Entrance','Exit','Kitchen','Restrooms','Pillar / column','Wall / partition','Window','Round table'];
const c=p.locator('svg[style*="background:#0e0e0e"]');
for(let i=0;i<types.length;i++){await p.locator('.lay-pal button[title="'+types[i]+'"]').click();const bb=await c.boundingBox();await p.mouse.click(bb.x+60+(i%6)*(bb.width-120)/5,bb.y+60+Math.floor(i/6)*(bb.height-120)/1.2);await p.waitForSelector('#overlay.on');await p.click('#overlay .btn:text-is("Save")');}
await c.scrollIntoViewIfNeeded();await p.screenshot({path:'v22-items.png'});await b.close();})();
