import 'dotenv/config';
import express from 'express';
import { rateLimit } from 'express-rate-limit';
import { MongoClient } from 'mongodb';
import { randomBytes, createHash, scryptSync, timingSafeEqual } from 'node:crypto';
import { createInterface } from 'node:readline/promises';

const demo = process.argv.includes('--demo');
const port = Number(process.env.PORT || 3000);
const localOrigin = new URL(`http://localhost:${port}`).origin;
const renderOrigin = process.env.RENDER_EXTERNAL_URL;
const origin = demo ? localOrigin : process.env.APP_ORIGIN || renderOrigin;
const host = !demo && renderOrigin ? '0.0.0.0' : '127.0.0.1';
const local = origin === localOrigin;
if (!demo && (!process.env.MONGODB_URI || !origin || new URL(origin).origin !== origin || (!local && !origin.startsWith('https://')))) {
  throw Error('Set MONGODB_URI and APP_ORIGIN to an HTTPS origin or the localhost URL for this port.');
}
const client = demo ? null : await new MongoClient(process.env.MONGODB_URI).connect();
const db = client?.db(process.env.MONGODB_DATABASE || 'rahman_chat');
const tables = new Map();
const table = name => {
  if (!tables.has(name)) tables.set(name, new Map());
  return tables.get(name);
};
const get = async (name, id) => db ? db.collection(name).findOne({_id:id}) : table(name).get(id);
const put = async (name, row) => db ? db.collection(name).insertOne(row) : table(name).set(row._id, row);
const patch = async (name, id, data, match = {}) => {
  if (db) return (await db.collection(name).updateOne({_id:id,...match}, {$set:data})).modifiedCount;
  const row = table(name).get(id);
  if (!row || !Object.entries(match).every(([key,value]) => row[key] === value)) return 0;
  table(name).set(id, {...row,...data});
  return 1;
};
const del = async (name, id) => db ? db.collection(name).deleteOne({_id:id}) : table(name).delete(id);
async function deleteInteractions(scope,target) {
  if (db) await db.collection('interactions').deleteMany({scope,target});
  else for (const [id,row] of table('interactions')) {
    if (row.scope===scope && row.target===target) table('interactions').delete(id);
  }
}
const list = async (name, query, test, sort, limit=100) => db ?
  db.collection(name).find(query).sort(sort).limit(limit).toArray() :
  Array.from(table(name).values()).filter(test).sort((a,b) => {
    for (const [key, direction] of Object.entries(sort)) {
      if (a[key] < b[key]) return -direction;
      if (a[key] > b[key]) return direction;
    }
    return 0;
  }).slice(0,limit);
const token = () => randomBytes(32).toString('hex');
const digest = value => createHash('sha256').update(value).digest('hex');
async function upsert(name, id, data) {
  if (db) await db.collection(name).updateOne({_id:id}, {$set:data}, {upsert:true});
  else table(name).set(id, {_id:id,...data});
}
const secret = value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value);
const uuid = value => typeof value === 'string' && /^[a-f0-9-]{36}$/i.test(value);
const text = (value, size) => typeof value === 'string' && value.length <= size;
const expires = seconds => new Date(Date.now()+seconds*1000);
const makeHash = (value, salt) => scryptSync(value,salt,32).toString('hex');
const emailValid = value => text(value,254) && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
const check = (value, row) => timingSafeEqual(Buffer.from(row.hash,'hex'),Buffer.from(makeHash(value,row.salt),'hex'));
const dummy = {hash:'0'.repeat(64),salt:token()};
const boxValid = (box, ids) => box && text(box.ephemeral,64) && text(box.iv,32) && text(box.data,7200000) && text(box.sig,128) && box.keys &&
  Object.keys(box.keys).length === ids.length && ids.every(id => text(box.keys[id],128));
