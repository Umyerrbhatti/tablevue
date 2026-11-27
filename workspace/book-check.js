const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();for(const q of ['','?demo=1']){const p=await b.newPage({viewport:{width:1280,height:900}});
await p.goto('file://'+process.cwd()+'/booking.html'+q);await p.waitForTimeout(300);
const r=await p.evaluate(()=>({h1:document.querySelectorAll('h1').length,main:document.querySelectorAll('main').length,text:(document.querySelector('#app')||document.body).innerText.slice(0,60).replace(/\n/g,' | ')}));
console.log(JSON.stringify(q),JSON.stringify(r));await p.close();}await b.close();})();
