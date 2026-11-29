const {chromium}=require('playwright');
(async()=>{const b=await chromium.launch();const p=await b.newPage({viewport:{width:1280,height:900}});const errs=[];p.on('pageerror',e=>errs.push(e.message));
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v18.html');await p.click('.rl[title="Services"]');
const out=[];
try{
 const link=await p.inputValue('textarea[aria-label="Booking link"]');out.push(link.endsWith('/book/kilo-jeddah')?'ok   booking link is the restaurant slug':'FAIL link '+link);
 const emb=await p.inputValue('textarea[aria-label="Website embed code"]');out.push(emb.includes('<iframe')&&emb.includes('widget/kilo-jeddah')?'ok   embed code present':'FAIL embed');
 await p.click('button:text-is("Copy") >> nth=0');await p.waitForTimeout(150);
 const t=await p.textContent('#toast');out.push(/Copied|Select the text/.test(t)?'ok   copy gives feedback':'FAIL toast '+t);
}catch(e){out.push('FAIL '+e.message.split('\n')[0])}
await b.close();console.log(out.join('\n'));console.log(errs.length?'JS errors: '+errs.join(' | '):'no JS errors');})();