const view = ({_id,name,avatar,bio,key}) => ({id:_id,name,avatar,bio,key});
const dir = () => list('users',{},()=>true,{name:1});
const createUser = async (email,name) => {
  const invite = token();
  await put('users',{_id:email,name,avatar:'',bio:'',salt:token(),hash:'',invite:digest(invite),version:0});
  return invite;
};
if (db) {
  await Promise.all(['sessions','stories','signals','live'].map(name => db.collection(name).createIndex({expires:1},{expireAfterSeconds:0})));
  await db.collection('messages').createIndex({chat:1,time:-1,_id:-1});
  await db.collection('receipts').createIndex({chat:1,message:1});
  await db.collection('clearedChats').createIndex({owner:1});
  await db.collection('interactions').createIndex({scope:1,target:1});
  await db.collection('interactions').createIndex({expires:1},{expireAfterSeconds:0});
  await db.collection('drives').createIndex({owner:1,ownerKey:1,_id:1});
}
if (process.argv.includes('--invite')) {
  const [, , , email, ...name] = process.argv;
  if (!emailValid(email) || !name.join(' ').trim() || name.join(' ').length > 60) throw Error('Usage: npm run invite -- member@example.com "Display name"');
  console.log('One-time invitation code:', await createUser(email.toLowerCase(),name.join(' ')));
  await client.close();
  process.exit();
}
if (demo) {
  for (const [local,name] of Object.entries({alex:'Alex Morgan',maya:'Maya Chen',jordan:'Jordan Lee',sam:'Sam Rivera',taylor:'Taylor Reed'})) {
    const email = local+'@example.com';
    console.log(email,await createUser(email,name));
  }
}
const app = express();
app.disable('x-powered-by');
if (!local) app.set('trust proxy',1);
app.use('/api', (req,res,next) => {
  res.set('Cache-Control','no-store');
  if (req.method !== 'GET' && req.get('origin') !== origin) return res.sendStatus(403);
  next();
});
app.use('/api', express.json({limit:'8mb'}));
const limit = rateLimit({windowMs:15*60*1000,limit:40,standardHeaders:'draft-7',legacyHeaders:false});
async function session(res,user) {
  const id = token();
  const duration = 60*60*24*30;
  await put('sessions',{_id:digest(id),user:user._id,version:user.version,expires:expires(duration)});
  res.json({user:view(user),vault:user.vault,token:id});
}
app.post('/api/login',limit,async (req,res) => {
  const {email,auth,invite,key,vault} = req.body;
  if (!emailValid(email) || !secret(auth)) return res.status(400).json({error:'Check your email and password.'});
  const user = await get('users',email.toLowerCase());
  if (user?.invite && secret(invite) && user.invite === digest(invite) && text(key?.exchange,44) && text(key?.signing,44) && text(vault,10000)) {
    const data = {invite:null,key,vault,hash:makeHash(auth,user.salt)};
    if (await patch('users',user._id,data,{invite:user.invite})) return session(res,{...user,...data});
  }
  const valid = check(auth,user?.hash ? user : dummy);
  if (!user?.hash || !valid) return res.status(401).json({error:'Sign-in failed. Check your credentials or invitation code.'});
  await session(res,user);
});
app.use('/api',async (req,res,next) => {
  const id = req.get('authorization')?.match(/^Bearer ([a-f0-9]{64})$/)?.[1];
  const current = secret(id) && await get('sessions',digest(id));
  const user = current && current.expires > new Date() && await get('users',current.user);
  if (!user || user.version !== current.version) return res.status(401).json({error:'Sign in to continue.'});
  req.user = user;
  req.sessionId = current._id;
  next();
});
app.get('/api/me',(req,res)=>res.json({user:view(req.user),vault:req.user.vault}));
app.post('/api/logout',async (req,res)=>{
  await del('sessions',req.sessionId);
  res.sendStatus(204);
});
app.patch('/api/profile',async (req,res)=>{
  const {name,bio,avatar} = req.body;
  if (!text(name,60) || !name.trim() || !text(bio,200) || !text(avatar,400000) ||
    (avatar && !/^data:image\/jpeg;base64,[A-Za-z0-9+/=]+$/.test(avatar))) return res.sendStatus(400);
  await patch('users',req.user._id,{name:name.trim(),bio,avatar});
  res.sendStatus(204);
});
app.post('/api/password',limit,async (req,res)=>{
  const {current,auth,vault} = req.body;
  if (!secret(current) || !secret(auth) || !text(vault,10000) || !check(current,req.user)) return res.status(400).json({error:'Check your current password.'});
  const salt = token();
  const data = {salt,hash:makeHash(auth,salt),vault,version:req.user.version+1};
  if (!await patch('users',req.user._id,data,{version:req.user.version})) return res.sendStatus(409);
  await del('sessions',req.sessionId);
  await session(res,{...req.user,...data});
});
app.get('/api/directory',async (req,res)=>{
  const now = Date.now();
  if (req.query.active === '1' && now - (req.user.lastSeen || 0) >= 10000) {
    await patch('users',req.user._id,{lastSeen:now});
  }
  res.json((await dir()).map(user=>({
    ...view(user), online: Boolean(user.key) && now - (user.lastSeen || 0) <= 30000
  })));
});
const clearKey = (owner,chat) => digest(JSON.stringify([owner,chat]));
app.get('/api/chats',async (req,res)=>{
  const owner=req.user._id;
  const [chats,cleared]=await Promise.all([
    list('chats',{members:owner},row=>row.members.includes(owner),{updated:-1}),
    list('clearedChats',{owner},row=>row.owner===owner,{through:-1},1000)
  ]);
  const limits=new Map(cleared.map(row=>[row.chat,row.through]));
  res.json(chats.filter(chat=>chat.updated>(limits.get(chat._id) ?? 0)));
});
app.post('/api/chats',async (req,res)=>{
  const {members,name} = req.body;
  if (!Array.isArray(members) || members.length < 1 || members.length > 4 || !members.every(emailValid)) return res.sendStatus(400);
  const ids = [...new Set([...members,req.user._id])].sort();
  if (ids.length < 2 || (ids.length > 2 && (!text(name,60) || !name.trim()))) return res.sendStatus(400);
  const directory = await dir();
  if (!ids.every(id=>directory.some(user=>user._id===id))) return res.sendStatus(400);
  const id = ids.length === 2 ? digest(JSON.stringify(ids)) : token();
  const row = {_id:id,name:ids.length===2?'':name.trim(),members:ids,updated:Date.now()};
  if (!await get('chats',id)) {
    try { await put('chats',row); } catch (error) { if(error.code!==11000) throw error; }
  }
  res.json(await get('chats',id));
});
app.use('/api/chats/:id',async (req,res,next)=>{
  const chat = await get('chats',req.params.id);
  if (!chat?.members.includes(req.user._id)) return res.sendStatus(404);
  req.chat = chat;
  next();
});
app.get('/api/chats/:id',(req,res)=>res.json(req.chat));
app.get('/api/chats/:id/messages',async (req,res)=>{
  const chat = req.chat._id;
  const {before,after,cursor,latest} = req.query;
  const cutoff = Number(before ?? after);
  const newer = after !== undefined;
  const bounded = before !== undefined || newer;
  if ((newer && before !== undefined) || (bounded && (!secret(cursor) || !Number.isSafeInteger(cutoff)))) return res.sendStatus(400);
  const op = newer ? '$gt' : '$lt';
  const direction = newer ? 1 : -1;
  const range = bounded ? {$or:[{time:{[op]:cutoff}},{time:cutoff,_id:{[op]:cursor}}]} : {};
  const compare = (a,b) => newer ? a>b : a<b;
  const owner=req.user._id;
  const through=(await get('clearedChats',clearKey(owner,chat)))?.through ?? 0;
  const rows = await list('messages',{chat,time:{$gt:through},removed:{$ne:true},hiddenFor:{$ne:owner},...range},
    row=>row.chat===chat && row.time>through && !row.removed && !row.hiddenFor?.includes(owner) && (
    !bounded || compare(row.time,cutoff) || row.time===cutoff && compare(row._id,cursor)
  ),{time:direction,_id:direction},latest==='1'?1:20);
  const visible=rows.map(({hiddenFor,...row})=>row);
  res.json(newer?visible:visible.reverse());
});
app.post('/api/chats/:id/messages',async (req,res)=>{
  if (!boxValid(req.body.box,req.chat.members)) return res.sendStatus(400);
  const row = {_id:token(),chat:req.chat._id,from:req.user._id,time:Date.now(),box:req.body.box};
  await put('messages',row);
  if (db) await db.collection('chats').updateOne({_id:row.chat},{$max:{updated:row.time}});
  else await patch('chats',row.chat,{updated:row.time});
  res.status(201).json(row);
});
app.delete('/api/chats/:id/history',async(req,res)=>{
  const owner=req.user._id, chat=req.chat._id;
  const id=clearKey(owner,chat), through=Date.now();
  if (db) await db.collection('clearedChats').updateOne({_id:id},{
    $setOnInsert:{owner,chat},$max:{through}
  },{upsert:true});
  else await upsert('clearedChats',id,{owner,chat,through});
  res.json({through});
});
app.delete('/api/chats/:id/messages/:message',async(req,res)=>{
  const {message}=req.params, {scope}=req.query;
  if (!secret(message) || !['me','everyone'].includes(scope)) return res.sendStatus(400);
  const row=await get('messages',message), owner=req.user._id;
  if (!row || row.chat!==req.chat._id) return res.sendStatus(404);
  if (scope==='everyone') {
    if (row.from!==owner) return res.sendStatus(403);
    if (db) await db.collection('messages').updateOne({_id:message},{$set:{removed:true},$unset:{box:''}});
    else {
      const {box,...metadata}=table('messages').get(message);
      table('messages').set(message,{...metadata,removed:true});
    }
    await deleteInteractions(row.chat,message);
  } else if (db) {
    await db.collection('messages').updateOne({_id:message},{$addToSet:{hiddenFor:owner}});
  } else {
    const current=table('messages').get(message);
    await patch('messages',message,{hiddenFor:[...new Set([...(current.hiddenFor ?? []),owner])]});
  }
  res.sendStatus(204);
});
const interactionView = ({_id,from,target,kind,box,revision}) => ({_id,from,target,kind,box,revision});
async function writeInteraction(scope,target,kind,from,box,expiration) {
  const _id=digest(JSON.stringify([scope,target,kind,from]));
  const fields={scope,target,kind,from,box,...(expiration ? {expires:expiration} : {})};
  if (db) {
    return db.collection('interactions').findOneAndUpdate({_id},{$set:fields,$inc:{revision:1}},
      {upsert:true,returnDocument:'after'});
  }
  const row={_id,...fields,revision:(table('interactions').get(_id)?.revision ?? 0)+1};
  table('interactions').set(_id,row);
  return row;
}
const smallInteractionBox = (box,recipients) => boxValid(box,recipients) && text(box.data,2048);
app.post('/api/chats/:id/interactions/query',async(req,res)=>{
  const {targets}=req.body;
  if (!Array.isArray(targets) || targets.length>40 || !targets.every(secret)) return res.sendStatus(400);
  const owner=req.user._id, chat=req.chat._id;
  const through=(await get('clearedChats',clearKey(owner,chat)))?.through ?? 0;
  const messages=await list('messages',{
    chat,_id:{$in:targets},time:{$gt:through},removed:{$ne:true},hiddenFor:{$ne:owner}
  },row=>row.chat===chat && targets.includes(row._id) && row.time>through && !row.removed &&
    !row.hiddenFor?.includes(owner),{},40);
  const visible=messages.map(row=>row._id);
  const rows=await list('interactions',{scope:chat,target:{$in:visible}},
    row=>row.scope===chat && visible.includes(row.target),{},visible.length*req.chat.members.length*2 || 1);
  res.json(rows.map(interactionView));
});
app.put('/api/chats/:id/interactions/:target/:kind',async(req,res)=>{
  const {target,kind}=req.params, {box}=req.body;
  const chat=req.chat._id, owner=req.user._id;
  if (!secret(target) || !['reaction','vote'].includes(kind) ||
      !smallInteractionBox(box,req.chat.members)) return res.sendStatus(400);
  const [message,clear]=await Promise.all([
    get('messages',target),get('clearedChats',clearKey(owner,chat))
  ]);
  if (!message || message.chat!==chat || message.removed || message.hiddenFor?.includes(owner) ||
      message.time<=(clear?.through ?? 0)) return res.sendStatus(404);
  res.json(interactionView(await writeInteraction(chat,target,kind,owner,box)));
});

