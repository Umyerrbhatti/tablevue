'use strict';
const fs = require('fs'); const os = require('os'); const path = require('path'); const assert = require('assert');
const { startFakeEpson } = require('./fake-epson');
const { startMockCloud } = require('./mock-cloud');
const KEY = 'agent-key-1234567890';
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'tv-agent-'));
const cfgPath = path.join(dir, 'agent.json');
fs.writeFileSync(cfgPath, JSON.stringify({ cloudUrl: 'http://127.0.0.1:8097', agentKey: KEY, siteId: 'kilo-jeddah', agentId: 'agent-test',
  printers: [{ id: 'check-desk', name: 'Test Epson', ip: '127.0.0.1', port: 9191, paper: 80, drawer: false }] }));
process.env.TV_AGENT_CONFIG = cfgPath;

(async () => {
  const epson = await startFakeEpson(9191);
  const cloud = await startMockCloud(8097, KEY);
  const agent = require('../agent');
  const results = []; const check = async (name, fn) => { try { await fn(); results.push('PASS ' + name); } catch (e) { results.push('FAIL ' + name + ' :: ' + e.message); } };
  try {
    await check('wrong key is rejected by the cloud', async () => {
      const r = await fetch('http://127.0.0.1:8097/rest/v1/print_jobs', { headers: { apikey: 'nope', Authorization: 'Bearer nope' } });
      assert.equal(r.status, 401);
    });
    await check('check job prints guest and total, then is marked done', async () => {
      const job = cloud.addJob({ site_id: 'kilo-jeddah', printer_id: 'check-desk', kind: 'check', payload: { restaurant: 'Kilo Jeddah', date: 'Wed 25 Nov', time: '7:00p', guest: 'Ahmed Al-Rashidi', party: 4, table: 'T8', server: 'Layla', total: 310, deposit: 600 } });
      assert.equal(await agent.processOne(), true);
      assert.equal(cloud.jobs.find((j) => j.id === job.id).status, 'done');
      const bytes = epson.bytes().toString('latin1');
      assert.ok(bytes.includes('Ahmed Al-Rashidi') && bytes.includes('310.00') && bytes.includes('Deposit paid'));
    });
    await check('jobs for another site are never claimed', async () => {
      const other = cloud.addJob({ site_id: 'cielo', printer_id: 'check-desk', kind: 'test', payload: {} });
      assert.equal(await agent.processOne(), false);
      assert.equal(cloud.jobs.find((j) => j.id === other.id).status, 'pending');
    });
    await check('a job already claimed by another agent is not taken again', async () => {
      const j = cloud.addJob({ site_id: 'kilo-jeddah', printer_id: 'check-desk', kind: 'test', payload: {} });
      cloud.jobs.find((x) => x.id === j.id).status = 'claimed';
      assert.equal(await agent.claimNext(), null);
      cloud.jobs.find((x) => x.id === j.id).status = 'done';
    });
    await check('unknown printer marks the job failed with a reason', async () => {
      const j = cloud.addJob({ site_id: 'kilo-jeddah', printer_id: 'bar-printer', kind: 'test', payload: {} });
      await agent.processOne();
      const row = cloud.jobs.find((x) => x.id === j.id);
      assert.equal(row.status, 'failed'); assert.match(row.error, /not configured/);
    });
    await check('offline printer is retried and marked failed', async () => {
      const j = cloud.addJob({ site_id: 'kilo-jeddah', printer_id: 'check-desk', kind: 'test', payload: {} });
      await epson.close();
      await agent.processOne();
      const row = cloud.jobs.find((x) => x.id === j.id);
      assert.equal(row.status, 'failed'); assert.equal(row.attempts, 3);
    });
    await check('heartbeat reports to the cloud', async () => {
      await agent.heartbeat();
      assert.equal(cloud.beats.length, 1); assert.equal(cloud.beats[0].site_id, 'kilo-jeddah');
    });
  } finally {
    await cloud.close();
    try { await epson.close(); } catch {}
  }
  results.forEach((r) => console.log(r));
  const failed = results.filter((r) => r.startsWith('FAIL')).length;
  console.log(failed ? failed + ' FAILED' : 'All ' + results.length + ' agent checks passed');
  process.exit(failed ? 1 : 0);
})();
