const subtle = crypto.subtle;
const utf = new TextEncoder();
const decoder = new TextDecoder();
const rsa = {name:'RSA-OAEP',hash:'SHA-256'};
const signature = {name:'ECDSA',namedCurve:'P-256'};
const signing = {name:'ECDSA',hash:'SHA-256'};
const random = size => crypto.getRandomValues(new Uint8Array(size));
const hex = buffer => Array.from(new Uint8Array(buffer),x=>x.toString(16).padStart(2,'0')).join('');
export function base64(buffer) {
  const bytes = new Uint8Array(buffer);
  let value = '';
  for(let offset=0;offset<bytes.length;offset+=16384) value += String.fromCharCode(...bytes.subarray(offset,offset+16384));
  return btoa(value);
}
const bytes = value => Uint8Array.from(atob(value),letter=>letter.charCodeAt(0));
const context = (...parts) => utf.encode(JSON.stringify(parts));
export async function fingerprint(key) {
  return hex(await subtle.digest('SHA-256',context(key.n,key.e,key.sign.x,key.sign.y)));
}
async function derive(password,salt,kind) {
  const material = await subtle.importKey('raw',utf.encode(password),'PBKDF2',false,['deriveBits']);
  return subtle.deriveBits({name:'PBKDF2',hash:'SHA-256',iterations:600000,salt:context('Rahman Chat v1',kind,salt)},material,256);
}
export const auth = async (email,password) => hex(await derive(password,email,'login'));
const aes = (key,ops) => subtle.importKey('raw',key,'AES-GCM',false,ops);
const aesParams = (iv,aad) => ({name:'AES-GCM',iv,additionalData:aad});
export async function wrap(email,password,identity) {
  const salt=base64(random(32)), iv=random(12);
  const key = await aes(await derive(password,salt,'vault'),['encrypt']);
  const data = await subtle.encrypt(aesParams(iv,context(email)),key,context(identity));
  return JSON.stringify({salt,iv:base64(iv),data:base64(data)});
}
export async function unwrap(email,password,vault) {
  const {salt,iv,data}=JSON.parse(vault);
  const key = await aes(await derive(password,salt,'vault'),['decrypt']);
  const [identity] = JSON.parse(decoder.decode(await subtle.decrypt(aesParams(bytes(iv),context(email)),key,bytes(data))));
  return identity;
}
export async function newIdentity() {
  const [box,sign] = await Promise.all([
    subtle.generateKey({...rsa,modulusLength:2048,publicExponent:new Uint8Array([1,0,1])},true,['encrypt','decrypt']),
    subtle.generateKey(signature,true,['sign','verify'])
  ]);
  const [key,verify,decrypt,signKey] = await Promise.all([box.publicKey,sign.publicKey,box.privateKey,sign.privateKey].map(key=>subtle.exportKey('jwk',key)));
  return {key:{...key,sign:verify},identity:{decrypt,sign:signKey}};
}
export async function importIdentity(identity) {
  return {
    decrypt:await subtle.importKey('jwk',identity.decrypt,rsa,false,['decrypt']),
    sign:await subtle.importKey('jwk',identity.sign,signature,false,['sign'])
  };
}
const proof = (label,iv,data,keys) => context(label,iv,data,Object.entries(keys).sort(([a],[b])=>a<b?-1:a>b?1:0));
async function verifyContact(owner,person) {
  if (!person?.key) throw Error('This member needs to activate their invitation first.');
  const value = await fingerprint(person.key);
  const slot = 'rahman-pin:'+JSON.stringify([owner,person.id]);
  const pinned=localStorage.getItem(slot);
  if (pinned && pinned!==value) throw Error('A member’s encryption key changed. Compare safety fingerprints before continuing.');
  localStorage.setItem(slot,value);
}
export async function seal(owner,identity,people,label,payload) {
  const raw=random(32), iv=random(12);
  const key=await aes(raw,['encrypt']);
  const keys=Object.fromEntries(await Promise.all(people.map(async person=>{
    await verifyContact(owner,person);
    const publicKey=await subtle.importKey('jwk',person.key,rsa,false,['encrypt']);
    const wrapped=await subtle.encrypt(rsa,publicKey,raw);
    return [person.id,base64(wrapped)];
  })));
  const data=base64(await subtle.encrypt(aesParams(iv,context(label)),key,context(payload)));
  const iv64=base64(iv);
  const sig=base64(await subtle.sign(signing,identity.sign,proof(label,iv64,data,keys)));
  return {iv:iv64,data,keys,sig};
}
export async function open(owner,identity,sender,label,{iv,data,keys,sig}) {
  await verifyContact(owner,sender);
  const publicKey=await subtle.importKey('jwk',sender.key.sign,signature,false,['verify']);
  if (!await subtle.verify(signing,publicKey,bytes(sig),proof(label,iv,data,keys))) throw Error('Signature verification failed.');
  const raw=await subtle.decrypt(rsa,identity.decrypt,bytes(keys[owner]));
  const key=await aes(raw,['decrypt']);
  const [payload]=JSON.parse(decoder.decode(await subtle.decrypt(aesParams(bytes(iv),context(label)),key,bytes(data))));
  return payload;
}
function browserDB() {
  return new Promise((resolve,reject)=>{
    const request=indexedDB.open('rahman-local',1);
    request.onupgradeneeded=()=>request.result.createObjectStore('identities');
    request.onsuccess=()=>resolve(request.result);
    request.onerror=()=>reject(request.error);
  });
}
export async function deviceIdentity(email,identity) {
  const db=await browserDB();
  try {
    return await new Promise((resolve,reject)=>{
      const transaction=db.transaction('identities',identity===undefined?'readonly':'readwrite');
      const store=transaction.objectStore('identities');
      const operation=identity===undefined?store.get(email):identity?store.put(identity,email):store.delete(email);
      transaction.oncomplete=()=>resolve(operation.result);
      transaction.onerror=()=>reject(transaction.error);
      transaction.onabort=()=>reject(transaction.error);
    });
  } finally { db.close(); }
}