app.post('/api/chats/:id/receipts',async(req,res)=>{
  const {delivered=[],seen=[],check=[],visibility}=req.body;
  if (![delivered,seen,check,...(visibility===undefined?[]:[visibility])].every(ids=>Array.isArray(ids) && ids.length<=100 && ids.every(secret))) return res.sendStatus(400);
  const chat=req.chat._id, user=req.user._id;
  const seenSet=new Set(seen);
  const ids=[...new Set([...delivered,...seen])];
  if (ids.length) {
    const rows=await list('messages',{_id:{$in:ids},chat,from:{$ne:user}},
      row=>row.chat===chat && row.from!==user && ids.includes(row._id),{},200);
    await Promise.all(rows.map(row=>{
      const id=digest(JSON.stringify([user,row._id]));
      const level=seenSet.has(row._id)?2:1;
      if (db) return db.collection('receipts').updateOne({_id:id}, {
        $setOnInsert:{message:row._id,chat,user},$max:{level}
      },{upsert:true});
      const previous=table('receipts').get(id)?.level || 0;
      return upsert('receipts',id,{message:row._id,chat,user,level:Math.max(level,previous)});
    }));
  }
  const rows=check.length?await list('receipts',{chat,message:{$in:check}},
    row=>row.chat===chat && check.includes(row.message),{},500):[];
  const result={};
  for (const row of rows) (result[row.message] ??= {})[row.user]=row.level;
  if (visibility===undefined) return res.json(result);
  const through=(await get('clearedChats',clearKey(user,chat)))?.through ?? 0;
  const hidden=visibility.length?await list('messages',{
    chat,_id:{$in:visibility},$or:[{removed:true},{hiddenFor:user},{time:{$lte:through}}]
  },row=>row.chat===chat && visibility.includes(row._id) &&
    (row.removed || row.hiddenFor?.includes(user) || row.time<=through),{},100):[];
  res.json({receipts:result,removed:hidden.map(row=>row._id),through});
});

