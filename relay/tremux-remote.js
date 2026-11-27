#!/usr/bin/env node
// Controller CLI for Tremux remote mode.
//
//   node tremux-remote.js <CODE> "ls -la"     run one command, print output, exit with its status
//   node tremux-remote.js <CODE>              interactive mode
//
// Options:
//   --relay <wss://host>   relay base URL (default: $RELAY_URL or the hosted relay)
//   --color / --plain      force keeping / stripping ANSI colors (default: keep only on a TTY)
//   --timeout <seconds>    per-command timeout (default 120)
//
// The relay token is read from $RELAY_TOKEN, else from ~/.config/tremux/relay.env
// (lines like RELAY_TOKEN=... and RELAY_URL=...).
'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const readline = require('node:readline');
const crypto = require('node:crypto');
const WebSocket = require('ws');

const DEFAULT_RELAY = 'wss://tremux-relay-production.up.railway.app';

function loadEnvFile(file = path.join(os.homedir(), '.config', 'tremux', 'relay.env')) {
  const out = {};
  try {
    for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
      const m = /^\s*([A-Z_][A-Z0-9_]*)\s*=\s*(.*)\s*$/.exec(line);
      if (m) out[m[1]] = m[2].replace(/^['"]|['"]$/g, '');
    }
  } catch (_) {}
  return out;
}

const stripAnsi = (s) => s.replace(/\x1b\[[0-9;?]*[ -/]*[@-~]/g, '').replace(/\x1b[()][A-Z0-9]/g, '');

/**
 * Connect to the relay as the controller for `code`.
 * Resolves once paired with the phone, with { exec(command) -> Promise<{output,status,cwd}>, close(), hello }.
 */
function connectController({ relay, code, token, pairTimeoutMs = 20000, onEvent = () => {} }) {
  return new Promise((resolve, reject) => {
    const base = relay.replace(/\/+$/, '');
    const ws = new WebSocket(`${base}/controller?code=${encodeURIComponent(code.toUpperCase())}`, {
      headers: { authorization: `Bearer ${token}` },
    });
    const pending = new Map();
    let paired = false;
    let hello = null;
    const timer = setTimeout(() => {
      if (!paired) { ws.terminate(); reject(new Error(`phone with code ${code} did not connect within ${pairTimeoutMs / 1000}s (is "remote on" running in Tremux?)`)); }
    }, pairTimeoutMs);

    const api = {
      get hello() { return hello; },
      exec(command, timeoutMs = 120000) {
        const id = crypto.randomUUID();
        return new Promise((res, rej) => {
          const t = setTimeout(() => { pending.delete(id); rej(new Error('timed out waiting for the phone')); }, timeoutMs);
          pending.set(id, { res, rej, t });
          ws.send(JSON.stringify({ type: 'exec', id, command }));
        });
      },
      close() { ws.close(1000); },
    };

    const finishPairing = () => {
      if (paired) return;
      paired = true; clearTimeout(timer); resolve(api);
    };

    ws.on('unexpected-response', (_req, res) => {
      clearTimeout(timer);
      reject(new Error(res.statusCode === 401 ? 'relay rejected the token (401)' : `relay refused connection (HTTP ${res.statusCode})`));
    });
    ws.on('error', (err) => { if (!paired) { clearTimeout(timer); reject(err); } });
    ws.on('message', (data) => {
      let msg;
      try { msg = JSON.parse(data.toString()); } catch (_) { return; }
      onEvent(msg);
      switch (msg.type) {
        case 'hello':
          hello = msg; finishPairing(); break;
        case 'paired':
          // Give the phone a moment to introduce itself, but don't require it.
          setTimeout(finishPairing, 1500); break;
        case 'result': {
          const p = pending.get(msg.id);
          if (p) { clearTimeout(p.t); pending.delete(msg.id); p.res(msg); }
          break;
        }
        case 'error': {
          const p = msg.id && pending.get(msg.id);
          if (p) { clearTimeout(p.t); pending.delete(msg.id); p.rej(new Error(msg.message)); }
          break;
        }
        case 'peer_left':
          for (const [id, p] of pending) { clearTimeout(p.t); p.rej(new Error('phone disconnected')); pending.delete(id); }
          break;
      }
    });
    ws.on('close', () => {
      for (const [, p] of pending) { clearTimeout(p.t); p.rej(new Error('connection closed')); }
      pending.clear();
    });
  });
}

function parseArgs(argv) {
  const opts = { color: null, timeout: 120, rest: [] };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--relay') opts.relay = argv[++i];
    else if (a === '--color') opts.color = true;
    else if (a === '--plain') opts.color = false;
    else if (a === '--timeout') opts.timeout = Number(argv[++i]);
    else if (a === '-h' || a === '--help') opts.help = true;
    else opts.rest.push(a);
  }
  return opts;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const [code, ...cmdParts] = opts.rest;
  if (opts.help || !code) {
    console.error('usage: node tremux-remote.js [--relay wss://host] [--plain|--color] <CODE> ["command"]');
    process.exit(opts.help ? 0 : 2);
  }
  const fileEnv = loadEnvFile();
  const token = process.env.RELAY_TOKEN || fileEnv.RELAY_TOKEN;
  const relay = opts.relay || process.env.RELAY_URL || fileEnv.RELAY_URL || DEFAULT_RELAY;
  if (!token) { console.error('tremux-remote: no RELAY_TOKEN (set it or put it in ~/.config/tremux/relay.env)'); process.exit(2); }
  const color = opts.color ?? process.stdout.isTTY;
  const show = (s) => process.stdout.write(color ? s : stripAnsi(s));

  let ctl;
  try {
    ctl = await connectController({ relay, code, token, onEvent: (m) => {
      if (m.type === 'peer_left') console.error('\n[tremux-remote] phone disconnected');
    } });
  } catch (err) {
    console.error(`tremux-remote: ${err.message}`);
    process.exit(3);
  }

  if (cmdParts.length) {
    const command = cmdParts.join(' ');
    try {
      const r = await ctl.exec(command, opts.timeout * 1000);
      show(r.output);
      if (r.output && !r.output.endsWith('\n') && process.stdout.isTTY) process.stdout.write('\n');
      console.error(`[exit ${r.status}]`);
      ctl.close();
      process.exit(Math.max(0, Math.min(255, r.status | 0)));
    } catch (err) {
      console.error(`tremux-remote: ${err.message}`);
      ctl.close();
      process.exit(4);
    }
  }

  // Interactive mode.
  let cwd = ctl.hello?.cwd || '~';
  console.error(`[tremux-remote] connected to ${ctl.hello?.app || 'phone'} ${ctl.hello?.version || ''} (${code}). Ctrl-D to quit.`);
  const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: process.stdin.isTTY });
  const prompt = () => { if (!closing && process.stdin.isTTY) { rl.setPrompt(`tremux:${cwd}$ `); rl.prompt(); } };
  // Lines are queued and run one at a time, so piped input (and fast typing) keeps its order.
  const queue = [];
  let busy = false;
  let closing = false;
  const finish = () => { ctl.close(); process.exit(0); };
  async function drain() {
    if (busy) return;
    busy = true;
    while (queue.length) {
      const line = queue.shift();
      if (!process.stdin.isTTY) process.stdout.write(`tremux:${cwd}$ ${line}\n`);
      try {
        const r = await ctl.exec(line, opts.timeout * 1000);
        show(r.output);
        if (r.output && !r.output.endsWith('\n')) process.stdout.write('\n');
        if (r.status !== 0) console.error(`[exit ${r.status}]`);
        if (r.cwd) cwd = r.cwd;
      } catch (err) {
        console.error(`tremux-remote: ${err.message}`);
      }
    }
    busy = false;
    if (closing) finish(); else prompt();
  }
  rl.on('line', (line) => {
    if (!line.trim()) return prompt();
    queue.push(line);
    drain();
  });
  rl.on('close', () => { closing = true; if (!busy && !queue.length) finish(); });
  prompt();
}

module.exports = { connectController, loadEnvFile, stripAnsi, DEFAULT_RELAY };

if (require.main === module) main();
