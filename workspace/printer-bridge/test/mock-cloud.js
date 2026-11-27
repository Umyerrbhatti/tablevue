'use strict';
// Minimal stand-in for Supabase PostgREST: print_jobs and agent_heartbeats only.
const http = require('http');
const crypto = require('crypto');

function startMockCloud(port, key) {
  const jobs = [];
  const beats = [];
  const server = http.createServer((req, res) => {
    const u = new URL(req.url, 'http://x');
    if (req.headers.apikey !== key || req.headers.authorization !== 'Bearer ' + key) { res.writeHead(401); return res.end('{"message":"bad key"}'); }
    let body = ''; req.on('data', (c) => (body += c)); req.on('end', () => {
      const table = u.pathname.replace('/rest/v1/', '');
      const filters = [...u.searchParams.entries()].filter(([k]) => !['order', 'limit', 'select', 'on_conflict'].includes(k));
      const match = (row) => filters.every(([k, v]) => { const [op, val] = v.split('.', 2).length === 2 ? [v.split('.')[0], v.slice(v.indexOf('.') + 1)] : ['eq', v]; return op === 'eq' ? String(row[k]) === val : true; });
      const send = (code, obj) => { res.writeHead(code, { 'Content-Type': 'application/json' }); res.end(obj === undefined ? '' : JSON.stringify(obj)); };
      if (req.method === 'GET' && table === 'print_jobs') {
        let rows = jobs.filter(match);
        rows = rows.sort((a, b) => a.created_at.localeCompare(b.created_at));
        const lim = Number(u.searchParams.get('limit') || 1000);
        return send(200, rows.slice(0, lim));
      }
      if (req.method === 'PATCH' && table === 'print_jobs') {
        const changed = jobs.filter(match).map((row) => Object.assign(row, JSON.parse(body)));
        return send(200, Object.values(Object.fromEntries(changed.map((r) => [r.id, r]))));
      }
      if (req.method === 'POST' && table === 'agent_heartbeats') { beats.push(JSON.parse(body)); return send(201); }
      send(404, { message: 'no table' });
    });
  });
  return new Promise((resolve) => server.listen(port, '127.0.0.1', () => resolve({
    jobs, beats,
    addJob: (row) => { const j = { id: crypto.randomUUID(), status: 'pending', attempts: 0, error: null, created_at: new Date().toISOString(), ...row }; jobs.push(j); return j; },
    close: () => new Promise((r) => server.close(r)),
  })));
}
module.exports = { startMockCloud };
