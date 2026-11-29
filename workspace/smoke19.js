const {chromium}=require('playwright');
(async()=>{
const b=await chromium.launch();const p=await b.newPage({viewport:{width:1180,height:820}});
const errs=[];p.on('pageerror',e=>errs.push('PAGEERR '+e.message));p.on('console',m=>{if(m.type()==='error'&&!/fonts|ERR_|net::/.test(m.text()))errs.push('CONSOLE '+m.text())});
await p.goto('file://'+process.cwd()+'/tablevue-ipad-v19.html');
const step=async(n,f)=>{try{await f();console.log('ok  ',n)}catch(e){console.log('FAIL',n,e.message.split('\n')[0])}};
const txt=async s=>(await p.locator(s).first().innerText());
await step('floor renders 28 tables',async()=>{const n=await p.locator('svg.fsvg g.tbl').count();if(n!==28)throw new Error('tables='+n)});
for(const v of ['Timeline','Reservations','Guests','Pacing','Servers','Floor'])await step('view '+v,async()=>{await p.click('.rl[title="'+v+'"]');await p.waitForTimeout(100)});
await step('mark arrived->seat flow (Fatima)',async()=>{await p.click('.qtab:has-text("Upcoming")');await p.locator('.qi:has-text("Fatima") .btn.p').click();await p.waitForTimeout(100);const t=await txt('#queue');});
await step('seated tab has Fatima',async()=>{await p.click('.qtab:has-text("Seated")');if(!(await txt('#queue')).includes('Fatima'))throw new Error('not seated')});
await step('advance course',async()=>{await p.locator('.qi:has-text("Leilani") .btn.p').click();if(!(await txt('#queue')).includes('Appetizer'))throw new Error('no advance')});
await step('open drawer',async()=>{await p.locator('.qi:has-text("Leilani")').click();await p.waitForSelector('#drawer.on')});
await step('drawer message modal',async()=>{await p.locator('#drawer .btn:text-is("Message")').click();await p.click('#overlay .btn.p');await p.waitForTimeout(100)});
await step('drawer close',async()=>{await p.click('#drawer .x')});
await step('late guest no-show',async()=>{await p.click('.qtab:has-text("Upcoming")');await p.locator('.qi:has-text("Tariq") .btn:text-is("No-show")').click();await p.click('#overlay .btn.d')});
await step('new reservation validation',async()=>{await p.click('.btn:text-is("+ Reservation")');await p.click('#overlay .btn.p:text-is("Create reservation")');if(!(await txt('#overlay')).includes('required'))throw new Error('no validation')});
await step('create reservation',async()=>{await p.fill('#overlay input[placeholder="Guest name"]','Test <b>Guest</b>');await p.click('#overlay .btn.p:text-is("Create reservation")');await p.waitForSelector('#drawer.on');if(!(await txt('#drawer')).includes('Test <b>Guest</b>'))throw new Error('name not literal')});
await step('walk-in seat now',async()=>{await p.click('#drawer .x');await p.click('.btn:text-is("+ Walk-in")');await p.click('#overlay .btn.p:text-is("Seat now")');await p.waitForTimeout(100)});
await step('waitlist add + seat',async()=>{await p.click('.btn:text-is("+ Walk-in")');await p.click('#overlay .btn:text-is("Add to waitlist")');await p.click('.qtab:has-text("Waitlist")');await p.locator('.qi').first().locator('.btn:text-is("Seat now")').click();await p.click('#overlay .btn:text-is("Auto-pick best fit")');await p.click('#overlay .btn.p:text-is("Confirm")')});
await step('table modal (click T9 dirty->clean)',async()=>{await p.click('.rl[title="Floor"]');await p.locator('svg.fsvg g.tbl').nth(8).dispatchEvent('click');await p.click('#overlay .btn:text-is("Mark clean")')});
await step('timeline click empty slot',async()=>{await p.click('.rl[title="Timeline"]');const c=p.locator('.tl-row:nth-child(3) .tl-cells');const bb=await c.boundingBox();await p.mouse.click(bb.x+150,bb.y+10);await p.waitForSelector('#overlay.on');await p.click('#overlay .x')});
await step('pacing close slot',async()=>{await p.click('.rl[title="Pacing"]');await p.locator('.pc .btn').first().click()});
await step('servers assign',async()=>{await p.click('.rl[title="Servers"]');await p.locator('.gi').nth(2).click();await p.locator('svg.fsvg g.tbl').first().dispatchEvent('click')});
await step('guests book',async()=>{await p.click('.rl[title="Guests"]');await p.click('.r .btn.p:text-is("Book table")');await p.click('#overlay .x')});
await step('date next/prev',async()=>{await p.click('[aria-label="Next day"]');await p.click('.rl[title="Floor"]');await p.click('.btn:text-is("Today")')});
await step('activity log',async()=>{await p.click('.btn.bell');await p.click('#overlay .btn:text-is("Close")')});
await step('shift note edit',async()=>{await p.click('#note .lnk');await p.fill('#note input','hello');await p.click('#note .btn.p')});

await step('rail hide then show',async()=>{await p.click('.btn:text-is("☰ Menu")');await p.click('.btn:text-is("☰ Menu")');const c=await p.getAttribute('#rail','class');if(c!=='hid')throw new Error('rail class '+c);await p.click('.btn:text-is("☰ Menu")');await p.click('.btn:text-is("☰ Menu")');if(!(await p.isVisible('.rl[title="Guests"]')))throw new Error('rail not visible')});
await step('guest profile contact + allergy picker',async()=>{await p.click('.rl[title="Guests"]');await p.locator('.gi:has-text("Omar")').click();await p.fill('input[aria-label="Email"]','omar.new@example.com');await p.locator('input[aria-label="Email"]').press('Tab');await p.click('.fchip:has-text("Peanuts")');await p.selectOption('select[aria-label="Severity for Peanuts"]','anaphylaxis');await p.check('input[type="checkbox"]:near(:text("EpiPen carried"))');if(!(await txt('#content')).includes('EpiPen carried'))throw new Error('EpiPen not shown')});
await step('allergy flag carried to queue',async()=>{await p.click('.rl[title="Floor"]');await p.click('.qtab:has-text("Upcoming")');if(!(await txt('#queue')).includes('Omar'))throw new Error('Omar not in upcoming')});
await step('spend card shows not connected',async()=>{await p.click('.rl[title="Guests"]');await p.locator('.gi:has-text("Leilani")').click();if(!(await txt('#content')).includes('POS not connected'))throw new Error('no POS status')});
await step('print check modal from completed booking',async()=>{await p.click('.rl[title="Reservations"]');await p.click('tr.r:has-text("Ahmed")');await p.click('#drawer .btn:text-is("Print check")');await p.waitForSelector('#checkSlip');if(!(await txt('#overlay')).toLowerCase().includes('manager comment'))throw new Error('no manager comment');await p.fill('#overlay textarea','Loved it');await p.click('#overlay textarea');await p.keyboard.press('Tab');await p.click('#overlay .btn:text-is("Close")')});


await step('reports show covers today and forecast',async()=>{await p.click('.rl[title="Covers"]');const t=(await txt('#content')).toLowerCase();if(!t.includes('covers today')||!t.includes('next 14 days'))throw new Error('no covers KPIs');if(!t.includes('covers forecast'))throw new Error('no forecast');});
await step('services editor: add lunch-less brunch then overlap is rejected',async()=>{await p.click('.rl[title="Services"]');await p.click('.btn:text-is("+ Add service")');await p.click('.btn:text-is("Save services")');const e=await txt('#content');if(!e.includes('overlap'))throw new Error('overlap not rejected: '+e.slice(0,200))});
await step('services editor: remove brunch and save',async()=>{await p.locator('.btn.d:text-is("Remove")').last().click();await p.click('.btn:text-is("Save services")');await p.waitForTimeout(100);if(!(await p.locator('.tabs .tab').allInnerTexts()).some(x=>x.includes('Dinner')))throw new Error('tabs lost')});
await step('service tabs render from data',async()=>{await p.click('.rl[title="Floor"]');const tabs=await p.locator('#subbar .tab').allInnerTexts();if(!tabs.includes('Morning')||!tabs.includes('Lunch')||!tabs.includes('Dinner'))throw new Error('tabs '+tabs)});
await step('timeline uses lunch range when Lunch selected',async()=>{await p.click('#subbar .tab:text-is("Lunch")');await p.click('.rl[title="Timeline"]');const t=await txt('#content');if(!t.includes('12 PM')&&!t.includes('12PM')&&!t.includes('1 PM'))throw new Error('no lunch axis')});

await p.setViewportSize({width:900,height:700});await p.waitForTimeout(100);
await step('narrow: queue toggle',async()=>{await p.click('#qtoggle')});
await p.screenshot({path:'ipad-narrow.png'});
await p.setViewportSize({width:1180,height:820});await p.click('.rl[title="Floor"]');await p.screenshot({path:'ipad-floor.png'});
await p.click('.rl[title="Timeline"]');await p.screenshot({path:'ipad-timeline.png'});
console.log(errs.length?errs.join('\n'):'no JS errors');await b.close();})();
