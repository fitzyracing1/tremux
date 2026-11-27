# tremux-relay

A small WebSocket relay that lets a computer drive Tremux on an iPhone. The phone
connects **outbound** (no ports to open, works on cellular), so neither side needs
to be reachable from the internet. The relay only pairs the two sides and forwards
messages; it never runs anything itself.

```
 iPhone (Tremux)                    relay                       your computer
 remote on  ──wss /phone?code=K7QD-M2XP──▶ ◀──wss /controller?code=K7QD-M2XP──  tremux-remote.js
                                           Authorization: Bearer $RELAY_TOKEN
```

## Security model

- Nothing runs until the user types `remote on` in Tremux; `remote off` or the
  **Stop** button in the red banner disconnects immediately.
- Controlling needs **both** the pairing code shown on the phone (random, about 39 bits,
  changes each `remote on`) **and** the relay's secret `RELAY_TOKEN`. The phone itself
  carries no secret, so nothing sensitive is baked into the public app.
- One phone per code; a second phone can't take over a live code. A newer controller
  replaces an older one.
- Every remote command is echoed on the phone's screen as `[remote] ~ $ command`.

## Protocol

JSON text frames (see `Sources/TremuxCore/Remote.swift`):

| from | message |
|---|---|
| relay | `{"type":"waiting","peer":"controller"}`, `{"type":"paired","peer":"phone"}`, `{"type":"peer_left","peer":"…"}`, `{"type":"error","id":…,"message":"phone not connected"}` |
| controller → phone | `{"type":"exec","id":"<uuid>","command":"ls -la"}` |
| phone → controller | `{"type":"hello","app":"Tremux","version":"0.2.0","cwd":"~"}` then `{"type":"result","id":"<uuid>","output":"…","status":0,"cwd":"~"}` |

`GET /healthz` returns `{"ok":true,"service":"tremux-relay",…}`.

## Controller CLI

```sh
cd relay && npm ci
export RELAY_TOKEN=…            # or put RELAY_TOKEN=… (and RELAY_URL=…) in ~/.config/tremux/relay.env
node tremux-remote.js K7QD-M2XP "ls -la"     # prints output, exits with the command's status
node tremux-remote.js K7QD-M2XP              # interactive
```

Options: `--relay wss://host`, `--plain`/`--color`, `--timeout <seconds>`.

`node fake-phone.js [CODE]` pretends to be the app, for testing without an iPhone.
`swift run tremux-headless [CODE] --relay URL` runs the real Tremux shell as the phone
(macOS; see `scripts/e2e-remote.sh`).

## Deploy your own

Any Node 20+ host works. Set `RELAY_TOKEN` (32+ random characters) and `PORT`, then
`npm start`. On Railway: root directory `relay`, start command `node server.js`,
health check `/healthz`, and generate a domain. Point Tremux at it with
`remote on --relay wss://your-host` or `export TREMUX_RELAY=wss://your-host`.

## Tests

`npm test` (pairing, token checks, forwarding, peer events, healthz).
