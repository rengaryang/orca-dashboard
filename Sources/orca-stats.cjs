// Read-only analytics bridge. Uses the installed Orca RuntimeClient and its existing auth.
const path = require('node:path');
const app = process.env.ORCA_DASHBOARD_APP || '/Applications/Orca.app';
const cliRoot = process.versions.electron ? 'app.asar/out/cli/runtime/client.js' : 'app.asar.unpacked/out/cli/runtime/client.js';
const { RuntimeClient } = require(path.join(app,'Contents/Resources',cliRoot));
const host = process.argv[2] || 'local';
const range = ['7d','30d','90d','all'].includes(process.argv[3]) ? process.argv[3] : '7d';
for (const key of Object.keys(process.env)) if (key.startsWith('ORCA_') && key !== 'ORCA_DASHBOARD_APP') delete process.env[key];
const client = new RuntimeClient(undefined,10000,null,host === 'local' ? null : host);
(async()=>{
  const providers = ['claudeUsage','codexUsage','openCodeUsage','museUsage'];
  const usage = await Promise.all(providers.map(async provider=>{
    try {
      const response = await client.call('usage.call',{method:provider+':getSnapshot',params:{scope:'orca',range,limit:0}});
      const r = response.result || {};
      return {provider,scanState:r.scanState,summary:r.summary,models:r.modelBreakdown,daily:r.daily};
    } catch(e) { return {provider,error:String(e.message || e)}; }
  }));
  let rateLimits = null, quotaError = null;
  try { const response = await client.call('accounts.list',{refreshUsage:false}); rateLimits = response.result?.rateLimits || null; }
  catch(e) { quotaError = String(e.message || e); }
  process.stdout.write(JSON.stringify({ok:true,result:{host,range,usage,rateLimits,quotaError}}));
})().then(()=>process.exit(0)).catch(e=>{process.stdout.write(JSON.stringify({ok:false,error:{message:String(e.message || e)}}));process.exit(1);});
