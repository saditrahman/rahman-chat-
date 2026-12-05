import {auth,wrap,unwrap,newIdentity,importIdentity,deviceIdentity,seal,open,fingerprint,base64} from './crypto.js';
import {setupCalls} from './calls.js';
const $=id=>document.getElementById(id);
const root=$('app'), dialog=$('dialog'), status=$('status');
const escape=value=>String(value??'').replace(/[&<>"']/g,char=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[char]));
const icon=name=>`<img class="icon" src="/icons/${name}.svg" alt="">`;
const button=(name,label,action,extra='')=>`<button type="button" class="icon-button ${extra}" title="${label}" aria-label="${label}" data-action="${action}">${icon(name)}</button>`;
const initials=name=>name.split(/\s+/).slice(0,2).map(x=>x[0]).join('').toUpperCase();
const validAvatar=value=>/^data:image\/jpeg;base64,[A-Za-z0-9+/=]+$/.test(value||'');
const avatar=(person,size='')=>{
  const label=person?.name||'?';
  const color=Array.from(label).reduce((sum,char)=>sum+char.charCodeAt(0),0)%5;
  return `<span class="avatar shade-${color} ${size}">${validAvatar(person?.avatar)?`<img src="${person.avatar}" alt="">`:escape(initials(label))}</span>`;
};
const mark=()=>`<span class="mark">${icon('messages-square')}</span>`;
const time=value=>new Date(value).toLocaleTimeString([],{hour:'numeric',minute:'2-digit'});
const date=value=>new Date(value).toLocaleDateString([],{month:'short',day:'numeric'});
const state={user:null,id:null,directory:[],chats:[],stories:[],history:[],older:[],messageCache:new Map(),sidebar:'chats',details:true,search:'',mobileChat:false};
const person=id=>state.directory.find(user=>user.id===id) || (state.user?.id===id?state.user:null);
const selected=()=>state.chats.find(chat=>chat._id===state.id);
const other=chat=>person(chat.members.find(id=>id!==state.user.id));
const title=chat=>chat.name || other(chat)?.name || 'Conversation';
const chatAvatar=chat=>chat.name?`<span class="avatar group-avatar">${icon('users-round')}</span>`:avatar(other(chat));
const protect=(people,label,payload)=>seal(state.user.id,state.keys,people,label,payload);
const reveal=(sender,label,box)=>open(state.user.id,state.keys,sender,label,box);
let noticeTimer, pollTimer, pollGeneration=0, polling=false, recording;
function notice(message) {
  status.textContent=message;
  status.hidden=false;
  clearTimeout(noticeTimer);
  noticeTimer=setTimeout(()=>status.hidden=true,5800);
}
async function run(work) {
  try { return await work(); }
  catch(error) { notice(error.status===401?'Sign in to continue.':error.message || 'Something went wrong.'); }
}
async function api(path,data,method=data===undefined?'GET':'POST') {
  const response=await fetch('/api'+path,{method,headers:data===undefined?{}:{'Content-Type':'application/json'},body:data===undefined?undefined:JSON.stringify(data)});
  if (!response.ok) {
    const body=await response.json().catch(()=>({}));
    throw Object.assign(Error(body.error||`Request failed (${response.status}).`),{status:response.status});
  }
  return response.status===204 || response.headers.get('content-length')==='0'?null:response.json().catch(()=>null);
}
const calls=setupCalls({api,icon,person,me:()=>state.user,seal:protect,open:reveal,notice,run});
function renderLogin({email='',invite='',unlock=false}={}) {
  root.innerHTML=`<main class="login-shell">
    <section class="login-art">
      <div class="login-brand">${mark()} <span>Rahman Chat</span></div>
      <div class="orbit orbit-a"></div><div class="orbit orbit-b"></div><div class="orbit orbit-c"></div>
      <div class="hero-art" aria-hidden="true"><span class="hero-message">${icon('message-circle')}</span><span class="hero-lock">${icon('lock-keyhole')}</span><span class="hero-spark">${icon('sparkles')}</span></div>
      <div class="hero-copy"><p class="eyebrow"><span></span> YOUR PRIVATE CIRCLE</p><h1>Closer together.<br><em>Just between us.</em></h1><p>A private space to talk, share moments, and stay close to your people.</p></div>
      <div class="art-footer">${icon('shield-check')} End-to-end encrypted messages</div>
    </section>
    <section class="login-main">
      <div class="login-card">
        <div class="login-mobile-brand">${mark()} Rahman Chat</div>
        <div class="login-pip">${icon('lock-keyhole')}</div>
        <h2>${invite?'Activate your invite':unlock?'Unlock your chats':'Welcome back'}</h2><p>${invite?'Set a password to join your private circle.':unlock?'Enter your password to restore your encryption keys on this device.':'Sign in to join your private circle.'}</p>
        <form id="login-form">
          <label>Email address<span class="input-wrap">${icon('mail')}<input name="email" type="email" autocomplete="username" placeholder="you@example.com" value="${escape(email)}" required ${unlock?'readonly':''}></span></label>
          <label>Password<span class="input-wrap">${icon('lock-keyhole')}<input name="password" type="password" autocomplete="${invite?'new-password':'current-password'}" placeholder="Enter your password" required ${invite?'minlength="12"':''}><button type="button" class="icon-button" aria-label="Show password" data-action="show-password">${icon('eye')}</button></span></label>
          <button class="primary login-submit">${invite?'Activate and sign in':'Sign in'} ${icon('arrow-right')}</button>
          <div class="form-error" role="alert"></div>
        </form>
        <div class="invite-note">${icon('key-round')} Access is by invitation only.</div>
      </div>
      <div class="login-footer"><span>© ${new Date().getFullYear()} Rahman Chat</span><span>${icon('shield-check')} Private by design</span></div>
    </section>
  </main>`;
  $('login-form').onsubmit=async event=>{
    event.preventDefault();
    const form=event.currentTarget;
    const fields=new FormData(form);
    const userEmail=fields.get('email').trim().toLowerCase(), password=fields.get('password');
    const submit=form.querySelector('[type=submit],.login-submit');
    submit.disabled=true;
    form.querySelector('.form-error').textContent='';
    try {
      let stored, signup={};
      if(invite) {
        const created=await newIdentity();
        signup={invite,key:created.key,vault:await wrap(userEmail,password,created.identity)};
        stored=created.identity;
      }
      const result=await api('/login',{email:userEmail,auth:await auth(userEmail,password),...signup});
      state.keys=await importIdentity(stored && result.vault===signup.vault?stored:await unwrap(userEmail,password,result.vault));
      await deviceIdentity(userEmail,state.keys);
      history.replaceState(null,'',location.pathname);
      await enter(result.user);
    } catch(error) {
      form.querySelector('.form-error').textContent=error.message;
      submit.disabled=false;
    }
  };
}
async function enter(user) {
  state.user=user;
  state.id=null;
  state.history=[];
  state.older=[];
  state.messageCache.clear();
  state.search='';
  state.sidebar='chats';
  state.mobileChat=false;
  root.innerHTML=`<div class="workspace">
    <nav class="rail" aria-label="Main navigation">
      <div class="rail-mark" title="Rahman Chat">${mark()}</div>
      <div class="rail-main">
        ${button('message-square','Chats','nav-chat','rail-button is-active')}
        ${button('panels-top-left','Stories','nav-stories','rail-button')}
        ${button('users-round','People','nav-people','rail-button')}
      </div>
      <div class="rail-bottom">
        ${button('settings','Settings','settings','rail-button')}
        <button type="button" class="rail-profile" data-action="settings" aria-label="Your profile" id="rail-profile"></button>
      </div>
    </nav>
    <aside class="sidebar">
      <div class="sidebar-head"><div class="wordmark">RAHMAN CHAT</div><div class="section-heading"><h1 id="sidebar-title">Messages</h1>${button('square-pen','New conversation','new','new-button')}</div>
      <label class="search">${icon('search')}<input id="search" type="search" placeholder="Search chats or people" aria-label="Search chats or people"></label></div>
      <div id="sidebar-body"></div>
      <div class="sidebar-foot">${icon('shield-check')} <span>Invite-only circle</span></div>
    </aside>
    <main class="main-pane">
      <header id="chat-header" class="chat-header"></header>
      <div id="timeline" class="timeline" aria-label="Conversation"></div>
      <div id="composer-shell">
        <form id="composer"><div class="composer-field"><input id="draft" placeholder="Write a message…" aria-label="Message" autocomplete="off"><button class="send primary" aria-label="Send message">${icon('send')}</button></div>
          <div class="composer-tools">
            ${button('paperclip','Attach file','attach')}${button('smile','Stickers and GIFs','media')}${button('mic','Record voice message','voice')}${button('map-pin','Share location','location')}
            <span>${icon('lock-keyhole')} End-to-end encrypted</span>
          </div>
        </form>
        <input id="attachment" type="file" hidden>
      </div>
    </main>
    <aside class="details" id="details" aria-label="Conversation information"></aside>
  </div>`;
  $('search').oninput=event=>{state.search=event.target.value; renderSidebar();};
  $('composer').onsubmit=event=>{
    event.preventDefault();
    const draft=$('draft'), value=draft.value;
    if(value.trim()) run(async()=>{
      draft.disabled=true;
      try { await sendPayload({type:'text',value:value.trim()}); draft.value=''; }
      finally { draft.disabled=false; draft.focus(); }
    });
  };
  $('attachment').onchange=event=>{
    const file=event.target.files[0];
    event.target.value='';
    if(file) run(async()=>sendPayload(await filePayload(file)));
  };
  state.details=innerWidth>=1120;
  renderAccount();
  renderChat();
  clearInterval(pollTimer);
  ++pollGeneration;
  await refresh(true);
  pollTimer=setInterval(()=>refresh(),1550);
}
function renderAccount() {
  $('rail-profile').innerHTML=avatar(state.user,'small');
}
function bind(id,handler) {
  const form=$(id);
  form.onsubmit=event=>{
    event.preventDefault();
    const submit=form.querySelector('button[type="submit"],.primary');
    if(submit?.disabled) return;
    if(submit) submit.disabled=true;
    run(async()=>{
      try { await handler(new FormData(form)); }
      finally { if(submit) submit.disabled=false; }
    });
  };
}
function modal(title,body) {
  if(dialog.open) dialog.close();
  dialog.innerHTML=`<div class="dialog-head"><h2>${escape(title)}</h2>${button('x','Close','close')}</div>${body}`;
  dialog.showModal();
}
function peopleRows(users) {
  return users.map(user=>`<button class="person-row" data-person="${escape(user.id)}">${avatar(user)}<span><strong>${escape(user.name)}</strong><small>${user.key?'Circle member':'Invited · awaiting activation'}</small></span>${icon('chevron-right')}</button>`).join('');
}
function storyStrip() {
  const owners=[...new Set(state.stories.map(row=>row.from))];
  return `<section class="story-section"><h2>Stories</h2><div class="story-strip">
    <button data-action="add-story" class="story-chip"><span class="story-add">${icon('plus')}</span><small>Add story</small></button>
    ${owners.map(id=>`<button class="story-chip" data-story="${escape(id)}"><span class="story-ring">${avatar(person(id))}</span><small>${escape(id===state.user.id?'Your story':person(id)?.name?.split(' ')[0]||'Member')}</small></button>`).join('')}
  </div></section>`;
}
function renderSidebar() {
  if(!$('sidebar-body')) return;
  const query=state.search.trim().toLowerCase();
  const matches=user=>user?.name.toLowerCase().includes(query) || user?.id.toLowerCase().includes(query);
  const users=state.directory.filter(user=>user.id!==state.user.id && matches(user));
  $('sidebar-title').textContent=state.sidebar==='people'?'People':state.sidebar==='stories'?'Stories':'Messages';
  document.querySelectorAll('.rail-main button').forEach(node=>node.classList.toggle('is-active',node.dataset.action===('nav-'+(state.sidebar==='chats'?'chat':state.sidebar))));
  let body='';
  if(state.sidebar==='stories') body=storyStrip()+`<p class="side-empty">Stories are visible to your active circle for 24 hours.</p>`;
  if(state.sidebar==='people') body=`<h2 class="list-heading">Circle members</h2>${peopleRows(users)||'<p class="side-empty">No matching people.</p>'}`;
  if(state.sidebar==='chats') {
    const chats=state.chats.filter(chat=>title(chat).toLowerCase().includes(query)||chat.members.some(id=>id!==state.user.id&&matches(person(id))));
    body=(query?'':storyStrip())+`<h2 class="list-heading">Recent chats</h2>`;
    body+=chats.map(chat=>{
      const cached=state.messageCache.get(chat._id);
      const preview=cached?.empty?null:cached;
      return `<button class="chat-row ${state.id===chat._id?'is-selected':''}" data-chat="${chat._id}">
        ${chatAvatar(chat)}<span class="chat-row-content"><strong>${escape(title(chat))}</strong><small>${escape(preview?((preview.from===state.user.id?'You: ':'')+summary(preview.payload)):(chat.name?'Group conversation':'Private conversation'))}</small></span>
        <span class="chat-time">${escape(preview?time(preview.time):'')}</span></button>`;
    }).join('') || '<p class="side-empty">No conversations yet.</p>';
    if(query) body+=`<h2 class="list-heading">People</h2>${peopleRows(users)||'<p class="side-empty">No matching people.</p>'}`;
  }
  if($('sidebar-body').innerHTML!==body && $('sidebar-body').dataset.render!==body) {
    $('sidebar-body').innerHTML=body;
    $('sidebar-body').dataset.render=body;
  }
}
const summary=payload=>payload?.type==='text'?payload.value:({file:'Attachment',voice:'Voice message',location:'Shared location',sticker:'Sticker',gif:'GIF'}[payload?.type]||'Encrypted message');
function renderChat() {
  const chat=selected();
  const workspace=root.firstElementChild;
  workspace.classList.toggle('details-open',Boolean(chat&&state.details));
  workspace.classList.toggle('mobile-chat',state.mobileChat);
  $('composer-shell').hidden=!chat;
  $('details').hidden=!chat||!state.details;
  if(!chat) {
    $('chat-header').innerHTML=`<span class="header-brand">${mark()} Rahman Chat</span>`;
    $('timeline').innerHTML=`<div class="empty-chat"><div class="login-pip">${icon('message-square')}</div><h2>Your private conversations</h2><p>Choose a chat or start one with someone in your circle.</p><button class="primary" data-action="new">${icon('square-pen')} New conversation</button></div>`;
    return;
  }
  const subtitle=chat.name?`${chat.members.length} members`:'Private conversation';
  $('chat-header').innerHTML=`<div class="chat-heading">${button('arrow-left','Back to conversations','back','mobile-back')}${chatAvatar(chat)}<div><h2>${escape(title(chat))}</h2><small>${escape(subtitle)}</small></div></div>
    <div class="header-actions">${button('video','Start video call','video')}${button('panel-right','Conversation details','details',state.details?'selected-tool':'')}</div>`;
  $('details').innerHTML=`<div class="details-head"><h2>Conversation info</h2>${button('x','Close details','details')}</div>
    <div class="details-hero">${chatAvatar(chat)}<h3>${escape(title(chat))}</h3><p>${escape(subtitle)}</p></div>
    <div class="details-section"><div class="details-label"><h3>Members</h3><span>${chat.members.length}</span></div>
    ${chat.members.map(id=>`<button class="member-row" data-safety="${escape(id)}">${avatar(person(id),'small')}<span>${escape(person(id)?.name || id)}${id===state.user.id?' <small>(you)</small>':''}</span>${icon('chevron-right')}</button>`).join('')}</div>
    <div class="details-section"><h3>Privacy</h3><div class="privacy-card"><span>${icon('shield-check')}</span><div><strong>End-to-end encrypted</strong><p>Messages can be read by the people in this conversation.</p></div></div></div>`;
  renderMessages(true);
}
function messageContent(payload) {
  if(!payload) return 'This message could not be verified or decrypted.';
  if(payload.type==='text'||payload.type==='sticker') return escape(payload.value);
  if(payload.type==='gif' && ['hello','spark','party'].includes(payload.value)) return `<img class="gif" src="/media/${payload.value}.gif" alt="${payload.value} GIF">`;
  if(payload.type==='location') {
    const {lat,lon}=payload;
    if(!Number.isFinite(lat)||!Number.isFinite(lon)||Math.abs(lat)>90||Math.abs(lon)>180) return 'Invalid location';
    return `<a class="attachment-link" href="https://www.openstreetmap.org/?mlat=${lat}&amp;mlon=${lon}#map=16/${lat}/${lon}" target="_blank" rel="noreferrer">${icon('map-pin')}<span>View shared location <small>${lat.toFixed(5)}, ${lon.toFixed(5)}</small></span></a>`;
  }
  if(payload.type==='voice') return '<span class="voice-player"></span>';
  if(payload.type==='file') return `<button class="attachment-link file-download">${icon('file-down')}<span>${escape(payload.name)}<small>Download attachment</small></span></button>`;
  return 'Unsupported message';
}
function blobOf(payload, type='application/octet-stream') {
  return new Blob([Uint8Array.from(atob(payload.data),letter=>letter.charCodeAt(0))],{type});
}
const objectURLs=new Set();
function audioOf(payload) {
  const mime=/^audio\/(webm|ogg|mp4)(;.*)?$/.test(payload.mime)?payload.mime:'audio/webm';
  const url=URL.createObjectURL(blobOf(payload,mime));
  objectURLs.add(url);
  const audio=document.createElement('audio');
  audio.controls=true;
  audio.preload='none';
  audio.src=url;
  return audio;
}
function renderMessages(force=false,preserveTop=false) {
  const timeline=$('timeline'), chat=selected();
  if(!timeline||!chat) return;
  const rows=[...state.older,...state.history];
  const key=chat._id+rows.map(row=>row._id+String(!!row.payload)).join(',');
  if(!force && timeline.dataset.key===key) return;
  timeline.dataset.key=key;
  const previousHeight=timeline.scrollHeight, previousTop=timeline.scrollTop;
  const nearBottom=previousHeight-previousTop-timeline.clientHeight<95;
  objectURLs.forEach(url=>URL.revokeObjectURL(url));
  objectURLs.clear();
  if(!rows.length) {
    timeline.innerHTML=`<div class="empty-chat"><div class="login-pip">${icon('message-circle')}</div><h2>Start the conversation</h2><p>Send a message to ${escape(title(chat))}.</p></div>`;
    return;
  }
  let day='';
  timeline.innerHTML=((state.history.length>=20 || state.older.length>0) && !state.noOlder?'<button class="load-older" data-action="older">Load earlier messages</button>':'')+rows.map(row=>{
    const own=row.from===state.user.id;
    const sender=person(row.from);
    const nextDay=date(row.time);
    const separator=day===nextDay?'':`<div class="day-divider"><span>${nextDay===date(Date.now())?'Today':escape(nextDay)}</span></div>`;
    day=nextDay;
    return separator+`<article class="message ${own?'own':''}" data-message="${row._id}">
      ${own?'':avatar(sender,'small')}<div class="message-body"><div class="message-meta">${own?'You':escape(sender?.name||'Member')} <time>${escape(time(row.time))}</time></div>
      <div class="bubble ${row.payload?.type==='sticker'?'sticker':''}">${messageContent(row.payload)}</div></div></article>`;
  }).join('');
  for(const row of rows) {
    const node=timeline.querySelector('[data-message="'+row._id+'"]');
    if(row.payload?.type==='voice') run(()=>node.querySelector('.voice-player').append(audioOf(row.payload)));
    const file=node.querySelector('.file-download');
    if(file) file.onclick=()=>run(()=>{
      const url=URL.createObjectURL(blobOf(row.payload));
      const link=document.createElement('a');
      link.href=url;
      link.download=row.payload.name || 'attachment';
      link.click();
      setTimeout(()=>URL.revokeObjectURL(url),10000);
    });
  }
  if(preserveTop) timeline.scrollTop=timeline.scrollHeight-previousHeight+previousTop;
  else if(force||nearBottom) timeline.scrollTop=timeline.scrollHeight;
}
async function decode(rows,label) {
  return Promise.all(rows.map(async row=>{
    if(row.payload) return row;
    try { return {...row,payload:await reveal(person(row.from),label,row.box)}; }
    catch { return row; }
  }));
}
async function messages(chat,earlier=false) {
  const edge=earlier?(state.older[0] || state.history[0]):state.history.at(-1);
  const range=edge?`?${earlier?'before':'after'}=${edge.time}&cursor=${edge._id}`:'';
  const rows=await api(`/chats/${chat._id}/messages`+range);
  if(state.id!==chat._id) return;
  const decoded=await decode(rows,'chat:'+chat._id);
  if(state.id!==chat._id) return;
  const known=new Set([...state.older,...state.history].map(row=>row._id));
  const incoming=decoded.filter(row=>!known.has(row._id));
  if(earlier) {
    state.older=[...incoming,...state.older];
    state.noOlder=rows.length<20;
  } else {
    state.history=[...state.history,...incoming].sort((a,b)=>a.time-b.time || (a._id<b._id?-1:1));
    if(edge && state.history.length>20) state.older.push(...state.history.splice(0,state.history.length-20));
    if(state.history.length) state.messageCache.set(chat._id,state.history.at(-1));
  }
  renderMessages(earlier,earlier);
}
async function refresh(initial=false) {
  if(!state.user || polling&&!initial) return;
  polling=true;
  const generation=pollGeneration;
  try {
    const [directory,chats,stories]=await Promise.all([api('/directory'),api('/chats'),api('/stories')]);
    if(generation!==pollGeneration) return;
    const headerChanged=JSON.stringify(state.directory)!==JSON.stringify(directory);
    state.directory=directory;
    state.user=person(state.user.id);
    state.chats=chats;
    state.stories=stories;
    if (!selected() && chats.length) state.id=chats[0]._id;
    if(initial||headerChanged) { renderAccount(); renderChat(); }
    if(selected()) await messages(selected());
    const previews=state.chats.filter(chat=>chat._id!==state.id && (state.messageCache.get(chat._id)?.time||0)<chat.updated);
    await Promise.all(previews.slice(0,12).map(async chat=>{
      const rows=await api('/chats/'+chat._id+'/messages?latest=1');
      if(rows.length && generation===pollGeneration) {
        const [last]=await decode(rows.slice(-1),'chat:'+chat._id);
        if(generation===pollGeneration && last.time>=(state.messageCache.get(chat._id)?.time||0)) state.messageCache.set(chat._id,last);
      } else if(!rows.length && generation===pollGeneration) state.messageCache.set(chat._id,{time:chat.updated,empty:true});
    }));
    if(generation!==pollGeneration) return;
    renderSidebar();
    await calls.poll(chats);
  } catch(error) {
    if(generation!==pollGeneration) return;
    if(error.status===401) await exit(false);
    else if(initial) notice(error.message);
  } finally { if(generation===pollGeneration) polling=false; }
}
async function chooseChat(chat) {
  if(!chat) return;
  state.mobileChat=true;
  if(state.id!==chat._id) {
    state.id=chat._id;
    state.history=[];
    state.older=[];
    state.noOlder=false;
    $('draft').value='';
  }
  state.sidebar='chats';
  state.search='';
  $('search').value='';
  renderChat();
  renderSidebar();
  await messages(chat);
  renderSidebar();
}
async function createChat(ids,name='') {
  const chat=await api('/chats',{members:ids,name});
  if(!state.chats.some(item=>item._id===chat._id)) state.chats.unshift(chat);
  if(dialog.open) dialog.close();
  await chooseChat(chat);
}
async function sendPayload(payload,chat=selected()) {
  if(!chat) throw Error('Choose a conversation first.');
  const box=await protect(chat.members.map(person),'chat:'+chat._id,payload);
  await api('/chats/'+chat._id+'/messages',{box});
  if(state.id===chat._id) await messages(chat);
  renderSidebar();
}
async function filePayload(file,type='file') {
  if(file.size>3500000) throw Error('Choose a file under 3.5 MB.');
  return {type,name:file.name,mime:file.type,data:base64(await file.arrayBuffer())};
}
function newConversation() {
  const users=state.directory.filter(user=>user.id!==state.user.id);
  modal('New conversation',`<div class="dialog-body"><h3>Direct message</h3>${peopleRows(users)||'<p>There are no other members yet.</p>'}
    <button class="secondary full" data-action="new-group">${icon('users-round')} Create a group</button></div>`);
}
function group() {
  const users=state.directory.filter(user=>user.id!==state.user.id);
  modal('Create group',`<form id="group-form" class="dialog-body"><label>Group name<input name="name" required maxlength="60" placeholder="e.g. The inner circle"></label>
    <fieldset><legend>Choose at least two members</legend>${users.map(user=>`<label class="checkbox"><input type="checkbox" name="members" value="${escape(user.id)}">${avatar(user,'small')}${escape(user.name)}</label>`).join('')}</fieldset><button class="primary">Create group</button></form>`);
  bind('group-form',async data=>{
    const members=data.getAll('members');
    if(members.length<2) throw Error('Choose at least two other members.');
    await createChat(members,data.get('name'));
  });
}
function imageFile(file) {
  if(!/^image\/(jpeg|png|webp|gif|avif)$/.test(file.type) || file.size>12000000) throw Error('Choose a supported image under 12 MB.');
  return createImageBitmap(file);
}
async function photo(file,limit) {
  const image=await imageFile(file);
  const scale=Math.min(1,limit/Math.max(image.width,image.height));
  const canvas=document.createElement('canvas');
  canvas.width=Math.max(1,Math.round(scale*image.width));
  canvas.height=Math.max(1,Math.round(scale*image.height));
  const ctx=canvas.getContext('2d');
  ctx.fillStyle='#fff';
  ctx.fillRect(0,0,canvas.width,canvas.height);
  ctx.drawImage(image,0,0,canvas.width,canvas.height);
  image.close();
  return canvas.toDataURL('image/jpeg',.84);
}
function settings() {
  const user=state.user;
  modal('Your settings',`<div class="dialog-body settings-body"><form id="profile-form">
    <div class="profile-edit"><div id="profile-preview">${avatar(user)}</div><label>Profile picture<input name="photo" type="file" accept="image/jpeg,image/png,image/webp,image/gif,image/avif"></label></div>
    <label>Display name<input name="name" value="${escape(user.name)}" required maxlength="60"></label>
    <label>About<input name="bio" value="${escape(user.bio)}" maxlength="200" placeholder="A little about you"></label>
    <label>Email address<input value="${escape(user.id)}" readonly></label>
    <div class="actions"><button class="primary">Save profile</button><button type="button" class="secondary" data-action="password">Change password</button></div>
    </form><button class="signout" data-action="logout">${icon('log-out')} Sign out of this device</button></div>`);
  let newAvatar=user.avatar;
  const input=$('profile-form').elements.photo;
  input.onchange=()=>run(async()=>{
    if(!input.files[0]) return;
    newAvatar=await photo(input.files[0],360);
    $('profile-preview').innerHTML=avatar({...user,avatar:newAvatar});
  });
  bind('profile-form',async data=>{
    const file=data.get('photo');
    if(file.size) newAvatar=await photo(file,360);
    const profile={name:data.get('name').trim(),bio:data.get('bio'),avatar:newAvatar};
    await api('/profile',profile,'PATCH');
    state.directory=state.directory.map(member=>member.id===user.id?{...member,...profile}:member);
    state.user={...user,...profile};
    renderAccount();
    renderChat();
    dialog.close();
    notice('Profile saved.');
  });
}
function password() {
  modal('Change password',`<form id="password-form" class="dialog-body">
    <label>Current password<input type="password" name="current" autocomplete="current-password" required></label>
    <label>New password<input type="password" name="next" minlength="12" autocomplete="new-password" required></label>
    <label>Confirm new password<input type="password" name="confirm" minlength="12" autocomplete="new-password" required></label>
    <button class="primary">Update password</button></form>`);
  bind('password-form',async data=>{
    const current=data.get('current'), next=data.get('next'), email=state.user.id;
    if(next!==data.get('confirm')) throw Error('The new passwords must match.');
    const response=await api('/me');
    const identity=await unwrap(email,current,response.vault).catch(()=>{throw Error('Check your current password.');});
    await api('/password',{current:await auth(email,current),auth:await auth(email,next),vault:await wrap(email,next,identity)});
    dialog.close();
    notice('Password updated. Other sessions have been signed out.');
  });
}
function addStory() {
  modal('Share a story',`<form id="story-form" class="dialog-body"><p>Visible to your active circle for 24 hours.</p>
    <label>Caption<textarea name="caption" maxlength="500" placeholder="What are you sharing today?"></textarea></label>
    <label>Photo<input name="photo" type="file" accept="image/jpeg,image/png,image/webp,image/gif,image/avif"></label>
    <label>Card color<select name="theme"><option value="blue">Blue</option><option value="ink">Midnight</option><option value="violet">Indigo</option></select></label>
    <button class="primary">Share story</button></form>`);
  bind('story-form',async data=>{
    const caption=data.get('caption').trim(), file=data.get('photo');
    if(!caption&&!file.size) throw Error('Add a caption or a photo.');
    const image=file.size?await photo(file,1400):'';
    const members=(await api('/directory')).filter(user=>user.key);
    const nonce=crypto.randomUUID();
    const box=await protect(members,'story:'+nonce,{caption,image,theme:data.get('theme')});
    await api('/stories',{box,nonce});
    dialog.close();
    await refresh(true);
  });
}
async function story(id,index=0) {
  const stories=state.stories.filter(row=>row.from===id && new Date(row.expires)>new Date());
  const row=stories[index];
  if(!row) return;
  const item=await reveal(person(id),'story:'+row.nonce,row.box);
  const theme=['blue','ink','violet'].includes(item.theme)?item.theme:'blue';
  modal(person(id)?.name||'Story',`<div class="story-view"><div class="story-card theme-${theme}">
    <div class="story-progress">${stories.map((_,n)=>`<span class="${n<=index?'filled':''}"></span>`).join('')}</div>
    ${validAvatar(item.image)?`<img class="story-photo" src="${item.image}" alt="Story photo">`:''}
    ${item.caption?`<p>${escape(item.caption)}</p>`:''}
    </div><div class="story-controls">
    <button class="secondary" data-story="${escape(id)}" data-index="${index-1}" ${index===0?'disabled':''}>${icon('chevron-left')} Previous</button>
    ${id===state.user.id?button('trash-2','Delete story','delete-story'):''}
    <button class="secondary" data-story="${escape(id)}" data-index="${index+1}" ${index===stories.length-1?'disabled':''}>Next ${icon('chevron-right')}</button></div></div>`);
  const remove=dialog.querySelector('[data-action=delete-story]');
  if(remove) remove.onclick=()=>run(async()=>{
    if(!confirm('Delete this story for everyone?')) return;
    await api('/stories/'+row._id,undefined,'DELETE');
    dialog.close();
    await refresh(true);
  });
}
function media() {
  modal('Stickers and GIFs',`<div class="dialog-body"><h3>Stickers</h3><div class="sticker-grid">${['👋','💙','✨','🎉','🙌','😂','🫶','☕'].map(value=>`<button data-media="sticker" data-value="${value}">${value}</button>`).join('')}</div>
    <h3>GIFs</h3><div class="gif-grid">${['hello','spark','party'].map(value=>`<button data-media="gif" data-value="${value}"><img src="/media/${value}.gif" alt="Send ${value} GIF"></button>`).join('')}</div></div>`);
}
function locationDialog() {
  const chat=selected();
  modal('Share your location',`<div class="dialog-body"><p>Send your current coordinates to ${escape(title(chat))}. Your location is captured once when you choose Share.</p><button class="primary" data-action="confirm-location">${icon('map-pin')} Share current location</button></div>`);
}
async function shareLocation() {
  const chat=selected();
  const node=dialog.querySelector('[data-action=confirm-location]');
  if(node.disabled) return;
  node.disabled=true;
  try {
    const {coords}=await new Promise((resolve,reject)=>navigator.geolocation.getCurrentPosition(resolve,()=>reject(Error('Location is unavailable or permission was denied.')),{timeout:12000,maximumAge:0}));
    await sendPayload({type:'location',lat:coords.latitude,lon:coords.longitude},chat);
    dialog.close();
  } finally { node.disabled=false; }
}
async function voice() {
  if(recording) { if(recording.recorder.state!=='inactive') recording.recorder.stop(); return; }
  if(!navigator.mediaDevices?.getUserMedia || typeof MediaRecorder==='undefined') throw Error('Voice recording is unavailable in this browser.');
  const chat=selected();
  const stream=await navigator.mediaDevices.getUserMedia({audio:true});
  let recorder;
  try { recorder=new MediaRecorder(stream); }
  catch(error) { stream.getTracks().forEach(track=>track.stop()); throw error; }
  const chunks=[];
  const item={recorder,stream,cancelled:false};
  recording=item;
  const control=document.querySelector('[data-action=voice]');
  control.classList.add('recording');
  control.setAttribute('aria-label','Stop recording');
  control.title='Stop recording';
  recorder.ondataavailable=event=>chunks.push(event.data);
  recorder.onstop=()=>{
    clearTimeout(item.timeout);
    stream.getTracks().forEach(track=>track.stop());
    if(recording===item) recording=null;
    control.classList.remove('recording');
    control.setAttribute('aria-label','Record voice message');
    control.title='Record voice message';
    if(!item.cancelled) run(async()=>sendPayload(await filePayload(new File(chunks,'voice-message',{type:recorder.mimeType}),'voice'),chat));
  };
  recorder.start();
  item.timeout=setTimeout(()=>{if(recorder.state!=='inactive') recorder.stop();},120000);
  notice('Recording. Press the microphone again to send.');
}
async function exit(remote=true) {
  ++pollGeneration;
  polling=false;
  clearInterval(pollTimer);
  if(recording) {
    recording.cancelled=true;
    if(recording.recorder.state!=='inactive') recording.recorder.stop();
  }
  await calls.leave(remote);
  if(remote) await api('/logout',{}).catch(error=>{if(error.status!==401) throw error;});
  if(state.user) await deviceIdentity(state.user.id,null);
  objectURLs.forEach(url=>URL.revokeObjectURL(url));
  objectURLs.clear();
  Object.assign(state,{user:null,keys:null,chats:[],directory:[],history:[],older:[],stories:[]});
  state.messageCache.clear();
  if(dialog.open) dialog.close();
  dialog.replaceChildren();
  renderLogin();
}
const actions={
  'show-password':node=>{
    const input=node.parentElement.querySelector('input');
    const show=input.type==='password';
    input.type=show?'text':'password';
    node.innerHTML=icon(show?'eye-off':'eye');
    node.setAttribute('aria-label',show?'Hide password':'Show password');
  },
  'nav-chat':()=>navigate('chats'),'nav-stories':()=>navigate('stories'),'nav-people':()=>navigate('people'),
  back:()=>{state.mobileChat=false; root.firstElementChild.classList.remove('mobile-chat');},
  details:()=>{state.details=!state.details; renderChat();},
  new:newConversation,'new-group':group,settings,password,logout:()=>exit(),
  close:()=>dialog.close(),'add-story':addStory,media,voice,location:locationDialog,'confirm-location':shareLocation,
  attach:()=>$('attachment').click(),older:()=>messages(selected(),true),
  video:()=>calls.start(selected(),title(selected()))
};
function navigate(sidebar) {
  state.sidebar=sidebar;
  state.search='';
  state.mobileChat=false;
  $('search').value='';
  root.firstElementChild.classList.remove('mobile-chat');
  renderSidebar();
}
document.addEventListener('click',event=>{
  const node=event.target.closest('button');
  if(!node || node.disabled) return;
  const {action,chat,person:id,story:owner,index,media:type,value,safety}=node.dataset;
  if(action && actions[action]) run(()=>actions[action](node));
  if(chat) run(()=>chooseChat(state.chats.find(row=>row._id===chat)));
  if(id) run(()=>createChat([id]));
  if(owner) run(()=>story(owner,Number(index||0)));
  if(type) run(async()=>{await sendPayload({type,value}); dialog.close();});
  if(safety) run(async()=>{
    const user=person(safety);
    const code=user.key?(await fingerprint(user.key)).match(/.{4}/g).join(' '):'This member has not activated their invitation.';
    modal(user.name,`<div class="dialog-body"><p>${escape(user.bio)}</p><h3>Safety fingerprint</h3><p>Compare this fingerprint with the member through a trusted channel.</p><code class="fingerprint">${escape(code)}</code></div>`);
  });
});
async function start() {
  const invitation=new URLSearchParams(location.hash.slice(1));
  if(invitation.has('invite')) return renderLogin({invite:invitation.get('invite'),email:invitation.get('email')||''});
  try {
    const {user}=await api('/me');
    state.keys=await deviceIdentity(user.id);
    if(state.keys) return enter(user);
    return renderLogin({email:user.id,unlock:true});
  } catch { renderLogin(); }
}
start();
