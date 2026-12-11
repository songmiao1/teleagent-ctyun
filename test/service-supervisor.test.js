'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const net = require('node:net');
const http = require('node:http');
const { once } = require('node:events');
const { Supervisor, probe } = require('../lib/service-supervisor');

const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
async function waitFor(fn, timeout = 45000) {
  const end = Date.now() + timeout;
  while (Date.now() < end) {
    if (await fn()) return;
    await pause(25);
  }
  throw new Error('Timed out waiting for supervisor');
}
async function freePort() {
  const s = net.createServer();
  s.listen(0, '127.0.0.1');
  await once(s, 'listening');
  const port = s.address().port;
  await new Promise((resolve) => s.close(resolve));
  return port;
}
function supervise(t, options = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'teleagent-service-'));
  const supervisor = new Supervisor({
    env: { ...process.env, TA_OFFLINE: '1', TA_HOST: '127.0.0.1', TA_DATA_DIR: dir },
    stdio: 'ignore', log: () => {}, startupGraceMs: 5000,
    checkIntervalMs: 250, healthTimeoutMs: 1000, failureThreshold: 3,
    retryMinMs: 30, retryMaxMs: 100, killTimeoutMs: 150, ...options,
  });
  t.after(async () => {
    if (!supervisor.stopping || supervisor.child) {
      const stopped = once(supervisor, 'stopped');
      supervisor.stop();
      await stopped;
    }
    fs.rmSync(dir, { recursive: true, force: true });
  });
  return { supervisor, dir };
}

test('health probe rejects the wrong process and times out on a stuck server', async (t) => {
  let stuck = false;
  const server = http.createServer((req, res) => {
    if (stuck) return;
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: true, service: 'teleagent-ctyun', pid: 123 }));
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => { server.closeAllConnections(); server.close(); });
  const options = { port: server.address().port, token: 'test', timeoutMs: 3000 };
  assert.equal(await probe({ ...options, pid: 124 }), false);
  assert.equal(await probe({ ...options, pid: 123 }), true);
  stuck = true;
  assert.equal(await probe({ ...options, pid: 123 }), false);
});

test('service restarts a killed server and keeps credentials', async (t) => {
  const port = await freePort();
  const { supervisor, dir } = supervise(t, { port, startupGraceMs: 5000, healthTimeoutMs: 1000 });
  let healthyPid;
  supervisor.on('healthy', (pid) => { healthyPid = pid; });
  supervisor.start();
  await waitFor(() => healthyPid);
  const base = `http://127.0.0.1:${port}`;
  assert.equal((await fetch(base + '/healthz')).status, 404);
  assert.equal((await fetch(base + '/healthz', { headers: { 'X-TeleAgent-Health': 'wrong' } })).status, 404);
  assert.equal((await fetch(base + '/api/status')).status, 401);
  const response = await fetch(base + '/api/panel/setup', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ user: 'service-test', password: 'Service-test-pass-2026' }),
  });
  assert.equal(response.status, 200);
  const before = fs.readFileSync(path.join(dir, 'config.json'), 'utf8');
  const oldPid = supervisor.child.pid;
  supervisor.child.kill('SIGKILL');
  await waitFor(() => healthyPid && healthyPid !== oldPid);
  assert.equal(fs.readFileSync(path.join(dir, 'config.json'), 'utf8'), before);
  const login = await fetch(base + '/api/panel/login', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ user: 'service-test', password: 'Service-test-pass-2026' }),
  });
  assert.equal(login.status, 200);
  const stopped = once(supervisor, 'stopped');
  supervisor.stop();
  await stopped;
  const lastPid = healthyPid;
  await pause(250);
  assert.equal(supervisor.child, null);
  assert.equal(healthyPid, lastPid);
});

test('watchdog replaces an unresponsive child instead of trusting an occupied port', async (t) => {
  const port = await freePort();
  const { supervisor, dir } = supervise(t, { port, log: console.log, stdio: 'inherit' });
  const fixture = path.join(dir, 'fixture.cjs');
  fs.writeFileSync(fixture, `
    const http = require('node:http');
    http.createServer((req, res) => {
      if (req.url === '/hang') {
        res.end('hanging');
        setImmediate(() => { while (true) {} });
        return;
      }
      res.end(JSON.stringify({ ok: true, service: 'teleagent-ctyun', pid: process.pid }));
    }).listen(Number(process.env.PORT), '127.0.0.1');
  `);
  supervisor.options.entry = fixture;
  let healthyPid;
  supervisor.on('healthy', (pid) => { healthyPid = pid; });
  supervisor.start();
  await waitFor(() => healthyPid);
  const oldPid = healthyPid;
  await fetch(`http://127.0.0.1:${port}/hang`);
  await waitFor(() => healthyPid !== oldPid);
  assert.notEqual(supervisor.child.pid, oldPid);
});

test('repeated startup failures continue retrying until explicitly stopped', async (t) => {
  const { supervisor, dir } = supervise(t);
  supervisor.options.entry = path.join(dir, 'missing.cjs');
  let starts = 0;
  supervisor.on('child', () => { starts++; });
  supervisor.start();
  await waitFor(() => starts >= 7);
});
