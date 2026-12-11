'use strict';

// The Windows service owns this process; this process owns exactly one server.
// A failed platform login/network request must not restart the web server.
const { EventEmitter } = require('node:events');
const { spawn } = require('node:child_process');
const http = require('node:http');
const crypto = require('node:crypto');
const path = require('node:path');

function probe({ port, token, pid, timeoutMs = 5000 }) {
  return new Promise((resolve) => {
    const req = http.get({
      hostname: '127.0.0.1', port, path: '/healthz', agent: false,
      headers: { 'X-TeleAgent-Health': token },
    }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => {
        body += chunk;
        if (body.length > 4096) req.destroy();
      });
      res.on('error', () => resolve(false));
      res.on('end', () => {
        try {
          const j = JSON.parse(body);
          resolve(res.statusCode === 200 && j.ok === true &&
            j.service === 'teleagent-ctyun' && j.pid === pid);
        } catch { resolve(false); }
      });
    });
    // Absolute deadline, including a server that accepts but never responds.
    const timer = setTimeout(() => req.destroy(), timeoutMs);
    req.on('close', () => clearTimeout(timer));
    req.on('error', () => resolve(false));
  });
}

class Supervisor extends EventEmitter {
  constructor(options = {}) {
    super();
    this.options = {
      entry: path.join(__dirname, '..', 'server.js'),
      port: Number(process.env.PORT || 8590),
      env: process.env,
      startupGraceMs: 30000, checkIntervalMs: 30000, healthTimeoutMs: 5000,
      failureThreshold: 3, retryMinMs: 5000, retryMaxMs: 60000,
      healthyAfterMs: 300000, killTimeoutMs: 5000,
      stdio: 'inherit',
      log: (message) => console.log(`${new Date().toISOString()} [Supervisor] ${message}`),
      ...options,
    };
    this.child = null;
    this.stopping = false;
    this.failures = 0;
    this.retryTimer = null;
    this.checkTimer = null;
    this.killTimer = null;
  }

  start() {
    if (this.child || this.retryTimer || this.stopping) return;
    const o = this.options;
    const token = crypto.randomBytes(32).toString('hex');
    const started = Date.now();
    let misses = 0;
    let healthy = false;
    let checking = false;
    const child = spawn(process.execPath, [o.entry], {
      cwd: path.dirname(o.entry), windowsHide: true, stdio: o.stdio,
      env: { ...o.env, PORT: String(o.port), TA_HEALTH_TOKEN: token },
    });
    this.child = child;
    o.log(`Started server pid=${child.pid || 'pending'}`);
    this.emit('child', child);
    child.on('error', (error) => o.log(`Server launch failed: ${error.message}`));
    child.once('close', (code, signal) => {
      clearInterval(this.checkTimer);
      clearTimeout(this.killTimer);
      this.killTimer = null;
      this.child = null;
      o.log(`Server exited code=${code} signal=${signal}`);
      if (this.stopping) { this.emit('stopped'); return; }
      this.failures = healthy && Date.now() - started >= o.healthyAfterMs ? 0 : this.failures + 1;
      const delay = Math.min(o.retryMaxMs, o.retryMinMs * 2 ** Math.max(0, Math.min(this.failures - 1, 8)));
      o.log(`Restarting in ${delay}ms`);
      this.retryTimer = setTimeout(() => {
        this.retryTimer = null;
        this.start();
      }, delay);
    });
    this.checkTimer = setInterval(async () => {
      if (checking || this.stopping || this.killTimer || this.child !== child || Date.now() - started < o.startupGraceMs) return;
      checking = true;
      const ok = await probe({ port: o.port, token, pid: child.pid, timeoutMs: o.healthTimeoutMs });
      checking = false;
      if (this.stopping || this.child !== child) return;
      if (ok) {
        misses = 0;
        if (!healthy) { healthy = true; this.emit('healthy', child.pid); }
      } else if (++misses >= o.failureThreshold) {
        o.log(`Health check failed ${misses} times; restarting server pid=${child.pid}`);
        this.terminateChild();
      }
    }, o.checkIntervalMs);
  }

  terminateChild() {
    const child = this.child;
    if (!child || this.killTimer) return;
    child.kill('SIGTERM');
    this.killTimer = setTimeout(() => {
      if (this.child === child) child.kill('SIGKILL');
    }, this.options.killTimeoutMs);
  }

  stop() {
    if (this.stopping) return;
    this.stopping = true;
    clearTimeout(this.retryTimer);
    clearInterval(this.checkTimer);
    if (this.child) this.terminateChild();
    else this.emit('stopped');
  }
}

if (require.main === module) {
  const supervisor = new Supervisor();
  process.on('SIGINT', () => supervisor.stop());
  process.on('SIGTERM', () => supervisor.stop());
  supervisor.start();
}

module.exports = { Supervisor, probe };
