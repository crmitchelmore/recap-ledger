import test from "node:test";
import assert from "node:assert/strict";
import {createHash,randomBytes} from "node:crypto";
import {handle} from "./lib/flow.mjs";
const host="example.invalid";
const env={NOTION_CLIENT_ID:"demo",NOTION_CLIENT_SECRET:"example",AUTH_ORIGIN:"https://"+host};
const verifier=randomBytes(32).toString("base64url");
const state=randomBytes(32).toString("base64url");
const challenge=createHash('sha256').update(verifier).digest('base64url');
const req={headers:{host},method:'GET',query:{challenge,state}};
async function authorize(){
  const r=await handle("start",req,env,null,100);
  assert.equal(r.status,302);
  const url=new URL(r.headers.Location);
  assert.equal(url.origin,"https://api.notion.com");
  assert.equal(url.searchParams.get("redirect_uri"),env.AUTH_ORIGIN+"/api/callback");
  return {headers:{host},method:"GET",query:{state:url.searchParams.get("state"),code:"private-code"},
    cookies:{"__Host-recap":r.headers["Set-Cookie"].split(";")[0].split("=")[1]}};
}
const exchange=(body,fn,now=201)=>handle("token",{headers:{host,"content-type":"application/json"},method:'POST',body},env,fn,now);
test("unconfigured deployments remain disabled",async()=>{
 assert.equal((await handle("status",req,{})).body.ready,false);
 assert.equal((await handle("start",req,{})).status,503);
});
test("browser binding, denial, tampering and expiry",async()=>{
 const cb=await authorize();
 assert.equal((await handle("callback",{...cb,cookies:{}},env,null,200)).status,400);
 assert.equal((await handle("callback",cb,env,null,999999)).status,400);
 cb.query.error="access_denied";
 const denial=await handle("callback",cb,env,null,200);
 assert.equal(new URL(denial.headers.Location).searchParams.get("error"),"denied");
 cb.query.state="X"+cb.query.state.slice(2);
 assert.equal((await handle("callback",cb,env,null,200)).status,400);
});
test("single-use Notion code is exchanged only with the app verifier",async()=>{
 const cb=await authorize();
 const r=await handle("callback",cb,env,null,200);
 const url=new URL(r.headers.Location);
 assert.equal(url.protocol,"org.recapledger.desktop:");
 assert.equal(url.searchParams.get("state"),state);
 assert.ok(!url.href.includes("private-code"));
 const body={action:"exchange",ticket:url.searchParams.get("ticket"),verifier};
 let sent=0;
 const send=async(url,opts)=>{
  sent++;assert.equal(url,"https://api.notion.com/v1/oauth/token");
  assert.equal(JSON.parse(opts.body).code,"private-code");
  return Response.json({access_token:"alpha",refresh_token:"beta",owner:"not returned"});
 };
 assert.equal((await exchange({...body,verifier:state},send)).status,400);
 assert.equal((await exchange(body,send,999999)).status,400);
 assert.equal(sent,0);
 const result=await exchange(body,send);
 assert.equal(result.status,200);assert.equal(result.body.owner,undefined);assert.equal(sent,1);
});
test("refresh, revoke, redirects and errors",async()=>{
 const r=await exchange({action:"refresh",token:"demo"},async(_,o)=>{
  assert.equal(o.redirect,"error");assert.equal(JSON.parse(o.body).refresh_token,"demo");
  return Response.json({access_token:"new",refresh_token:"rotated"});
 });
 assert.equal(r.body.refresh_token,"rotated");
 assert.equal((await exchange({action:"revoke",token:"demo"},async()=>new Response(null,{status:204}))).body.revoked,true);
 assert.equal((await exchange({action:"refresh",token:"demo"},async()=>new Response("sensitive",{status:401}))).body.error,"connection_failed");
});
