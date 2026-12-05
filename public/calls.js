export function setupCalls({api,icon,person,me,seal,open,notice,run}) {
  const panel=document.querySelector('#call');
  let active, incoming, ringTimer;
  const seen=new Set();
  const signalLabel = ({chat,call,from,to,type}) => JSON.stringify(['call',chat,call,from,to,type]);
  async function send(state,to,type,data=null) {
    const {chat,call}=state;
    const label=signalLabel({chat,call,from:me().id,to,type});
    const box=await seal([person(to)],label,data);
    await api('/chats/'+chat+'/signal',{to,call,type,data:box});
  }
  async function broadcast(state,type) {
    const results=await Promise.allSettled(state.members.filter(id=>id!==me().id).map(id=>send(state,id,type)));
    if (results.some(result=>result.status==='rejected')) notice('Some call participants could not be reached.');
  }
  function button(name,label,handler) {
    const node=document.createElement('button');
    node.innerHTML=icon(name)+label;
    node.onclick=()=>run(handler);
    return node;
  }
  function frame(title) {
    panel.replaceChildren();
    panel.hidden=false;
    const heading=document.createElement('h2');
    heading.textContent=title;
    panel.append(heading);
  }
  function video(state,id,stream,muted=false) {
    if (!state.grid.isConnected) return;
    let tile=state.tiles.get(id);
    if (!tile) {
      tile=document.createElement('figure');
      const video=document.createElement('video');
      video.autoplay=true;
      video.playsInline=true;
      video.muted=muted;
      const caption=document.createElement('figcaption');
      caption.textContent=muted?'You':person(id)?.name || 'Member';
      tile.append(video,caption);
      state.tiles.set(id,tile);
      state.grid.append(tile);
    }
    tile.firstChild.srcObject=stream;
  }
  async function begin(state,type) {
    if (active) throw Error('End the current call first.');
    if (!navigator.mediaDevices?.getUserMedia) throw Error('Camera and microphone access requires HTTPS.');
    incoming=null;
    clearTimeout(ringTimer);
    active=state;
    try {
      state.iceServers=await api('/ice');
      state.stream=await navigator.mediaDevices.getUserMedia({audio:true,video:true});
      if (active!==state) {
        state.stream.getTracks().forEach(track=>track.stop());
        return;
      }
      state.peers=new Map();
      state.tiles=new Map();
      state.pending=new Map();
      state.grid=document.createElement('div');
      state.grid.className='video-grid';
      frame(state.title);
      panel.append(state.grid);
      video(state,me().id,state.stream,true);
      const actions=document.createElement('div');
      actions.className='actions';
      actions.append(
        button('mic','Mute',()=>toggleTrack(state,actions.children[0],'audio','mic','mic-off','Mute','Unmute')),
        button('video','Camera off',()=>toggleTrack(state,actions.children[1],'video','video','video-off','Camera off','Camera on')),
        button('phone-off','End call',()=>leave(true))
      );
      panel.append(actions);
      await broadcast(state,type);
    } catch(error) {
      await leave(false);
      throw error;
    }
  }
  function toggleTrack(state,button,kind,on,off,label,other) {
    const tracks=state.stream.getTracks().filter(track=>track.kind===kind);
    const enabled=!tracks[0]?.enabled;
    tracks.forEach(track=>{track.enabled=enabled;});
    button.innerHTML=icon(enabled?on:off)+(enabled?label:other);
  }
  function peer(state,id) {
    if (state.peers.has(id)) return state.peers.get(id);
    const pc=new RTCPeerConnection({iceServers:state.iceServers});
    const connection={pc,makingOffer:false,ignoreOffer:false};
    state.peers.set(id,connection);
    state.stream.getTracks().forEach(track=>pc.addTrack(track,state.stream));
    pc.ontrack=event=>video(state,id,event.streams[0]);
    pc.onicecandidate=event=>{
      if(event.candidate && active===state) run(()=>send(state,id,'ice',event.candidate.toJSON()));
    };
    pc.onconnectionstatechange=()=>{
      if (pc.connectionState==='failed') notice('A video connection failed. Check the TURN configuration or try again.');
    };
    return connection;
  }
  async function leave(notify) {
    const state=active;
    active=null;
    incoming=null;
    clearTimeout(ringTimer);
    panel.hidden=true;
    panel.replaceChildren();
    state?.stream?.getTracks().forEach(track=>track.stop());
    state?.peers?.forEach(({pc})=>pc.close());
    if (state && notify) await broadcast(state,'leave');
  }
  async function handle(row,data,chats) {
    const {chat,call,from,type}=row;
    const conversation=chats.find(item=>item._id===chat);
    if (!conversation) return;
    if (type==='invite') {
      if (active || incoming) return;
      incoming={chat,call,host:from,members:conversation.members,title:conversation.name || 'Video call'};
      const state=incoming;
      ringTimer=setTimeout(()=>{if(incoming===state) leave(false);},90000);
      frame('Video call from '+person(from).name);
      panel.append(button('video','Join',()=>begin(state,'join')),button('phone-off','Decline',async()=>{
        incoming=null;
        panel.hidden=true;
        await send(state,from,'decline');
      }));
      return;
    }
    const state=active;
    if (!state || state.call!==call) {
      if (incoming?.call===call && incoming.host===from && type==='leave') await leave(false);
      return;
    }
    if (!state.peers) return;
    if (type==='leave' || type==='decline') {
      state.peers.get(from)?.pc.close();
      state.peers.delete(from);
      state.tiles.get(from)?.remove();
      state.tiles.delete(from);
      state.pending.delete(from);
      if (state.members.length===2) {
        await leave(false);
        notice(type==='decline'?'Call declined.':'Call ended.');
      }
      return;
    }
    const connection=peer(state,from);
    const {pc}=connection;
    if (type==='join') {
      if (pc.signalingState!=='stable' || connection.makingOffer) return;
      connection.makingOffer=true;
      try {
        await pc.setLocalDescription(await pc.createOffer());
        await send(state,from,'offer',pc.localDescription.toJSON());
      } finally { connection.makingOffer=false; }
    }
    if (type==='offer' || type==='answer') {
      const collision=type==='offer' && (connection.makingOffer || pc.signalingState!=='stable');
      connection.ignoreOffer=collision && me().id<from;
      if (connection.ignoreOffer) return;
      await pc.setRemoteDescription(data);
      for (const candidate of state.pending.get(from) || []) await pc.addIceCandidate(candidate).catch(()=>{});
      state.pending.delete(from);
      if (type==='offer') {
        await pc.setLocalDescription(await pc.createAnswer());
        await send(state,from,'answer',pc.localDescription.toJSON());
      }
    }
    if (type==='ice' && !connection.ignoreOffer) {
      if (pc.remoteDescription) await pc.addIceCandidate(data).catch(()=>{});
      else state.pending.set(from,[...(state.pending.get(from)||[]),data]);
    }
  }
  return {
    start:async(chat,title)=>{
      if (chat.members.some(id=>!person(id)?.key)) throw Error('Everyone in this chat must activate their invitation before calling.');
      await begin({chat:chat._id,call:crypto.randomUUID(),members:chat.members,title},'invite');
    },
    leave,
    poll:async chats=>{
      for (const row of await api('/signals')) {
        if (!chats.some(chat=>chat._id===row.chat) || (active?.call===row.call && !active.peers)) continue;
        if (!seen.has(row._id)) {
          try { await handle(row,await open(person(row.from),signalLabel(row),row.data),chats); }
          catch (error) { notice(error.message); }
          seen.add(row._id);
        }
        await api('/signals/ack',{id:row._id});
        seen.delete(row._id);
      }
    }
  };
}
