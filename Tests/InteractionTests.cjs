// Isolated RPC fixture. Never connects to Orca, starts bots or grants permissions.
const assert=require('node:assert/strict');
const Module=require('node:module');
const original=Module._load;
let calls=[],state='waiting',kind='chat',epoch='epoch',revision=1,personOnly=false,compat=false,reply='Please confirm before continuing.',pendingRead=false;
let prompt={itemId:'fixture',revision:1,body:{kind:'approval',title:'Fixture approval',options:[{id:'deny',label:'Deny'},{id:'allow',label:'Allow'}],resolution:{state:'pending'}}};
let requests=[prompt];
class FakeClient {
  async call(method,params) {
    calls.push({method,params});
    let result;
    if(method==='agent.show') result={kind,orcaSessionId:'fixture-session',places:[{state}]};
    else if(method==='agentSession.history') {
      if(compat) throw Object.assign(new Error('structured_agent_session_unsupported'),{code:'structured_agent_session_unsupported'});
      result={ok:true,page:{epoch,fence:2,working:false,latestTurn:{itemId:'turn-1'},actionablePromptIds:requests.map(r=>r.itemId)}};
    }
    else if(method==='agent.read') result={state,entries:[{kind:'message',role:'assistant',text:reply},...(pendingRead?[{kind:'approval',pending:true}]:[])]};
    else if(method==='agent.send') result={status:'accepted',receipt:{orcaSessionId:'fixture-session',delivery:'admitted_submitted'}};
    else if(method==='agentSession.item') result={item:{...prompt,revision,body:{...prompt.body,personOnly}}};
    else if(method.startsWith('agentSession.respondTo')) result={ok:true,value:{resolution:{state:'resolved'}}};
    else if(method==='agentSession.send') result={ok:true,value:{submission:{dispatchState:'accepted'}}};
    else throw new Error('Unexpected RPC');
    return {ok:true,result};
  }
}
Module._load=function(id,parent,isMain) {
  if(id.endsWith('/runtime-environment-store-execution.js')) return {useInlineEnvironmentStoreForCli(){}};
  if(id.endsWith('/out/cli/runtime/client.js')) return {RuntimeClient:FakeClient};
  return original.apply(this,arguments);
};
const bridge=require('../Sources/orca-interaction.cjs');
Module._load=original;
const target={host:'local',sessionId:'fixture-session'};
const input={action:'respond',target,operationId:'1796370000000-0123456789abcdef0123456789abcdef',epoch:'epoch',fence:2,kind:'approval',itemId:'fixture',revision:1,optionId:'deny'};
function mutations(){return calls.filter(c=>c.method==='agent.send'||c.method==='agentSession.send'||c.method.startsWith('agentSession.respondTo'));}
(async()=>{
  assert.equal(bridge.fingerprint('m','s',{b:1,a:2}),bridge.fingerprint('m','s',{a:2,b:1}));
  let r=await bridge.act(input); assert.equal(r.accepted,true); assert.equal(mutations().length,1);
  assert.equal(mutations()[0].params.envelope.payloadFingerprint,bridge.fingerprint('agentSession.respondTo:approval','fixture-session',{itemId:'fixture',expectedRevision:1,optionId:'deny'}));
  calls=[];revision=2;await assert.rejects(()=>bridge.act(input));assert.equal(mutations().length,0);
  revision=1;personOnly=true;await assert.rejects(()=>bridge.act(input));assert.equal(mutations().length,0);
  await assert.rejects(()=>bridge.act({...input,retry:true}));assert.equal(mutations().length,0);
  personOnly=false;await assert.rejects(()=>bridge.act({...input,optionId:'invented'}));assert.equal(mutations().length,0);
  epoch='new-epoch';await assert.rejects(()=>bridge.act(input));assert.equal(mutations().length,0);epoch='epoch';
  kind='terminal';r=await bridge.act({action:'read',target});assert.equal(r.supported,false);kind='chat';
  requests=[];state='blocked';r=await bridge.act({action:'read',target});assert.equal(r.canSend,false);
  state='waiting';r=await bridge.act({action:'read',target});assert.equal(r.canSend,true);
  const send={action:'send',target,operationId:input.operationId,epoch:'epoch',fence:2,waitingKey:'turn-1',text:'fixture reply'};
  calls=[];r=await bridge.act(send);assert.equal(r.accepted,true);assert.equal(mutations().length,1);
  calls=[];await assert.rejects(()=>bridge.act({...send,waitingKey:'old-turn'}));assert.equal(mutations().length,0);
  const body={question:'Fixture',options:[{id:'a'}],freeTextQuestionId:'q1'};
  assert(bridge.validAnswers(body,[{questionId:'q1',optionIds:[],other:'typed answer'}]));
  assert(!bridge.validAnswers(body,[{questionId:'q1',optionIds:['a'],other:'typed answer'}]));
  assert(!bridge.validAnswers(body,[{questionId:'q1',optionIds:['invented']} ]));
  compat=true;state='done';calls=[];
  const compatible=await bridge.readSession(target);assert.equal(compatible.compatibility,'agent-send');assert(compatible.canSend);
  const compatSend={...send,epoch:compatible.epoch,fence:compatible.fence,waitingKey:compatible.waitingKey,compatibility:'agent-send',requestId:'01234567-89ab-cdef-0123-456789abcdef'};
  calls=[];assert((await bridge.act(compatSend)).accepted);assert.equal(mutations()[0].method,'agent.send');
  calls=[];reply='Reply changed';await assert.rejects(()=>bridge.act(compatSend));assert.equal(mutations().length,0);
  pendingRead=true;await assert.rejects(()=>bridge.readSession(target));assert.equal(mutations().length,0);pendingRead=false;
  state='working';await assert.rejects(()=>bridge.readSession(target));assert.equal(mutations().length,0);
  console.log('PASS: compatible text reply; exact reply hash; pending permissions and busy sessions refused');
  console.log('PASS: interaction bridge identity, revision, person-only, no guessed choices, blocked-no-text, turn binding, fingerprint and answer validation');
})().catch(e=>{console.error(e);process.exitCode=1;});
