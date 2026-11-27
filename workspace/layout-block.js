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
  function endDrag(){if(DES.drag){if(!DES.drag.moved)DES.undo.pop();DES.drag=null;drawLayoutCanvas();renderInspector()}}
  svg.addEventListener('pointerup',endDrag);svg.addEventListener('pointerleave',endDrag);
  svg.addEventListener('click',function(e){
    if(!DES.tool||DES.drag)return;
    var p=svgPoint(svg,e);placeItem(DES.tool,Math.round(p.x/10)*10,Math.round(p.y/10)*10);
  });
  svg.addEventListener('pointerdown',function(e){if(e.target===svg&&!DES.tool){DES.sel=null;drawLayoutCanvas();renderInspector()}});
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
   }}},'Save')]);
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
  return h('div',{class:'lay-pal',style:'display:grid;grid-template-columns:repeat(auto-fill,minmax(104px,1fr));gap:8px'},ITEM_TYPES.map(function(tp){
    var on=DES.tool===tp.key;
    return h('button',{class:'pk'+(on?' on':''),type:'button','aria-pressed':on?'true':'false',title:tp.label,style:'display:flex;flex-direction:column;align-items:center;gap:4px;padding:8px 4px',onclick:function(){DES.tool=on?null:tp.key;DES.sel=null;renderLayout()}},
      iconSvg(tp.shape,40),h('span',{style:'font-size:11px;text-align:center'},tp.label));
  }));
}
function renderLayout(){
  var floorSel=h('select',{class:'in','aria-label':'Floor',style:'max-width:200px',onchange:function(){S.curFloor=this.value;DES.sel=null;renderLayout()}},S.floors.map(function(f){return h('option',{value:f.id,selected:f.id===S.curFloor},f.name)}));
  var addFloor=h('input',{class:'in',placeholder:'New floor name',maxlength:30,'aria-label':'New floor name',style:'max-width:180px'});
  var toolHint=DES.tool?h('div',{class:'avail wn',style:'margin-top:8px'},'Click the plan to place: '+(ITEM_TYPES.filter(function(x){return x.key===DES.tool})[0]||{label:''}).label+'. Click the icon again to stop.'):h('div',{class:'muted',style:'font-size:12px;margin-top:8px'},'Choose an icon, then click the plan. Drag placed items to move them.');
  var zoomRow=h('div',{class:'row',style:'align-items:center;margin-top:8px'},
    h('button',{class:'btn sm',onclick:function(){DES.zoom=Math.max(0.6,DES.zoom-0.2);drawLayoutCanvas()}},'−'),
    h('span',{class:'mono',style:'font-size:12px'},Math.round(DES.zoom*100)+'%'),
    h('button',{class:'btn sm',onclick:function(){DES.zoom=Math.min(2,DES.zoom+0.2);drawLayoutCanvas()}},'+'),
    h('button',{class:'btn sm',onclick:undoLayout},'Undo'),h('button',{class:'btn sm',onclick:redoLayout},'Redo'));
  var floorRow=h('div',{class:'row',style:'align-items:center'},h('span',{class:'lbl',style:'margin:0'},'Floor'),floorSel,
    h('input',{class:'in',placeholder:'New floor name',maxlength:30,'aria-label':'New floor name',style:'max-width:180px',id:'newFloorName'}),
    h('button',{class:'btn sm p',onclick:function(){var v=document.getElementById('newFloorName').value.trim();if(!v){toast('Enter a floor name');return}var id='f'+Date.now();S.floors.push({id:id,name:v});S.curFloor=id;DES.sel=null;toast('Floor added: '+v);renderLayout()}},'Add floor'),
    h('button',{class:'btn sm d',onclick:function(){var f=S.floors.filter(function(x){return x.id===S.curFloor})[0];if(S.floors.length<2){toast('Keep at least one floor');return}if(S.tables.some(function(t){return (t.floor||'ground')===S.curFloor})){toast('Move or delete this floor\'s tables first');return}S.floors=S.floors.filter(function(x){return x!==f});S.curFloor=S.floors[0].id;renderLayout()}},'Delete floor'));
  var canvasBox=h('div',{style:'overflow:auto'});
  DES.box=canvasBox;
  DES.insp=h('div',{class:'card',style:'min-width:240px;max-width:300px;flex:0 0 280px'});
  var joinList=h('div',null,S.joins.filter(function(p){return S.tables.some(function(t){return t.id===p[0]&&(t.floor||'ground')===S.curFloor})}).map(function(p){
    return h('div',{class:'logi',style:'align-items:center'},h('span',{style:'flex:1'},p[0]+' + '+p[1]),h('button',{class:'btn sm d',onclick:function(){pushUndo();S.joins.splice(S.joins.indexOf(p),1);renderLayout()}},'Remove'));
  }));
  var seatTables=S.tables.filter(function(t){return isSeat(t)&&(t.floor||'ground')===S.curFloor});
  var pairA=h('select',{class:'in','aria-label':'First table'},seatTables.map(function(t){return h('option',{value:t.id},t.id+' · '+t.seats+' covers')}));
  var pairB=h('select',{class:'in','aria-label':'Second table'},seatTables.map(function(t){return h('option',{value:t.id},t.id+' · '+t.seats+' covers')}));
  var joinBox=h('div',{class:'card',style:'margin-top:14px'},h('h4',null,'Tables that can be joined'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:8px'},'Only tables that sit physically next to each other should be joined. The system joins only the pairs listed here.'),
    h('div',{class:'row',style:'align-items:center'},pairA,h('span',null,'+'),pairB,h('button',{class:'btn sm p',onclick:function(){var a=pairA.value,b=pairB.value;if(!a||!b||a===b){toast('Choose two different tables');return}if(S.joins.some(function(p){return (p[0]===a&&p[1]===b)||(p[0]===b&&p[1]===a)})){toast('Already allowed');return}pushUndo();S.joins.push([a,b]);renderLayout()}},'Allow joining')),
    joinList);
  renderInspectorSoon();
  var main=h('div',{style:'display:flex;gap:14px;flex-wrap:wrap;align-items:flex-start'},
    h('div',{style:'flex:0 0 230px;max-width:250px'},h('div',{class:'lbl'},'Icons'),layoutPalette(),toolHint),
    h('div',{style:'flex:1;min-width:300px'},zoomRow,canvasBox),
    DES.insp);
  return h('div',{class:'scroll',style:'padding:16px'},
    h('h4',{style:'margin-bottom:6px'},'Floor plan'),
    h('div',{style:'font-size:12px;color:var(--muted);margin-bottom:10px'},'Lay out the restaurant as it is. Choose an icon, click the plan to place it, then set its name and minimum and maximum covers.'),
    floorRow,main,joinBox);
}
function renderInspectorSoon(){setTimeout(function(){drawLayoutCanvas();renderInspector()},0)}