app.get('/api/family/live',async(req,res)=>{
  const user=req.user._id, now=new Date();
  const members = new Map((await dir()).map(member=>[member._id,member.version]));
  const rows=await list('live',{audience:user,expires:{$gt:now}},
    row=>row.audience.includes(user) && row.expires>now,{expires:-1});
  res.json(rows.filter(row=>members.get(row._id)===row.version));
});
app.put('/api/family/live',async(req,res)=>{
  const {box}=req.body;
  const audience=(await dir()).filter(member=>member.key).map(member=>member._id);
  if (!boxValid(box,audience) || box.data.length>8192) return res.sendStatus(400);
  const id=req.user._id;
  await upsert('live',id,{box,audience,version:req.user.version,expires:expires(90)});
  res.sendStatus(204);
});
app.delete('/api/family/live',async(req,res)=>{
  await del('live',req.user._id);
  res.sendStatus(204);
});
app.get('/api/drives',async(req,res)=>{
  const {after}=req.query;
  if (after!==undefined && !uuid(after)) return res.sendStatus(400);
  const owner=req.user._id, ownerKey=req.user.key.exchange;
  const rows=await list('drives',{owner,ownerKey,...(after?{_id:{$gt:after}}:{})},
    row=>row.owner===owner && row.ownerKey===ownerKey && (!after || row._id>after),{_id:1},20);
  res.json(rows.map(({_id,box})=>({_id,box})));
});
app.put('/api/drives/:id',async(req,res)=>{
  const id=req.params.id, owner=req.user._id, ownerKey=req.user.key.exchange;
  const box=req.body.box;
  if (!uuid(id) || !boxValid(box,[owner]) || box.data.length>2500000) return res.sendStatus(400);
  const prior=await get('drives',id);
  if (prior && (prior.owner!==owner || prior.ownerKey!==ownerKey)) return res.sendStatus(404);
  if (prior) await patch('drives',id,{box},{owner,ownerKey});
  else {
    try { await put('drives',{_id:id,owner,ownerKey,box}); }
    catch(error) { if (error.code===11000) return res.sendStatus(409); throw error; }
  }
  res.sendStatus(204);
});
app.delete('/api/drives/:id',async(req,res)=>{
  if (!uuid(req.params.id)) return res.sendStatus(400);
  const row=await get('drives',req.params.id);
  if (row?.owner!==req.user._id || row.ownerKey!==req.user.key.exchange) return res.sendStatus(404);
  await del('drives',row._id);
  res.sendStatus(204);
});

