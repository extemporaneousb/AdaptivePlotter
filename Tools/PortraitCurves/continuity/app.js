"use strict";
const $=id=>document.getElementById(id);
const cache=new Map(), banks=new Map();
const profileNames={compact:"Lower",balanced:"Balanced",continuous:"Higher"};
const profiles=Object.keys(profileNames);
const fades=["off","gradual","quick","strong","deep"];
let activePhoto;
const fadeNames={off:"Off",gradual:"Gradual",quick:"Quick",strong:"Strong",deep:"Deep"};
function splitProfile(key){const [continuity,fade="off"]=key.split("-");return {continuity,fade};}
function profileLabel(key){const {continuity,fade}=splitProfile(key);return profileNames[continuity]+" · "+fadeNames[fade]+" fade";}
let catalog=[], state={choices:[],transitions:[]}, current=null, count=30, ticket=0, writing=false, frame;
const params=new URLSearchParams(location.search);
async function json(url,opts) {
  const res=await fetch(url,opts);
  if(!res.ok) throw Error((await res.text())||res.statusText);
  return res.json();
}
function message(text){$('status').textContent=text;}
function action(name,label,fn){const b=document.createElement('button');b.className=name;b.textContent=label;b.onclick=fn;return b;}
async function fetchPhoto(rec,profile) {
  const key=rec.id+'-'+profile;
  if(!banks.has(rec.id)){
    const allocation=rec.allocationHash?json('/data/'+rec.id+'/allocation.json'):null;
    banks.set(rec.id,Promise.all([json('/data/'+rec.id+'/bank.json'),allocation]).then(([bank,allocation])=>{
      const paths=bank.paths.map(coords=>{
        const path=new Path2D();
        path.moveTo(coords[0]/1000,coords[1]/1000);
        for(let k=2;k<coords.length;k+=2)path.lineTo(coords[k]/1000,coords[k+1]/1000);
        return path;
      });
      return {paths,extent:bank.extent,lengths:bank.lengths,allocation};
    }).catch(error=>{banks.delete(rec.id);throw error}));
  }
  if(!cache.has(key)){
    if(cache.size>=4)cache.delete(cache.keys().next().value);
    const job=Promise.all([banks.get(rec.id),json('/data/'+rec.id+'/'+profile+'.json')]).then(([bank,views])=>{
      const transitions=[];let prev=new Set();
      for(let k=1;k<=rec.maximum;k++){const now=new Set(views[k]);if(k>1&&[...prev].some(i=>!now.has(i)))transitions.push(k);prev=now;}
      return {...bank,rec,profile,views,transitions};
    }).catch(error=>{cache.delete(key);throw error});
    cache.set(key,job);
  }
  return cache.get(key);
}
async function switchPhoto(pid,k,continuity=profiles[+$('profile').value],fade=fades[+$('fade').value]) {
  const seq=++ticket,rec=catalog.find(r=>r.id===pid);
  const profile=fade!=="off"&&rec.profiles[continuity+"-"+fade]?continuity+"-"+fade:continuity;
  const actualFade=splitProfile(profile).fade;
  $('fadeControls').hidden=!rec.fadeHalfLives;
  $('fade').max=Math.max(0,...fades.map((f,i)=>rec.profiles[continuity+'-'+f]?i:0));
  $('fade').value=fades.indexOf(actualFade);
  $('fade').setAttribute('aria-valuetext',fadeNames[actualFade]);
  $('fadeValue').textContent=fadeNames[actualFade];
  $('allocation').textContent='';
  current=null;$('profile').value=profiles.indexOf(continuity);$('profileValue').textContent=profileNames[continuity];$('profile').setAttribute('aria-valuetext',profileNames[continuity]);$('pen').textContent='';$('drawing').width=$('drawing').width;refreshButtons();$('choices').replaceChildren();$('marks').replaceChildren();message('Loading drawing bank…');
  activePhoto=pid;
  $('photoTitle').textContent=rec.title;
  $('position').textContent=(catalog.indexOf(rec)+1)+' / '+catalog.length;
  for(const b of $('photos').children)b.setAttribute('aria-pressed',String(b.dataset.photo===pid));
  showSource();
  $('previousModel').hidden=true;
  try{
    const next=await fetchPhoto(rec,profile);if(seq!==ticket)return;
    current=next;$('count').max=rec.maximum;$('amount').max=rec.maximum;$('maxCount').textContent=rec.maximum.toLocaleString()+' strokes';
    setCount(k);showSaved();message('');
  }catch(e){if(seq===ticket)message(e.message)}
}
function showSource(){
  const plate=$('plate').checked;
  $('sourceCaption').textContent=plate?'Facial lighting plate':'Source photograph';
  $('photo').alt=plate?'Luminance used to find drawing edges':'Source portrait';
  $('photo').src='/data/'+activePhoto+'/'+(plate?'tone':'photo')+'.png';
}
$('plate').onchange=showSource;
function refreshButtons() {
  const off=!current||writing;
  for(const id of ['select','favorite','mark','nextChange'])$(id).disabled=off;
  for(const id of ['count','amount','minus','plus','overlay'])$(id).disabled=!current;
  if(!current)return;
  const pid=current.rec.id, picked=state.choices.find(r=>r.photo===pid&&r.profile===current.profile&&r.count===count);
  $('minus').disabled=count<=1;$('plus').disabled=count>=current.rec.maximum;
  $('select').textContent=picked?'Deselect drawing':'Select drawing';
  $('favorite').textContent=picked?.favorite?'Clear favorite':'Set favorite';
  const marked=state.transitions.some(r=>r.photo===pid&&r.profile===current.profile&&r.count===count);
  $('mark').textContent=marked?'Unmark structural change':'Mark structural change';$('mark').hidden=!$('overlay').checked||count===1;
  $('nextChange').disabled=off||!current.transitions.some(n=>n>count);
  const idx=catalog.indexOf(current.rec);$('prevPhoto').disabled=idx===0;$('nextPhoto').disabled=idx===catalog.length-1;
}
function setCount(k) {
  if(!current)return;
  if(!Number.isFinite(+k))return;
  count=Math.max(1,Math.min(current.rec.maximum,Math.round(+k)));
  $('count').value=count;$('amount').value=count;$('countCaption').textContent=count.toLocaleString()+(count===1?' stroke':' strokes');
  const u=new URL(location.href);u.searchParams.set('photo',current.rec.id);const {continuity,fade}=splitProfile(current.profile);u.searchParams.set('profile',continuity);u.searchParams.set('fade',fade);u.searchParams.set('count',count);if($('overlay').checked)u.searchParams.set('changes','1');else u.searchParams.delete('changes');history.replaceState(null,'',u);
  refreshButtons();cancelAnimationFrame(frame);frame=requestAnimationFrame(draw);
}
function draw(){
  const el=$('drawing'),ctx=el.getContext('2d'),w=el.clientWidth,h=el.clientHeight,dpr=window.devicePixelRatio||1;
  if(!current||!w||!h)return;
  el.width=Math.max(1,Math.round(w*dpr));el.height=Math.max(1,Math.round(h*dpr));ctx.fillStyle='#fff';ctx.fillRect(0,0,el.width,el.height);
  const [ew,eh]=current.extent,scale=Math.min(el.width/ew,el.height/eh);
  ctx.setTransform(scale,0,0,scale,(el.width-ew*scale)/2,(el.height-eh*scale)/2);
  ctx.lineWidth=.4;ctx.lineCap='round';ctx.lineJoin='round';
  const ids=current.views[count], prev=current.views[count-1]||[],now=new Set(ids),before=new Set(prev),plus=ids.filter(i=>!before.has(i)),minus=prev.filter(i=>!now.has(i));
  const lines=(ar,color)=>{ctx.strokeStyle=color;for(const i of ar)ctx.stroke(current.paths[i]);};
  if($('overlay').checked){lines(ids.filter(i=>before.has(i)),'#656d69');lines(minus,'#c34b50');lines(plus,'#00806c');}
  else lines(ids,'#000');
  const ink=ids.reduce((total,id)=>total+current.lengths[id],0);
  $('pen').textContent=ink.toFixed(0)+' mm pen-down · '+(ink/count).toFixed(1)+' mm average stroke · '+(count-1).toLocaleString()+' lifts between strokes';
  if(current.allocation){
    const sum=values=>ids.reduce((total,id)=>total+values[id],0);
    $('allocation').textContent=(current.rec.faceCount>1?current.rec.faceCount+' visible faces ':'Visible face ')+sum(current.allocation.face).toFixed(1)+' mm, including '+sum(current.allocation.nose).toFixed(1)+' mm in the nose area';
  }
  const earlier=current.rec.previous;
  $('previousModel').hidden=!earlier && current.rec.faceCount!==undefined;
  if(!$('previousModel').hidden){
    const {continuity,fade}=splitProfile(current.profile);
    const url=new URL(earlier?'http://127.0.0.1:8820/':'http://127.0.0.1:8819/');
    url.searchParams.set('photo',earlier||current.rec.id);url.searchParams.set('count',count);
    url.searchParams.set('profile',continuity);
    if(earlier)url.searchParams.set('fade',['deep','strong'].includes(fade)?'quick':fade);
    $('previousModel').href=url;
    $('previousModel').textContent=earlier&&['deep','strong'].includes(fade)?'Earlier drawing at Quick fade':'Earlier drawing of this crop';
  }
  $('changeInfo').innerHTML=count>1?'From '+(count-1)+': <b class="new">'+plus.length+' added</b> · <b class="old">'+minus.length+' removed</b> · '+(100*minus.length/prev.length).toFixed(1)+'% replaced':'First stroke';
}
function showSaved(){
  if(!current)return;
  const pid=current.rec.id,container=$('choices');container.replaceChildren();
  const selected=state.choices.filter(v=>v.photo===pid);
  if(!selected.length){const p=document.createElement('p');p.className='empty';p.textContent='Select one or more drawings for this photo.';container.append(p)}
  for(const item of selected){
    const b=action('choice',item.count+(item.count===1?' stroke':' strokes')+' · '+profileLabel(item.profile)+(item.favorite?' · Favorite':''),()=>{const {continuity,fade}=splitProfile(item.profile);switchPhoto(pid,item.count,continuity,fade);});
    const img=document.createElement('img');img.alt='';img.src='/saved/'+item.geometry+'/preview.png';b.prepend(img);const a=document.createElement('a');a.href='/saved/'+item.geometry+'/program.json';a.download='portrait-'+pid+'-'+item.profile+'-'+item.count+'.json';a.textContent='Native program';const group=document.createElement('div');group.className='savedChoice';group.append(b,a);container.append(group);
  }
  const marks=state.transitions.filter(v=>v.photo===pid&&v.profile===current.profile);$('marks').replaceChildren();
  if(marks.length){$('marks').append('Marked structural changes: ');for(const m of marks)$('marks').append(action('link',(m.count-1)+' → '+m.count,()=>{$('overlay').checked=true;setCount(m.count)}),'  ');}
  refreshButtons();
}
async function mutate(kind){
  if(!current||writing)return;
  const pid=current.rec.id,k=count,profile=current.profile,v=current.rec.profiles[profile];
  const picked=state.choices.find(r=>r.photo===pid&&r.profile===profile&&r.count===k);
  const active=kind==='favorite'?!picked?.favorite:kind==='select'?!picked:!state.transitions.some(r=>r.photo===pid&&r.profile===profile&&r.count===k);
  writing=true;refreshButtons();message('Saving…');
  try{state=await json('/api/review',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({photo:pid,profile,count:k,action:kind,active,views:v})});showSaved();message('Saved on this Mac.');}
  catch(e){message(e.message);}
  finally{writing=false;refreshButtons();}
}
$('count').oninput=e=>setCount(+e.target.value);
$('amount').oninput=e=>{
  const n=e.target.valueAsNumber;
  if(current&&Number.isInteger(n)&&n>=1&&n<=current.rec.maximum)setCount(n);
};
$('amount').onchange=e=>setCount(e.target.value===''?count:+e.target.value);
$('amount').onkeydown=e=>{if(e.key==='Enter'){setCount(e.target.value===''?count:+e.target.value);e.target.blur();}};
$('minus').onclick=()=>setCount(count-1);$('plus').onclick=()=>setCount(count+1);
$('nextChange').onclick=()=>{const k=current.transitions.find(n=>n>count);if(k){$('overlay').checked=true;setCount(k);}};
$('overlay').onchange=()=>setCount(count);
$('select').onclick=()=>mutate('select');$('favorite').onclick=()=>mutate('favorite');$('mark').onclick=()=>mutate('transition');
$('fade').oninput=e=>switchPhoto(activePhoto,count,profiles[+$('profile').value],fades[+e.target.value]);
$('profile').oninput=e=>switchPhoto(activePhoto,count,profiles[+e.target.value]);
function stepPhoto(offset){const ix=catalog.findIndex(r=>r.id===activePhoto)+offset;if(catalog[ix])switchPhoto(catalog[ix].id,count)}
$('prevPhoto').onclick=()=>stepPhoto(-1);$('nextPhoto').onclick=()=>stepPhoto(1);
new ResizeObserver(()=>{cancelAnimationFrame(frame);frame=requestAnimationFrame(draw)}).observe($('drawing'));
(async()=>{try{
 [catalog,state]=await Promise.all([json('/catalog.json'),json('/api/state')]);
 for(const rec of catalog){
   const b=action('photoChoice','',()=>switchPhoto(rec.id,count));b.dataset.photo=rec.id;
   b.setAttribute('aria-label',rec.title);b.title=rec.title;
   const img=document.createElement('img');img.src='/data/'+rec.id+'/photo.png';img.alt='';b.append(img);$('photos').append(b);
 }
 $('overlay').checked=params.get('changes')==='1';
 const pid=catalog.find(r=>r.id===params.get('photo'))?.id||catalog[0].id;
 const profile=params.get('profile');
 await switchPhoto(pid,params.has('count')?+params.get('count'):30,Object.hasOwn(profileNames,profile)?profile:'balanced',fades.includes(params.get('fade'))?params.get('fade'):'quick');
}catch(e){message(e.message);}})();
