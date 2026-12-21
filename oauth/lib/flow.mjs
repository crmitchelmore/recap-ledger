// Stateless broker. No database, browser tokens or client-supplied redirect URIs.
import { createCipheriv, createDecipheriv, createHash, randomBytes } from 'node:crypto';

const digest = s => createHash('sha256').update(s).digest('base64url');
const proof = s => typeof s === 'string' && /^[A-Za-z0-9_-]{43}$/.test(s);
const credential = s => typeof s === 'string' && /^[!-~]{1,4096}$/.test(s);
const cookie = '__Host-recap';
const headers = {
  'Cache-Control':'private, no-store', 'Referrer-Policy':'no-referrer',
  'X-Content-Type-Options':'nosniff', 'Content-Security-Policy':"default-src 'none'; frame-ancestors 'none'"
};
function result(status, body, extra={}) {
  return {status,body,headers:{...headers,...extra}};
}
const reject = (status=400) => result(status,{error:'connection_failed'});
function seal(key, purpose, value) {
  const iv=randomBytes(12);
  const cipher=createCipheriv('aes-256-gcm',key,iv);
  cipher.setAAD(Buffer.from(purpose));
  const data=Buffer.concat([cipher.update(JSON.stringify(value)),cipher.final()]);
  return Buffer.concat([iv,cipher.getAuthTag(),data]).toString('base64url');
}
function open(key,purpose,token,now) {
  if(typeof token!=='string'||token.length>9000) throw Error();
  const data=Buffer.from(token,'base64url');
  const cipher=createDecipheriv('aes-256-gcm',key,data.subarray(0,12));
  cipher.setAAD(Buffer.from(purpose));
  cipher.setAuthTag(data.subarray(12,28));
  const payload=JSON.parse(Buffer.concat([cipher.update(data.subarray(28)),cipher.final()]));
  if(!(payload.until>now)) throw Error();
  return payload;
}
export async function handle(route,req,env=process.env,post=fetch,now=Date.now()) {
  const id=env.NOTION_CLIENT_ID, secret=env.NOTION_CLIENT_SECRET;
  const origin=env.AUTH_ORIGIN || 'https://recap-ledger-auth.vercel.app';
  const ready=Boolean(id&&secret&&/^https:\/\/[a-z0-9.-]+$/.test(origin));
  if(route==='status') return result(200,{ready});
  if(!ready) return result(503,{error:'setup_required'});
  if(req.headers.host!==new URL(origin).host) return reject();
  const key=createHash('sha256').update('Recap Ledger OAuth v1\0'+secret).digest();
  const redirect_uri=origin+'/api/callback';
  try {
    if(route==='start'){
      const {state,challenge}=req.query;
      if(req.method!=='GET'||!proof(state)||!proof(challenge)) return reject();
      const browser=randomBytes(32).toString('base64url');
      const token=seal(key,'state',{state,challenge,browser:digest(browser),until:now+600000});
      const params=new URLSearchParams({client_id:id,owner:'user',response_type:'code',redirect_uri,state:token});
      return result(302,null,{'Location':'https://api.notion.com/v1/oauth/authorize?'+params,
        'Set-Cookie':cookie+'='+browser+'; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=600'});
    }
    if(route==='callback'){
      if(req.method!=='GET') return reject();
      const auth=open(key,'state',req.query.state,now);
      const browser=req.cookies[cookie];
      if(!proof(browser)||digest(browser)!==auth.browser) return reject();
      const params=new URLSearchParams({state:auth.state});
      if(req.query.error) params.set('error','denied');
      else {
        if(!credential(req.query.code)) return reject();
        params.set('ticket',seal(key,'ticket',{code:req.query.code,challenge:auth.challenge,until:now+90000}));
      }
      return result(302,null,{'Location':'org.recapledger.desktop://notion/callback?'+params,
        'Set-Cookie':cookie+'=; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=0'});
    }
    if(route!=='token'||req.method!=='POST'||req.headers.origin||
       !/^application\/json(?:;|$)/i.test(req.headers['content-type']||'')) return reject();
    const {action, ticket, verifier, token}=req.body;
    let body;
    if(action==='exchange'){
      const grant=open(key,'ticket',ticket,now);
      if(!proof(verifier)||digest(verifier)!==grant.challenge) return reject();
      body={grant_type:'authorization_code',code:grant.code,redirect_uri};
    }else if(action==='refresh'&&credential(token)) body={grant_type:'refresh_token',refresh_token:token};
    else if(action==='revoke'&&credential(token)) body={token};
    else return reject();
    const reply=await post('https://api.notion.com/v1/oauth/'+(action==='revoke'?'revoke':'token'),{
      method:'POST',redirect:'error',signal:AbortSignal.timeout(12000),
      headers:{'Content-Type':'application/json','Notion-Version':'2026-03-11',
        Authorization:'Basic '+Buffer.from(id+':'+secret).toString('base64')},body:JSON.stringify(body)});
    if(!reply.ok) return reject(reply.status>=500?502:400);
    if(action==='revoke') return result(200,{revoked:true});
    const {access_token,refresh_token,workspace_name,workspace_id,expires_in}=await reply.json();
    if(!credential(access_token)||!credential(refresh_token)) return reject(502);
    return result(200,{access_token,refresh_token,workspace_name,workspace_id,expires_in});
  }catch{return reject();}
}
export const endpoint=route=>async(req,res)=>{
  const r=await handle(route,req);
  for(const [name,v] of Object.entries(r.headers)) res.setHeader(name,v);
  res.statusCode=r.status;
  if(r.body===null) return res.end();
  res.setHeader('Content-Type','application/json');
  res.end(JSON.stringify(r.body));
};
