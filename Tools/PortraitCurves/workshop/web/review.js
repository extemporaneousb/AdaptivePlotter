'use strict';
const el=id=>document.getElementById(id);
const names=['prefer','keep','tie','neither','save','skip'];
const operations=['move','trim','trace'];
const base={count:1000,edits:operations,background:0,face:0};
const enabled=edits=>Array.isArray(edits)?edits:(edits?operations:[]);
const sources=['guides',...operations];
const rangeIds=['stroke','exact','bg','face',...sources];
const memoryKey='portrait-workshop-v1-positions';
let manifest,state,current=null,anchor=null,round=0,epoch=0,caseEpoch=0,timer=null,busy=false;
let positions={};
try{positions=JSON.parse(localStorage.getItem(memoryKey)||'{}');}catch{}
const item=()=>manifest.cases[round];
const model=()=>el('model').value||'initial';
function message(text,error=false){el('status').textContent=text;el('status').classList.toggle('error',error);}
async function api(url,data){
  const opts=data===undefined?{cache:'no-store'}:{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)};
  const response=await fetch(url,opts);
  const value=await response.json();
  if(!response.ok)throw Error(value.error||'Local request failed');
  return value;
}
function controls(){
  const count=Math.round(Number(el('exact').value));
  return {count,edits:operations.filter(op=>el(op).checked),guides:el('guides').checked,background:el('guides').checked?Number(el('bg').value):0,face:Number(el('face').value)};
}
function paintControls(cfg){
  const guides=cfg.guides!==false, ops=enabled(cfg.edits);
  const max=guides?item().maximum:Math.min(item().maximum,ops.reduce((n,op)=>n+item().operationCapacities[op],0));
  el('stroke').max=el('exact').max=max;
  el('stroke').value=el('exact').value=String(Math.min(max,Math.max(1,cfg.count)));
  el('guides').checked=guides;el('capacity').hidden=guides;
  el('capacity').textContent='These sources supply up to '+max+' distinct subject strokes. Background ink requires edge guides.';
  el('bg').value=String(cfg.background);el('face').value=String(cfg.face);
  for(const op of operations)el(op).checked=enabled(cfg.edits).includes(op);
  el('bnum').value=el('bg').value+'%';el('fnum').value=el('face').value;
}
function buttons(){
  const ready=Boolean(current&&anchor&&!busy);
  for(const k of names)el(k).disabled=!ready;
  const comparable=ready&&current.programHash!==anchor.programHash&&el('showRef').checked;
  for(const k of ['prefer','keep','tie','neither'])el(k).disabled=!comparable;
  for(const id of [...rangeIds,'round','model'])el(id).disabled=busy;
  const active=sources.filter(id=>el(id).checked);
  if(active.length===1)el(active[0]).disabled=true;
  el('bg').disabled=busy||!el('guides').checked;
  el('prev').disabled=busy||round===0;el('next').disabled=busy||round===manifest.cases.length-1;
  el('fit').disabled=busy||!state.decisiveTrain;el('suggest').disabled=busy||model()==='initial';
}
function showImage(name,path){el(name).src=path;el(name+'Link').href=path;}
function photoImage(){showImage('photo','/photo/'+item().case+'/'+(el('mask').checked?'mask':'source'));}
const fmt=n=>Math.round(n).toLocaleString();
function describe(r){
  const s=r.settings;
  const ops=enabled(s.edits);
  const detail=ops.map(op=>r.metrics.operationCounts?op+' '+r.metrics.operationCounts[op]:op);
  return fmt(s.count)+' strokes · '+(s.guides===false?'guides off · ':'')+(detail.join(', ')||'edge guides only')+(typeof s.edits==='boolean'?' (original ordering)':'')+' · '+(r.metrics.backgroundShare*100).toFixed(1)+'% background ink ('+s.background+'% limit) · eye/mouth priority '+s.face+(r.model==='initial'?'':' · fit '+r.model.slice(0,8));
}
async function preload(record){
  const url='/drawing/'+record.id+'/preview.png';const im=new Image();im.src=url;await im.decode();return url;
}
function showState(){
  el('progress').textContent=state.reviewed.length+' of '+manifest.cases.length+' reviewed';
  Array.from(el('round').options).forEach((o,i)=>{o.textContent=String(i+1)+(state.reviewed.includes(manifest.cases[i].case)?' · reviewed':'');});
  const chosen=model();
  el('model').replaceChildren(new Option('Initial weights','initial'));
  for(const m of state.models)el('model').add(new Option('Fit '+m.id.slice(0,8)+' · '+m.metrics.train.pairs+' pairs',m.id));
  if(chosen==='initial'||state.models.some(m=>m.id===chosen))el('model').value=chosen;
  showMetrics();buttons();
}
function showMetrics(){
  const fitted=state.models.find(m=>m.id===model());
  let text=state.decisiveTrain+' explicit training comparisons available.';
  if(fitted){
    text+=' This fit used '+fitted.metrics.train.photos+' training photos.';
    for(const split of ['holdout','comparison']){
      const s=fitted.metrics[split];
      text+=' '+split+' · '+(s.pairs?s.correct+' correct, '+s.ties+' tied scores in '+s.pairs+' choices.':'no decisive choices yet.');
    }
  }
  el('metrics').textContent=text;
}
async function renderCurrent(token){
  try{
    const c=item(),cfg=controls(),mid=model();
    const r=await api('/api/render',{case:c.case,settings:cfg,model:mid});
    if(token!==epoch)return;
    const path=await preload(r);if(token!==epoch)return;
    current=r;showImage('current',path);el('currentMeta').textContent=describe(r);
    el('currentCount').textContent=fmt(r.settings.count)+' strokes';
    el('program').href='/drawing/'+r.id+'/program.json';buttons();message(anchor&&anchor.programHash===r.programHash?'Current and reference are identical. Adjust a control to compare.':'');
  }catch(e){if(token===epoch){message(e.message,true);buttons();}}
}
function schedule(delay=90){
  clearTimeout(timer);const token=++epoch;
  current=null;el('program').removeAttribute('href');el('currentCount').textContent='Rendering…';el('currentMeta').textContent='';
  el('accept').value='';buttons();timer=setTimeout(()=>renderCurrent(token),delay);
}
async function loadReference(token){
  const c=item(),id=state.favorites[c.case];
  const r=id?await api('/drawing/'+id+'/record'):await api('/api/render',{case:c.case,settings:{...base,count:Math.min(c.maximum,1000),edits:[]},model:'initial'});
  if(caseEpoch!==token)return;
  const path=await preload(r);if(caseEpoch!==token)return;
  anchor=r;showImage('reference',path);el('refTitle').textContent=id?'Saved favorite':'Starting reference';
  el('refMeta').textContent=describe(r);buttons();
}
async function navigate(n){
  const token=++caseEpoch;round=n;current=anchor=null;el('round').value=String(n);el('stroke').max=el('exact').max=item().maximum;
  for(const id of ['current','reference']){el(id).removeAttribute('src');el(id+'Link').removeAttribute('href');}
  el('refMeta').textContent='';const id=item().case;let cfg=positions[id];
  if(!cfg&&state.favorites[id]){
    try{cfg=(await api('/drawing/'+state.favorites[id]+'/record')).settings;}catch{}
  }
  if(token!==caseEpoch)return;
  paintControls(cfg||base);photoImage();history.replaceState(null,'','?round='+(n+1));
  try{localStorage.setItem('portrait-workshop-last-round',String(n+1));}catch{}
  schedule(0);try{await loadReference(token);}catch(e){if(token===caseEpoch)message(e.message,true);}
}
for(const id of rangeIds){
  el(id).addEventListener(sources.includes(id)?'change':'input',()=>{
    if(id==='stroke')el('exact').value=el('stroke').value;
    if(id==='exact'){
      const n=Number(el('exact').value);
      const max=Number(el('exact').max);
      if(!Number.isInteger(n)||n<1||n>max){clearTimeout(timer);++epoch;current=null;buttons();message('Enter 1–'+max+' strokes.');return;}
      el('stroke').value=String(n);
    }
    const cfg=controls();paintControls(cfg);positions[item().case]=controls();
    try{localStorage.setItem(memoryKey,JSON.stringify(positions));}catch{}
    schedule();
  });
}
el('prev').onclick=()=>navigate(round-1);el('next').onclick=()=>navigate(round+1);
el('round').onchange=()=>navigate(Number(el('round').value));el('mask').onchange=photoImage;
el('showRef').onchange=()=>{el('refPanel').hidden=!el('showRef').checked;el('gallery').classList.toggle('two',!el('showRef').checked);buttons();};
el('model').onchange=()=>{try{localStorage.setItem('portrait-workshop-model',model());}catch{}showMetrics();schedule(0);};
for(const action of names){
  el(action).onclick=async()=>{
    if(busy||!current||!anchor)return;busy=true;buttons();
    try{
      const payload={case:item().case,action,drawing:current.id,anchor:anchor.id,expectedFavorite:state.favorites[item().case]||null,
                     plotToday:el('accept').value,token:crypto.randomUUID()};
      await api('/api/judge',payload);state=await api('/api/state');showState();await loadReference(caseEpoch);
      el('accept').value='';
      const responses={save:'Favorite saved without a comparison.',prefer:'Saved. Current drawing is now the reference.',keep:'Saved. Reference preferred.',
                       tie:'Tie saved.',neither:'Neither saved.',skip:'Photo skipped.'};
      message(responses[action]);
      if(action==='skip'&&round<manifest.cases.length-1)await navigate(round+1);
    }catch(e){message(e.message,true);}finally{busy=false;buttons();}
  };
}
el('fit').onclick=async()=>{
  busy=true;buttons();try{
    const m=await api('/api/fit',{});state=await api('/api/state');showState();el('model').value=m.id;
    try{localStorage.setItem('portrait-workshop-model',m.id);}catch{}
    showMetrics();schedule(0);message('Checkpoint '+m.id.slice(0,8)+' selected.');
  }catch(e){message(e.message,true);}finally{busy=false;buttons();}
};
el('suggest').onclick=async()=>{
  busy=true;buttons();try{
    const cfg=await api('/api/suggest',{case:item().case,model:model()});paintControls(cfg);positions[item().case]=cfg;
    try{localStorage.setItem(memoryKey,JSON.stringify(positions));}catch{}
    schedule(0);
  }catch(e){message(e.message,true);}finally{busy=false;buttons();}
};
(async()=>{
  try{
    [manifest,state]=await Promise.all([api('/api/manifest'),api('/api/state')]);
    manifest.cases.forEach((c,i)=>el('round').add(new Option(String(i+1),String(i))));
    showState();
    let remembered;try{remembered=localStorage.getItem('portrait-workshop-model');}catch{}
    if(state.models.some(m=>m.id===remembered))el('model').value=remembered;
    showMetrics();
    const n=Number(new URL(location.href).searchParams.get('round')||localStorage.getItem('portrait-workshop-last-round')||1);
    await navigate(Number.isInteger(n)&&n>=1&&n<=manifest.cases.length?n-1:0);
  }catch(e){message(e.message,true);}
})();
