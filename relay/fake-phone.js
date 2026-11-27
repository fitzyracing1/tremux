#!/usr/bin/env node
// A stand-in for the Tremux app, for testing the relay and controller without an iPhone.
//   node fake-phone.js [--relay wss://host] [CODE]
// It speaks the same protocol as the app: sends "hello" when paired and answers
// "exec" with a "result". It understands a few commands (echo, pwd, exit N).
'use strict';

const WebSocket = require('ws');
const { DEFAULT_RELAY, loadEnvFile } = require('./tremux-remote.js');

function randomCode() {
  const alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  const bytes = require('node:crypto').randomBytes(8);
  const chars = [...bytes].map((b) => alphabet[b % alphabet.length]).join('');
  return `${chars.slice(0, 4)}-${chars.slice(4)}`;
}

function fakeShell(command) {
  const [cmd, ...args] = command.trim().split(/\s+/);
  switch (cmd) {
    case 'echo': return { output: args.join(' ') + '\n', status: 0 };
    case 'pwd': return { output: '/var/mobile/Documents\n', status: 0 };
    case 'exit': return { output: '', status: Number(args[0] || 0) };
    default: return { output: `tremux: ${cmd}: command not found\n`, status: 127 };
  }
}

function startFakePhone({ relay, code, onOpen = () => {} }) {
  const ws = new WebSocket(`${relay.replace(/\/+$/, '')}/phone?code=${code}`);
  ws.on('open', onOpen);
  ws.on('message', (data) => {
    const msg = JSON.parse(data.toString());
    if (msg.type === 'paired') {
      ws.send(JSON.stringify({ type: 'hello', app: 'Tremux (fake phone)', version: '0.0.0', cwd: '~' }));
    } else if (msg.type === 'exec') {
      const r = fakeShell(msg.command);
      ws.send(JSON.stringify({ type: 'result', id: msg.id, output: r.output, status: r.status, cwd: '~' }));
    }
  });
  return ws;
}

module.exports = { startFakePhone, randomCode, fakeShell };

if (require.main === module) {
  const args = process.argv.slice(2);
  let relay = process.env.RELAY_URL || loadEnvFile().RELAY_URL || DEFAULT_RELAY;
  const i = args.indexOf('--relay');
  if (i >= 0) { relay = args[i + 1]; args.splice(i, 2); }
  const code = (args[0] || randomCode()).toUpperCase();
  const ws = startFakePhone({ relay, code, onOpen: () => console.log(`fake phone connected; code ${code}`) });
  ws.on('close', (c, r) => { console.log(`closed ${c} ${r}`); process.exit(0); });
  ws.on('error', (e) => { console.error(e.message); process.exit(1); });
}