app.get('/api/stories',async (req,res)=>{
  const now = new Date();
  res.json(await list('stories',{expires:{$gt:now},audience:req.user._id},row=>row.expires>now && row.audience.includes(req.user._id),{time:1}));
});
app.post('/api/stories',async (req,res)=>{
  const audience = (await dir()).filter(row=>row.key).map(row=>row._id);
  if (!text(req.body.nonce,36) || !boxValid(req.body.box,audience)) return res.sendStatus(400);
  await put('stories',{_id:token(),from:req.user._id,box:req.body.box,nonce:req.body.nonce,audience,time:Date.now(),expires:expires(86400)});
  res.sendStatus(201);
});
app.delete('/api/stories/:id',async(req,res)=>{
  const story=await get('stories',req.params.id);
  if (story?.from!==req.user._id) return res.sendStatus(404);
  await del('stories',story._id);
  await deleteInteractions('story',story._id);
  res.sendStatus(204);
});
async function activeStory(req,res,next) {
  const story=await get('stories',req.params.story);
  if (!story || story.expires<=new Date() || !story.audience.includes(req.user._id)) return res.sendStatus(404);
  req.story=story;
  next();
}
app.get('/api/stories/:story/reactions',activeStory,async(req,res)=>{
  const story=req.story, owner=req.user._id;
  const ownStory=story.from===owner;
  const rows=await list('interactions',{scope:'story',target:story._id,...(ownStory ? {} : {from:owner})},
    row=>row.scope==='story' && row.target===story._id && (ownStory || row.from===owner),{},story.audience.length);
  res.json(rows.map(interactionView));
});
app.put('/api/stories/:story/reactions',activeStory,async(req,res)=>{
  const story=req.story, owner=req.user._id, {box}=req.body;
  if (story.from===owner || !smallInteractionBox(box,[owner,story.from])) return res.sendStatus(400);
  res.json(interactionView(await writeInteraction('story',story._id,'reaction',owner,box,story.expires)));
});
app.post('/api/chats/:id/signal',async (req,res)=>{
  const {to,call,type,data} = req.body;
  if (to===req.user._id || !req.chat.members.includes(to) || !text(call,64) ||
    !['invite','ringing','join','ready','offer','answer','ice','leave','decline'].includes(type) ||
    !boxValid(data,[to]) || data.data.length > 64000) return res.sendStatus(400);
  await put('signals',{_id:token(),to,from:req.user._id,chat:req.chat._id,call,type,data:data??null,time:Date.now(),expires:expires(90)});
  res.sendStatus(202);
});
app.get('/api/signals',async(req,res)=>{
  const now = new Date(), to = req.user._id;
  res.json(await list('signals',{to,expires:{$gt:now}},row=>row.to===to && row.expires>now,{time:1,_id:1}));
});
app.post('/api/signals/ack',async(req,res)=>{
  const {id}=req.body;
  if (secret(id) && (await get('signals',id))?.to===req.user._id) await del('signals',id);
  res.sendStatus(204);
});
app.get('/api/ice',async(req,res)=>{
  const {
    TWILIO_ACCOUNT_SID: sid, TWILIO_API_KEY: key, TWILIO_API_SECRET: secret,
    TWILIO_AUTH_TOKEN: auth
  } = process.env;
  if (!(sid || key || secret || auth)) return res.json([]);
  const usingKey = Boolean(key || secret);
  if (!/^AC[a-f0-9]{32}$/i.test(sid) || (usingKey ? !/^SK[a-f0-9]{32}$/i.test(key) || !secret : !auth)) {
    return res.status(503).json({error:'The call relay is not configured correctly.'});
  }
  const credentials = usingKey ? [key, secret] : [sid, auth];
  const response = await fetch(`https://api.twilio.com/2010-04-01/Accounts/${sid}/Tokens.json`,{
    method:'POST',headers:{Authorization:'Basic '+Buffer.from(credentials.join(':')).toString('base64')},
    body:new URLSearchParams({Ttl:'3600'}),signal:AbortSignal.timeout(6000)
  });
  if (!response.ok) return res.status(503).json({error:'The call relay could not issue a token.'});
  const result = await response.json();
  if (!Array.isArray(result.ice_servers)) return res.sendStatus(503);
  res.json(result.ice_servers.map(({urls,url,username,credential})=>({urls:urls||url,username,credential})));
});
app.get('/health', (req,res)=>res.json({service:'Rahman Chat',client:'iOS'}));
app.use((error,req,res,next)=>{
  if (res.headersSent) return next(error);
  console.error(error.name);
  const status = error.status === 413 ? 413 : error.status === 400 ? 400 : 500;
  res.status(status).json({error:status===413?'This file is too large.':status===400?'Invalid request.':'Something went wrong. Try again.'});
});
if (demo) {
  setInterval(()=>{
    for (const name of ['stories','sessions','signals']) {
      for (const row of table(name).values()) if (row.expires <= new Date()) table(name).delete(row._id);
    }
  },60000).unref();
}
app.listen(port,host,()=>console.log(`Rahman Chat listening on ${host}:${port}`));
