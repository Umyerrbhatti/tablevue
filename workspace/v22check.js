(function(){
/* ───────── helpers ───────── */
function p2(n){return (n<10?'0':'')+n}
function iso(d){return d.getFullYear()+'-'+p2(d.getMonth()+1)+'-'+p2(d.getDate())}
function addDays(s,n){var d=new Date(s+'T12:00:00');d.setDate(d.getDate()+n);return iso(d)}
var DAYS=['Sun','Mon','Tue','Wed','Thu','Fri','Sat'],MON=['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
function dlabel(s){var d=new Date(s+'T12:00:00');return DAYS[d.getDay()]+' '+d.getDate()+' '+MON[d.getMonth()]}
function fmt(m){var h=Math.floor(m/60)%24,ap=h>=12?'PM':'AM';return (h%12||12)+':'+p2(m%60)+' '+ap}
function fmtS(m){var h=Math.floor(m/60)%24;return (h%12||12)+(m%60?':'+p2(m%60):'')+(h>=12?'p':'a')}
function fmtD(m){return m<60?m+'m':Math.floor(m/60)+'h'+(m%60?' '+p2(m%60)+'m':'')}
function hhmm(m){return p2(Math.floor(m/60))+':'+p2(m%60)}
function defDur(p){return p<=2?75:p<=4?90:120}
function h(tag,a){
  var e=document.createElement(tag);a=a||{};
  for(var k in a){var v=a[k];
    if(v==null||v===false)continue;
    if(k==='class')e.className=v;
    else if(k==='style')e.style.cssText=v;
    else if(k.slice(0,2)==='on')e.addEventListener(k.slice(2),v);
    else if(k==='value')e.value=v;
    else if(v===true)e.setAttribute(k,'');
    else e.setAttribute(k,v);
  }
  for(var i=2;i<arguments.length;i++)kid(e,arguments[i]);
  return e;
}
function kid(e,c){
  if(c==null||c===false)return;
  if(Array.isArray(c)){c.forEach(function(x){kid(e,x)});return}
  e.appendChild(c.nodeType?c:document.createTextNode(String(c)));
}
function sv(tag,a){
  var e=document.createElementNS('http://www.w3.org/2000/svg',tag);a=a||{};
  for(var k in a){if(k.slice(0,2)==='on')e.addEventListener(k.slice(2),a[k]);else e.setAttribute(k,a[k])}
  for(var i=2;i<arguments.length;i++){if(arguments[i])e.appendChild(arguments[i])}
  return e;
}
function $(id){return document.getElementById(id)}
function put(el,node){el.replaceChildren();kid(el,node)}

/* ───────── constants ───────── */
var TODAY=iso(new Date()),TOM=addDays(TODAY,1);
var ST={
  booked:{l:'Booked',c:'#8A847D'},confirmed:{l:'Confirmed',c:'#C9973F'},arrived:{l:'Arrived',c:'#E8773F'},
  seated:{l:'Seated',c:'#5B9CF6'},appetizer:{l:'Appetizer',c:'#5B9CF6'},entree:{l:'Entrée',c:'#8B7CF6'},
  dessert:{l:'Dessert',c:'#C77DDB'},check:{l:'Check dropped',c:'#3DB87A'},paid:{l:'Paid',c:'#3DB87A'},
  left:{l:'Completed',c:'#55504B'},cancelled:{l:'Cancelled',c:'#E05252'},noshow:{l:'No-show',c:'#E05252'}
};
var FLOW=['booked','confirmed','arrived','seated','appetizer','entree','dessert','check','paid','left'];
var SEATED=['seated','appetizer','entree','dessert','check','paid'];
var PENDING=['booked','confirmed','arrived'];
var TAGS=['VIP','Birthday','Anniversary','Business','Allergy','Regular','Window','First visit','Press'];
var SOURCES=['Phone','Walk-in','TableVue app','Website','Google','Instagram','Concierge'];
var SECT={bar:'Bar',main:'Main Dining',private:'Private'};
var MSG_TEMPLATES={
  'Confirmation':'Hi {n}, your table for {p} at Kilo Jeddah is confirmed for {t}. Reply C to confirm or X to cancel.',
  'Table ready':'Hi {n}, your table is ready! Please see the host stand.',
  'Running late?':'Hi {n}, we are holding your table. Are you running late? Please reply with your ETA.',
  'Wait update':'Hi {n}, thanks for waiting. Your table should be ready in about 10 minutes.',
  'Thanks / feedback':'Thank you for dining with us, {n}! We would love your feedback.',
  'Reservation link':'{r}: {n}, booking confirmed {t}. Show this link at the host stand: {l}'
};
var SERVERS=[
  {id:'s1',name:'Layla',c:'#5B9CF6'},{id:'s2',name:'Faris',c:'#E8773F'},{id:'s3',name:'Sana',c:'#3DB87A'},
  {id:'s4',name:'Karim',c:'#C77DDB'},{id:'s5',name:'Dina',c:'#E8B55A'}
];

/* ───────── seed data ───────── */
var _id=100;function uid(p){return p+(++_id)}
function mkT(id,x,y,seats,section,view,srv){return {id:id,x:x,y:y,r:seats<=2?18:seats<=4?21:seats<=6?25:28,seats:seats,section:section,view:view,server:srv,blocked:false,dirty:false}}
var S={
  restaurant:{name:'Kilo Jeddah',slug:'kilo-jeddah',logo:'',address:'',mapsQuery:'',phone:'',email:'',welcome:'Welcome to {r}! Your booking details and entry code will arrive here. Reply to this chat any time.',linkBase:'https://tablevue.app/r/',bookLinkBase:'https://tablevue.app/book/',widgetBase:'https://tablevue.app/widget/',online:{open:true,maxParty:8,largeMsg:'For parties larger than {max}, please call or email us so we can plan your table.',contact:'both'}},
  outbox:[],
  rail:'ic',printers:[],printerStatus:{},printerMsg:'',tok:(function(){try{return sessionStorage.getItem('tv_bridge_token')||''}catch(e){return ''}})(),date:TODAY,now:20*60+15,viewT:null,view:'floor',shift:'dinner',todayTab:'all',restaurantId:'kilo-jeddah',floors:[{id:'ground',name:'Ground floor'}],curFloor:'ground',sections:['main','bar','private','terrace'],joins:null,rules:{graceMin:10,frequentVisits:5,cancelFlag:2,cancelRatePct:30,noShowFlag:2},policy:{model:'per_cover',amount:150,minParty:4,refundHours:48,forfeitNoShow:true,noShowFee:0,terms:'',termsVersion:0},services:[{id:'morning',name:'Morning',start:420,end:660,step:30,cap:20},{id:'lunch',name:'Lunch',start:720,end:930,step:15,cap:30},{id:'dinner',name:'Dinner',start:1080,end:1410,step:15,cap:40,dep:{model:'per_table',amount:250,minParty:6}}],section:'all',overlay:'status',
  q:'',tagFilter:'',qtab:'upcoming',drawer:null,selServer:'s1',pcap:24,closed:{},fstat:'all',tlScroll:0,
  note:'Chef special: lamb shank (limited 12). Table T28 out of service. Birthday cake for T8 at 7:45p.',
  tables:[
    mkT('T1',50,55,2,'bar','Bar','s1'),mkT('T2',100,55,2,'bar','Bar','s1'),mkT('T3',155,55,4,'bar','Bar','s1'),
    mkT('T4',210,55,4,'bar','Bar','s1'),mkT('T5',265,55,4,'bar','Bar','s1'),mkT('T6',320,55,4,'bar','Bar','s1'),
    mkT('T7',375,55,4,'bar','Bar','s1'),mkT('T8',430,55,4,'bar','Bar corner','s1'),mkT('T9',485,55,4,'bar','Bar','s1'),
    mkT('T10',550,55,4,'main','Window','s2'),mkT('T11',620,55,4,'main','Window','s2'),
    mkT('T12',50,150,4,'main','Garden','s2'),mkT('T13',110,150,6,'main','Centre','s2'),mkT('T14',178,150,6,'main','Centre','s2'),
    mkT('T15',246,150,6,'main','Centre','s3'),mkT('T16',314,150,8,'main','Centre','s3'),mkT('T17',382,150,4,'main','Garden','s3'),
    mkT('T18',440,150,4,'main','Garden','s3'),mkT('T19',510,150,8,'main','Private adj.','s3'),
    mkT('T20',590,150,8,'private','Private','s5'),mkT('T21',655,150,4,'private','Private','s5'),
    mkT('T22',50,250,8,'private','Private suite','s5'),mkT('T23',120,250,8,'private','Private','s5'),
    mkT('T24',195,250,4,'main','Centre','s4'),mkT('T25',250,250,4,'main','Centre','s4'),mkT('T26',305,250,4,'main','Centre','s4'),
    mkT('T27',360,250,4,'main','Centre','s4'),mkT('T28',420,250,4,'main','Window','s4')
  ],
  res:[],wait:[],log:[],guests:{},unread:0
};
function R(date,start,name,phone,party,tables,status,o){
  o=o||{};
  if(o.deposit&&!o.dep){var dq=depositQuote(start,party,tables.length);o.dep={amount:dq,status:'collected',method:'mada',paid:dq}}
  var r={id:uid('r'),restaurant:'kilo-jeddah',date:date,start:start,dur:o.dur||defDur(party),name:name,phone:phone||'',email:o.email||'',party:party,
    tables:tables,status:status,tags:o.tags||[],notes:o.notes||'',source:o.source||'Phone',dep:o.dep||null,
    seatedAt:o.seatedAt||null,leftAt:o.leftAt||null,check:o.check||0,request:o.request||'',feedback:o.feedback||null,log:[]};
  S.res.push(r);return r;
}
function G(name,visits,avg,last,rating,tags,notes,phone){S.guests[name.toLowerCase()]={name:name,phone:phone||'',email:'',visits:visits,avg:avg,last:last,rating:rating,tags:tags||[],notes:notes||''}}
(function seed(){
  var m=function(h,mi){return h*60+(mi||0)};
  R(TODAY,m(12),'Hana Al-Zahrani','+966 50 111 2201',4,['T8'],'left',{seatedAt:m(12,4),leftAt:m(13,25),check:520,tags:['Regular'],request:'Table near the window if possible.',feedback:{rating:5,comment:'Wonderful lunch. Service was quick and the lamb was perfect.',at:830}});
  R(TODAY,m(12,30),'Peter Williams','+966 55 220 3302',2,['T5'],'left',{seatedAt:m(12,31),leftAt:m(13,35),check:260,feedback:{rating:4,comment:'Great food, but the music was a little loud for a lunch.',at:840}});
  R(TODAY,m(13),'Nour Khalil','+966 54 330 4403',6,['T13'],'left',{seatedAt:m(13,10),leftAt:m(14,50),check:890,tags:['Birthday'],notes:'Birthday celebration',request:'Birthday lunch for my sister, please bring a dessert with a candle.',feedback:{rating:5,comment:'The staff made the birthday so special. Thank you!',at:900}});
  R(addDays(TODAY,-2),m(20),'Ahmed Al-Rashidi','+966 50 440 5504',4,['T8'],'left',{seatedAt:m(20,3),leftAt:m(21,40),check:310,tags:['Regular'],request:'Window table please.',feedback:{rating:5,comment:'Best steak in Jeddah. Our server Layla was excellent.',at:1300}});
  R(addDays(TODAY,-9),m(19,30),'Mohammed Al-Otaibi','+966 50 770 8807',6,['T14'],'left',{seatedAt:m(19,35),leftAt:m(21,30),check:540,tags:['VIP'],request:'Quiet table, we are discussing business.',feedback:{rating:4,comment:'Food was excellent. The wait for the check was a bit long.',at:1290}});
  R(TODAY,m(19),'Ahmed Al-Rashidi','+966 50 440 5504',4,['T8'],'dessert',{seatedAt:m(19,5),tags:['Birthday','Regular'],notes:'Cake confirmed with pastry for 7:45',request:'Birthday dinner for my father. Could you bring a small cake, no candles please?',source:'TableVue app'});
  R(TODAY,m(19,30),'Sara Johnson','+966 56 550 6605',2,['T5'],'entree',{seatedAt:m(19,32),source:'Website'});
  R(TODAY,m(19),'Dr. Khalid Al-Mutairi','+966 50 660 7706',8,['T22'],'check',{seatedAt:m(18,58),tags:['VIP','Business'],notes:'Corporate dinner, set menu',request:'Set menu for 8, one guest is vegetarian.',deposit:true,dur:120});
  R(TODAY,m(20),'Mohammed Al-Otaibi','+966 50 770 8807',6,['T14'],'appetizer',{seatedAt:m(20,2),tags:['VIP','Window'],notes:'Window preference',request:'Still water without ice, as usual. Thank you.',dur:120,source:'Concierge'});
  R(TODAY,m(20),'Leilani Makoa','+966 55 880 9908',3,['T12'],'seated',{seatedAt:m(20,5),tags:['Allergy'],notes:'Chef informed - no dairy in sauces',request:'Severe lactose intolerance, please check all sauces.',source:'Instagram'});
  R(TODAY,m(20,15),'Fatima Al-Qahtani','+966 54 990 1109',5,['T15'],'arrived',{notes:'Arrived early, waiting at bar',request:'We are bringing a toddler. A high chair please.',source:'Google',dur:105});
  R(TODAY,m(20),'Tariq Hussein','+966 56 101 2210',2,['T26'],'confirmed',{source:'Phone'});
  R(TODAY,m(20,30),'Walid Haddad','+966 50 112 3311',8,['T16'],'confirmed',{tags:['Anniversary'],notes:'Flowers ordered for the table',request:'Our 10th anniversary. A quiet corner table would be wonderful.',deposit:true,source:'Phone'});
  R(TODAY,m(20,30),'Aisha Rahman','+966 55 123 4412',2,['T2'],'booked',{source:'TableVue app'});
  R(TODAY,m(20,45),'Nadia Boukhalfa','+966 54 134 5513',2,['T1'],'confirmed',{source:'Website'});
  R(TODAY,m(21),'Omar Farooq','+966 50 145 6614',4,['T17'],'booked',{tags:['Business'],notes:'Business dinner',source:'Phone'});
  R(TODAY,m(21),'Maya Chen','+966 56 156 7715',4,['T10'],'confirmed',{tags:['First visit','Window'],request:'First time visiting. Any dish you recommend for a table of four?',source:'Google'});
  R(TODAY,m(21,30),'Li Wei','+966 55 167 8816',3,['T18'],'confirmed',{source:'TableVue app'});
  R(TODAY,m(21,30),'Yusuf Karimi','+966 50 178 9917',6,['T20'],'confirmed',{tags:['VIP'],notes:'Private dining, set menu',deposit:true,source:'Concierge',dur:150});
  R(TODAY,m(22),'Rania Saleh','+966 54 189 0018',2,['T25'],'booked',{source:'Instagram'});
  R(TOM,m(19),'Mohammed Al-Otaibi','+966 50 770 8807',4,['T11'],'confirmed',{tags:['VIP'],source:'Concierge'});
  R(TOM,m(19,30),'Salma Idris','+966 55 190 1119',2,['T3'],'booked',{source:'Website'});
  R(TOM,m(20),'Brandon Ortiz','+966 54 201 2220',6,['T13'],'booked',{tags:['Press'],source:'Phone'});
  R(TOM,m(21),'Sara Johnson','+966 56 550 6605',2,['T5'],'confirmed',{source:'TableVue app'});
  G('Mohammed Al-Otaibi',28,420,'Today',5,['VIP','Window'],'Prefers window, still water, no ice.','+966 50 770 8807');
  G('Ahmed Al-Rashidi',14,285,'2 days ago',5,['Regular','Birthday'],'Window pref','+966 50 440 5504');
  G('Sara Johnson',7,190,'1 week ago',4,[],'','+966 56 550 6605');
  G('Walid Haddad',5,380,'3 weeks ago',4,['Anniversary'],'Large groups','+966 50 112 3311');
  G('Nour Khalil',3,220,'1 month ago',5,['Birthday'],'','+966 54 330 4403');
  G('Leilani Makoa',2,155,'Today',4,['Allergy'],'Lactose free','+966 55 880 9908');
  G('Omar Farooq',1,240,'Today',4,['Business'],'','+966 50 145 6614');
  G('Dr. Khalid Al-Mutairi',9,610,'3 weeks ago',5,['VIP','Business'],'Corporate account - set menus','+966 50 660 7706');
  G('Hana Al-Zahrani',11,260,'Today',5,['Regular'],'','+966 50 111 2201');
  G('Peter Williams',2,130,'Today',4,[],'','+966 55 220 3302');
  var EM={'hana al-zahrani':'hana.z@example.com','peter williams':'peter.w@example.com','nour khalil':'nour.k@example.com','ahmed al-rashidi':'ahmed.r@example.com','mohammed al-otaibi':'m.otaibi@example.com','sara johnson':'sara.j@example.com','walid haddad':'walid.h@example.com','leilani makoa':'leilani.m@example.com','omar farooq':'omar.f@example.com','dr. khalid al-mutairi':'k.mutairi@example.com'};
  Object.keys(EM).forEach(function(k){if(S.guests[k])S.guests[k].email=EM[k]});
  var AL={'leilani makoa':[{code:'milk',severity:'intolerance',epipen:false}],'walid haddad':[{code:'crustaceans',severity:'allergy',epipen:false}]};
  Object.keys(AL).forEach(function(k){if(S.guests[k])S.guests[k].allergens=AL[k].slice()});
  R(addDays(TODAY,-10),m(19,30),'Sara Johnson','+966 56 550 6605',2,['T5'],'left',{seatedAt:m(19,35),leftAt:m(21,0),check:190});
  R(addDays(TODAY,-20),m(19,30),'Sara Johnson','+966 56 550 6605',2,['T5'],'left',{seatedAt:m(19,35),leftAt:m(21,0),check:210});
  R(addDays(TODAY,-30),m(19,30),'Sara Johnson','+966 56 550 6605',2,['T5'],'left',{seatedAt:m(19,35),leftAt:m(21,0),check:175});
  R(addDays(TODAY,-40),m(19,30),'Sara Johnson','+966 56 550 6605',2,['T5'],'left',{seatedAt:m(19,35),leftAt:m(21,0),check:230});
  R(addDays(TODAY,-50),m(19,30),'Sara Johnson','+966 56 550 6605',2,['T5'],'left',{seatedAt:m(19,35),leftAt:m(21,0),check:200});
  R(addDays(TODAY,-15),m(20),'Omar Farooq','+966 50 145 6614',4,['T17'],'cancelled',{});
  R(addDays(TODAY,-25),m(20),'Omar Farooq','+966 50 145 6614',4,['T17'],'cancelled',{});
  R(addDays(TODAY,-5),m(20),'Walid Haddad','+966 50 112 3311',8,['T16'],'noshow',{});
  R(addDays(TODAY,-35),m(20),'Walid Haddad','+966 50 112 3311',8,['T16'],'noshow',{});
  S.res.forEach(function(r){ensureGuest(r.name,r.phone,r.email)});
  S.wait=[
    {id:uid('w'),name:'Fahad Al-Ghamdi',phone:'+966 50 212 3321',party:4,quote:25,added:20*60,notified:false,notes:''},
    {id:uid('w'),name:'Emily Brooks',phone:'+966 55 223 4432',party:2,quote:15,added:20*60+8,notified:false,notes:'Prefers bar'}
  ];
  tbl('T9').dirty=true;tbl('T28').blocked=true;
  S.log=[{t:20*60+12,txt:'Fatima Al-Qahtani arrived (party of 5)'},{t:20*60+5,txt:'Leilani Makoa seated at T12'},{t:20*60+2,txt:'Mohammed Al-Otaibi seated at T14'}];
  S.unread=2;
})();

/* ───────── domain logic ───────── */
function tbl(id){return S.tables.filter(function(t){return t.id===id})[0]}
function resById(id){return S.res.filter(function(r){return r.id===id})[0]}
function ensureGuest(name,phone,email){
  var k=name.trim().toLowerCase();if(!k)return null;
  var g=S.guests[k];
  if(!g){g=S.guests[k]={name:name.trim(),phone:phone||'',email:email||'',visits:0,avg:0,last:'—',rating:0,tags:[],notes:''}}
  if(phone&&!g.phone)g.phone=phone;
  if(email&&!g.email)g.email=email;
  return g;
}
function guestOf(r){return ensureGuest(r.name,r.phone,r.email)}
function log(txt){S.log.unshift({t:S.now,txt:txt});S.unread++}
function rlog(r,txt){r.log.unshift({t:S.now,txt:txt})}
function toast(msg){var t=$('toast');t.textContent=msg;t.classList.add('on');clearTimeout(toast._t);toast._t=setTimeout(function(){t.classList.remove('on')},2400)}
function isToday(){return S.date===TODAY}
function dayRes(date){return S.res.filter(function(r){return r.date===(date||S.date)})}
function live(r){return r.status!=='cancelled'&&r.status!=='noshow'}
function span(r){
  var s=r.start,e=r.start+r.dur;
  if(SEATED.indexOf(r.status)>=0){s=Math.min(s,r.seatedAt==null?s:r.seatedAt);if(r.date===TODAY)e=Math.max(e,S.now)}
  if(r.status==='left'){s=Math.min(s,r.seatedAt==null?s:r.seatedAt);e=r.leftAt!=null?r.leftAt:e}
  return [s,e];
}
function resOn(tid,date){return S.res.filter(function(r){return r.date===date&&live(r)&&r.tables.indexOf(tid)>=0})}
function tableAt(t,T){
  if(t.blocked)return {st:'blocked'};
  var rs=resOn(t.id,S.date),hit=null;
  for(var i=0;i<rs.length;i++){
    var r=rs[i];if(r.status==='left')continue;
    var sp=span(r);if(T>=sp[0]&&T<sp[1]){hit=r;if(SEATED.indexOf(r.status)>=0)break}
  }
  if(hit)return {st:SEATED.indexOf(hit.status)>=0?'seated':'reserved',res:hit};
  if(t.dirty&&isToday()&&T>=S.now)return {st:'dirty'};
  return {st:'free'};
}
function conflict(tid,date,start,dur,ignoreId){
  var t=tbl(tid);if(t.blocked)return 'Out of service';
  if(t.dirty&&date===TODAY&&start<=S.now+5)return 'Needs cleaning';
  var rs=resOn(tid,date);
  for(var i=0;i<rs.length;i++){
    var r=rs[i];if(r.id===ignoreId)continue;
    var sp=span(r);if(start<sp[1]&&sp[0]<start+dur)return (SEATED.indexOf(r.status)>=0?'Occupied':'Booked')+' '+fmtS(r.start)+' · '+r.name.split(' ')[0];
  }
  return null;
}
function autoAssign(party,date,start,dur,ignoreId){
  var free=S.tables.filter(function(t){return isSeat(t)&&!conflict(t.id,date,start,dur,ignoreId)&&(t.minSeats||1)<=party});
  var one=free.filter(function(t){return t.seats>=party}).sort(function(a,b){return a.seats-b.seats||parseInt(a.id.slice(1))-parseInt(b.id.slice(1))});
  if(one.length)return [one[0].id];
  var best=null,bestW=99;
  for(var i=0;i<free.length;i++)for(var j=i+1;j<free.length;j++){
    var a=free[i],b=free[j];
    if(!joinable(a,b))continue;
    var tot=a.seats+b.seats;if(tot<party)continue;
    if(tot-party<bestW){bestW=tot-party;best=[a.id,b.id]}
  }
  return best;
}
function slotClosed(date,start){return !!S.closed[date+'|'+(Math.floor(start/30)*30)]}
function slotCovers(date,slot,ignoreId){
  return S.res.filter(function(r){return r.date===date&&live(r)&&r.id!==ignoreId&&r.start>=slot&&r.start<slot+30}).reduce(function(a,r){return a+r.party},0);
}
function primaryLabel(r){
  var n=FLOW[FLOW.indexOf(r.status)+1];if(!n)return null;
  return {confirmed:'Confirm',arrived:'Mark arrived',seated:'Seat',appetizer:'Appetizer served',entree:'Entrée served',dessert:'Dessert served',check:'Drop check',paid:'Mark paid',left:'Clear table'}[n];
}
function advance(r){var n=FLOW[FLOW.indexOf(r.status)+1];if(n)setStatus(r,n)}
function setStatus(r,st){
  if(SEATED.indexOf(st)>=0&&SEATED.indexOf(r.status)<0){return seat(r,st)}
  applyStatus(r,st);
}
function applyStatus(r,st){
  var wasConfirmed=r.status==='confirmed';
  r.status=st;
  if(st==='confirmed')tokenOf(r);
  else if(wasConfirmed&&(st==='booked'||st==='pending')&&r.token){r.token=null;rlog(r,'Guest link revoked: booking no longer confirmed')}
  if(SEATED.indexOf(st)>=0&&r.seatedAt==null)r.seatedAt=S.now;
  if(PENDING.indexOf(st)>=0){r.seatedAt=null}
  if(st==='left'){
    r.leftAt=S.now;
    r.tables.forEach(function(id){tbl(id).dirty=true});
    var g=guestOf(r);
    if(g&&!r.countedVisit){r.countedVisit=true;var c=+r.check||0;if(c>0){g.avg=Math.round((g.avg*g.visits+c)/(g.visits+1))}g.visits++;g.last='Today'}
  }
  rlog(r,'Status → '+ST[st].l);
  log(r.name+' → '+ST[st].l+(r.tables.length?' ('+r.tables.join('+')+')':''));
  render();
}
function seat(r,st){
  if(r.date!==TODAY){toast('Can only seat guests on today\'s service');return}
  var d=r.dur,ok=r.tables.length>0;
  r.tables.forEach(function(id){if(conflict(id,TODAY,S.now,d,r.id))ok=false});
  if(ok){applyStatus(r,st||'seated');toast(r.name+' seated at '+r.tables.join('+'));return}
  pickTables({title:'Seat '+r.name,party:r.party,date:TODAY,start:S.now,dur:d,ignoreId:r.id,current:r.tables,
    onPick:function(ids){r.tables=ids;rlog(r,'Table → '+ids.join('+'));applyStatus(r,st||'seated');toast(r.name+' seated at '+ids.join('+'))}});
}
function cancelRes(r,status,reason){
  if(r.dep&&r.dep.status==='collected'&&(status==='cancelled'||status==='noshow')){
    var pol=depPolicyFor(r.start);
    var refund=status==='cancelled'?hoursUntil(r)>=pol.refundHours:!pol.forfeitNoShow;
    r.dep.status=refund?'refunded':'forfeited';rlog(r,'Deposit '+r.dep.status+' ('+(status==='cancelled'?'cancelled':'no-show')+')');
  }
  if(r.dep&&r.dep.status==='required'&&(status==='cancelled'||status==='noshow')){r.dep.status='waived';r.dep.waivedReason='Booking cancelled before payment';rlog(r,'Deposit closed: cancelled before payment')}
  r.status=status;if(status==='cancelled'||status==='noshow'){r.token=null;rlog(r,'Guest link revoked')}
  rlog(r,ST[status].l+(reason?' · '+reason:''));
  log(r.name+' '+ST[status].l.toLowerCase()+(reason?' ('+reason+')':''));
  render();
}

/* ───────── modal infra ───────── */
function openModal(title,body,foot,wide){
  var m=h('div',{class:'modal',style:wide?'width:760px':''},
    h('div',{class:'mhd'},h('h3',null,title),h('button',{class:'x',onclick:closeModal,'aria-label':'Close'},'×')),
    h('div',{class:'mbd'},body),foot?h('div',{class:'mft'},foot):null);
  put($('overlay'),m);$('overlay').classList.add('on');
}
function closeModal(){stopScan();$('overlay').classList.remove('on');$('overlay').replaceChildren()}
$('overlay').addEventListener('mousedown',function(e){if(e.target===$('overlay'))closeModal()});
document.addEventListener('keydown',function(e){if(e.key==='Escape'){if($('overlay').classList.contains('on'))closeModal();else closeDrawer()}});
function confirmModal(title,msg,okLabel,fn,danger){
  openModal(title,h('p',null,msg),[
    h('button',{class:'btn',onclick:closeModal},'Back'),
    h('button',{class:'btn '+(danger?'d':'p'),onclick:function(){closeModal();fn()}},okLabel)]);
}

/* ───────── table picker ───────── */
function pickTables(o){
  var sel=(o.current||[]).filter(function(id){return !conflict(id,o.date,o.start,o.dur,o.ignoreId)});
  var info=h('div',{class:'avail wn'}),ok=h('button',{class:'btn p',disabled:true},'Confirm');
  var grid=h('div');
  function seatsSel(){return sel.reduce(function(a,id){return a+tbl(id).seats},0)}
  function refresh(){
    var tot=seatsSel(),good=sel.length&&tot>=o.party;
    info.className='avail '+(good?'ok':'wn');
    info.textContent=sel.length?('Selected '+sel.join(' + ')+' · '+tot+' seats for party of '+o.party+(good?' ✓':' — need more seats')):'Tap a table (select two to combine) for party of '+o.party;
    ok.disabled=!good;
    grid.replaceChildren();
    ['bar','main','private'].forEach(function(sc){
      var ts=S.tables.filter(function(t){return t.section===sc});
      grid.appendChild(h('div',{class:'lbl',style:'margin:10px 0 6px'},SECT[sc]));
      grid.appendChild(h('div',{class:'pick'},ts.map(function(t){
        var why=conflict(t.id,o.date,o.start,o.dur,o.ignoreId),on=sel.indexOf(t.id)>=0;
        return h('button',{class:'pk'+(on?' on':''),disabled:!!why,onclick:function(){
          var i=sel.indexOf(t.id);if(i>=0)sel.splice(i,1);else sel.push(t.id);refresh()}},
          h('b',null,t.id+' · '+t.seats+' seats'),h('small',null,why||(t.seats>=o.party?t.view:t.view+' · small')));
      })));
    });
  }
  ok.addEventListener('click',function(){closeModal();o.onPick(sel.slice())});
  refresh();
  openModal(o.title,[
    h('div',{class:'row',style:'justify-content:space-between;align-items:center'},
      h('span',{class:'mono',style:'color:var(--muted);font-size:11px'},fmt(o.start)+' · '+fmtD(o.dur)),
      h('button',{class:'btn sm',onclick:function(){
        var a=autoAssign(o.party,o.date,o.start,o.dur,o.ignoreId);
        if(!a){toast('No single or combinable tables free for '+o.party);return}
        sel=a;refresh()}},'Auto-pick best fit')),
    info,grid],[h('button',{class:'btn',onclick:closeModal},'Cancel'),ok],true);
}

/* ───────── reservation form ───────── */
function slotsOf(svc){var a=[];for(var m=svc.start;m<svc.end;m+=svc.step)a.push(m);return a}
function resForm(o){
  o=o||{};var ex=o.res||null;
  var v={name:ex?ex.name:(o.name||''),phone:ex?ex.phone:(o.phone||''),email:ex?ex.email:'',party:ex?ex.party:(o.party||2),
    date:ex?ex.date:(o.date||S.date),start:ex?ex.start:(o.start!=null?o.start:Math.max(svcById(S.shift).start,Math.ceil((S.now+15)/15)*15)),
    dur:ex?ex.dur:null,table:ex?(ex.tables.join(',')):(o.table||'auto'),source:ex?ex.source:'Phone',
    tags:ex?ex.tags.slice():[],notes:ex?ex.notes:'',request:ex?ex.request:'',dep:ex?(ex.dep?Object.assign({},ex.dep):{status:'required',method:null}):{status:'required',method:null},sms:!ex};
  if(v.date<TODAY)v.date=TODAY;
  var durTouched=!!ex;
  if(!v.dur)v.dur=defDur(v.party);
  var inName=h('input',{class:'in',value:v.name,placeholder:'Guest name',oninput:function(){v.name=this.value;this.classList.remove('err');eName.textContent='';suggest()}});
  var eName=h('div',{class:'ferr'});
  var inPhone=h('input',{class:'in',value:v.phone,placeholder:'+966 5x xxx xxxx',inputmode:'tel',oninput:function(){v.phone=this.value;ePhone.textContent=''}});
  var ePhone=h('div',{class:'ferr'});
  var inEmail=h('input',{class:'in',value:v.email,placeholder:'name@email.com',inputmode:'email',oninput:function(){v.email=this.value;eEmail.textContent=''}});
  var eEmail=h('div',{class:'ferr'});
  var partyNum=h('b',null,v.party);
  function setParty(n){v.party=Math.max(1,Math.min(20,n));partyNum.textContent=v.party;if(!durTouched){v.dur=defDur(v.party);selDur.value=v.dur}check()}
  var inDate=h('input',{class:'in',type:'date',value:v.date,min:TODAY,onchange:function(){v.date=this.value||TODAY;check()}});
  var selTime=h('select',{class:'in',onchange:function(){v.start=+this.value;check()}},S.services.map(function(svc){return h('optgroup',{label:svc.name+' · '+fmt(svc.start)+' – '+fmt(svc.end)},slotsOf(svc).map(function(m){return h('option',{value:m,selected:m===v.start},fmt(m))}))}));
  var selDur=h('select',{class:'in',onchange:function(){v.dur=+this.value;durTouched=true;check()}},[60,75,90,105,120,150,180].map(function(d){return h('option',{value:d,selected:d===v.dur},fmtD(d))}));
  var selTbl=h('select',{class:'in',onchange:function(){v.table=this.value;check()}});
  var selSrc=h('select',{class:'in',onchange:function(){v.source=this.value}},SOURCES.map(function(s){return h('option',{selected:s===v.source},s)}));
  var notes=h('textarea',{class:'in',rows:2,placeholder:'Internal notes visible to staff only…',oninput:function(){v.notes=this.value}},v.notes);
  var request=h('textarea',{class:'in',rows:2,placeholder:'What the guest asked for: allergies, occasion, seating…',oninput:function(){v.request=this.value}},v.request);
  var avail=h('div',{class:'avail'}),sug=h('div',{style:'font-size:11px;color:var(--muted)'});
  var tagRow=h('div',{class:'row'});
  function drawTags(){tagRow.replaceChildren();TAGS.forEach(function(t){tagRow.appendChild(h('button',{class:'fchip'+(v.tags.indexOf(t)>=0?' on':''),type:'button',onclick:function(){var i=v.tags.indexOf(t);if(i>=0)v.tags.splice(i,1);else v.tags.push(t);drawTags()}},t))})}
  drawTags();
  function suggest(){
    var g=S.guests[v.name.trim().toLowerCase()];
    sug.textContent=g?('Returning guest · '+g.visits+' visits'+(g.avg?' · avg SAR '+g.avg:'')+(g.tags.length?' · '+g.tags.join(', '):'')+(g.notes?' · "'+g.notes+'"':'')):'';
    if(g){if(!v.phone&&g.phone){v.phone=g.phone;inPhone.value=g.phone}g.tags.forEach(function(t){if(v.tags.indexOf(t)<0&&(t==='VIP'||t==='Allergy'))v.tags.push(t)});drawTags()}
  }
  var chk={ok:false,ids:null};
  function check(){
    var ign=ex?ex.id:null;
    selTbl.replaceChildren();
    selTbl.appendChild(h('option',{value:'auto',selected:v.table==='auto'},'Auto-assign best fit'));
    S.tables.forEach(function(t){
      var why=conflict(t.id,v.date,v.start,v.dur,ign);
      selTbl.appendChild(h('option',{value:t.id,selected:v.table===t.id,disabled:!!why&&v.table!==t.id},t.id+' · '+t.seats+' seats · '+t.view+(why?' — '+why:'')));
    });
    var msg='',cls='ok',ids=null;
    if(v.table==='auto'){
      ids=autoAssign(v.party,v.date,v.start,v.dur,ign);
      if(ids)msg='Available: '+ids.join(' + ')+' ('+ids.reduce(function(a,id){return a+tbl(id).seats},0)+' seats)';
      else{cls='no';msg='No table (or combination) free for '+v.party+' at '+fmt(v.start)+'. Try another time or use the waitlist.'}
    }else{
      ids=v.table.split(',');
      var bad=ids.map(function(id){return conflict(id,v.date,v.start,v.dur,ign)}).filter(Boolean);
      var seats=ids.reduce(function(a,id){return a+tbl(id).seats},0);
      if(bad.length){cls='no';msg=ids.join('+')+' unavailable: '+bad[0]}
      else if(seats<v.party){cls='wn';msg=ids.join('+')+' seats '+seats+' — too small for '+v.party}
      else msg=ids.join('+')+' is free'
    }
    if(slotClosed(v.date,v.start)){cls=cls==='no'?'no':'wn';msg+=' · This slot is CLOSED in pacing'}
    else{
      var cov=slotCovers(v.date,Math.floor(v.start/30)*30,ign);
      var cap=svcAt(v.start).cap;if(cov+v.party>cap){cls=cls==='no'?'no':'wn';msg+=' · Pacing: slot would reach '+(cov+v.party)+'/'+cap+' covers'}
    }
    avail.className='avail '+cls;avail.textContent=msg;chk.ok=cls!=='no';chk.ids=ids;drawDep();
  }
  function submit(){
    var bad=false;
    if(!v.name.trim()){eName.textContent='Guest name is required';inName.classList.add('err');bad=true}
    if(v.phone.trim()&&v.phone.replace(/\D/g,'').length<7){ePhone.textContent='Enter a valid phone number';bad=true}
    if(v.email.trim()&&!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(v.email.trim())){eEmail.textContent='Enter a valid email';bad=true}
    check();
    if(v.date<TODAY){avail.className='avail no';avail.textContent='That date has already passed.';bad=true}
    if(v.date===TODAY&&v.start<S.now-15){avail.className='avail no';avail.textContent='That time has already passed.';bad=true}
    if(!chk.ok||!chk.ids){bad=true}
    if(chk.ids){var seats=chk.ids.reduce(function(a,id){return a+tbl(id).seats},0);if(seats<v.party&&v.table!=='auto'){bad=true}}
    if(v.dep&&v.dep.status==='waived'&&depositQuote(v.start,v.party,chk.ids.length)&&!(v.dep.waivedReason||'').trim()){avail.className='avail no';avail.textContent='Enter the reason for waiving the deposit.';bad=true}
    if(depositQuote(v.start,v.party,chk.ids.length)&&depPolicyFor(v.start).terms&&!v.dep.termsAccepted){avail.className='avail no';avail.textContent='Guest must accept the deposit terms before the booking is saved.';bad=true}
    if(bad)return;
    var data={name:v.name.trim(),phone:v.phone.trim(),email:v.email.trim(),party:v.party,date:v.date,start:v.start,dur:v.dur,
      tables:chk.ids.slice(),source:v.source,tags:v.tags.slice(),notes:v.notes.trim(),request:v.request.trim(),dep:depositRecord(v,chk.ids.length)};
    if(data.tags.indexOf('Allergy')<0&&ALLERGY_RE.test(data.request)){data.tags.push('Allergy');toast('Allergy tag added from guest request')}
    var r;
    if(ex){Object.keys(data).forEach(function(k){ex[k]=data[k]});r=ex;rlog(r,'Reservation edited');log('Edited reservation: '+r.name);toast('Reservation updated')}
    else{r=R(data.date,data.start,data.name,data.phone,data.party,data.tables,'booked',data);r.dur=data.dur;r.email=data.email;rlog(r,'Created ('+data.source+')');log('New reservation: '+r.name+' · '+r.party+' · '+fmt(r.start)+' · '+r.tables.join('+'));
      if(v.sms&&(r.phone||r.email))rlog(r,'Confirmation queued by '+(r.phone?'WhatsApp':'email'));toast('Reservation created · '+r.tables.join('+'))}
    var g=ensureGuest(r.name,r.phone,r.email);r.tags.forEach(function(t){if(g.tags.indexOf(t)<0&&t!=='First visit'&&t!=='Birthday'&&t!=='Anniversary')g.tags.push(t)});
    if(o.fromWait){S.wait=S.wait.filter(function(w){return w.id!==o.fromWait})}
    closeModal();
    if(r.date!==S.date){S.date=r.date}
    S.drawer={id:r.id};render(true);
  }
  var depBox=h('div',{class:'card'});
  var body=h('div',{class:'fg'},
    h('div',{class:'full'},h('div',{class:'lbl'},'Guest name *'),inName,eName,sug),
    h('div',null,h('div',{class:'lbl'},'Phone'),inPhone,ePhone),
    h('div',null,h('div',{class:'lbl'},'Email'),inEmail,eEmail),
    h('div',null,h('div',{class:'lbl'},'Party size'),h('div',{class:'stepper'},h('button',{type:'button',onclick:function(){setParty(v.party-1)}},'−'),partyNum,h('button',{type:'button',onclick:function(){setParty(v.party+1)}},'+'))),
    h('div',null,h('div',{class:'lbl'},'Date'),inDate),
    h('div',null,h('div',{class:'lbl'},'Time'),selTime),
    h('div',null,h('div',{class:'lbl'},'Duration'),selDur),
    h('div',{class:'full'},h('div',{class:'lbl'},'Table'),selTbl),
    h('div',{class:'full'},avail),
    h('div',null,h('div',{class:'lbl'},'Source'),selSrc),
    h('div',{class:'full'},depBox),
    h('div',{class:'full'},h('div',{class:'lbl'},'Tags'),tagRow,tagAdder(function(n){if(v.tags.indexOf(n)<0)v.tags.push(n);drawTags()})),
    h('div',{class:'full'},h('div',{class:'lbl'},'Guest request (as submitted by the guest)'),request),
    h('div',{class:'full'},h('div',{class:'lbl'},'Staff notes'),notes),
    ex?null:h('label',{class:'full',style:'display:flex;gap:8px;align-items:center'},h('input',{type:'checkbox',checked:true,onchange:function(){v.sms=this.checked}}),'Send confirmation (demo, not sent)')
  );
  function drawDep(){
    var ids=chk.ids||[],q=depositQuote(v.start,v.party,ids.length),pol=depPolicyFor(v.start);
    depBox.replaceChildren();
    depBox.appendChild(h('div',{class:'lbl'},'Deposit — '+svcAt(v.start).name+' · '+DEP_MODELS[pol.model]));
    if(!q){depBox.appendChild(h('div',{style:'font-size:12px;color:var(--muted)'},pol.model==='none'?'No deposit for this service.':'Party of '+v.party+' is below the deposit minimum of '+pol.minParty+'. No deposit.'));v.dep=ex?v.dep:{status:'required',method:null};return}
    var basis=pol.model==='per_cover'?v.party+' guests × SAR '+pol.amount:pol.model==='per_table'?Math.max(1,ids.length)+' table(s) × SAR '+pol.amount:'fixed for this booking';
    depBox.appendChild(h('div',{style:'font-size:13px;margin-bottom:8px'},h('b',null,'SAR '+q),' required ('+basis+')'));
    var st=h('select',{class:'in',style:'max-width:220px','aria-label':'Deposit status',onchange:function(){v.dep.status=this.value;drawDep()}},DEP_STATUS_FORM.map(function(x){return h('option',{value:x[0],selected:x[0]===v.dep.status},x[1])}));
    depBox.appendChild(h('div',{class:'row',style:'align-items:center'},st,v.dep.status==='collected'?h('select',{class:'in',style:'max-width:200px','aria-label':'Payment method',onchange:function(){v.dep.method=this.value}},METHODS.map(function(x){return h('option',{value:x[0],selected:x[0]===v.dep.method},x[1])})):null));
    if(v.dep.status==='waived')depBox.appendChild(h('input',{class:'in',style:'margin-top:8px',placeholder:'Reason for waiving the deposit (required)','aria-label':'Waiver reason',value:v.dep.waivedReason||'',oninput:function(){v.dep.waivedReason=this.value}}));
    depBox.appendChild(h('div',{style:'font-size:11px;color:var(--muted);margin-top:6px'},'Refund if cancelled at least '+pol.refundHours+' h before the visit; forfeited on no-show or late cancellation.'));
    if(pol.terms){
      depBox.appendChild(h('div',{style:'margin-top:8px;padding:8px;border:1px solid var(--bdr2);border-radius:8px;font-size:12px;white-space:pre-wrap;max-height:110px;overflow:auto'},pol.terms));
      depBox.appendChild(h('label',{style:'display:flex;gap:8px;align-items:center;margin-top:6px;font-size:12px'},h('input',{type:'checkbox',checked:!!v.dep.termsAccepted,onchange:function(){v.dep.termsAccepted=this.checked}}),'Guest has read and accepts the deposit terms (version '+(pol.termsVersion||1)+')'));
    }
  }
  check();suggest();
  openModal(ex?'Edit reservation':'New reservation',body,[
    h('button',{class:'btn',onclick:closeModal},'Cancel'),
    (!ex?h('button',{class:'btn',onclick:function(){
      if(!v.name.trim()){eName.textContent='Guest name is required';inName.classList.add('err');return}
      closeModal();addWait({name:v.name.trim(),phone:v.phone.trim(),party:v.party,quote:20,notes:v.notes})}},'Add to waitlist'):null),
    h('button',{class:'btn p',onclick:submit},ex?'Save changes':'Create reservation')],true);
}

/* ───────── walk-in / waitlist ───────── */
function walkinForm(pre){
  pre=pre||{};var v={name:'',phone:'',party:2,quote:20,notes:''};
  var partyNum=h('b',null,v.party),eP=h('div',{class:'ferr'}),eN=h('div',{class:'ferr'}),hint=h('div',{class:'avail'});
  function hintUpd(){
    var ids=pre.table?(conflict(pre.table,TODAY,S.now,defDur(v.party))?null:[pre.table]):autoAssign(v.party,TODAY,S.now,defDur(v.party));
    if(ids){hint.className='avail ok';hint.textContent='Table available now: '+ids.join(' + ')}
    else{hint.className='avail wn';hint.textContent='No table free right now — add to waitlist with a quoted wait.'}
    return ids;
  }
  function setParty(n){v.party=Math.max(1,Math.min(20,n));partyNum.textContent=v.party;hintUpd()}
  var inPhone=h('input',{class:'in',placeholder:'Phone (for WhatsApp)',inputmode:'tel',oninput:function(){v.phone=this.value;eP.textContent=''}});
  function validate(){
    var bad=false;
    if(v.phone.trim()&&v.phone.replace(/\D/g,'').length<7){eP.textContent='Enter a valid phone number';bad=true}
    return !bad;
  }
  function nm(){return v.name.trim()||'Walk-in'}
  hintUpd();
  openModal('Walk-in',h('div',{class:'fg'},
    h('div',null,h('div',{class:'lbl'},'Name'),h('input',{class:'in',placeholder:'Optional',oninput:function(){v.name=this.value}}),eN),
    h('div',null,h('div',{class:'lbl'},'Phone'),inPhone,eP),
    h('div',null,h('div',{class:'lbl'},'Party size'),h('div',{class:'stepper'},h('button',{onclick:function(){setParty(v.party-1)}},'−'),partyNum,h('button',{onclick:function(){setParty(v.party+1)}},'+'))),
    h('div',null,h('div',{class:'lbl'},'Quoted wait (if waitlisted)'),h('select',{class:'in',onchange:function(){v.quote=+this.value}},[10,15,20,25,30,45,60,90].map(function(q){return h('option',{value:q,selected:q===20},q+' min')}))),
    h('div',{class:'full'},hint),
    h('div',{class:'full'},h('div',{class:'lbl'},'Notes'),h('input',{class:'in',placeholder:'High chair, wheelchair access, allergy…',oninput:function(){v.notes=this.value}}))),
  [h('button',{class:'btn',onclick:closeModal},'Cancel'),
   h('button',{class:'btn',onclick:function(){if(!validate())return;closeModal();addWait({name:nm(),phone:v.phone.trim(),party:v.party,quote:v.quote,notes:v.notes})}},'Add to waitlist'),
   h('button',{class:'btn p',onclick:function(){
     if(!validate())return;
     var ids=hintUpd();if(!ids){toast('No table free — add to waitlist instead');return}
     closeModal();seatWalkin({name:nm(),phone:v.phone.trim(),party:v.party,notes:v.notes},ids);
   }},'Seat now')]);
}
function seatWalkin(w,ids){
  var r=R(TODAY,S.now,w.name,w.phone,w.party,ids,'seated',{source:'Walk-in',notes:w.notes,seatedAt:S.now});
  rlog(r,'Walk-in seated at '+ids.join('+'));log('Walk-in seated: '+r.name+' ('+r.party+') at '+ids.join('+'));
  if(w.name!=='Walk-in')ensureGuest(r.name,r.phone,'');
  toast(r.name+' seated at '+ids.join('+'));
  if(S.date!==TODAY)S.date=TODAY;
  render();
}
function addWait(w){
  S.wait.push({id:uid('w'),name:w.name,phone:w.phone||'',party:w.party,quote:w.quote||20,added:S.now,notified:false,notes:w.notes||''});
  log('Waitlist: '+w.name+' ('+w.party+') · quote '+(w.quote||20)+'m');S.qtab='waitlist';toast('Added to waitlist · quote '+(w.quote||20)+' min');render();
}
function seatWait(w){
  pickTables({title:'Seat '+w.name,party:w.party,date:TODAY,start:S.now,dur:defDur(w.party),
    onPick:function(ids){S.wait=S.wait.filter(function(x){return x.id!==w.id});seatWalkin(w,ids)}});
}

/* ───────── messaging ───────── */
function msgModal(who,onSent,tpl){
  var g=S.guests[String(who.name||'').trim().toLowerCase()]||{};
  var phone=who.phone||g.phone||'',email=who.email||g.email||'';
  var keys=Object.keys(MSG_TEMPLATES),cur=tpl||keys[0],chan=phone?'whatsapp':(email?'email':'whatsapp');
  var ta=h('textarea',{class:'in',rows:4});
  function fill(k){cur=k;ta.value=MSG_TEMPLATES[k].replace('{n}',who.name.split(' ')[0]).replace('{p}',who.party||'').replace('{t}',who.time||'').replace('{r}',S.restaurant.name).replace('{l}',who.link||'')}
  fill(cur);
  var addr=function(){return chan==='email'?email:phone};
  var to=h('div',{class:'mono'},addr()||'—');
  var sendBtn=h('button',{class:'btn p',onclick:function(){if(!ta.value.trim()||!addr())return;var c=chan;closeModal();onSent(cur,ta.value,c);toast((c==='email'?'Email':'WhatsApp')+' queued to '+who.name)}},'Send');
  function paint(){
    to.textContent=addr()||('No '+(chan==='email'?'email':'WhatsApp number')+' on file');
    sendBtn.disabled=!addr();
    sendBtn.textContent=chan==='email'?'Send by email':'Send on WhatsApp';
  }
  var chanSel=h('select',{class:'in','aria-label':'Channel',onchange:function(){chan=this.value;paint()}},
    [h('option',{value:'whatsapp',selected:chan==='whatsapp',disabled:!phone},'WhatsApp'+(phone?'':' (no number)')),
     h('option',{value:'email',selected:chan==='email',disabled:!email},'Email'+(email?'':' (no address)'))]);
  paint();
  openModal('Message '+who.name,[
    h('div',null,h('div',{class:'lbl'},'Channel'),chanSel),
    h('div',null,h('div',{class:'lbl'},'To'),to),
    h('div',null,h('div',{class:'lbl'},'Template'),h('select',{class:'in',onchange:function(){fill(this.value)}},keys.map(function(k){return h('option',{value:k,selected:k===cur},k)}))),
    h('div',null,h('div',{class:'lbl'},'Message'),ta),
    h('div',{style:'font-size:11px;color:var(--muted)'},'Demo only: nothing is sent until the WhatsApp Business and email providers are connected.')],
  [h('button',{class:'btn',onclick:closeModal},'Cancel'),sendBtn]);
}

function openTable(id){
  var t=tbl(id),T=S.viewT,a=tableAt(t,T),cur=a.res;
  var rs=resOn(t.id,S.date).filter(function(r){return r.status!=='left'}).sort(function(x,y){return x.start-y.start});
  var body=[
    h('div',{class:'row',style:'align-items:center'},
      h('span',{class:'badge',style:'background:'+stColor(a.st)+'22;color:'+stColor(a.st)},stLabel(a.st)),
      h('span',{style:'color:var(--muted)'},t.seats+' seats · '+SECT[t.section]+' · '+t.view)),
    cur?h('div',{class:'card'},h('div',{class:'lbl'},'Current / next'),
      h('b',null,cur.name+' · '+cur.party),
      h('div',{style:'color:var(--muted);font-size:12px;margin-top:2px'},fmt(cur.start)+' · '+ST[cur.status].l+(cur.tables.length>1?' · combined '+cur.tables.join('+'):'')),
      cur.request?h('div',{style:'margin-top:6px;color:#8db6f7;font-size:12px'},'✎ '+cur.request):null,cur.tags.length?h('div',{style:'margin-top:6px'},cur.tags.map(tagChip)):null,
      h('div',{class:'row',style:'margin-top:8px'},h('button',{class:'btn sm p',onclick:function(){closeModal();openRes(cur.id)}},'Open reservation'))):null,
    rs.length?h('div',null,h('div',{class:'lbl'},'Today on this table'),rs.map(function(r){return h('div',{class:'logi',style:'cursor:pointer',onclick:function(){closeModal();openRes(r.id)}},h('span',null,fmt(r.start)),h('span',null,r.name+' · '+r.party+' · '+ST[r.status].l))})):h('div',{style:'color:var(--muted);font-size:12px'},'No reservations on this table.'),
    h('div',null,h('div',{class:'lbl'},'Server'),h('select',{class:'in',onchange:function(){t.server=this.value;log(t.id+' assigned to '+srv(t.server).name);toast(t.id+' → '+srv(t.server).name);render()}},SERVERS.map(function(s){return h('option',{value:s.id,selected:s.id===t.server},s.name)})))
  ];
  var foot=[];
  if(a.st==='free'&&isToday())foot.push(h('button',{class:'btn p',onclick:function(){closeModal();walkinForm({table:t.id})}},'Seat walk-in here'));
  foot.push(h('button',{class:'btn',onclick:function(){closeModal();resForm({table:t.id,date:S.date,start:Math.round(T/15)*15,party:Math.min(t.seats,2)})}},'New reservation'));
  foot.push(h('button',{class:'btn',onclick:function(){closeModal();assignRes(t)}},'Assign existing…'));
  if(t.dirty)foot.push(h('button',{class:'btn p',onclick:function(){t.dirty=false;log(t.id+' cleaned');closeModal();toast(t.id+' ready');render()}},'Mark clean'));
  else if(a.st==='free'||a.st==='blocked')foot.push(h('button',{class:'btn'+(t.blocked?'':' d'),onclick:function(){t.blocked=!t.blocked;log(t.id+(t.blocked?' blocked':' unblocked'));closeModal();render()}},t.blocked?'Unblock':'Block table'));
  openModal('Table '+t.id.slice(1),body,foot);
}
function assignRes(t){
  var list=dayRes().filter(function(r){return PENDING.indexOf(r.status)>=0}).sort(function(a,b){return a.start-b.start});
  openModal('Assign to '+t.id,list.length?list.map(function(r){
    var why=conflict(t.id,r.date,r.start,r.dur,r.id),small=t.seats<r.party;
    return h('button',{class:'pk',style:'width:100%',disabled:!!why||small,onclick:function(){
      r.tables=[t.id];rlog(r,'Table → '+t.id);log(r.name+' moved to '+t.id);closeModal();toast(r.name+' → '+t.id);render()}},
      h('b',null,fmt(r.start)+' · '+r.name+' · '+r.party),h('small',null,why||(small?'Table too small':'Currently '+(r.tables.join('+')||'unassigned'))));
  }):h('div',{class:'empty'},'No pending reservations to assign.'),[h('button',{class:'btn',onclick:closeModal},'Close')]);
}
function stColor(s){return {free:'#3DB87A',reserved:'#E8773F',seated:'#5B9CF6',dirty:'#C7B33D',blocked:'#77716B'}[s]}
function stLabel(s){return {free:'Available',reserved:'Reserved',seated:'Occupied',dirty:'Needs cleaning',blocked:'Out of service'}[s]}
function srv(id){return SERVERS.filter(function(s){return s.id===id})[0]}

/* ───────── drawer ───────── */
function openRes(id){S.drawer={id:id};renderDrawer()}
function closeDrawer(){S.drawer=null;renderDrawer()}
function renderDrawer(){
  var d=$('drawer');
  var r=S.drawer&&resById(S.drawer.id);
  if(!r){d.classList.remove('on');d.replaceChildren();return}
  d.classList.add('on');
  var g=guestOf(r),late=isLate(r),pl=primaryLabel(r);
  var stepper=h('div',{class:'steps'},FLOW.map(function(s,i){
    var idx=FLOW.indexOf(r.status),on=s===r.status;
    return h('button',{class:'step'+(on?' on':i<idx?' done':''),style:on?'background:'+ST[s].c:'',onclick:function(){if(s!==r.status&&r.status!=='left')setStatus(r,s)}},ST[s].l);
  }));
  var checkIn=h('input',{class:'in',type:'number',min:0,value:r.check||'',placeholder:'0',style:'max-width:120px',onchange:function(){r.check=Math.max(0,+this.value||0)}});
  var notes=h('textarea',{class:'in',rows:3,placeholder:'Notes…',onchange:function(){r.notes=this.value;rlog(r,'Notes updated')}},r.notes);
  var tagRow=h('div',{class:'row'},TAGS.map(function(t){
    return h('button',{class:'fchip'+(r.tags.indexOf(t)>=0?' on':''),onclick:function(){var i=r.tags.indexOf(t);if(i>=0)r.tags.splice(i,1);else r.tags.push(t);
      if(g&&(t==='VIP'||t==='Allergy'||t==='Regular')){var j=g.tags.indexOf(t);if(r.tags.indexOf(t)>=0&&j<0)g.tags.push(t);else if(r.tags.indexOf(t)<0&&j>=0)g.tags.splice(j,1)}
      renderDrawer();render()}},t)}));
  var acts=[];
  if(pl)acts.push(h('button',{class:'btn p',onclick:function(){advance(r)}},pl));
  if(PENDING.indexOf(r.status)>=0){
    acts.push(h('button',{class:'btn',onclick:function(){resForm({res:r})}},'Edit'));
    acts.push(h('button',{class:'btn',onclick:function(){transferModal(r)}},'Transfer'));
    acts.push(h('button',{class:'btn',onclick:function(){moveTable(r)}},'Move table'));
  }
  if(SEATED.indexOf(r.status)>=0)acts.push(h('button',{class:'btn',onclick:function(){moveTable(r)}},'Move table'));
  if(SEATED.indexOf(r.status)>=0||r.status==='left')acts.push(h('button',{class:'btn',onclick:function(){printCheck(r)}},'Print check'));
  if(r.status==='confirmed')acts.push(h('button',{class:'btn',onclick:function(){openConfirmation(r)}},'Guest confirmation'));
  acts.push(h('button',{class:'btn',onclick:function(){msgModal({name:r.name,phone:r.phone,party:r.party,time:fmt(r.start)},function(k,txt,ch){rlog(r,'Message sent by '+(ch||'?')+': '+k+' to '+(ch==='email'?(r.email||S.guests[r.name.toLowerCase()]&&S.guests[r.name.toLowerCase()].email||''):(r.phone||'')));log('Message by '+(ch||'?')+' to '+r.name+': '+k);renderDrawer()},late?'Running late?':'Confirmation')}},'Message'));
  if(PENDING.indexOf(r.status)>=0){
    acts.push(h('button',{class:'btn d',onclick:function(){reasonModal(r,'cancelled','Cancel reservation',['Guest request','Duplicate','Restaurant closed','Other'])}},'Cancel'));
    acts.push(h('button',{class:'btn d',onclick:function(){confirmModal('Mark no-show','Mark '+r.name+' as a no-show? The table is released.','Mark no-show',function(){cancelRes(r,'noshow','')},true)}},'No-show'));
  }
  if(r.status==='cancelled'||r.status==='noshow')acts.push(h('button',{class:'btn',onclick:function(){if(r.dep&&(r.dep.status==='forfeited'||r.dep.status==='refunded'))r.dep.status=(r.dep.paid||0)>0?'collected':'required';applyStatus(r,'booked')}},'Restore'));
  put(d,[
    h('div',{class:'dhd'},
      h('div',{style:'flex:1;min-width:0'},
        h('div',{class:'hd',style:'font-size:17px;font-weight:700'},r.name),
        h('div',{style:'margin-top:4px'},h('span',{class:'badge',style:'background:'+ST[r.status].c+'33;color:'+ST[r.status].c},ST[r.status].l),late?h('span',{class:'badge',style:'background:rgba(224,82,82,.15);color:var(--bad);margin-left:5px'},'Late '+(S.now-r.start)+'m'):null,r.deposit?h('span',{class:'chip',style:'margin-left:6px'},'Deposit'):null)),
      h('button',{class:'x',onclick:closeDrawer,'aria-label':'Close'},'×')),
    h('div',{class:'dbody'},
      stepper,
      h('div',{class:'row'},acts),
      h('dl',{class:'kv'},
        h('dt',null,'When'),h('dd',null,dlabel(r.date)+' · '+fmt(r.start)+' · '+fmtD(r.dur)),
        h('dt',null,'Party'),h('dd',null,r.party+' guests'),
        h('dt',null,'Table'),h('dd',null,r.tables.length?r.tables.join(' + ')+' ('+r.tables.reduce(function(a,id){return a+tbl(id).seats},0)+' seats)':'Unassigned'),
        h('dt',null,'Phone'),h('dd',{class:'mono'},r.phone||'—'),
        h('dt',null,'Email'),h('dd',null,r.email||(g&&g.email)||'—'),
        h('dt',null,'Source'),h('dd',null,r.source),
        r.seatedAt!=null&&SEATED.indexOf(r.status)>=0?[h('dt',null,'Seated'),h('dd',null,fmt(r.seatedAt)+' · '+fmtD(Math.max(0,S.now-r.seatedAt))+' ago')]:null),
      depositCard(r),
      g&&hasAlert(g)?allergyDrawer(g):null,
      r.request?h('div',{class:'card',style:'border-color:rgba(91,156,246,.45);background:rgba(91,156,246,.07)'},h('div',{class:'lbl',style:'color:#8db6f7'},'✎ Guest request'),h('div',{style:'font-size:13px;line-height:1.45'},r.request)):null,
      h('div',null,h('div',{class:'lbl'},'Tags'),tagRow,tagAdder(function(n){if(r.tags.indexOf(n)<0)r.tags.push(n);render()})),
      h('div',null,h('div',{class:'lbl'},'Staff notes'),notes),
      r.status==='left'?feedbackCard(r):null,
      h('div',null,h('div',{class:'lbl'},'Check total (SAR) — recorded to guest profile on completion'),checkIn),
      h('div',{class:'card'},h('div',{class:'lbl'},'Guest profile'),
        h('div',{style:'font-size:12px'},g?(g.visits+' past visits · avg check '+(g.avg?'SAR '+g.avg:'—')+' · last visit '+g.last):'—'),
        g&&g.notes?h('div',{style:'font-size:12px;color:var(--muted);margin-top:4px'},'"'+g.notes+'"'):null,
        h('div',{class:'row',style:'margin-top:8px'},h('button',{class:'btn sm',onclick:function(){S.view='guests';S.gsel=r.name.toLowerCase();closeDrawer();render(true)}},'Open profile'))),
      r.log.length?h('div',null,h('div',{class:'lbl'},'Activity'),r.log.slice(0,8).map(function(l){return h('div',{class:'logi'},h('span',null,fmt(l.t)),h('span',null,l.txt))})):null)
  ]);
}
function reasonModal(r,status,title,reasons){
  openModal(title,h('div',{class:'row'},reasons.map(function(x){return h('button',{class:'btn',onclick:function(){closeModal();cancelRes(r,status,x)}},x)})),[h('button',{class:'btn',onclick:closeModal},'Back')]);
}
function moveTable(r){
  var seated=SEATED.indexOf(r.status)>=0,start=seated?S.now:r.start;
  pickTables({title:'Move '+r.name,party:r.party,date:r.date,start:start,dur:seated?Math.max(30,r.dur-(S.now-r.seatedAt)):r.dur,ignoreId:r.id,current:r.tables,
    onPick:function(ids){
      if(seated)r.tables.forEach(function(id){if(ids.indexOf(id)<0)tbl(id).dirty=true});
      r.tables=ids;rlog(r,'Table → '+ids.join('+'));log(r.name+' moved to '+ids.join('+'));toast('Moved to '+ids.join('+'));render()}});
}
function isLate(r){return r.date===TODAY&&(r.status==='booked'||r.status==='confirmed')&&S.now>r.start+S.rules.graceMin}
var ALLERGY_RE=/allerg|intoleran|celiac|coeliac|gluten|\bnuts?\b|peanut|lactose|dairy|milk|\begg|sesame|\bsoy|\bfish|shellfish|crustacean|prawn|shrimp|mustard|celery|lupin|mollus|sulphite|sulfite|anaphyla|epipen|gluten-free|dairy-free|nut-free|egg-free|soy-free|wheat-free|lactose-free/i;
var FLAG={A:{g:'!',c:'#E05252',l:'Allergy'},V:{g:'★',c:'#E8B55A',l:'VIP'},R:{g:'✎',c:'#5B9CF6',l:'Guest request'}};
function flagsOf(r){var f=[],g=S.guests[r.name.trim().toLowerCase()];if((g&&hasAlert(g))||r.tags.indexOf('Allergy')>=0||ALLERGY_RE.test(r.request+' '+r.notes))f.push('A');if((g&&g.tags.indexOf('VIP')>=0)||r.tags.indexOf('VIP')>=0)f.push('V');if(r.request)f.push('R');return f}
function stars(n){return '★'.repeat(n)+'☆'.repeat(5-n)}
function tagChip(t){return h('span',{class:'chip'+(t==='VIP'?' vip':t==='Allergy'?' al':'')},t)}
function tagAdder(cb){
  var inp=h('input',{class:'in',placeholder:'New tag…',maxlength:20,'aria-label':'New tag',style:'max-width:150px;padding:5px 8px;font-size:12px'});
  function add(){
    var n=inp.value.trim();if(!n)return;
    var ex=TAGS.filter(function(t){return t.toLowerCase()===n.toLowerCase()})[0];
    if(!ex){TAGS.push(n);ex=n;renderSub();toast('Tag "'+n+'" created')}
    inp.value='';cb(ex);
  }
  inp.addEventListener('keydown',function(e){if(e.key==='Enter'){e.preventDefault();add()}});
  return h('div',{class:'row',style:'align-items:center;margin-top:6px'},inp,h('button',{class:'btn sm',type:'button',onclick:add},'+ Add tag'));
}
function updateRating(r){
  var g=guestOf(r);if(!g)return;
  var rs=S.res.filter(function(x){return x.name.toLowerCase()===r.name.toLowerCase()&&x.feedback});
  if(rs.length)g.rating=Math.round(rs.reduce(function(a,x){return a+x.feedback.rating},0)/rs.length);
}
function feedbackCard(r){
  var fb=r.feedback||{rating:0,comment:''},cur=fb.rating,row=h('div',{class:'row'});
  var ta=h('textarea',{class:'in',rows:2,placeholder:'What did the guest say about their visit?'},fb.comment);
  function draw(){row.replaceChildren();for(var i=1;i<=5;i++)(function(i){row.appendChild(h('button',{class:'btn sm',type:'button','aria-label':i+' stars',style:i<=cur?'color:var(--gold);border-color:var(--gold)':'',onclick:function(){cur=i;draw()}},'★'))})(i)}
  draw();
  return h('div',{class:'card'},h('div',{class:'lbl'},'Post-visit feedback'),row,h('div',{style:'height:6px'}),ta,
    h('div',{class:'row',style:'margin-top:8px'},h('button',{class:'btn sm p',onclick:function(){
      if(!cur){toast('Pick a star rating first');return}
      r.feedback={rating:cur,comment:ta.value.trim(),at:S.now};updateRating(r);log('Feedback from '+r.name+': '+cur+' stars');toast('Feedback saved');render()}},fb.rating?'Update feedback':'Save feedback')));
}
function commentsCard(hist){
  var items=hist.filter(function(r){return r.request||r.feedback||r.managerComment});
  return h('div',{class:'card'},h('h4',null,'Guest comments & requests'),items.length?items.map(function(r){
    return h('div',{style:'padding:8px 0;border-bottom:1px solid #1d1d1d;cursor:pointer',onclick:function(){openRes(r.id)}},
      h('div',{class:'qmeta',style:'margin:0 0 3px'},dlabel(r.date)+' · '+fmt(r.start)+' · party of '+r.party),
      r.request?h('div',{style:'font-size:12px;color:#8db6f7'},'✎ Request: '+r.request):null,
      r.feedback?h('div',{style:'font-size:12px;margin-top:3px'},h('span',{style:'color:var(--gold)'},stars(r.feedback.rating)),' ',r.feedback.comment||''):null,r.managerComment?h('div',{style:'font-size:12px;margin-top:3px;color:var(--gold-lt)'},'Manager: '+r.managerComment):null);
  }):h('div',{style:'color:var(--muted)'},'No comments or requests yet.'));
}

/* ───────── renderers ───────── */
function counts(){
  var rs=dayRes(),seatedCovers=0,seatedN=0,up=0;
  rs.forEach(function(r){if(SEATED.indexOf(r.status)>=0){seatedCovers+=r.party;seatedN++}if(PENDING.indexOf(r.status)>=0)up++});
  var arrived=rs.filter(function(r){return r.status==='arrived'}).length;
  return {seatedCovers:seatedCovers,seatedN:seatedN,up:up,waiting:arrived+(isToday()?S.wait.length:0),total:rs.filter(live).reduce(function(a,r){return a+r.party},0)};
}
function renderTop(){
  var c=counts();
  put($('topbar'),[
    h('div',{class:'logo'},h('div',{class:'mark'},'TV'),'TableVue · Host'),
    h('button',{class:'btn sm',onclick:cycleRail,'aria-label':'Show or hide navigation',title:'Navigation: hidden, icons, full'},'☰ Menu'),
    h('div',{class:'pill'},'Kilo Jeddah'),
    h('div',{class:'sp'}),
    h('div',{class:'stat'},h('span',{class:'dot',style:'background:var(--info)'}),h('b',null,c.seatedCovers),' seated covers'),
    h('div',{class:'stat'},h('span',{class:'dot',style:'background:var(--warn)'}),h('b',null,c.waiting),' waiting'),
    h('div',{class:'stat hide-s'},h('span',{class:'dot',style:'background:var(--gold)'}),h('b',null,c.up),' upcoming'),
    h('div',{class:'stat hide-s'},h('b',null,c.total),' booked covers'),
    h('div',{class:'clock'},
      h('button',{class:'btn sm',title:'Back 15 min (demo)',onclick:function(){tick(-15)}},'◀'),
      h('span',{class:'t'},fmt(S.now)),
      h('button',{class:'btn sm',title:'Forward 15 min (demo)',onclick:function(){tick(15)}},'▶')),
    h('button',{class:'btn p',onclick:function(){resForm()}},'+ Reservation'),
    h('button',{class:'btn p',onclick:function(){walkinForm()}},'+ Walk-in'),
    h('button',{class:'btn',onclick:openScan},'Scan QR'),
    h('button',{class:'btn bell',onclick:openLog,'aria-label':'Activity'},'Activity',S.unread?h('i',null,S.unread):null),
    h('button',{class:'btn',onclick:function(){toast('Synced · '+fmt(S.now));}},'Sync')
  ]);
}
function tick(n){S.now=Math.max(dayMin(),Math.min(1439,S.now+n));if(isToday())S.viewT=S.now;render()}
function openLog(){
  S.unread=0;renderTop();
  openModal('Activity log',S.log.length?S.log.slice(0,60).map(function(l){return h('div',{class:'logi'},h('span',null,fmt(l.t)),h('span',null,l.txt))}):h('div',{class:'empty'},'No activity yet'),[h('button',{class:'btn',onclick:closeModal},'Close')]);
}
function renderSub(){
  put($('subbar'),[
    h('div',{class:'sp'}),
    h('div',{class:'datenav'},
      h('button',{class:'btn sm',onclick:function(){setDate(addDays(S.date,-1))},'aria-label':'Previous day'},'‹'),
      h('span',{class:'dlabel'},(isToday()?'Today · ':'')+dlabel(S.date)),
      h('button',{class:'btn sm',onclick:function(){setDate(addDays(S.date,1))},'aria-label':'Next day'},'›'),
      isToday()?null:h('button',{class:'btn sm',onclick:function(){setDate(TODAY)}},'Today')),
    h('div',{class:'tabs'},S.services.map(function(sv1){return h('button',{class:'tab'+(S.shift===sv1.id?' on':''),title:fmt(sv1.start)+' – '+fmt(sv1.end),onclick:function(){S.shift=sv1.id;S.viewT=isToday()?Math.max(S.now,sv1.start):sv1.start;render(true)}},sv1.name)})),
    h('select',{class:'sel','aria-label':'Filter by tag',onchange:function(){S.tagFilter=this.value;render()}},h('option',{value:''},'All tags'),TAGS.concat(DERIVED_TAGS).map(function(t){return h('option',{value:t,selected:t===S.tagFilter},t)})),
    h('input',{class:'search',placeholder:'Search guests, tables, phone…',value:S.q,oninput:function(){S.q=this.value;render()},'aria-label':'Search'}),
    h('button',{class:'btn',id:'qtoggle',onclick:function(){$('main').classList.toggle('showq')}},'Queue')
  ]);
}
function setDate(d){if(d<TODAY)d=TODAY;S.date=d;S.viewT=isToday()?S.now:svcById(S.shift).start;S.drawer=null;render(true)}
function renderNote(){
  var n=$('note');
  if(S.noteEdit){
    var inp=h('input',{value:S.note,maxlength:200,'aria-label':'Shift note'});
    put(n,[h('span',null,'Shift note:'),inp,h('button',{class:'btn sm p',onclick:function(){S.note=inp.value.trim();S.noteEdit=false;renderNote()}},'Save')]);
    inp.focus();
  }else{
    put(n,[h('span',null,'📌 Shift note: '+(S.note||'none')),h('span',{class:'sp'}),h('button',{class:'lnk',onclick:function(){S.noteEdit=true;renderNote()}},'Edit')]);
  }
}
function match(r){
  if(S.tagFilter&&tagsOfRes(r).indexOf(S.tagFilter)<0)return false;
  var q=S.q.trim().toLowerCase();if(!q)return true;
  return (r.name+' '+r.phone+' '+r.tables.join(' ')+' '+r.notes+' '+r.request+' '+r.tags.join(' ')).toLowerCase().indexOf(q)>=0;
}
function shiftOf(r){return svcAt(r.start).id}
function badge(st){return h('span',{class:'badge',style:'background:'+ST[st].c+'33;color:'+ST[st].c},ST[st].l)}

/* floor */
function floorSVG(o){
  var svg=sv('svg',{viewBox:'0 0 700 310',class:'fsvg',preserveAspectRatio:'xMidYMid meet'});
  svg.appendChild(sv('rect',{x:4,y:4,width:692,height:302,rx:14,fill:'#0e0e0e',stroke:'#242424'}));
  [['BAR',14,20],['MAIN DINING',14,118],['PRIVATE',560,118]].forEach(function(l){var t=sv('text',{x:l[1],y:l[2],fill:'#3a3835','font-size':'8','letter-spacing':'1.5','font-family':'Inter'});t.textContent=l[0];svg.appendChild(t)});
  floorTables().filter(isSeat).forEach(function(t){
    var a=tableAt(t,o.T),col=stColor(a.st),dim=o.dim&&o.dim(t),stroke=col,fill=col+'26';
    if(o.mode==='server'){stroke=srv(t.server).c;fill=stroke+'30'}
    var g=sv('g',{class:'tbl',opacity:dim?'.22':'1',onclick:function(){o.onTable(t)}});
    for(var i=0;i<t.seats;i++){var ang=Math.PI*2*i/t.seats-Math.PI/2;g.appendChild(sv('circle',{cx:t.x+(t.r+6)*Math.cos(ang),cy:t.y+(t.r+6)*Math.sin(ang),r:2.6,fill:'#4a4642'}))}
    g.appendChild(sv('circle',{class:'main',cx:t.x,cy:t.y,r:t.r,fill:fill,stroke:o.sel===t.id?'#E8B55A':stroke,'stroke-width':o.sel===t.id?3:2}));
    var tx=sv('text',{x:t.x,y:t.y-1,'text-anchor':'middle',fill:'#F0EBE0','font-size':'10','font-weight':'700','font-family':'Space Grotesk'});tx.textContent=t.id;g.appendChild(tx);
    var sub='';
    if(o.mode==='server')sub=srv(t.server).name;
    else if(a.st==='seated')sub=fmtD(Math.max(0,o.T-(a.res.seatedAt==null?a.res.start:a.res.seatedAt)));
    else if(a.st==='reserved')sub=fmtS(a.res.start);
    else if(a.st==='free')sub=t.seats+'';
    else if(a.st==='dirty')sub='clean';else sub='✕';
    var t2=sv('text',{x:t.x,y:t.y+9,'text-anchor':'middle',fill:'#bdb6ab','font-size':'7.5','font-family':'JetBrains Mono'});t2.textContent=sub;g.appendChild(t2);
    if(a.res&&isLate(a.res)&&o.mode!=='server')g.appendChild(sv('circle',{cx:t.x+t.r-3,cy:t.y-t.r+3,r:4,fill:'#E05252'}));
    if(a.res&&o.mode!=='server'&&a.st!=='blocked')flagsOf(a.res).forEach(function(f,i){
      var fx=t.x-t.r+1+i*11,fy=t.y-t.r-3;
      g.appendChild(sv('circle',{cx:fx,cy:fy,r:5,fill:FLAG[f].c}));
      var ft=sv('text',{x:fx,y:fy+2.6,'text-anchor':'middle',fill:'#000','font-size':'7','font-weight':'700','font-family':'Inter'});ft.textContent=FLAG[f].g;g.appendChild(ft);
    });
    svg.appendChild(g);
  });
  return svg;
}
function renderFloor(){
  if(S.viewT==null)S.viewT=isToday()?S.now:svcById(S.shift).start;
  var T=S.viewT;
  var secs=['all','bar','main','private'];
  var tb=h('div',{class:'toolbar'},
    h('select',{class:'sel','aria-label':'Floor',onchange:function(){S.curFloor=this.value;renderContent()}},S.floors.map(function(f){return h('option',{value:f.id,selected:f.id===S.curFloor},f.name)})),
    h('span',{style:'color:var(--muted);font-size:11px'},'Time'),
    h('input',{type:'range',min:dayMin(),max:dayMax(),step:15,value:T,'aria-label':'Floor time',oninput:function(){S.viewT=+this.value;renderContent()}}),
    h('span',{class:'mono',style:'min-width:70px'},fmt(T)),
    isToday()&&T!==S.now?h('button',{class:'btn sm',onclick:function(){S.viewT=S.now;renderContent()}},'Now'):null,
    h('div',{class:'tabs'},secs.map(function(s){return h('button',{class:'tab'+(S.section===s?' on':''),onclick:function(){S.section=s;renderContent()}},s==='all'?'All':SECT[s])})),
    h('div',{class:'tabs'},[['status','Status'],['server','Servers']].map(function(s){return h('button',{class:'tab'+(S.overlay===s[0]?' on':''),onclick:function(){S.overlay=s[0];renderContent()}},s[1])})),
    h('div',{class:'sp'}),
    h('div',{class:'legend'},[['free','Available'],['reserved','Reserved'],['seated','Occupied'],['dirty','Cleaning'],['blocked','Closed']].map(function(l){return h('span',null,h('i',{class:'dot',style:'background:'+stColor(l[0])}),l[1])}),['A','V','R'].map(function(f){return h('span',null,h('i',{class:'dot',style:'background:'+FLAG[f].c}),FLAG[f].g+' '+FLAG[f].l)})));
  var q=S.q.trim().toLowerCase();
  var svg=floorSVG({T:T,mode:S.overlay,dim:function(t){
    if(S.section!=='all'&&t.section!==S.section)return true;
    if(q||S.tagFilter){var rs=resOn(t.id,S.date);return !((q&&t.id.toLowerCase()===q)||rs.some(match))}
    return false},
    onTable:function(t){openTable(t.id)}});
  return [tb,h('div',{class:'floorwrap'},svg)];
}

/* timeline */
function renderTimeline(){
  var svc=svcById(S.shift),s0=svc.start,s1=svc.end,cw=64,W=(s1-s0)/30*cw;
  var hd=h('div',{class:'tl-row tl-h'},h('div',{class:'tl-lab',style:'background:var(--surf)'},'Table'),
    h('div',{class:'tl-cells',style:'width:'+W+'px'},(function(){var a=[];for(var m=s0;m<s1;m+=30)a.push(h('div',{class:'tl-c'+(m%60===0?' h':''),style:'left:'+((m-s0)/30*cw)+'px;width:'+cw+'px'},m%60===0?fmt(m).replace(':00',''):''));return a})()));
  var secOk=function(t){return S.section==='all'||t.section===S.section};
  var rows=S.tables.filter(secOk).map(function(t){
    var cells=h('div',{class:'tl-cells',style:'width:'+W+'px',onclick:function(e){
      if(e.target!==cells&&!e.target.classList.contains('tl-c'))return;
      var x=e.clientX-cells.getBoundingClientRect().left,m=s0+Math.floor(x/cw*30/15)*15;
      resForm({table:t.id,start:m,date:S.date,party:Math.min(t.seats,2)})}});
    for(var m=s0;m<s1;m+=30)cells.appendChild(h('div',{class:'tl-c'+(m%60===0?' h':''),style:'left:'+((m-s0)/30*cw)+'px;width:'+cw+'px'}));
    if(t.blocked)cells.appendChild(h('div',{style:'position:absolute;inset:4px 0;background:repeating-linear-gradient(45deg,#1b1b1b,#1b1b1b 8px,#141414 8px,#141414 16px);border-radius:6px;font-size:10px;color:var(--muted);padding:9px'},'Out of service'));
    resOn(t.id,S.date).forEach(function(r){
      var sp=span(r),a=Math.max(sp[0],s0),b=Math.min(sp[1],s1);if(b<=a)return;
      var dim=(S.q.trim()||S.tagFilter)&&!match(r);
      cells.appendChild(h('div',{class:'tl-bar',style:'left:'+((a-s0)/30*cw)+'px;width:'+Math.max(30,(b-a)/30*cw-2)+'px;background:'+ST[r.status].c+(r.status==='left'?'':'')+';opacity:'+(dim?'.25':r.status==='left'?'.55':'1')+(isLate(r)?';outline:2px solid var(--bad)':''),title:r.name+' · '+r.party+' · '+ST[r.status].l+(r.request?' · '+r.request:''),
        onclick:function(e){e.stopPropagation();openRes(r.id)}},flagsOf(r).map(function(f){return FLAG[f].g}).join('')+(flagsOf(r).length?' ':'')+r.name,h('small',null,r.party+' · '+fmtS(r.start)+(r.tables.length>1?' · '+r.tables.join('+'):''))));
    });
    return h('div',{class:'tl-row'},h('div',{class:'tl-lab'},t.id,h('small',null,t.seats+'p')),cells);
  });
  var tl=h('div',{class:'tl'},hd,rows);
  if(isToday()&&S.now>=s0&&S.now<=s1){
    var nl=h('div',{class:'tl-now',style:'left:'+(84+(S.now-s0)/30*cw)+'px'});tl.appendChild(nl);
  }
  var sc=h('div',{class:'scroll',onscroll:function(){S.tlScroll=this.scrollLeft}},tl);
  setTimeout(function(){sc.scrollLeft=S.tlScroll},0);
  return [h('div',{class:'toolbar'},
    h('span',{style:'color:var(--muted);font-size:11px'},'Tap a bar to open · tap an empty slot to book'),
    h('div',{class:'tabs'},['all','bar','main','private'].map(function(s){return h('button',{class:'tab'+(S.section===s?' on':''),onclick:function(){S.section=s;renderContent()}},s==='all'?'All':SECT[s])}))),sc];
}

/* list */
function renderList(){
  var filters=[['all','All'],['pending','Upcoming'],['seated','Seated'],['done','Completed'],['cancelled','Cancelled / No-show']];
  var rs=dayRes().filter(function(r){
    if(shiftOf(r)!==S.shift&&!S.q.trim())return false;
    if(!match(r))return false;
    var f=S.fstat;
    if(f==='pending')return PENDING.indexOf(r.status)>=0;
    if(f==='seated')return SEATED.indexOf(r.status)>=0;
    if(f==='done')return r.status==='left';
    if(f==='cancelled')return !live(r);
    return true;
  }).sort(function(a,b){return a.start-b.start});
  var tb=h('div',{class:'toolbar'},h('div',{class:'fchips'},filters.map(function(f){return h('button',{class:'fchip'+(S.fstat===f[0]?' on':''),onclick:function(){S.fstat=f[0];renderContent()}},f[1])})),
    h('div',{class:'sp'}),h('span',{style:'color:var(--muted);font-size:11px'},rs.length+' reservations · '+rs.filter(live).reduce(function(a,r){return a+r.party},0)+' covers'));
  var tbl_=h('table',{class:'dt'},
    h('thead',null,h('tr',null,['Time','Guest','Party','Table','Status','Tags','Guest request','Staff notes','Source'].map(function(x){return h('th',null,x)}))),
    h('tbody',null,rs.length?rs.map(function(r){
      return h('tr',{class:'r',onclick:function(){openRes(r.id)}},
        h('td',{class:'mono'},fmt(r.start)),
        h('td',null,flagsOf(r).map(function(f){return h('span',{class:'badge',title:FLAG[f].l,style:'background:'+FLAG[f].c+';color:#000;margin-right:4px'},FLAG[f].g)}),h('b',null,r.name),isLate(r)?h('span',{class:'badge',style:'background:rgba(224,82,82,.15);color:var(--bad);margin-left:6px'},'Late'):null),
        h('td',null,r.party),h('td',{class:'mono',style:'color:var(--gold)'},r.tables.join('+')||'—'),
        h('td',null,badge(r.status)),
        h('td',null,r.tags.map(tagChip)),
        h('td',{style:'color:#8db6f7;max-width:220px'},r.request),h('td',{style:'color:var(--muted);max-width:180px'},r.notes),h('td',{style:'color:var(--muted)'},r.source));
    }):h('tr',null,h('td',{colspan:9,class:'empty'},'No reservations match.'))));
  return [tb,h('div',{class:'scroll'},tbl_)];
}

/* guests */
function renderGuests(){
  var q=S.q.trim().toLowerCase();
  var gs=Object.keys(S.guests).map(function(k){return S.guests[k]}).filter(function(g){return (!q||(g.name+' '+g.phone+' '+g.email+' '+g.tags.join(' ')).toLowerCase().indexOf(q)>=0)&&(!S.tagFilter||g.tags.indexOf(S.tagFilter)>=0)}).sort(function(a,b){return b.visits-a.visits||a.name.localeCompare(b.name)});
  if(!S.gsel||!S.guests[S.gsel])S.gsel=gs.length?gs[0].name.toLowerCase():null;
  var g=S.gsel&&S.guests[S.gsel];
  var left=h('div',{class:'l'},gs.length?gs.map(function(x){
    return h('div',{class:'gi'+(x.name.toLowerCase()===S.gsel?' on':''),onclick:function(){S.gsel=x.name.toLowerCase();renderContent()}},
      h('div',{class:'qrow'},h('b',{class:'qname'},x.name),hasAlert(x)?h('span',{class:'badge',style:'background:rgba(224,82,82,.2);color:var(--bad)'},'A'):null,x.tags.indexOf('VIP')>=0?h('span',{class:'chip vip'},'VIP'):null),
      h('div',{class:'qmeta'},(x.phone||'no phone')+' · '+x.visits+' visits'));
  }):h('div',{class:'empty'},'No guests found.'));
  var right=h('div',{class:'r'});
  if(g){
    var hist=S.res.filter(function(r){return r.name.toLowerCase()===S.gsel}).sort(function(a,b){return a.date<b.date?1:a.date>b.date?-1:b.start-a.start});
    var upcoming=hist.filter(function(r){return r.date>=TODAY&&live(r)});
    var pos=g.pos||null;
    var tags=h('div',{class:'row'},TAGS.map(function(t){return h('button',{class:'fchip'+(g.tags.indexOf(t)>=0?' on':''),onclick:function(){var i=g.tags.indexOf(t);if(i>=0)g.tags.splice(i,1);else g.tags.push(t);renderContent()}},t)}));
    var notes=h('textarea',{class:'in',rows:2,placeholder:'Seating, drinks, occasions, service notes…',onchange:function(){g.notes=this.value;toast('Preferences saved')}},g.notes);
    var header=h('div',{class:'row',style:'justify-content:space-between;align-items:center;margin-bottom:12px'},
      h('div',null,h('div',{class:'hd',style:'font-size:20px;font-weight:700'},g.name),h('div',{style:'color:var(--muted);font-size:12px;margin-top:2px'},(g.phone||'No phone')+(g.email?' · '+g.email:''))),
      h('button',{class:'btn p',onclick:function(){resForm({name:g.name,phone:g.phone})}},'Book table'));
    var kpis=h('div',{class:'grid g4',style:'margin-bottom:12px'},[[g.visits,'Visits'],[g.avg?'SAR '+g.avg:'—','Avg check'],[g.last,'Last visit'],[g.rating?'★'.repeat(g.rating):'—','Rating']].map(function(k){return h('div',{class:'card kpi'},h('div',{class:'v',style:k[1]==='Rating'?'color:var(--gold);font-size:16px':''},k[0]),h('div',{class:'k'},k[1]))}));
    var contact=h('div',{class:'card',style:'margin-bottom:12px'},h('h4',null,'Contact'),h('div',{class:'fg'},
      h('div',null,h('div',{class:'lbl'},'Phone'),h('input',{class:'in',value:g.phone||'',placeholder:'+966 5x xxx xxxx',inputmode:'tel','aria-label':'Phone',onchange:function(){var v=this.value.trim();if(v&&v.replace(/\D/g,'').length<7){toast('Enter a valid phone number');this.value=g.phone||'';return}g.phone=v;toast('Contact saved')}})),
      h('div',null,h('div',{class:'lbl'},'Email'),h('input',{class:'in',type:'email',value:g.email||'',placeholder:'name@email.com','aria-label':'Email',onchange:function(){var v=this.value.trim();if(v&&!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(v)){toast('Enter a valid email');this.value=g.email||'';return}g.email=v;toast('Contact saved')}}))));
    var allergyCard=allergyPicker(g);
    var tagCard=h('div',{class:'card',style:'margin-bottom:12px'},h('h4',null,'Tags'),tags,tagAdder(function(n){if(g.tags.indexOf(n)<0)g.tags.push(n);renderContent()}));
    var nextCard=h('div',{class:'card',style:'margin-bottom:12px'},h('h4',null,'Carry to next visit'),
      h('div',{class:'lbl'},'Preferences'),notes,
      h('div',{class:'lbl',style:'margin-top:10px'},'Upcoming bookings'),
      upcoming.length?upcoming.map(function(r){return h('div',{class:'logi',style:'cursor:pointer',onclick:function(){openRes(r.id)}},h('span',null,dlabel(r.date)+' '+fmt(r.start)),h('span',{style:'flex:1'},'party of '+r.party+' · '+(r.tables.join('+')||'no table')),badge(r.status))}):h('div',{style:'color:var(--muted);font-size:12px'},'No upcoming bookings.'));
    var posCard=h('div',{class:'card',style:'margin-bottom:12px'},h('div',{class:'row',style:'justify-content:space-between;align-items:center'},h('h4',null,'Spend & favourites'),h('span',{class:'badge',style:'background:var(--card2);color:var(--muted)'},pos?'POS connected':'POS not connected')),
      h('dl',{class:'kv'},
        h('dt',null,'Total spend'),h('dd',null,pos?'SAR '+pos.spend:'—'),
        h('dt',null,'Visits (POS)'),h('dd',null,pos?String(pos.visits):'—'),
        h('dt',null,'Visits (TableVue)'),h('dd',null,String(g.visits)),
        h('dt',null,'Top dishes'),h('dd',null,pos&&pos.dishes&&pos.dishes.length?pos.dishes.join(', '):'—'),
        h('dt',null,'Top dessert'),h('dd',null,pos&&pos.dessert?pos.dessert:'—')),
      h('div',{style:'font-size:11px;color:var(--muted);margin-top:8px'},'Connect a POS (Foodics, Oracle Simphony, Revel or Oracle MICROS) to fill these in automatically from checks.'));
    var histCard=h('div',{class:'card',style:'margin-top:12px'},h('h4',null,'Reservation history'),hist.length?hist.map(function(r){return h('div',{class:'logi',style:'cursor:pointer',onclick:function(){openRes(r.id)}},h('span',null,dlabel(r.date)),h('span',{style:'flex:1'},fmt(r.start)+' · party of '+r.party+' · '+(r.tables.join('+')||'unassigned')),badge(r.status))}):h('div',{style:'color:var(--muted)'},'No reservations on record.'));
    put(right,[header,kpis,frequencyCard(g),contact,allergyCard,tagCard,nextCard,posCard,commentsCard(hist),histCard]);
  }else put(right,h('div',{class:'empty'},'Select a guest'));
  return h('div',{class:'split'},left,right);
}

var ALLERGENS=[
  {code:'gluten',group:'eu14',en:'Cereals with gluten',ar:'الحبوب المحتوية على الغلوتين'},
  {code:'crustaceans',group:'eu14',en:'Crustaceans',ar:'القشريات'},
  {code:'eggs',group:'eu14',en:'Eggs',ar:'البيض'},
  {code:'fish',group:'eu14',en:'Fish',ar:'الأسماك'},
  {code:'peanuts',group:'eu14',en:'Peanuts',ar:'الفول السوداني'},
  {code:'soy',group:'eu14',en:'Soy',ar:'فول الصويا'},
  {code:'milk',group:'eu14',en:'Milk / lactose',ar:'الحليب واللاكتوز'},
  {code:'tree_nuts',group:'eu14',en:'Tree nuts',ar:'المكسرات'},
  {code:'celery',group:'eu14',en:'Celery',ar:'الكرفس'},
  {code:'mustard',group:'eu14',en:'Mustard',ar:'الخردل'},
  {code:'sesame',group:'eu14',en:'Sesame',ar:'السمسم'},
  {code:'sulphites',group:'eu14',en:'Sulphites',ar:'الكبريتيات'},
  {code:'lupin',group:'eu14',en:'Lupin',ar:'الترمس'},
  {code:'molluscs',group:'eu14',en:'Molluscs',ar:'الرخويات'},
  {code:'dates',group:'local',en:'Dates & date syrup',ar:'التمر ودبس التمر'},
  {code:'cardamom',group:'local',en:'Cardamom',ar:'الهيل'},
  {code:'saffron',group:'local',en:'Saffron',ar:'الزعفران'},
  {code:'ghee',group:'local',en:'Ghee',ar:'السمن البلدي'},
  {code:'rose_water',group:'local',en:'Rose water',ar:'ماء الورد'},
  {code:'tahini',group:'local',en:'Tahini',ar:'الطحينة'},
  {code:'pine_nuts',group:'local',en:'Pine nuts',ar:'الصنوبر'},
  {code:'honey',group:'local',en:'Honey',ar:'العسل'},
  {code:'halal_only',group:'dietary',en:'Halal only',ar:'حلال فقط'},
  {code:'no_pork_gelatin',group:'dietary',en:'No pork or gelatin',ar:'بدون لحم خنزير أو جيلاتين'},
  {code:'no_alcohol_food',group:'dietary',en:'No alcohol in food',ar:'بدون كحول في الطعام'},
  {code:'vegetarian',group:'dietary',en:'Vegetarian',ar:'نباتي'},
  {code:'vegan',group:'dietary',en:'Vegan',ar:'فيغان'}
];
var GROUPS=[['eu14','EU-14 allergens'],['local','Saudi / Gulf local (confirm with food-safety team)'],['dietary','Dietary & religious']];
var SEV=[['preference','Preference'],['intolerance','Intolerance'],['allergy','Allergy'],['anaphylaxis','Anaphylaxis (EpiPen)']];
var DEP_MODELS={none:'No deposit',per_cover:'Per cover',per_table:'Per table',fixed_per_booking:'Fixed per booking (events)'};
var DEP_STATUS=[['required','Not collected'],['collected','Collected'],['refunded','Refunded'],['forfeited','Forfeited'],['applied','Applied to bill']];
var DEP_STATUS_FORM=[['required','Not collected yet'],['collected','Collected'],['waived','Waived']];
var METHODS=[['cash','Cash'],['mada','mada'],['visa_mastercard','Visa / Mastercard'],['apple_pay','Apple Pay'],['bank_transfer','Bank transfer'],['link','Payment link']];
function allergenOf(code){return ALLERGENS.filter(function(a){return a.code===code})[0]||{code:code,en:code,ar:''}}
function hasAlert(g){return !!g&&(g.allergens||[]).some(function(x){return x.severity!=='preference'})}
function depPolicyFor(start){var d=svcAt(start).dep;return d?Object.assign({},S.policy,d):S.policy}
function depositQuote(start,party,tables){
  var pol=depPolicyFor(start);
  if(pol.model==='none'||party<pol.minParty)return 0;
  if(pol.model==='per_cover')return pol.amount*party;
  if(pol.model==='per_table')return pol.amount*Math.max(1,tables);
  return pol.amount;
}
function depositRecord(v,tables){
  var q=depositQuote(v.start,v.party,tables);
  if(!q)return null;
  var pol=depPolicyFor(v.start);
  return {amount:q,paid:v.dep.status==='collected'?q:0,status:v.dep.status||'required',method:v.dep.method||null,waivedReason:v.dep.waivedReason||null,terms:{version:pol.termsVersion||0,accepted:!!v.dep.termsAccepted,at:S.now}};
}
function hoursUntil(r){return (Date.parse(r.date)-Date.parse(TODAY))/3600000+(r.start-S.now)/60}
function allergyPicker(g){
  var list=g.allergens||(g.allergens=[]);
  var card=h('div',{class:'card',style:'margin-bottom:12px;border-color:rgba(224,82,82,.45)'});
  function find(code){return list.filter(function(x){return x.code===code})[0]}
  function draw(){
    card.replaceChildren();
    card.appendChild(h('h4',{style:'color:var(--bad)'},'Allergies & dietary needs — shown on every visit'));
    GROUPS.forEach(function(gr){
      card.appendChild(h('div',{class:'lbl',style:'margin-top:8px'},gr[1]));
      card.appendChild(h('div',{class:'row'},ALLERGENS.filter(function(a){return a.group===gr[0]}).map(function(a){
        var on=!!find(a.code);
        return h('button',{class:'fchip'+(on?' on':''),type:'button','aria-pressed':on?'true':'false',onclick:function(){
          if(find(a.code)){list.splice(list.indexOf(find(a.code)),1);log(g.name+': '+a.en+' removed')}
          else{list.push({code:a.code,severity:a.group==='dietary'?'preference':'allergy',epipen:false});log(g.name+': '+a.en+' added')}
          renderContent();
        }},a.en,' ',h('span',{lang:'ar',dir:'rtl',style:'color:var(--muted)'},a.ar));
      })));
    });
    if(list.length){
      card.appendChild(h('div',{class:'lbl',style:'margin-top:10px'},'Severity'));
      list.forEach(function(x){
        var a=allergenOf(x.code);
        card.appendChild(h('div',{class:'row',style:'align-items:center;margin-bottom:6px'},
          h('span',{style:'min-width:150px;font-size:12px;font-weight:600'},a.en),
          h('select',{class:'in',style:'max-width:210px;padding:5px 8px','aria-label':'Severity for '+a.en,onchange:function(){var nv=this.value;if(x.severity==='anaphylaxis'&&nv!=='anaphylaxis'){confirmModal('Lower the severity','Remove the anaphylaxis alert for '+a.en+'? Staff will no longer see the EpiPen warning for this guest.','Lower severity',function(){x.severity=nv;x.epipen=false;log(g.name+': '+a.en+' severity '+nv);renderContent()},true);renderContent();return}x.severity=nv;if(nv!=='anaphylaxis')x.epipen=false;log(g.name+': '+a.en+' severity '+nv);renderContent()}},SEV.map(function(q){return h('option',{value:q[0],selected:q[0]===x.severity},q[1])})),
          x.severity==='anaphylaxis'?h('label',{style:'font-size:12px;display:flex;gap:5px;align-items:center'},h('input',{type:'checkbox',checked:!!x.epipen,onchange:function(){x.epipen=this.checked;renderContent()}}),'EpiPen carried'):null));
      });
    }else card.appendChild(h('div',{style:'color:var(--muted);font-size:12px;margin-top:6px'},'None recorded. Tap any item above to add it.'));
  }
  draw();
  return card;
}
function allergyDrawer(g){
  return h('div',{class:'card',style:'border-color:rgba(224,82,82,.5);background:rgba(224,82,82,.07)'},
    h('div',{class:'lbl',style:'color:var(--bad)'},'Allergies & dietary — from guest profile'),
    h('div',{class:'row'},(g.allergens||[]).map(function(x){
      var a=allergenOf(x.code),lbl=x.severity==='preference'?'':' · '+(SEV.filter(function(q){return q[0]===x.severity})[0]||[0,''])[1]+(x.epipen?' · EpiPen':'');
      return h('span',{class:'chip al',style:'font-size:12px;padding:3px 8px'},a.en+lbl,' ',h('span',{lang:'ar',dir:'rtl'},a.ar));
    })));
}
function depositCard(r){
  var d=r.dep;if(!d)return null;
  var pol=depPolicyFor(r.start);
  var stSel=h('select',{class:'in',style:'max-width:200px','aria-label':'Deposit status',onchange:function(){var old=d.status;d.status=this.value;if(d.status==='collected')d.paid=d.amount;rlog(r,'Deposit '+old+' → '+d.status);log(r.name+': deposit '+d.status);render()}},
    DEP_STATUS.map(function(x){return h('option',{value:x[0],selected:x[0]===d.status},x[1])}));
  var mSel=h('select',{class:'in',style:'max-width:200px','aria-label':'Payment method',onchange:function(){d.method=this.value;rlog(r,'Deposit paid by '+this.value)}},
    METHODS.map(function(x){return h('option',{value:x[0],selected:x[0]===d.method},x[1])}));
  return h('div',{class:'card'},h('div',{class:'lbl'},'Deposit — SAR '+d.amount+' · '+DEP_MODELS[pol.model]),
    h('div',{class:'row',style:'align-items:center'},stSel,mSel),
    h('div',{style:'font-size:11px;color:var(--muted);margin-top:6px'},'Refund if cancelled at least '+pol.refundHours+' h before the visit. Forfeited on no-show or late cancellation.'),
    h('div',{style:'font-size:11px;color:var(--muted);margin-top:4px'},d.terms?'Terms v'+d.terms.version+(d.terms.accepted?' accepted by guest':' NOT accepted'):'No terms recorded on this booking'));
}

var DERIVED_TAGS=['Frequent guest','Frequent canceller','No-show risk'];
function guestHistory(name){
  var k=String(name||'').trim().toLowerCase();
  var rs=S.res.filter(function(r){return r.restaurant===S.restaurantId&&r.name.trim().toLowerCase()===k});
  var closed=rs.filter(function(r){return r.status==='left'||r.status==='cancelled'||r.status==='noshow'});
  var cancels=closed.filter(function(r){return r.status==='cancelled'}).length,total=closed.length;
  return {visits:rs.filter(function(r){return r.status==='left'}).length,cancels:cancels,noshows:rs.filter(function(r){return r.status==='noshow'}).length,total:total,rate:total?cancels/total:0};
}
function derivedTags(name){
  var g=guestHistory(name),out=[];
  if(g.visits>=S.rules.frequentVisits)out.push('Frequent guest');
  if(g.cancels>=S.rules.cancelFlag||(g.total>=3&&g.rate*100>=S.rules.cancelRatePct))out.push('Frequent canceller');
  if(g.noshows>=S.rules.noShowFlag)out.push('No-show risk');
  return out;
}
function tagsOfRes(r){return r.tags.concat(derivedTags(r.name))}
function frequencyCard(g){
  var hs=guestHistory(g.name),dt=derivedTags(g.name);
  return h('div',{class:'card',style:'margin-bottom:12px'},h('h4',null,'Visit pattern'),
    h('div',{class:'grid g4'},[[hs.visits,'Visits'],[hs.cancels,'Cancellations'],[hs.noshows,'No-shows'],[hs.total>=3?Math.round(hs.rate*100)+'%':'—','Cancel rate']].map(function(k){return h('div',{class:'card kpi'},h('div',{class:'v'},String(k[0])),h('div',{class:'k'},k[1]))})),
    h('div',{class:'row',style:'margin-top:10px'},dt.length?dt.map(function(t){return h('span',{class:'chip'+(t==='Frequent guest'?' vip':' al')},t)}):h('span',{style:'color:var(--muted);font-size:12px'},'No automatic flags yet')),
    h('div',{style:'font-size:11px;color:var(--muted);margin-top:8px'},'Automatic: Frequent guest after '+S.rules.frequentVisits+' visits · Frequent canceller after '+S.rules.cancelFlag+' cancellations or '+S.rules.cancelRatePct+'% cancel rate (closed bookings) · No-show risk after '+S.rules.noShowFlag+' no-shows.'));
}
function rulesCard(){
  return h('div',{class:'card',style:'margin-top:14px'},h('h4',null,'Timing & guest flags'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:10px'},'These rules set when a booking shows as late and when a guest gets an automatic flag.'),
    h('div',{class:'fg'},
      depNumber(S.rules,'graceMin','Late after (minutes past booked time)',0),
      depNumber(S.rules,'frequentVisits','Frequent guest after (visits)',1),
      depNumber(S.rules,'cancelFlag','Frequent canceller after (cancellations)',1),
      depNumber(S.rules,'cancelRatePct','…or cancel rate of (%)',1),
      depNumber(S.rules,'noShowFlag','No-show risk after (no-shows)',1)));
}
function transferModal(r){
  if(SEATED.indexOf(r.status)>=0||r.status==='left'||r.status==='cancelled'||r.status==='noshow'){toast('Only upcoming bookings can be transferred');return}
  var dateIn=h('input',{class:'in',type:'date',value:r.date,min:TODAY,'aria-label':'New date'});
  var timeSel=h('select',{class:'in','aria-label':'New time'},S.services.map(function(svc){return h('optgroup',{label:svc.name},slotsOf(svc).map(function(m){return h('option',{value:m,selected:m===r.start},fmt(m))}))}));
  var msg=h('div',{class:'avail'});
  var newIds=null,termsAcc=false;
  var tblSel=h('select',{class:'in','aria-label':'New table'},[h('option',{value:'auto'},'Auto-assign best fit')].concat(S.tables.filter(isSeat).map(function(t){return h('option',{value:t.id},t.id+' · '+t.seats+' seats · '+t.view)})));
  var termsBox=h('div');
  function drawTerms(){
    termsBox.replaceChildren();
    var st=+timeSel.value,q=newIds?depositQuote(st,r.party,newIds.length):0,pol=depPolicyFor(st);
    if(q>0&&pol.terms){
      termsBox.appendChild(h('div',{style:'font-size:12px;white-space:pre-wrap;border:1px solid var(--bdr2);border-radius:8px;padding:8px;max-height:100px;overflow:auto'},pol.terms));
      termsBox.appendChild(h('label',{style:'display:flex;gap:8px;font-size:12px;margin-top:6px'},h('input',{type:'checkbox',checked:termsAcc,onchange:function(){termsAcc=this.checked}}),'Guest accepts the deposit terms (version '+(pol.termsVersion||1)+')'));
    }
  }
  function check(){
    var d=dateIn.value,start=+timeSel.value;
    newIds=null;
    if(!d||d<TODAY){msg.className='avail no';msg.textContent='Choose a date from today onward.';return}
    if(d===TODAY&&start<S.now-15){msg.className='avail no';msg.textContent='That time has already passed today.';return}
    if(slotClosed(d,start)){msg.className='avail no';msg.textContent='That slot is closed in pacing.';return}
    var cap=svcAt(start).cap,cov=slotCovers(d,Math.floor(start/30)*30,r.id);
    if(cov+r.party>cap){msg.className='avail no';msg.textContent='Slot full: '+cov+' covers booked, cap '+cap+' per 30 min.';return}
    var ids=tblSel.value==='auto'?autoAssign(r.party,d,start,r.dur,r.id):(conflict(tblSel.value,d,start,r.dur,r.id)||tbl(tblSel.value).seats<r.party?null:[tblSel.value]);
    if(!ids){msg.className='avail no';msg.textContent='That table is not free for '+r.party+' on '+dlabel(d)+' at '+fmt(start)+'.';return}
    newIds=ids;
    var dep=depositQuote(start,r.party,ids.length),was=r.dep?r.dep.amount:0;
    msg.className='avail ok';
    msg.textContent='Available: '+ids.join(' + ')+(dep!==was?' · deposit for this slot is SAR '+dep+' (was SAR '+was+')':'');
    drawTerms();
  }
  dateIn.onchange=check;timeSel.onchange=check;tblSel.onchange=check;
  check();
  openModal('Transfer '+r.name,[
    h('div',{style:'font-size:12px;color:var(--muted)'},'Currently '+dlabel(r.date)+' · '+fmt(r.start)+' · party of '+r.party+'. The booking keeps its history, notes and deposit.'),
    h('div',{class:'fg'},h('div',null,h('div',{class:'lbl'},'New date'),dateIn),h('div',null,h('div',{class:'lbl'},'New time'),timeSel),h('div',null,h('div',{class:'lbl'},'Table'),tblSel)),msg,termsBox],
  [h('button',{class:'btn',onclick:closeModal},'Cancel'),
   h('button',{class:'btn p',onclick:function(){
     check();if(!newIds)return;
     var needT=depositQuote(+timeSel.value,r.party,newIds.length)>0&&depPolicyFor(+timeSel.value).terms;
     if(needT&&!termsAcc){msg.className='avail no';msg.textContent='Guest must accept the deposit terms before the transfer.';return}
     var from=dlabel(r.date)+' '+fmt(r.start);
     r.date=dateIn.value;r.start=+timeSel.value;r.tables=newIds.slice();
     var newDep=depositQuote(r.start,r.party,newIds.length),oldDep=r.dep?r.dep.amount:0;
     if(newDep>0&&!r.dep)r.dep={amount:newDep,status:'required',method:null,waivedReason:null};
     else if(r.dep){
       var paid=r.dep.paid||0;
       r.dep.amount=newDep;
       if(newDep>paid){r.dep.status='required';rlog(r,'Paid SAR '+paid+', top-up due SAR '+(newDep-paid))}
       else{r.dep.status='collected';if(paid>newDep)rlog(r,'Refund due SAR '+(paid-newDep))}
       if(newDep===0&&r.dep.status==='required')r.dep=null;
     }
     if(needT&&r.dep)r.dep.terms={version:depPolicyFor(r.start).termsVersion||0,accepted:true,at:S.now};
     rlog(r,'Transferred from '+from+' to '+dlabel(r.date)+' '+fmt(r.start));
     log(r.name+' transferred to '+dlabel(r.date)+' '+fmt(r.start));
     var moved=r;closeModal();toast('Transferred to '+dlabel(r.date)+' '+fmt(r.start));render(true);
     msgModal({name:moved.name,phone:moved.phone,party:moved.party,time:dlabel(moved.date)+' '+fmt(moved.start)},function(k,t,ch){rlog(moved,'Message sent by '+(ch||'?')+': '+k);renderContent()},'Confirmation');
   }},'Confirm transfer')]);
}
function etaModal(r){
  var sel=h('select',{class:'in','aria-label':'Minutes late'},[10,15,20,30,45].map(function(m){return h('option',{value:m,selected:m===15},'Table held '+m+' min')}));
  openModal('Running late — '+r.name,[h('div',{style:'font-size:12px;color:var(--muted)'},'Booked '+fmt(r.start)+'. Choose how long the table is held; the guest gets a message with the time.'),sel],[
    h('button',{class:'btn',onclick:closeModal},'Cancel'),
    h('button',{class:'btn p',onclick:function(){
      var mins=+sel.value;r.lateEta=S.now+mins;rlog(r,'Running late, held until '+fmt(r.lateEta));log(r.name+' running late, held until '+fmt(r.lateEta));
      closeModal();
      msgModal({name:r.name,phone:r.phone,party:r.party,time:fmt(r.lateEta)},function(k,t,ch){rlog(r,'Message sent by '+(ch||'?')+': '+k+' to '+(ch==='email'?(r.email||S.guests[r.name.toLowerCase()]&&S.guests[r.name.toLowerCase()].email||''):(r.phone||'')));renderContent()},'Running late?');
      renderContent();
    }},'Set ETA and message guest')]);
}
function todayRow(r){
  var late=isLate(r),fl=flagsOf(r),acts=[];
  var stop=function(fn){return function(ev){ev.stopPropagation();fn()}};
  if(PENDING.indexOf(r.status)>=0&&r.status!=='arrived'){
    acts.push(h('button',{class:'btn sm p',onclick:stop(function(){setStatus(r,'arrived')})},'Arrived'));
    acts.push(h('button',{class:'btn sm',onclick:stop(function(){etaModal(r)})},'Running late'));
    acts.push(h('button',{class:'btn sm',onclick:stop(function(){transferModal(r)})},'Transfer'));
    acts.push(h('button',{class:'btn sm d',onclick:stop(function(){reasonModal(r,'cancelled','Cancel reservation',['Guest request','Duplicate','Restaurant closed','Other'])})},'Cancel'));
    if(late)acts.push(h('button',{class:'btn sm d',onclick:stop(function(){confirmModal('Mark no-show','Mark '+r.name+' as a no-show? The deposit follows the policy.','No-show',function(){cancelRes(r,'noshow','')},true)})},'No-show'));
  }
  if(r.status==='arrived')acts.push(h('button',{class:'btn sm p',onclick:stop(function(){seat(r)})},'Seat'));
  if(SEATED.indexOf(r.status)>=0||r.status==='left')acts.push(h('button',{class:'btn sm',onclick:stop(function(){openRes(r.id)})},'Open'));
  return h('div',{class:'qi'+(late?' late':'')+(r.tags.indexOf('VIP')>=0?' vip':''),style:'margin-bottom:8px;cursor:pointer',onclick:function(){openRes(r.id)}},
    h('div',{class:'qrow',style:'flex-wrap:wrap'},
      h('span',{class:'qtime',style:'min-width:64px'},fmt(r.start)),
      h('span',{style:'display:inline-flex;gap:3px'},fl.map(function(f){return h('span',{class:'badge',title:FLAG[f].l,style:'background:'+FLAG[f].c+';color:#000'},FLAG[f].g)})),
      h('span',{class:'qname'},r.name),
      h('span',{class:'qmeta',style:'margin:0'},r.party+' guests · '+(r.tables.join('+')||'no table')),
      badge(r.status),
      late?h('span',{class:'badge',style:'background:rgba(224,82,82,.15);color:var(--bad)'},'Late '+(S.now-r.start)+'m'):null,
      !late&&r.lateEta?h('span',{class:'badge',style:'background:rgba(91,156,246,.15);color:var(--info)'},'ETA '+fmt(r.lateEta)):null),
    tagsOfRes(r).length||r.request?h('div',{class:'qmeta'},tagsOfRes(r).map(tagChip),r.request?h('div',{style:'color:#8db6f7;margin-top:4px'},'✎ '+r.request):null):null,
    h('div',{class:'qact'},acts));
}
function renderToday(){
  var all=dayRes(TODAY).sort(function(a,b){return a.start-b.start});
  var tabs=[['all','All'],['upcoming','Upcoming'],['arrived','Arrived'],['seated','Seated'],['late','Late'],['done','Done'],['cancelled','Cancelled / no-show']];
  function inTab(r,t){
    if(t==='upcoming')return PENDING.indexOf(r.status)>=0&&r.status!=='arrived';
    if(t==='arrived')return r.status==='arrived';
    if(t==='seated')return SEATED.indexOf(r.status)>=0;
    if(t==='late')return isLate(r)||(!!r.lateEta&&PENDING.indexOf(r.status)>=0);
    if(t==='done')return r.status==='left';
    if(t==='cancelled')return r.status==='cancelled'||r.status==='noshow';
    return true;
  }
  var liveRs=all.filter(live);
  var cov=function(rs){return rs.reduce(function(a,r){return a+r.party},0)};
  var rs=all.filter(function(r){return inTab(r,S.todayTab)&&match(r)});
  return [
    h('div',{class:'toolbar',style:'flex-wrap:wrap;height:auto;padding:8px 14px;gap:8px'},
      h('div',{class:'tabs'},tabs.map(function(t){
        var n=all.filter(function(r){return inTab(r,t[0])}).length;
        return h('button',{class:'tab'+(S.todayTab===t[0]?' on':''),onclick:function(){S.todayTab=t[0];renderContent()}},t[1]+' '+n);
      })),
      h('div',{class:'sp'}),
      h('span',{class:'stat'},'Covers booked ',h('b',null,cov(liveRs))),
      h('span',{class:'stat'},'Arrived ',h('b',null,cov(all.filter(function(r){return r.status==='arrived'})))),
      h('span',{class:'stat'},'Seated ',h('b',null,cov(all.filter(function(r){return SEATED.indexOf(r.status)>=0})))),
      h('span',{class:'stat'},'Late ',h('b',null,all.filter(isLate).length))),
    h('div',{class:'scroll',style:'padding:12px'},rs.length?rs.map(todayRow):h('div',{class:'empty'},'No bookings in this list.'))
  ];
}
function tokenOf(r){
  if(!r.token)r.token=Math.random().toString(36).slice(2,10).toUpperCase();
  return r.token;
}
function restaurantCard(){
  var R2=S.restaurant;
  function field(label,key,ph,type){return h('div',null,h('div',{class:'lbl'},label),h('input',{class:'in',type:type||'text',value:R2[key]||'',placeholder:ph,'aria-label':label,onchange:function(){R2[key]=this.value.trim();toast('Saved')}}))}
  var logoPrev=h('img',{alt:'Restaurant logo',style:'width:64px;height:64px;object-fit:cover;border-radius:12px;border:1px solid var(--bdr2);background:var(--card)'});
  if(R2.logo)logoPrev.setAttribute('src',R2.logo);
  var logoIn=h('input',{type:'file',accept:'image/png,image/jpeg,image/webp','aria-label':'Restaurant logo',onchange:function(){var f=this.files&&this.files[0];if(!f)return;if(f.size>200000){toast('Logo must be under 200 KB');this.value='';return}var rd=new FileReader();rd.onload=function(){R2.logo=rd.result;renderContent()};rd.readAsDataURL(f)}});
  var prev=h('div',{style:'font-size:12px;border:1px solid var(--bdr2);border-radius:10px;padding:10px;white-space:pre-wrap;background:var(--card)'},welcomeText('Ahmed'));
  var welcome=h('textarea',{class:'in',rows:3,maxlength:400,'aria-label':'Welcome message',oninput:function(){R2.welcome=this.value;prev.textContent=welcomeText('Ahmed')}},R2.welcome);
  return h('div',{class:'card',style:'margin-top:14px'},h('h4',null,'Restaurant profile'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:10px'},'Guests and the booking page see these details. Complete them before you publish the booking link.'),
    h('div',{class:'row',style:'align-items:center;gap:12px;margin-bottom:10px'},logoPrev,h('div',null,h('div',{class:'lbl'},'Logo (PNG, JPG or WebP, under 200 KB)'),logoIn)),
    h('div',{class:'fg'},
      h('div',null,field('Restaurant name','name','Kilo Jeddah')),
      h('div',null,field('Email','email','bookings@restaurant.com','email')),
      h('div',{class:'full'},field('Address','address','Street, district, city')),
      h('div',null,field('Google Maps search','mapsQuery','e.g. Kilo Jeddah, Jeddah')),
      h('div',null,field('Phone (guests call this)','phone','+966 …','tel')),
      h('div',{class:'full'},h('div',{class:'lbl'},'Welcome message (use {r} for the restaurant name)'),welcome,prev)),
    h('div',{class:'row',style:'margin-top:10px;align-items:center'},h('button',{class:'btn p',onclick:sendWelcome},'Send welcome on WhatsApp'),
      h('span',{style:'font-size:11px;color:var(--muted)'},'Queued to the restaurant\'s WhatsApp. Sends once the WhatsApp Business account is connected.')));
}
function welcomeText(guest){
  var R2=S.restaurant;
  return (R2.welcome||'').replace(/\{r\}/g,R2.name||'your restaurant').replace(/\{n\}/g,guest||'');
}
function sendWelcome(){
  var R2=S.restaurant;
  if(!R2.name||!R2.phone){toast('Add the restaurant name and phone first');return}
  S.outbox=S.outbox||[];
  S.outbox.push({type:'welcome',to:R2.phone,text:welcomeText(''),status:'queued',at:S.now});
  log('Welcome message queued to '+R2.name+' on WhatsApp');
  toast('Welcome message queued');
  renderContent();
}
function bookingControlsCard(){
  var O=S.restaurant.online,R2=S.restaurant;
  var stSel=h('select',{class:'in','aria-label':'Online booking',onchange:function(){O.open=this.value==='open';toast(O.open?'Online booking is open':'Online booking is closed');renderContent()}},
    [h('option',{value:'open',selected:O.open},'Open: guests can book online'),h('option',{value:'closed',selected:!O.open},'Closed: no online bookings')]);
  var maxIn=h('input',{class:'in',type:'number',min:1,max:20,value:O.maxParty,'aria-label':'Largest party booked online',onchange:function(){O.maxParty=Math.max(1,Math.min(20,+this.value||1));toast('Limit saved');renderContent()}});
  var lm=h('textarea',{class:'in',rows:2,maxlength:240,'aria-label':'Large party message',oninput:function(){O.largeMsg=this.value}},O.largeMsg);
  var chSel=h('select',{class:'in','aria-label':'Contact method for large parties',onchange:function(){O.contact=this.value}},
    [['phone','Phone'],['email','Email'],['both','Phone and email']].map(function(x){return h('option',{value:x[0],selected:O.contact===x[0]},x[1])}));
  var ch=O.contact==='phone'?R2.phone:O.contact==='email'?R2.email:[R2.phone,R2.email].filter(Boolean).join(' · ');
  return h('div',{class:'card',style:'margin-top:14px'},h('h4',null,'Online booking controls'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:10px'},'Open or close online booking, and set the largest party that can book online. Larger parties see your message and contact details instead of the form.'),
    h('div',{class:'fg'},
      h('div',null,h('div',{class:'lbl'},'Status'),stSel),
      h('div',null,h('div',{class:'lbl'},'Largest party booked online'),maxIn),
      h('div',{class:'full'},h('div',{class:'lbl'},'Message for larger parties'),lm),
      h('div',null,h('div',{class:'lbl'},'Show guests'),chSel)),
    h('div',{class:'avail wn',style:'margin-top:10px'},'Guests will see: '+(O.open?'booking form up to '+O.maxParty+' guests. Above that: "'+O.largeMsg.replace('{max}',O.maxParty)+'" and '+(ch||'add your contact details first')+'.':'"Online booking is closed right now." and '+(ch||'add your contact details first')+'.')));
}
function copyText(val){
  var ta=h('textarea',{style:'position:fixed;left:-9999px;top:0'},val);
  document.body.appendChild(ta);ta.select();
  var ok=false;try{ok=document.execCommand('copy')}catch(e){ok=false}
  ta.remove();
  if(ok){toast('Copied. Paste it anywhere.');return}
  try{navigator.clipboard.writeText(val).then(function(){toast('Copied. Paste it anywhere.')},function(){toast('Select the text above and copy it')})}catch(e){toast('Select the text above and copy it')}
}
function widgetCard(){
  var R2=S.restaurant,link=R2.bookLinkBase+R2.slug;
  var snippet='<iframe src="'+R2.widgetBase+R2.slug+'" width="100%" height="720" style="border:0;max-width:520px" title="Book a table at '+R2.name+'"></iframe>';
  var box=function(label,hint,val){return h('div',{style:'margin-top:12px'},h('div',{class:'lbl'},label),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:4px'},hint),
    h('textarea',{class:'in',rows:2,readOnly:true,'aria-label':label,onclick:function(){this.select()}},val),
    h('button',{class:'btn sm',style:'margin-top:6px',onclick:function(){copyText(val)}},'Copy'))};
  return h('div',{class:'card',style:'margin-top:14px'},h('h4',null,'Booking link and widget'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:6px'},'Copy the link or the embed code and paste it where your guests are. The link and widget work only while online booking is open.'),
    box('Booking link',
      'Instagram: Edit profile → Website → paste this link. Also works in Google Business, WhatsApp, email signatures, posters (as a QR) and anywhere else a link fits. Instagram accepts one link in the bio unless you use a link page.',
      link),
    box('Website embed code',
      'For a website that accepts HTML (for example a site builder\'s "Embed" or "HTML" block). Instagram and most social apps do not accept embed code; use the booking link there.',
      snippet));
}
function openConfirmation(r){
  if(r.status!=='confirmed'){toast('Confirm the booking first. The QR code and link are sent only to confirmed guests.');return}
  var tok=tokenOf(r),link=S.restaurant.linkBase+tok,pol=depPolicyFor(r.start);
  var qrHolder=h('div',{style:'background:#fff;padding:8px;border-radius:10px;width:200px;max-width:100%'});
  var q=qrcode(0,'M');q.addData(link);q.make();
  var svgDoc=new DOMParser().parseFromString(q.createSvgTag({cellSize:4,margin:0,scalable:true}),'image/svg+xml');
  qrHolder.appendChild(document.importNode(svgDoc.documentElement,true));
  var terms=pol.terms?h('div',{class:'card',style:'margin-top:12px'},h('div',{class:'lbl'},'Dining terms · version '+(pol.termsVersion||0)),
      h('div',{style:'white-space:pre-wrap;font-size:12px;max-height:110px;overflow:auto'},pol.terms),
      h('div',{style:'font-size:11px;color:var(--muted);margin-top:6px'},r.dep&&r.dep.terms&&r.dep.terms.accepted?'Accepted by guest · version '+r.dep.terms.version:'Not accepted yet')):null;
  openModal('Guest confirmation — '+r.name,[
    h('div',{class:'row',style:'align-items:flex-start;gap:16px'},qrHolder,
      h('div',{style:'min-width:200px;flex:1'},h('div',{class:'lbl'},'Secret link code (do not read out)'),h('div',{class:'mono',style:'font-size:16px;letter-spacing:.1em'},tok),
        h('div',{class:'lbl',style:'margin-top:8px'},'Guest link'),h('div',{class:'mono',style:'font-size:11px;word-break:break-all'},link),
        h('div',{style:'font-size:11px;color:var(--muted);margin-top:8px'},'The QR code holds only this link. No name or phone is inside it.'))),
    h('div',{class:'card',style:'margin-top:12px'},
      h('div',{class:'grid g4'},[[dlabel(r.date),'Date'],[fmt(r.start),'Time'],[r.party,'Guests'],[fmtD(r.dur),'Dining time']].map(function(k){return h('div',null,h('div',{class:'lbl'},k[1]),h('div',{style:'font-weight:600'},String(k[0])))})),
      h('div',{style:'margin-top:10px'},h('div',{class:'lbl'},'Location'),h('div',null,S.restaurant.address||'Add the address in Settings → Restaurant details'),
        h('div',{style:'font-size:12px;color:var(--muted)'},S.restaurant.phone?'Phone '+S.restaurant.phone:''))),
    terms],
  [h('button',{class:'btn',onclick:closeModal},'Close'),
   h('button',{class:'btn p',onclick:function(){closeModal();msgModal({name:r.name,phone:r.phone,party:r.party,time:fmt(r.start),link:link},function(k,t,ch){rlog(r,'Confirmation sent: '+k);log('Confirmation link to '+r.name);renderContent()},'Reservation link')}},'Send link to guest')]);
}
var SCAN={stream:null,raf:0,busy:false};
function stopScan(){
  if(SCAN.raf){cancelAnimationFrame(SCAN.raf);SCAN.raf=0}
  if(SCAN.stream){SCAN.stream.getTracks().forEach(function(t){t.stop()});SCAN.stream=null}
}
function codeFromText(text){
  var t=String(text||'').trim(),m=t.match(/\/r\/([A-Za-z0-9_-]+)/);
  return (m?m[1]:t).toUpperCase();
}
function findByCode(code){
  if(!code)return null;
  var hit=S.res.filter(function(r){return r.token&&r.token.toUpperCase()===code});
  hit.sort(function(a,b){return (a.date===TODAY?0:1)-(b.date===TODAY?0:1)});
  return hit[0]||null;
}
function lookupCode(text,msgEl){
  var code=codeFromText(text),r=findByCode(code);
  function say(t,ok){if(msgEl){msgEl.textContent=t;msgEl.style.color=ok?'var(--ok)':'var(--bad)'}}
  if(!r){say('No booking matches this code.',false);return}
  if(r.status==='confirmed'){
    applyStatus(r,'arrived');
    say('Arrived: '+r.name+' · '+r.party+' guests'+(r.tables.length?' · '+r.tables.join('+'):''),true);
    stopScan();closeModal();openRes(r.id);toast(r.name+' has arrived');return;
  }
  if(r.status==='arrived'){say(r.name+' has already arrived.',true);stopScan();closeModal();openRes(r.id);return}
  if(SEATED.indexOf(r.status)>=0){say(r.name+' is already seated.',true);stopScan();closeModal();openRes(r.id);return}
  if(r.status==='left'){say(r.name+' has already completed this visit.',true);return}
  if(r.status==='cancelled'||r.status==='noshow'){say('This booking is '+(r.status==='noshow'?'a no-show':'cancelled')+'. Entry is not allowed.',false);return}
  say('This booking is not confirmed yet. Confirm it first.',false);
}
function openScan(){
  var msg=h('div',{class:'avail wn',role:'status',style:'margin-top:8px'},'Point the camera at the guest\'s QR code, or type the code.');
  var video=h('video',{playsinline:'',muted:'',style:'width:100%;max-height:300px;background:#000;border-radius:10px;display:none'});
  var canvas=h('canvas',{style:'display:none'});
  var input=h('input',{class:'in',placeholder:'Code from the QR (e.g. TV7K2Q9M)','aria-label':'Guest code',maxlength:60,onkeydown:function(e){if(e.key==='Enter')lookupCode(input.value,msg)}});
  function tick(){
    if(!SCAN.stream)return;
    if(video.readyState===video.HAVE_ENOUGH_DATA){
      canvas.width=video.videoWidth;canvas.height=video.videoHeight;
      var ctx=canvas.getContext('2d',{willReadFrequently:true});ctx.drawImage(video,0,0);
      var img=ctx.getImageData(0,0,canvas.width,canvas.height);
      var code=jsQR(img.data,img.width,img.height,{inversionAttempts:'dontInvert'});
      if(code&&code.data&&!SCAN.busy){SCAN.busy=true;lookupCode(code.data,msg);setTimeout(function(){SCAN.busy=false},1500)}
    }
    SCAN.raf=requestAnimationFrame(tick);
  }
  openModal('Scan guest QR',[video,canvas,msg,
    h('div',{class:'lbl'},'Or type the code'),h('div',{class:'row'},input,h('button',{class:'btn sm p',onclick:function(){lookupCode(input.value,msg)}},'Look up'))],
    [h('button',{class:'btn',onclick:closeModal},'Close')]);
  if(navigator.mediaDevices&&navigator.mediaDevices.getUserMedia){
    navigator.mediaDevices.getUserMedia({video:{facingMode:'environment'},audio:false}).then(function(stream){
      SCAN.stream=stream;video.srcObject=stream;video.style.display='block';
      video.play().catch(function(){});
      msg.textContent='Camera ready. Hold the QR code in view.';
      SCAN.raf=requestAnimationFrame(tick);
    }).catch(function(){msg.textContent='Camera is not available here. Type the code from the guest\'s QR instead.'});
  }else{msg.textContent='Camera is not available here. Type the code from the guest\'s QR instead.'}
}
function svcById(id){return S.services.filter(function(x){return x.id===id})[0]||S.services[0]}
function svcAt(m){return S.services.filter(function(x){return m>=x.start&&m<x.end})[0]||S.services[S.services.length-1]}
function dayMin(){return Math.min.apply(null,S.services.map(function(x){return x.start}))}
function dayMax(){return Math.max.apply(null,S.services.map(function(x){return x.end}))}
function coversOf(rs){return rs.reduce(function(a,r){return a+r.party},0)}
function renderReports(){
  var todayRes=dayRes(TODAY),live1=todayRes.filter(live);
  var upcoming=function(from,to){var out=[];for(var i=from;i<=to;i++)out=out.concat(dayRes(addDays(TODAY,i)).filter(live));return out};
  var stats=[[coversOf(live1),'Covers today'],[coversOf(live1.filter(function(r){return SEATED.indexOf(r.status)>=0})),'Seated now'],[coversOf(upcoming(1,1)),'Tomorrow'],[coversOf(upcoming(1,7)),'Next 7 days'],[coversOf(upcoming(1,14)),'Next 14 days']];
  var svcRows=S.services.map(function(svc){
    var rs=live1.filter(function(r){return svcAt(r.start).id===svc.id});
    var peak=0;for(var m=svc.start;m<svc.end;m+=30)peak=Math.max(peak,slotCovers(TODAY,m));
    var noshow=todayRes.filter(function(r){return r.status==='noshow'&&svcAt(r.start).id===svc.id}).length;
    return [svc.name+' '+fmtS(svc.start)+'–'+fmtS(svc.end),rs.length,coversOf(rs),coversOf(rs.filter(function(r){return SEATED.indexOf(r.status)>=0})),coversOf(rs.filter(function(r){return r.status==='left'})),noshow,peak+' / '+svc.cap+' ('+Math.round(peak/svc.cap*100)+'%)'];
  });
  var fwd=[];
  for(var i=0;i<14;i++){
    var d=addDays(TODAY,i),rs=dayRes(d).filter(live);
    fwd.push([dlabel(d)].concat(S.services.map(function(svc){return coversOf(rs.filter(function(r){return svcAt(r.start).id===svc.id}))})).concat([coversOf(rs),rs.length]));
  }
  function table(cols,rows){
    return h('table',{class:'dt'},h('thead',null,h('tr',null,cols.map(function(c){return h('th',null,c)}))),
      h('tbody',null,rows.map(function(r){return h('tr',null,r.map(function(c){return h('td',{class:'mono'},c)}))})));
  }
  return h('div',{class:'scroll',style:'padding:16px'},
    h('div',{class:'grid g4',style:'margin-bottom:14px'},stats.map(function(k){return h('div',{class:'card kpi'},h('div',{class:'v'},String(k[0])),h('div',{class:'k'},k[1]))})),
    h('div',{class:'card',style:'margin-bottom:14px'},h('h4',null,'Today by service'),table(['Service','Bookings','Booked covers','Seated covers','Completed covers','No-shows','Peak 30-min load'],svcRows)),
    h('div',{class:'card'},h('h4',null,'Covers forecast — next 14 days'),table(['Date'].concat(S.services.map(function(x){return x.name})).concat(['Total covers','Bookings']),fwd)));
}

function depModelSelect(obj,label){
  return h('div',null,h('div',{class:'lbl'},label),h('select',{class:'in','aria-label':label,onchange:function(){obj.model=this.value}},
    Object.keys(DEP_MODELS).map(function(k){return h('option',{value:k,selected:k===obj.model},DEP_MODELS[k])})));
}
function depNumber(obj,key,label,min){
  return h('div',null,h('div',{class:'lbl'},label),h('input',{class:'in',type:'number',min:min,value:obj[key],'aria-label':label,onchange:function(){obj[key]=Math.max(min,+this.value||0)}}));
}
function depOverride(d){
  var on=!!d.dep;
  return h('div',{class:'full',style:'margin-top:8px'},
    h('label',{style:'display:flex;gap:8px;align-items:center;font-size:12px'},h('input',{type:'checkbox',checked:on,onchange:function(){d.dep=this.checked?{model:'per_cover',amount:S.policy.amount,minParty:S.policy.minParty}:null;renderContent()}}),
      'Deposit for '+(d.name||'this service')+' differs from the restaurant default'),
    on?h('div',{class:'fg',style:'margin-top:8px'},depModelSelect(d.dep,'Deposit model'),depNumber(d.dep,'amount','Amount (SAR)',0),depNumber(d.dep,'minParty','Minimum party',1)):null);
}
function depositPolicyCard(){
  var pol=S.policy;
  return h('div',{class:'card',style:'margin-top:14px'},h('h4',null,'Deposit & cancellation — restaurant default'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:10px'},'Choose how this restaurant charges deposits. Some restaurants charge per guest, some per table, some one fixed amount for an event. Set a different rule for any service above.'),
    h('div',{class:'fg'},
      depModelSelect(pol,'Deposit model'),
      depNumber(pol,'amount','Amount (SAR)',0),
      depNumber(pol,'minParty','Deposit applies from party size',1),
      depNumber(pol,'refundHours','Full refund if cancelled at least (hours before)',0),
      h('div',null,h('div',{class:'lbl'},'No-show'),h('select',{class:'in','aria-label':'No-show deposit',onchange:function(){pol.forfeitNoShow=this.value==='forfeit'}},
        [['forfeit','Forfeit the deposit'],['refund','Refund the deposit']].map(function(x){return h('option',{value:x[0],selected:(x[0]==='forfeit')===pol.forfeitNoShow},x[1])})))),
    h('div',{style:'margin-top:12px'},h('div',{class:'lbl'},'Deposit terms & conditions (shown to guests at booking; saving creates a new version)'),
      h('textarea',{class:'in',rows:4,maxlength:1200,'aria-label':'Deposit terms',placeholder:'e.g. The deposit is deducted from your bill. Cancellations at least 48 hours before the visit are refunded in full…',onchange:function(){
        var v=this.value.trim();if(v!==(pol.terms||'')){pol.terms=v;pol.termsVersion=(pol.termsVersion||0)+1;toast('Terms saved as version '+pol.termsVersion)}}},pol.terms||'')),
    h('div',{style:'font-size:11px;color:var(--muted);margin-top:8px'},'Per cover = amount × guests. Per table = amount × tables used. Fixed = one amount per booking. Changes apply to new bookings.'));
}

function renderSettings(){
  var draft=S.services.map(function(x){return {id:x.id,name:x.name,start:x.start,end:x.end,step:x.step,cap:x.cap,dep:x.dep?Object.assign({},x.dep):null}});
  var err=h('div',{class:'ferr'});
  var rows=h('div',null);
  function toMin(hm){var p=String(hm||'').split(':');return p.length===2?(+p[0])*60+(+p[1]):NaN}
  function drawRows(){
    rows.replaceChildren();
    draft.forEach(function(d,i){
      rows.appendChild(h('div',{class:'card',style:'margin-bottom:10px'},h('div',{class:'fg'},
        h('div',null,h('div',{class:'lbl'},'Service name'),h('input',{class:'in',value:d.name,maxlength:20,'aria-label':'Service name',oninput:function(){d.name=this.value}})),
        h('div',null,h('div',{class:'lbl'},'Slot interval'),h('select',{class:'in','aria-label':'Slot interval',onchange:function(){d.step=+this.value}},[15,30,60].map(function(x){return h('option',{value:x,selected:x===d.step},x+' min')}))),
        h('div',null,h('div',{class:'lbl'},'First seating'),h('input',{class:'in',type:'time',value:hhmm(d.start),'aria-label':'First seating',onchange:function(){d.start=toMin(this.value)}})),
        h('div',null,h('div',{class:'lbl'},'Last seating (ends)'),h('input',{class:'in',type:'time',value:hhmm(d.end),'aria-label':'Last seating',onchange:function(){d.end=toMin(this.value)}})),
        h('div',null,h('div',{class:'lbl'},'Max covers per 30 min'),h('input',{class:'in',type:'number',min:1,max:200,value:d.cap,'aria-label':'Covers per 30 min',onchange:function(){d.cap=Math.max(1,+this.value||1)}})),
        depOverride(d),
        h('div',{class:'row',style:'align-items:flex-end'},draft.length>1?h('button',{class:'btn sm d',onclick:function(){draft.splice(i,1);drawRows()}},'Remove'):null))));
    });
  }
  function save(){
    err.textContent='';
    var names=[];
    for(var i=0;i<draft.length;i++){
      var d=draft[i],nm=d.name.trim();
      if(!nm){err.textContent='Every service needs a name.';return}
      if(names.indexOf(nm.toLowerCase())>=0){err.textContent='Service names must be unique ('+nm+').';return}
      names.push(nm.toLowerCase());
      if(isNaN(d.start)||isNaN(d.end)){err.textContent=nm+': enter both times.';return}
      if(d.start<0||d.end>1439||d.start>=d.end){err.textContent=nm+': the first seating must be before the last seating, within the day.';return}
      d.name=nm;
    }
    var sorted=draft.slice().sort(function(a,b){return a.start-b.start});
    for(var j=1;j<sorted.length;j++){
      if(sorted[j].start<sorted[j-1].end){err.textContent=sorted[j-1].name+' and '+sorted[j].name+' overlap. Adjust the times.';return}
    }
    S.services=sorted;
    if(!S.services.some(function(x){return x.id===S.shift}))S.shift=S.services[0].id;
    toast('Service times saved');
    render(true);
  }
  drawRows();
  return h('div',{class:'scroll',style:'padding:16px;max-width:900px'},
    h('h4',{style:'margin-bottom:6px'},'Service periods'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:12px'},'Each service sets the time slots for bookings, the timeline, pacing and the time slider. Changes apply to new bookings; existing bookings keep their times.'),
    rows,err,
    h('div',{class:'row'},
      h('button',{class:'btn',onclick:function(){draft.push({id:'svc'+Date.now(),name:'Brunch',start:660,end:840,step:30,cap:20});drawRows()}},'+ Add service'),
      h('button',{class:'btn p',onclick:save},'Save services')),
    depositPolicyCard(),rulesCard(),restaurantCard(),bookingControlsCard(),widgetCard());
}

function floorTables(){return S.tables.filter(function(t){return (t.floor||'ground')===S.curFloor})}
function joinable(a,b){
  if(!a||!b||a.id===b.id||(a.floor||'ground')!==(b.floor||'ground'))return false;
  return S.joins.some(function(p){return (p[0]===a.id&&p[1]===b.id)||(p[0]===b.id&&p[1]===a.id)});
}
function nextTableId(){
  var n=0;S.tables.forEach(function(t){var k=parseInt(String(t.id).replace(/\D/g,''),10);if(k>n)n=k});
  return 'T'+(n+1);
}
var DES={sel:null,drag:null,undo:[],redo:[],zoom:1,tool:null};
function isSeat(t){return (t.kind||'table')==='table'}
function cloneLayout(){return {tables:S.tables.map(function(t){return Object.assign({},t)}),joins:S.joins.map(function(p){return p.slice()}),floors:S.floors.map(function(f){return Object.assign({},f)})}}
function pushUndo(){DES.undo.push(cloneLayout());if(DES.undo.length>60)DES.undo.shift();DES.redo=[]}
function applyLayout(snap){S.tables=snap.tables.map(function(t){return Object.assign({},t)});S.joins=snap.joins.map(function(p){return p.slice()});S.floors=snap.floors.map(function(f){return Object.assign({},f)});if(DES.sel&&!tbl(DES.sel))DES.sel=null}
function undoLayout(){if(!DES.undo.length)return;DES.redo.push(cloneLayout());applyLayout(DES.undo.pop());renderContent()}
function redoLayout(){if(!DES.redo.length)return;DES.undo.push(cloneLayout());applyLayout(DES.redo.pop());renderContent()}
function tableRadius(t){return t.seats<=2?18:t.seats<=4?21:t.seats<=6?25:28}
function itemSize(t){var w=t.w||(t.seats<=4?56:88),hh=t.h||(t.shape==='square'?w:44);if(t.kind==='element'){w=t.w||60;hh=t.h||40}return {w:w,h:hh}}
function seatPoints(t){
  var n=isSeat(t)?Math.max(0,t.seats):0,pts=[];
  if(t.shape==='round'){var r=tableRadius(t)+7;for(var i=0;i<n;i++){var ang=Math.PI*2*i/n-Math.PI/2;pts.push([r*Math.cos(ang),r*Math.sin(ang)])}return pts}
  var sz=itemSize(t),top=Math.ceil(n/2),bot=Math.floor(n/2);
  function row(count,y){for(var k=0;k<count;k++){var x=count===1?0:(-sz.w/2+8)+(sz.w-16)*k/(count-1);pts.push([x,y])}}
  row(top,-sz.h/2-8);row(bot,sz.h/2+8);
  return pts;
}
var ITEM_TYPES=[
  {key:'round',label:'Round table',kind:'table',shape:'round'},
  {key:'square',label:'Square table',kind:'table',shape:'square'},
  {key:'rect',label:'Rectangular table',kind:'table',shape:'rect'},
  {key:'booth',label:'Booth',kind:'table',shape:'booth'},
  {key:'sofa',label:'Sofa / lounge',kind:'table',shape:'sofa'},
  {key:'bar',label:'Bar counter',kind:'table',shape:'bar'},
  {key:'reception',label:'Reception desk',kind:'element',shape:'reception'},
  {key:'entrance',label:'Entrance',kind:'element',shape:'entrance'},
  {key:'exit',label:'Exit',kind:'element',shape:'exit'},
  {key:'kitchen',label:'Kitchen',kind:'element',shape:'kitchen'},
  {key:'restroom',label:'Restrooms',kind:'element',shape:'restroom'},
  {key:'pillar',label:'Pillar / column',kind:'element',shape:'pillar'},
  {key:'wall',label:'Wall / partition',kind:'element',shape:'wall'},
  {key:'window',label:'Window',kind:'element',shape:'window'}
];
function typeOf(t){return ITEM_TYPES.filter(function(x){return x.shape===t.shape})[0]||ITEM_TYPES[0]}
function iconSvg(shape,size){
  var s=sv('svg',{viewBox:'-30 -30 60 60',width:size||44,height:size||44,'aria-hidden':'true'});
  var st={fill:'#1f1d1a',stroke:'#C9973F','stroke-width':2};
  function seats(n,r){for(var i=0;i<n;i++){var a=Math.PI*2*i/n-Math.PI/2;s.appendChild(sv('circle',{cx:(r+6)*Math.cos(a),cy:(r+6)*Math.sin(a),r:2.4,fill:'#8a847d'}))}}
  if(shape==='round'){s.appendChild(sv('circle',Object.assign({cx:0,cy:0,r:14},st)));seats(4,14)}
  else if(shape==='square'){s.appendChild(sv('rect',Object.assign({x:-13,y:-13,width:26,height:26,rx:3},st)));seats(4,14)}
  else if(shape==='rect'){s.appendChild(sv('rect',Object.assign({x:-22,y:-11,width:44,height:22,rx:3},st)));[-14,-4,6,16].forEach(function(x){s.appendChild(sv('circle',{cx:x,cy:-17,r:2.4,fill:'#8a847d'}));s.appendChild(sv('circle',{cx:x,cy:17,r:2.4,fill:'#8a847d'}))})}
  else if(shape==='booth'){s.appendChild(sv('path',Object.assign({d:'M-22 -18 H22 V14 H-22 Z'},st,{'stroke-linejoin':'round'})));s.appendChild(sv('rect',{x:-22,y:-18,width:44,height:8,rx:2,fill:'#8a6420'}));s.appendChild(sv('rect',{x:-22,y:6,width:44,height:8,rx:2,fill:'#8a6420'}))}
  else if(shape==='sofa'){s.appendChild(sv('rect',Object.assign({x:-22,y:-12,width:44,height:24,rx:10},st)));s.appendChild(sv('rect',{x:-22,y:-16,width:44,height:6,rx:3,fill:'#8a6420'}))}
  else if(shape==='bar'){s.appendChild(sv('rect',Object.assign({x:-24,y:-8,width:48,height:16,rx:3},st)));[-16,-6,4,14].forEach(function(x){s.appendChild(sv('circle',{cx:x,cy:16,r:3,fill:'#8a847d'}))})}
  else if(shape==='reception'){s.appendChild(sv('rect',{x:-20,y:-9,width:40,height:18,rx:3,fill:'#2a2a2a',stroke:'#7a7570','stroke-width':2}));s.appendChild(sv('text',{x:0,y:4,'text-anchor':'middle',fill:'#bdb6ab','font-size':'8'})).textContent='DESK'}
  else if(shape==='entrance'){s.appendChild(sv('path',{d:'M-14 14 V-4 A14 14 0 0 1 14 -4 V14',fill:'none',stroke:'#3DB87A','stroke-width':2.5}));s.appendChild(sv('line',{x1:-18,y1:14,x2:18,y2:14,stroke:'#3DB87A','stroke-width':2.5}))}
  else if(shape==='exit'){s.appendChild(sv('rect',{x:-14,y:-14,width:28,height:28,fill:'none',stroke:'#E05252','stroke-width':2.5,rx:3}));s.appendChild(sv('text',{x:0,y:4,'text-anchor':'middle',fill:'#E05252','font-size':'9','font-weight':'700'})).textContent='EXIT'}
  else if(shape==='kitchen'){s.appendChild(sv('rect',{x:-22,y:-16,width:44,height:32,rx:3,fill:'#2a2a2a',stroke:'#7a7570','stroke-width':2}));s.appendChild(sv('text',{x:0,y:4,'text-anchor':'middle',fill:'#bdb6ab','font-size':'9'})).textContent='KITCHEN'}
  else if(shape==='restroom'){s.appendChild(sv('rect',{x:-16,y:-16,width:32,height:32,rx:3,fill:'#2a2a2a',stroke:'#7a7570','stroke-width':2}));s.appendChild(sv('text',{x:0,y:4,'text-anchor':'middle',fill:'#bdb6ab','font-size':'8'})).textContent='WC'}
  else if(shape==='pillar'){s.appendChild(sv('circle',{cx:0,cy:0,r:9,fill:'#55504b',stroke:'#7a7570','stroke-width':2}))}
  else if(shape==='wall'){s.appendChild(sv('line',{x1:-26,y1:0,x2:26,y2:0,stroke:'#9a948b','stroke-width':6,'stroke-linecap':'round'}))}
  else if(shape==='window'){s.appendChild(sv('rect',{x:-22,y:-6,width:44,height:12,fill:'none',stroke:'#5B9CF6','stroke-width':2}));s.appendChild(sv('line',{x1:-22,y1:0,x2:22,y2:0,stroke:'#5B9CF6'}))}
  return s;
}
function drawLayoutCanvas(){
  var box=DES.box;if(!box)return;
  var vw=900/DES.zoom,vh=520/DES.zoom,vx=(900-vw)/2,vy=(520-vh)/2;
  var svg=sv('svg',{viewBox:vx+' '+vy+' '+vw+' '+vh,width:'100%',style:'background:#0e0e0e;border:1px solid var(--bdr2);border-radius:10px;touch-action:none;max-height:520px;display:block'});
  for(var gx=0;gx<=900;gx+=30)svg.appendChild(sv('line',{x1:gx,y1:0,x2:gx,y2:520,stroke:'#181818'}));
  for(var gy=0;gy<=520;gy+=30)svg.appendChild(sv('line',{x1:0,y1:gy,x2:900,y2:gy,stroke:'#181818'}));
  S.tables.filter(function(t){return (t.floor||'ground')===S.curFloor}).forEach(function(t){
    var sel=DES.sel===t.id;
    var g=sv('g',{'data-id':t.id,transform:'translate('+t.x+','+t.y+') rotate('+(t.rot||0)+')',style:t.locked?'cursor:not-allowed':'cursor:move'});
    var sz=itemSize(t),stroke=sel?'#E8B55A':'#C9973F',sw=sel?3:2,st={fill:'#1f1d1a',stroke:stroke,'stroke-width':sw};
    var sh=t.shape;
    if(sh==='round')g.appendChild(sv('circle',Object.assign({r:tableRadius(t)},st)));
    else if(sh==='booth'){g.appendChild(sv('rect',Object.assign({x:-sz.w/2,y:-sz.h/2,width:sz.w,height:sz.h,rx:6},st)));g.appendChild(sv('rect',{x:-sz.w/2,y:-sz.h/2,width:sz.w,height:8,rx:2,fill:'#8a6420'}))}
    else if(sh==='sofa'){g.appendChild(sv('rect',Object.assign({x:-sz.w/2,y:-sz.h/2,width:sz.w,height:sz.h,rx:14},st)))}
    else if(sh==='bar'){g.appendChild(sv('rect',Object.assign({x:-sz.w/2,y:-sz.h/2,width:sz.w,height:sz.h,rx:3,fill:'#2a1f14'},st)))}
    else if(isSeat(t)){g.appendChild(sv('rect',Object.assign({x:-sz.w/2,y:-sz.h/2,width:sz.w,height:sz.h,rx:6},st)))}
    else{var ic=iconSvg(sh,Math.max(sz.w,sz.h));ic.setAttribute('x',-(Math.max(sz.w,sz.h)/2));ic.setAttribute('y',-(Math.max(sz.w,sz.h)/2));ic.setAttribute('width',Math.max(sz.w,sz.h));ic.setAttribute('height',Math.max(sz.w,sz.h));ic.setAttribute('viewBox','-30 -30 60 60');g.appendChild(ic)}
    seatPoints(t).forEach(function(p){g.appendChild(sv('circle',{cx:p[0],cy:p[1],r:3,fill:'#7a7570'}))});
    if(isSeat(t)){var lab=sv('text',{x:0,y:4,'text-anchor':'middle',fill:'#F0EBE0','font-size':'12','font-weight':'700','font-family':'Space Grotesk'});lab.textContent=t.id;g.appendChild(lab);
      var cap=sv('text',{x:0,y:17,'text-anchor':'middle',fill:'#9a948b','font-size':'9'});cap.textContent=(t.minSeats&&t.minSeats!==t.seats?t.minSeats+'–':'')+t.seats+' covers'+(t.locked?' · locked':'');g.appendChild(cap)}
    else{var el=sv('text',{x:0,y:sz.h/2+12,'text-anchor':'middle',fill:'#9a948b','font-size':'9'});el.textContent=t.id;g.appendChild(el)}
    g.addEventListener('pointerdown',function(e){
      if(DES.tool){e.stopPropagation();e.preventDefault();var pp=svgPoint(svg,e);placeItem(DES.tool,Math.round(pp.x/10)*10,Math.round(pp.y/10)*10);return}
      e.stopPropagation();DES.sel=t.id;
      if(t.locked){drawLayoutCanvas();return}
      pushUndo();DES.drag={t:t,moved:false,start:svgPoint(svg,e)};
      e.preventDefault();
    });
    svg.appendChild(g);
  });
  svg.addEventListener('pointermove',function(e){
    if(!DES.drag)return;
    var p=svgPoint(svg,e),d=DES.drag,nx=Math.round((d.t.x+(p.x-d.start.x))/10)*10,ny=Math.round((d.t.y+(p.y-d.start.y))/10)*10;
    nx=Math.max(20,Math.min(880,nx));ny=Math.max(20,Math.min(500,ny));
    if(nx!==d.t.x||ny!==d.t.y){d.t.x=nx;d.t.y=ny;d.moved=true;d.start=p;var el=svg.querySelector('g[data-id="'+d.t.id+'"]');if(el)el.setAttribute('transform','translate('+nx+','+ny+') rotate('+(d.t.rot||0)+')')}
  });
  function endDrag(){if(DES.drag){var moved=DES.drag.moved;if(!moved)DES.undo.pop();DES.drag=null;if(moved)drawLayoutCanvas();renderInspector()}}
  svg.addEventListener('pointerup',endDrag);svg.addEventListener('pointerleave',endDrag);
  svg.addEventListener('pointerdown',function(e){
    if(DES.tool){var p=svgPoint(svg,e);placeItem(DES.tool,Math.round(p.x/10)*10,Math.round(p.y/10)*10);return}
    if(e.target===svg){DES.sel=null;drawLayoutCanvas();renderInspector()}
  });
  box.replaceChildren(svg);
}
function svgPoint(svg,e){var pt=svg.createSVGPoint();pt.x=e.clientX;pt.y=e.clientY;var m=svg.getScreenCTM();var q=m?pt.matrixTransform(m.inverse()):pt;return {x:q.x,y:q.y}}
function placeItem(key,x,y){
  var type=ITEM_TYPES.filter(function(t){return t.key===key})[0];if(!type)return;
  pushUndo();
  var id=type.kind==='table'?nextTableId():(type.key.charAt(0).toUpperCase()+type.key.slice(1)+(S.tables.filter(function(t){return t.shape===type.shape}).length+1));
  var t={id:id,x:Math.min(880,Math.max(20,x)),y:Math.min(500,Math.max(20,y)),r:0,seats:type.kind==='table'?4:0,minSeats:type.kind==='table'?2:0,section:S.sections[0],view:'',server:S.tables[0]?S.tables[0].server:'s1',blocked:false,dirty:false,shape:type.shape,kind:type.kind,floor:S.curFloor,rot:0,locked:false,desc:''};
  t.r=type.kind==='table'?tableRadius(t):14;
  if(type.kind==='element'){t.w=60;t.h=40}
  if(type.shape==='bar'){t.seats=6;t.minSeats=1;t.w=110;t.h=30}
  if(type.shape==='rect'){t.w=t.seats<=4?56:88;t.h=44}
  if(type.shape==='square'){t.w=56;t.h=56}
  if(type.shape==='booth'){t.w=88;t.h=44;t.seats=4;t.minSeats=2}
  if(type.shape==='sofa'){t.w=96;t.h=36;t.seats=3;t.minSeats=1}
  S.tables.push(t);DES.sel=id;
  DES.tool=null;
  drawLayoutCanvas();renderInspector();
  openItemConfig(t,function(){S.tables=S.tables.filter(function(x){return x!==t});DES.undo.pop();DES.sel=null;drawLayoutCanvas();renderInspector()});
}
function openItemConfig(t,onCancel){
  var seat=isSeat(t);
  var name=h('input',{class:'in',value:t.id,maxlength:12,'aria-label':'Name'});
  var min=h('input',{class:'in',type:'number',min:1,max:40,value:t.minSeats||1,'aria-label':'Minimum covers'});
  var max=h('input',{class:'in',type:'number',min:1,max:40,value:t.seats,'aria-label':'Maximum covers'});
  var sec=h('select',{class:'in','aria-label':'Section'},S.sections.map(function(x){return h('option',{value:x,selected:x===t.section},x)}));
  var desc=h('textarea',{class:'in',rows:2,maxlength:200,'aria-label':'Description'},t.desc||'');
  var err=h('div',{class:'ferr'});
  openModal((seat?'Table ':'Item ')+t.id+' · '+typeOf(t).label,[
    h('div',{class:'fg'},h('div',null,h('div',{class:'lbl'},'Name'),name),h('div',null,h('div',{class:'lbl'},'Section'),sec),
      seat?h('div',null,h('div',{class:'lbl'},'Minimum covers'),min):null,seat?h('div',null,h('div',{class:'lbl'},'Maximum covers'),max):null,
      h('div',{class:'full'},h('div',{class:'lbl'},'Description (optional)'),desc)),err],
  [h('button',{class:'btn',onclick:function(){closeModal();onCancel&&onCancel()}},'Cancel'),
   h('button',{class:'btn p',onclick:function(){
     var nm=name.value.trim().toUpperCase(),mn=+min.value,mx=+max.value;
     if(!nm){err.textContent='Enter a name.';return}
     if(S.tables.some(function(x){return x!==t&&x.id===nm})){err.textContent='That name is already used.';return}
     if(seat&&(!(mn>=1)||!(mx>=mn)||mx>40)){err.textContent='Minimum must be at least 1, and maximum must be at least the minimum (up to 40).';return}
     var oldId=t.id;
     t.id=nm;t.section=sec.value;t.desc=desc.value.trim();
     if(oldId!==nm)S.joins=S.joins.map(function(p){return p.map(function(x){return x===oldId?nm:x})});
     if(seat){t.minSeats=mn;t.seats=mx;t.r=tableRadius(t)}
     DES.sel=nm;closeModal();drawLayoutCanvas();renderInspector();toast((seat?'Table ':'Item ')+nm+' saved');
   }},'Save')]);
}
function renderInspector(){
  var box=DES.insp;if(!box)return;
  box.replaceChildren();
  var t=S.tables.filter(function(x){return x.id===DES.sel&&(x.floor||'ground')===S.curFloor})[0];
  if(!t){box.appendChild(h('div',{class:'empty'},'Select a table or item on the plan to edit it. Choose an icon on the left, then click the plan to place it.'));return}
  var seat=isSeat(t);
  box.appendChild(h('div',{class:'lbl'},'Selected'));
  box.appendChild(h('div',{style:'font-weight:700;font-size:15px'},t.id+' · '+typeOf(t).label));
  box.appendChild(h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:8px'},seat?((t.minSeats||1)+' to '+t.seats+' covers · '+t.section):t.section));
  if(t.desc)box.appendChild(h('div',{style:'font-size:12px;margin-bottom:8px'},t.desc));
  box.appendChild(h('div',{class:'row'},
    h('button',{class:'btn sm',onclick:function(){openItemConfig(t)}},'Edit details'),
    h('button',{class:'btn sm',onclick:function(){pushUndo();t.rot=((t.rot||0)+90)%180;drawLayoutCanvas();renderInspector()}},'Rotate'),
    h('button',{class:'btn sm',onclick:function(){pushUndo();t.locked=!t.locked;drawLayoutCanvas();renderInspector()}},t.locked?'Unlock':'Lock'),
    h('button',{class:'btn sm',onclick:function(){var c=Object.assign({},t);pushUndo();c.id=nextTableId();c.x=Math.min(860,t.x+40);c.y=Math.min(480,t.y+40);S.tables.push(c);DES.sel=c.id;drawLayoutCanvas();renderInspector()}},'Duplicate'),
    h('button',{class:'btn sm d',onclick:function(){if(S.res.some(function(r){return r.tables.indexOf(t.id)>=0&&PENDING.concat(SEATED).indexOf(r.status)>=0})){toast('This table has active bookings. Move them first.');return}pushUndo();S.tables=S.tables.filter(function(x){return x!==t});S.joins=S.joins.filter(function(p){return p[0]!==t.id&&p[1]!==t.id});DES.sel=null;drawLayoutCanvas();renderInspector()}},'Delete')));
}
function layoutPalette(){
  return h('div',{class:'lay-pal',style:'display:grid;grid-template-columns:repeat(auto-fill,minmax(112px,1fr));gap:8px'},ITEM_TYPES.map(function(tp){
    var on=DES.tool===tp.key;
    return h('button',{class:'pk'+(on?' on':''),type:'button','aria-pressed':on?'true':'false',title:tp.label,style:'display:flex;flex-direction:column;align-items:center;gap:4px;padding:8px 4px',onclick:function(){DES.tool=on?null:tp.key;DES.sel=null;renderContent()}},
      iconSvg(tp.shape,36),h('span',{style:'font-size:11px;text-align:center'},tp.label));
  }));
}
function renderLayout(){
  var floorSel=h('select',{class:'in','aria-label':'Floor',style:'max-width:200px',onchange:function(){S.curFloor=this.value;DES.sel=null;renderContent()}},S.floors.map(function(f){return h('option',{value:f.id,selected:f.id===S.curFloor},f.name)}));
  var addFloor=h('input',{class:'in',placeholder:'New floor name',maxlength:30,'aria-label':'New floor name',style:'max-width:180px'});
  var toolHint=DES.tool?h('div',{class:'avail wn',style:'margin-top:8px'},'Click the plan to place: '+(ITEM_TYPES.filter(function(x){return x.key===DES.tool})[0]||{label:''}).label+'. Click the icon again to stop.'):h('div',{class:'muted',style:'font-size:12px;margin-top:8px'},'Choose an icon, then click the plan. Drag placed items to move them.');
  var zoomRow=h('div',{class:'row',style:'align-items:center;margin-top:8px'},
    h('button',{class:'btn sm',onclick:function(){DES.zoom=Math.max(0.6,DES.zoom-0.2);drawLayoutCanvas()}},'−'),
    h('span',{class:'mono',style:'font-size:12px'},Math.round(DES.zoom*100)+'%'),
    h('button',{class:'btn sm',onclick:function(){DES.zoom=Math.min(2,DES.zoom+0.2);drawLayoutCanvas()}},'+'),
    h('button',{class:'btn sm',onclick:undoLayout},'Undo'),h('button',{class:'btn sm',onclick:redoLayout},'Redo'));
  var floorRow=h('div',{class:'row',style:'align-items:center'},h('span',{class:'lbl',style:'margin:0'},'Floor'),floorSel,
    h('input',{class:'in',placeholder:'New floor name',maxlength:30,'aria-label':'New floor name',style:'max-width:180px',id:'newFloorName'}),
    h('button',{class:'btn sm p',onclick:function(){var v=document.getElementById('newFloorName').value.trim();if(!v){toast('Enter a floor name');return}var id='f'+Date.now();S.floors.push({id:id,name:v});S.curFloor=id;DES.sel=null;toast('Floor added: '+v);renderContent()}},'Add floor'),
    h('button',{class:'btn sm d',onclick:function(){var f=S.floors.filter(function(x){return x.id===S.curFloor})[0];if(S.floors.length<2){toast('Keep at least one floor');return}if(S.tables.some(function(t){return (t.floor||'ground')===S.curFloor})){toast('Move or delete this floor\'s tables first');return}S.floors=S.floors.filter(function(x){return x!==f});S.curFloor=S.floors[0].id;renderContent()}},'Delete floor'));
  var canvasBox=h('div',{style:'overflow:auto;margin-top:10px'});
  DES.box=canvasBox;
  DES.insp=h('div',{class:'card',style:'margin-top:12px;max-width:560px'});
  var joinList=h('div',null,S.joins.filter(function(p){return S.tables.some(function(t){return t.id===p[0]&&(t.floor||'ground')===S.curFloor})}).map(function(p){
    return h('div',{class:'logi',style:'align-items:center'},h('span',{style:'flex:1'},p[0]+' + '+p[1]),h('button',{class:'btn sm d',onclick:function(){pushUndo();S.joins.splice(S.joins.indexOf(p),1);renderContent()}},'Remove'));
  }));
  var seatTables=S.tables.filter(function(t){return isSeat(t)&&(t.floor||'ground')===S.curFloor});
  var pairA=h('select',{class:'in','aria-label':'First table'},seatTables.map(function(t){return h('option',{value:t.id},t.id+' · '+t.seats+' covers')}));
  var pairB=h('select',{class:'in','aria-label':'Second table'},seatTables.map(function(t){return h('option',{value:t.id},t.id+' · '+t.seats+' covers')}));
  var joinBox=h('div',{class:'card',style:'margin-top:14px'},h('h4',null,'Tables that can be joined'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:8px'},'Only tables that sit physically next to each other should be joined. The system joins only the pairs listed here.'),
    h('div',{class:'row',style:'align-items:center'},pairA,h('span',null,'+'),pairB,h('button',{class:'btn sm p',onclick:function(){var a=pairA.value,b=pairB.value;if(!a||!b||a===b){toast('Choose two different tables');return}if(S.joins.some(function(p){return (p[0]===a&&p[1]===b)||(p[0]===b&&p[1]===a)})){toast('Already allowed');return}pushUndo();S.joins.push([a,b]);renderContent()}},'Allow joining')),
    joinList);
  renderInspectorSoon();
  var main=h('div',null,
    h('div',{class:'lbl'},'Icons: choose one, then click the plan'),layoutPalette(),toolHint,
    zoomRow,canvasBox,
    DES.insp);
  return h('div',{class:'scroll',style:'padding:16px'},
    h('h4',{style:'margin-bottom:6px'},'Floor plan'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:10px'},'Lay out the restaurant as it is. Choose an icon, click the plan to place it, then set its name and minimum and maximum covers.'),
    floorRow,main,joinBox);
}
function renderInspectorSoon(){setTimeout(function(){drawLayoutCanvas();renderInspector()},0)}
function cycleRail(){S.rail=S.rail==='hid'?'ic':S.rail==='ic'?'full':'hid';render()}
function renderRail(){
  var items=[['today','Today','☀'],['floor','Floor','▦'],['timeline','Timeline','≡'],['list','Reservations','✎'],['guests','Guests','◉'],['pacing','Pacing','▮'],['servers','Servers','✚'],['reports','Covers','∑'],['layout','Floor plan','▣'],['printers','Printers','⎙'],['settings','Services','⚙']];
  var el=$('rail');
  el.className=S.rail==='hid'?'hid':S.rail==='full'?'full':'ic';
  put(el,items.map(function(v){
    return h('button',{class:'rl'+(S.view===v[0]?' on':''),title:v[1],'aria-label':v[1],onclick:function(){S.view=v[0];render(true);if(v[0]==='printers')loadPrinters()}},h('span',{class:'ri','aria-hidden':'true'},v[2]),h('span',{class:'rt'},v[1]));
  }));
}

function api(p,opt){
  opt=opt||{};
  var hd={'Content-Type':'application/json'};
  if(S.tok)hd.Authorization='Bearer '+S.tok;
  return fetch('/api'+p,{method:opt.method||'GET',headers:hd,body:opt.body?JSON.stringify(opt.body):undefined})
    .then(function(r){return r.json().catch(function(){return {}}).then(function(j){if(!r.ok)throw new Error(j.error||('HTTP '+r.status));return j})});
}
function loadPrinters(){
  return api('/printers').then(function(j){
    S.printers=j.printers||[];S.printerMsg='';
  }).catch(function(){
    S.printers=[];
    S.printerMsg='Printer bridge not reachable from this page. Open the app at the bridge address (e.g. http://host-stand.local:8080) and enter the access token.';
  }).then(function(){if(S.view==='printers')renderContent()});
}
function pollJob(id,tries){
  api('/jobs/'+id).then(function(j){
    if(j.status==='done')toast('Printed ✓');
    else if(j.status==='failed')toast('Print failed: '+(j.error||'printer unreachable'));
    else if(tries<30)setTimeout(function(){pollJob(id,tries+1)},500);
  }).catch(function(){});
}
function checkPayload(r){
  var tb=r.tables.map(tbl).filter(Boolean);
  return {restaurant:'Kilo Jeddah',date:dlabel(r.date),time:fmt(r.start)+' - '+fmt(r.leftAt!=null?r.leftAt:S.now),guest:r.name,party:r.party,table:r.tables.join('+')||'-',server:tb.length&&tb[0].server?srv(tb[0].server).name:'-',total:r.check||null,deposit:r.dep&&r.dep.status==='collected'?r.dep.amount:0,managerComment:r.managerComment||''};
}
function printOn(r,p){
  api('/printers/'+p.id+'/check',{method:'POST',body:checkPayload(r)}).then(function(j){
    toast('Sent to '+p.name);pollJob(j.id,0);
  }).catch(function(err){
    toast('Printer bridge unavailable ('+err.message+'). Opening browser print.');
    window.print();
  });
}
function renderPrinters(){
  var tok=h('input',{class:'in',type:'password',placeholder:'Bridge access token',value:S.tok||'','aria-label':'Bridge access token',style:'max-width:280px'});
  var connect=h('button',{class:'btn p',onclick:function(){
    S.tok=tok.value.trim();try{sessionStorage.setItem('tv_bridge_token',S.tok)}catch(e){}
    loadPrinters();toast('Connecting to print bridge…');
  }},'Connect');
  var list=S.printers.length?S.printers.map(function(p){
    var st=S.printerStatus[p.id];
    var badgeStyle=!st?'background:var(--card2);color:var(--muted)':st.online?'background:rgba(61,184,122,.2);color:var(--ok)':'background:rgba(224,82,82,.2);color:var(--bad)';
    var badgeText=!st?'Not checked':st.online?(st.paperLow?'Online · paper low':st.paperOut?'Online · OUT OF PAPER':'Online'):'Offline';
    return h('div',{class:'card',style:'margin-bottom:10px'},
      h('div',{class:'row',style:'justify-content:space-between;align-items:center'},
        h('div',null,h('b',null,p.name),h('div',{class:'mono',style:'color:var(--muted);font-size:11px;margin-top:2px'},p.ip+':'+p.port+' · '+p.paper+' mm'+(p.cut?' · auto-cut':'')+(p.drawer?' · cash drawer':''))),
        h('span',{class:'badge',style:badgeStyle},badgeText)),
      h('div',{class:'row',style:'margin-top:10px'},
        h('button',{class:'btn sm',onclick:function(){api('/printers/'+p.id+'/status').then(function(st2){S.printerStatus[p.id]=st2;renderContent()}).catch(function(err){toast('Status check failed: '+err.message)})}},'Check status'),
        h('button',{class:'btn sm p',onclick:function(){api('/printers/'+p.id+'/test',{method:'POST'}).then(function(j){toast('Test print sent');pollJob(j.id,0)}).catch(function(err){toast('Test failed: '+err.message)})}},'Test print'),
        h('button',{class:'btn sm d',onclick:function(){confirmModal('Remove printer','Remove '+p.name+' from the bridge?','Remove',function(){api('/printers/'+p.id,{method:'DELETE'}).then(function(){toast('Printer removed');loadPrinters()}).catch(function(err){toast(err.message)})},true)}},'Remove')));
  }):h('div',{class:'empty'},S.printerMsg||'No printers yet. Add one below.');
  var fName=h('input',{class:'in',placeholder:'e.g. Host stand check printer','aria-label':'Printer name',maxlength:40});
  var fIp=h('input',{class:'in',placeholder:'192.168.10.50','aria-label':'Printer IP address',inputmode:'decimal'});
  var fPort=h('input',{class:'in',value:'9100','aria-label':'Port',inputmode:'numeric'});
  var fPaper=h('select',{class:'in','aria-label':'Paper width'},h('option',{value:'80',selected:true},'80 mm'),h('option',{value:'58'},'58 mm'));
  var fCut=h('input',{type:'checkbox',checked:true,'aria-label':'Auto cut'});
  var fDrawer=h('input',{type:'checkbox','aria-label':'Open cash drawer on print'});
  var fErr=h('div',{class:'ferr'});
  function add(){
    fErr.textContent='';
    var ip=fIp.value.trim(),port=+fPort.value||9100,name=fName.value.trim();
    if(!name){fErr.textContent='Give the printer a name.';return}
    if(!/^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(ip)){fErr.textContent='Enter the printer\'s LAN IP, e.g. 192.168.10.50 (see the printer\'s network test sheet).';return}
    if(port<1||port>65535){fErr.textContent='Port must be 1–65535 (Epson default 9100).';return}
    api('/printers',{method:'POST',body:{name:name,ip:ip,port:port,paper:+fPaper.value,cut:fCut.checked,drawer:fDrawer.checked}}).then(function(){
      toast('Printer added');loadPrinters();
    }).catch(function(err){fErr.textContent=err.message});
  }
  return h('div',{class:'scroll',style:'padding:16px;max-width:760px'},
    h('div',{class:'card',style:'margin-bottom:14px'},h('h4',null,'Print bridge'),
      h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:8px'},'Receipts are sent through the print bridge on the restaurant network to Epson thermal printers (port 9100). Enter the bridge access token to connect.'),
      h('div',{class:'row',style:'align-items:center'},tok,connect)),
    h('h4',{style:'margin:6px 0 8px'},'Printers'),
    list,
    h('div',{class:'card',style:'margin-top:14px'},h('h4',null,'Add printer by IP address'),
      h('div',{class:'fg'},
        h('div',{class:'full'},h('div',{class:'lbl'},'Name'),fName),
        h('div',null,h('div',{class:'lbl'},'IP address'),fIp),
        h('div',null,h('div',{class:'lbl'},'Port'),fPort),
        h('div',null,h('div',{class:'lbl'},'Paper width'),fPaper),
        h('div',null,h('div',{class:'lbl'},'Options'),h('label',{style:'display:flex;gap:8px;align-items:center;padding:6px 0'},fCut,'Auto-cut after each receipt'),h('label',{style:'display:flex;gap:8px;align-items:center;padding:2px 0'},fDrawer,'Open cash drawer')),
        h('div',{class:'full'},fErr)),
      h('div',{class:'row',style:'margin-top:8px'},h('button',{class:'btn p',onclick:add},'Add printer'))));
}

function printCheck(r){
  loadPrinters().then(function(){
    var tb=r.tables.map(tbl).filter(Boolean),srvName=tb.length&&tb[0].server?srv(tb[0].server).name:'—';
    var mc=h('textarea',{class:'in',rows:3,placeholder:'e.g. Loved the lamb; anniversary next month; ask about private dining',onchange:function(){r.managerComment=this.value.trim();rlog(r,'Manager comment added');log('Manager comment: '+r.name)}},r.managerComment||'');
    var slip=h('div',{id:'checkSlip',class:'slip'},
      h('div',{class:'slip-h'},'Kilo Jeddah'),
      h('div',{class:'slip-s'},dlabel(r.date)+' · '+fmt(r.start)+' – '+fmt(r.leftAt!=null?r.leftAt:S.now)),
      h('div',{class:'slip-r'},h('span',null,'Guest'),h('span',null,r.name)),
      h('div',{class:'slip-r'},h('span',null,'Party'),h('span',null,String(r.party))),
      h('div',{class:'slip-r'},h('span',null,'Table'),h('span',null,r.tables.join(' + ')||'—')),
      h('div',{class:'slip-r'},h('span',null,'Server'),h('span',null,srvName)),
      h('div',{class:'slip-t'},'Total SAR '+(r.check?r.check:'— (not entered)')),
      h('div',{class:'slip-s'},'Thank you for dining with us.'));
    var sel=S.printers.length?h('select',{class:'in','aria-label':'Printer',style:'max-width:260px'},S.printers.map(function(p){return h('option',{value:p.id},p.name)})):null;
    var foot=[h('button',{class:'btn',onclick:closeModal},'Close'),h('button',{class:'btn',onclick:function(){closeModal();window.print()}},'Browser print')];
    if(sel)foot.push(h('button',{class:'btn p',onclick:function(){var p=S.printers.filter(function(x){return x.id===sel.value})[0];closeModal();printOn(r,p)}},'Print on thermal printer'));
    openModal('Check — '+r.name,[h('div',null,slip),h('div',null,h('div',{class:'lbl'},'Manager comment (for floor manager)'),mc),
      sel?h('div',null,h('div',{class:'lbl'},'Printer'),sel):h('div',{style:'font-size:12px;color:var(--muted)'},S.printerMsg||'No thermal printer configured. Add one in Printers.')],foot);
  });
}
/* pacing */
function renderPacing(){
  var svc=svcById(S.shift),s0=svc.start,s1=svc.end,rs=dayRes().filter(live);
  var tot=rs.reduce(function(a,r){return a+r.party},0),seatsTotal=S.tables.filter(function(t){return !t.blocked}).reduce(function(a,t){return a+t.seats},0);
  var seatedNow=rs.filter(function(r){return SEATED.indexOf(r.status)>=0}).reduce(function(a,r){return a+r.party},0);
  var ns=dayRes().filter(function(r){return r.status==='noshow'}).length,cn=dayRes().filter(function(r){return r.status==='cancelled'}).length;
  var kp=h('div',{class:'grid g4',style:'padding:14px'},[[tot,'Covers booked'],[seatedNow+' / '+seatsTotal,'Seats in use'],[rs.length?(tot/rs.length).toFixed(1):'—','Avg party'],[ns+' / '+cn,'No-shows / Cancels']].map(function(k){return h('div',{class:'card kpi'},h('div',{class:'v'},k[0]),h('div',{class:'k'},k[1]))}));
  var rowsEl=[];
  for(var m=s0;m<s1;m+=30){(function(m){
    var cov=slotCovers(S.date,m),cl=!!S.closed[S.date+'|'+m],pct=Math.min(100,cov/svc.cap*100),col=cl?'#55504B':cov>svc.cap?'#E05252':cov>svc.cap*.8?'#E8773F':'#3DB87A';
    rowsEl.push(h('div',{class:'pc'},h('span',{class:'tm'},fmt(m)),h('div',{class:'bar'},h('i',{style:'width:'+pct+'%;background:'+col})),
      h('span',{class:'n mono'},cov+' / '+svc.cap),
      h('button',{class:'btn sm'+(cl?' d':''),onclick:function(){var k=S.date+'|'+m;if(S.closed[k])delete S.closed[k];else S.closed[k]=1;log((cl?'Opened ':'Closed ')+'slot '+fmt(m));renderContent()}},cl?'Closed — open':'Close slot')));
  })(m)}
  return [h('div',{class:'toolbar'},h('span',null,svc.name+' · max covers per 30 min'),
      h('div',{class:'stepper'},h('button',{onclick:function(){svc.cap=Math.max(4,svc.cap-2);renderContent()}},'−'),h('b',{class:'mono'},svc.cap),h('button',{onclick:function(){svc.cap=Math.min(120,svc.cap+2);renderContent()}},'+')),
      h('span',{style:'color:var(--muted);font-size:11px'},'Pacing limits flag new bookings that exceed the cap')),
    h('div',{class:'scroll'},kp,rowsEl)];
}

/* servers */
function renderServers(){
  var rs=dayRes().filter(live);
  function covers(sid){return rs.filter(function(r){return r.tables.length&&tbl(r.tables[0]).server===sid}).reduce(function(a,r){return a+r.party},0)}
  var left=h('div',{class:'l'},SERVERS.map(function(s){
    return h('div',{class:'gi'+(S.selServer===s.id?' on':''),onclick:function(){S.selServer=s.id;renderContent()}},
      h('div',{class:'qrow'},h('i',{class:'dot',style:'background:'+s.c}),h('b',{class:'qname'},s.name),h('span',{class:'qtime'},S.tables.filter(function(t){return t.server===s.id}).length+' tables')),
      h('div',{class:'qmeta'},covers(s.id)+' covers booked today'));
  }));
  var right=h('div',{class:'r'},h('div',{style:'margin-bottom:10px;color:var(--muted)'},'Select a server, then tap tables to assign them to '+srv(S.selServer).name+'.'),
    h('div',{style:'height:min(62vh,420px)'},floorSVG({T:S.viewT==null?S.now:S.viewT,mode:'server',onTable:function(t){t.server=S.selServer;log(t.id+' → '+srv(S.selServer).name);renderContent();renderQueue()}})));
  return h('div',{class:'split'},left,right);
}

function renderContent(){
  var v={layout:renderLayout,today:renderToday,floor:renderFloor,timeline:renderTimeline,list:renderList,guests:renderGuests,pacing:renderPacing,servers:renderServers,reports:renderReports,printers:renderPrinters,settings:renderSettings}[S.view]();
  put($('content'),v);
}

/* queue */
function renderQueue(){
  var rs=dayRes().filter(match).sort(function(a,b){return a.start-b.start});
  var groups={
    upcoming:rs.filter(function(r){return PENDING.indexOf(r.status)>=0}),
    seated:rs.filter(function(r){return SEATED.indexOf(r.status)>=0}),
    done:rs.filter(function(r){return r.status==='left'||!live(r)})
  };
  var wl=isToday()?S.wait.filter(function(w){return !S.q.trim()||(w.name+w.phone).toLowerCase().indexOf(S.q.trim().toLowerCase())>=0}):[];
  var tabs=[['upcoming','Upcoming',groups.upcoming.length],['seated','Seated',groups.seated.length],['waitlist','Waitlist',wl.length],['done','Done',groups.done.length]];
  var list=h('div',{class:'qlist'});
  if(S.qtab==='waitlist'){
    if(!wl.length)list.appendChild(h('div',{class:'empty'},isToday()?'Waitlist is empty':'Waitlist only applies to today'));
    wl.forEach(function(w){
      var waited=S.now-w.added,over=waited>w.quote;
      list.appendChild(h('div',{class:'qi'+(over?' late':'')},
        h('div',{class:'qrow'},h('span',{class:'qname'},w.name),h('span',{class:'qtime',style:over?'color:var(--bad)':''},fmtD(Math.max(0,waited))+' / '+w.quote+'m')),
        h('div',{class:'qmeta'},'Party of '+w.party+(w.notified?' · notified '+fmtS(w.notifiedAt):'')+(w.notes?' · '+w.notes:'')),
        h('div',{class:'qact'},
          h('button',{class:'btn sm p',onclick:function(){seatWait(w)}},'Seat now'),
          h('button',{class:'btn sm',onclick:function(){msgModal({name:w.name,phone:w.phone,party:w.party},function(k,t,ch){w.notified=true;w.notifiedAt=S.now;log('Message by '+(ch||'?')+' to '+w.name+': '+k);render()},'Table ready')}},w.notified?'Re-notify':'Notify'),
          h('button',{class:'btn sm',onclick:function(){w.quote+=10;toast('Quote +10 min for '+w.name);renderQueue()}},'+10m'),
          h('button',{class:'btn sm d',onclick:function(){confirmModal('Remove from waitlist','Remove '+w.name+' (party of '+w.party+')?','Remove',function(){S.wait=S.wait.filter(function(x){return x.id!==w.id});log(w.name+' removed from waitlist');render()},true)}},'Remove'))));
    });
  }else{
    var items=groups[S.qtab];
    if(!items.length)list.appendChild(h('div',{class:'empty'},'Nothing here'));
    items.forEach(function(r){
      var late=isLate(r),pl=primaryLabel(r);
      var acts=[];
      if(PENDING.indexOf(r.status)>=0||SEATED.indexOf(r.status)>=0)acts.push(h('button',{class:'btn sm p',onclick:function(e){e.stopPropagation();advance(r)}},pl));
      if(late)acts.push(h('button',{class:'btn sm',onclick:function(e){e.stopPropagation();msgModal({name:r.name,phone:r.phone,party:r.party,time:fmt(r.start)},function(k,t,ch){rlog(r,'Message sent by '+(ch||'?')+': '+k+' to '+(ch==='email'?(r.email||S.guests[r.name.toLowerCase()]&&S.guests[r.name.toLowerCase()].email||''):(r.phone||'')));log('Message by '+(ch||'?')+' to '+r.name+': '+k);render()},'Running late?')}},'Message guest'));
      if(late)acts.push(h('button',{class:'btn sm d',onclick:function(e){e.stopPropagation();confirmModal('Mark no-show','Mark '+r.name+' as a no-show?','Mark no-show',function(){cancelRes(r,'noshow','')},true)}},'No-show'));
      if(r.status==='left'||!live(r))acts.push(h('button',{class:'btn sm',onclick:function(e){e.stopPropagation();openRes(r.id)}},'Details'));
      list.appendChild(h('div',{class:'qi'+(late?' late':'')+(r.tags.indexOf('VIP')>=0?' vip':''),onclick:function(){openRes(r.id)}},
        h('div',{class:'qrow'},h('span',{class:'qname'},r.name),h('span',{class:'qtime'},SEATED.indexOf(r.status)>=0&&r.seatedAt!=null?fmtD(Math.max(0,S.now-r.seatedAt)):fmtS(r.start))),
        h('div',{class:'qmeta'},r.party+' guests · '+(r.tables.join('+')||'no table')+' · ',badge(r.status),late?h('span',{style:'color:var(--bad);margin-left:6px'},'Late '+(S.now-r.start)+'m'):null),
        r.tags.length?h('div',{class:'qmeta'},r.tags.map(tagChip)):null,
        r.request?h('div',{class:'qmeta',style:'color:#8db6f7;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden'},'✎ '+r.request):null,
        r.notes?h('div',{class:'qmeta'},'Staff: '+r.notes):null,
        acts.length?h('div',{class:'qact'},acts):null));
    });
  }
  put($('queue'),[
    h('div',{class:'qhd'},h('h3',null,'Reservation queue'),h('button',{class:'btn sm',onclick:function(){walkinForm()}},'+ Walk-in')),
    h('div',{class:'qtabs'},tabs.map(function(t){return h('button',{class:'qtab'+(S.qtab===t[0]?' on':''),onclick:function(){S.qtab=t[0];renderQueue()}},t[1]+' '+t[2])})),
    list]);
}

function render(full){
  if(isToday()&&S.viewT==null)S.viewT=S.now;
  if(isToday()&&S.viewT!=null&&!S._scrub)S.viewT=S.viewT;
  renderTop();renderRail();if(full)renderSub();renderContent();renderQueue();renderDrawer();
}

/* init */
S.tables.forEach(function(t){if(!t.floor)t.floor='ground'});
if(!S.joins){S.joins=[];S.tables.forEach(function(a,i){S.tables.forEach(function(b,j){if(j>i&&a.section===b.section&&Math.abs(a.x-b.x)<=90&&Math.abs(a.y-b.y)<=10)S.joins.push([a.id,b.id])})})}
S.viewT=S.now;
renderSub();renderNote();render();
S.qtab='upcoming';
setInterval(function(){if(S.now<1439){S.now++;if(isToday()&&S.viewT===S.now-1)S.viewT=S.now;renderTop();if(S.view==='floor')renderContent();renderQueue()}},60000);
})();
