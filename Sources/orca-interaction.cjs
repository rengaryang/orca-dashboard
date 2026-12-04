// Narrow, explicitly user-driven interaction bridge. Payloads arrive on stdin,
// never argv. No terminal keystrokes, auto-approval, or permission-mode changes.
const path = require('node:path');
const {createHash} = require('node:crypto');
const app = '/Applications/Orca.app';
const cliBase = process.versions.electron ? 'app.asar/out' : 'app.asar.unpacked/out';
const environmentStore = require(path.join(app,'Contents/Resources',cliBase,'shared/remote-runtime/host-store/runtime-environment-store-execution.js'));
environmentStore.useInlineEnvironmentStoreForCli(); // Same supported bootstrap as Orca's CLI.
const {RuntimeClient} = require(path.join(app,'Contents/Resources',cliBase,'cli/runtime/client.js'));
for (const key of Object.keys(process.env)) if (key.startsWith('ORCA_')) delete process.env[key];
const clients = new Map();
function client(host) {
  if (!clients.has(host)) clients.set(host,new RuntimeClient(undefined,8000,null,host === 'local' ? null : host));
  return clients.get(host);
}
async function rpc(host,method,params) {
  const reply = await client(host).call(method,params);
  if (!reply.ok || reply.result?.ok === false) throw new Error('Orca refused this request; refresh or open the conversation in Orca.');
  return reply.result;
}
function canonical(value) {
  if (value === null || typeof value !== 'object') return JSON.stringify(value ?? null);
  if (Array.isArray(value)) return '['+value.map(canonical).join(',')+']';
  return '{'+Object.keys(value).filter(k=>value[k]!==undefined).sort().map(k=>JSON.stringify(k)+':'+canonical(value[k])).join(',')+'}';
}
function fingerprint(method,sessionId,fields) {
  return createHash('sha256').update(canonical({method,sessionId,fields})).digest('hex');
}
function questions(body) {
  return body.questions ?? [{id:body.freeTextQuestionId ?? 'q1',question:body.question,options:body.options,multiSelect:false,freeTextQuestionId:body.freeTextQuestionId,freeTextInput:body.freeTextInput}];
}
function validAnswers(body,answers) {
  const qs=questions(body);
  if (!Array.isArray(answers) || qs.length!==answers.length || new Set(answers.map(a=>a.questionId)).size!==answers.length) return false;
  let any=false;
  return qs.every(q=>{
    const a=answers.find(a=>a.questionId===q.id);
    if (!a || !Array.isArray(a.optionIds) || new Set(a.optionIds).size!==a.optionIds.length || a.optionIds.some(id=>!q.options.some(o=>o.id===id))) return false;
    if (a.other!==undefined && (typeof a.other!=='string' || Buffer.byteLength(a.other)>65536)) return false;
    const other=a.other!==undefined && (q.freeTextInput?.allowEmpty || a.other.trim().length>0);
    if (other && !q.freeTextQuestionId) return false;
    const count=a.optionIds.length+(other?1:0); any ||= count>0;
    return count===0 ? q.skippable===true : q.multiSelect || count===1;
  }) && any;
}
async function readSession(target) {
  const {host,sessionId}=target;
  const shown=await rpc(host,'agent.show',{id:'orca_session_id:'+sessionId});
  if (shown.kind!=='chat' || shown.orcaSessionId!==sessionId || !shown.places?.length) return {...target,supported:false,reason:'Terminal or closed session: handle it in Orca.',requests:[]};
  let history;
  try { history=await rpc(host,'agentSession.history',{sessionId,direction:'tail',limit:1}); }
  catch(error) {
    // Older paired runtimes expose the supported high-level agent verbs but not
    // full structured journal RPCs. Only a settled chat with a current assistant
    // message and no pending approval/question may use plain text compatibility.
    if(!['structured_agent_session_unsupported','method_not_found'].includes(error.code) && !/structured_agent_session_unsupported/.test(error.message||'')) throw error;
    const read=await rpc(host,'agent.read',{id:'orca_session_id:'+sessionId,limit:100});
    const messages=(read.entries||[]).filter(e=>e.kind==='message' && e.text);
    const last=messages.at(-1);
    if(read.state!=='done' || last?.role!=='assistant' || last.shortened || (read.entries||[]).some(e=>e.pending)) throw new Error('No safe current chat reply. Open Orca.');
    const waitingKey=createHash('sha256').update(last.text).digest('hex');
    return {...target,supported:true,compatibility:'agent-send',epoch:'compat:'+sessionId,fence:1,waitingKey,requests:[],canSend:true,working:false};
  }
  const p=history.page;
  if (!p || !Number.isInteger(p.fence) || p.fence<1 || !p.epoch) throw new Error('Session authority unavailable.');
  let ids=p.actionablePromptIds;
  let items=[];
  // Newer hosts publish operational requests independently of history pages.
  const marker=history.currentRequests || p.currentRequests;
  if (marker?.version) {
    let json='',cursor; let pages=0;
    do {
      const piece=await rpc(host,'agentSession.currentRequests',{sessionId,version:marker.version,...(cursor!==undefined?{cursor}:{})});
      if (piece.restart || piece.marker?.version!==marker.version || ++pages>64) throw new Error('Requests changed while reading.');
      json+=piece.json; if (Buffer.byteLength(json)>1048576) throw new Error('Requests too large; open Orca.');
      cursor=piece.nextCursor;
    } while(cursor!==null);
    const parsed=JSON.parse(json); items=Array.isArray(parsed)?parsed:parsed.items;
    if (!Array.isArray(items)) throw new Error('Unknown request format.');
    ids=items.map(i=>i.itemId);
  } else {
    if (!Array.isArray(ids)) throw new Error('Host cannot qualify current requests.');
    if (ids.length>32) throw new Error('Too many requests; open Orca.');
    for (const itemId of ids) {
      const r=await rpc(host,'agentSession.item',{sessionId,itemId});
      if (!r.item || r.item.shortened) throw new Error('Full request unavailable; open Orca.');
      items.push(r.item);
    }
  }
  const requests=items.filter(i=>ids.includes(i.itemId) && ['approval','question'].includes(i.body?.kind) && i.body.resolution?.state==='pending' && !i.shortened)
    .map(i=>({...i,body:{...i.body,...(i.body.subject?{subjectJSON:JSON.stringify(i.body.subject,null,2)}:{})}}));
  return {...target,supported:true,epoch:p.epoch,fence:p.fence,waitingKey:p.latestTurn?.itemId || p.epoch,working:p.working===true,requests,canSend:requests.length===0 && shown.places.some(p=>['waiting','done'].includes(p.state))};
}
async function act(input) {
  const target=input.target;
  if (!target || typeof target.host!=='string' || typeof target.sessionId!=='string') throw new Error('Missing target.');
  if (input.action==='read') return await readSession(target);
  const operation=input.operationId;
  if (!/^\d{13}-[0-9a-f]{32}$/.test(operation||'')) throw new Error('Invalid operation id.');
  let fields,method,digestMethod;
  if (input.action==='respond') {
    fields={itemId:input.itemId,expectedRevision:input.revision,...(input.optionId!==undefined?{optionId:input.optionId}:{answers:input.answers})};
    method=input.kind==='approval'?'agentSession.respondToApproval':'agentSession.respondToQuestion';
    digestMethod='agentSession.respondTo:'+input.kind;
  } else if(input.action==='send') {
    if (typeof input.text!=='string' || !input.text.trim() || Buffer.byteLength(input.text)>65536) throw new Error('Empty or oversized message.');
    fields={body:{kind:'message',role:'user',blocks:[{type:'text',text:input.text}]}};
    method=digestMethod='agentSession.send';
  } else throw new Error('Unsupported action.');
  // Every attempt rechecks the exact live request; no replay bypasses person-only
  // restrictions or changes target/revision. The same operation id prevents duplicates.
  {
    const current=await readSession(target);
    if (!current.supported || current.epoch!==input.epoch || current.fence!==input.fence) throw new Error('Session changed. Refresh before submitting.');
    if (input.action==='respond') {
      const item=current.requests.find(r=>r.itemId===input.itemId && r.revision===input.revision && r.body.kind===input.kind);
      if (!item) throw new Error('Request expired or already answered.');
      if (input.kind==='approval') {
        if (item.body.personOnly) throw new Error('This approval must be handled in Orca.');
        if (!item.body.options.some(o=>o.id===input.optionId)) throw new Error('Option not offered.');
      } else if (!validAnswers(item.body,input.answers)) throw new Error('Answers do not match this form.');
    } else if (!current.canSend || current.waitingKey!==input.waitingKey) throw new Error('No matching waiting chat input; refresh or open Orca.');
    if(input.compatibility==='agent-send') {
      if(input.action!=='send' || current.compatibility!=='agent-send') throw new Error('Compatibility is text-only.');
      if(!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(input.requestId||'')) throw new Error('Missing compatible receipt identity.');
      const result=(await client(target.host).call('agent.send',{id:'orca_session_id:'+target.sessionId,text:input.text},{orchestrationRequestId:input.requestId,...(input.retry?{orchestrationReplayOnly:true}:{})})).result;
      if(result.status!=='accepted' || result.receipt?.orcaSessionId!==target.sessionId) throw new Error('Message not accepted.');
      return {accepted:true,status:result.receipt.delivery==='admitted_queued'?'queued':'accepted'};
    }
    if(current.compatibility) throw new Error('Refresh to use the supported compatibility route.');
  }
  const envelope={sessionId:target.sessionId,clientOperationId:operation,expectedRuntimeFence:input.fence,payloadFingerprint:fingerprint(digestMethod,target.sessionId,fields)};
  const result=await rpc(target.host,method,{envelope,...fields});
  if(input.action==='respond') {
    const value=result.value ?? result;
    if(value.resolution?.state!=='resolved') throw new Error('Answer receipt unconfirmed.');
    return {accepted:true,status:'answered'};
  }
  const value=result.value ?? result;
  const state=value.submission?.dispatchState;
  if(state==='accepted') return {accepted:true,status:'accepted'};
  if(value.queued) return {accepted:true,status:'queued'};
  if(state==='rejected') throw new Error('Orca rejected this message.');
  return {accepted:false,status:'unconfirmed'};
}
module.exports={canonical,fingerprint,validAnswers,questions,act,readSession};
if(require.main===module) {
  let data=''; process.stdin.setEncoding('utf8');
  process.stdin.on('data',chunk=>{data+=chunk;if(Buffer.byteLength(data)>1048576) process.exit(1);});
  process.stdin.on('end',()=>act(JSON.parse(data)).then(result=>{process.stdout.write(JSON.stringify({ok:true,result}));process.exit(0);}).catch(()=>{process.stdout.write(JSON.stringify({ok:false,error:{message:'请求未完成或回执不确定；请刷新，或在 Orca 中核对。不要重新发送同一条内容。'}}));process.exit(1);}));
}
