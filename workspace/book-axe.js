const {chromium}=require('playwright');const fs=require('fs');
const AXE=fs.readFileSync(process.cwd()+'/axe/node_modules/axe-core/axe.min.js','utf8');
(async()=>{const b=await chromium.launch();for(const q of ['?demo=1','']){const p=await b.newPage({viewport:{width:1280,height:900}});
await p.goto('file://'+process.cwd()+'/booking.html'+q);await p.addScriptTag({content:AXE});
const r=await p.evaluate(async()=>{const res=await axe.run(document,{runOnly:['color-contrast']});return res.violations.flatMap(v=>v.nodes.map(n=>({t:n.target.join(' '),s:n.any.map(a=>a.message).join(' ').slice(0,160),h:(n.html||'').slice(0,120)})))});
console.log(JSON.stringify(q),JSON.stringify(r,null,1));await p.close();}await b.close();})();
