# Security

This system lets an SMS trigger work on your machine. That deserves a written
threat model rather than a vague reassurance.

## What an attacker would want

To send a text that your laptop acts on — running a command, exfiltrating a repo,
or burning your quota. The design assumes **SMS sender ID can be spoofed** and that
a webhook URL will eventually leak, and tries to make both survivable.

## Layers

**1. Capability URL.** The webhook only responds at `/api/sms?k=<192-bit token>`.
Every other path and any wrong token gets a 404. The token lives in exactly one
place — Twilio's number configuration — and never in git; `scripts/check-secrets.sh`
enforces that.

**2. Signature validation.** With `TWILIO_AUTH_TOKEN` set in the deployment, every
POST must carry a valid `X-Twilio-Signature`. This is the layer that survives the
token leaking, and it's why the setup guide recommends it.

**3. Sender/receiver allowlist.** SHA-256 pins of exactly one sender (your phone)
and one receiver (your Twilio number), compared in constant time. Any other pair
gets an empty 204 — no reply traffic for an attacker to farm, no oracle telling
them whether a number is right.

**4. Independent re-check on the poller.** `sms-drain.sh` filters Twilio's log by
both numbers itself, rather than trusting that the webhook did. A compromised or
misconfigured webhook does not get a free pass.

**5. Outbound is pinned.** Replies go only to the matched sender; `sms-send.sh`
hardcodes the destination from local config. There is deliberately no flag to text
an arbitrary number, so this cannot be turned into an SMS pump.

**6. Verb design.** This is the layer that matters if all the others fail.

## Why no verb ships, merges, or deploys

Every verb is **read-only or stop-shaped**:

- `R`, `WHEN`, `HELP` — read and report
- `KILL` — stops work; safe by construction, which is also why it needs no
  confirmation
- `PAUSE` / `UNPAUSE` — local state only
- `Q` — creates a **draft** that the overnight runner explicitly refuses to
  execute; a human must promote it at a desk
- anything else — appended to a notes file

So the worst case for a successfully spoofed text is: your jobs stop, your alerts
mute, and a note appears in a file. Annoying, recoverable, not dangerous.

**Do not add a verb that starts irreversible work.** A `DEPLOY` or `MERGE` verb
would make every layer above load-bearing, and layer 3 is a phone number.

## Custom handlers move that boundary, and you own where it lands

The paragraph above describes the shipped verbs. Once you put an executable in
`SMS_HANDLER_DIR`, the worst case for a spoofed text is no longer bounded by
this repo — it is whatever your handler does with an attacker-chosen argument.
Nothing here can constrain that, so the rule for verbs becomes the rule for
handlers: **keep them read-only or stop-shaped.**

What the drain does guarantee:

- Verbs are consumed first, so a handler cannot shadow `KILL` or `PAUSE`.
- The message is appended to the inbox file *before* any handler runs, so a
  broken handler cannot make a text disappear.
- Handlers receive the body as a single argument, never as a shell string, and
  run with stdin closed so one cannot consume the message pipe behind it.
- A missing directory, a non-executable file, or a non-zero exit falls through
  to the default behaviour. Handler failure is inert, not fatal.

What it does not:

- **No sandbox.** A handler runs as you, with your environment and your files.
- **No timeout.** A handler that hangs delays the poll until the 15-minute
  stale-lock check clears it.
- **No validation of the body.** Treat that argument as hostile input — it
  arrived over the channel this document assumes is spoofable.

Handlers are off until you create the directory. That is deliberate: a default
install keeps the bounded worst case described above.

## What is not protected

- **Your Twilio auth token can send messages and spend money.** It lives in
  `~/.claude/.twilio.env` at `chmod 600`. Anyone with read access to your home
  directory has it. This is the same exposure as any `.env` on a dev machine.
- **The unattended runner has `Edit`/`Write`** when running a queued task. It's
  confined to a git worktree, but it is a real agent with real tools. `KILL` exists
  because that needed a brake.
- **No rate limiting on inbound.** A flood of texts costs Twilio money and fills a
  log. The allowlist means only your number can trigger anything, so the realistic
  version of this is your own phone misbehaving.

## Rotating the token

```bash
cd webhook
./build.sh            # regenerates .build-constants and api/sms.js
vercel --prod
```

Then update the `?k=` value in Twilio's number configuration. The old URL 404s
immediately.

## Reporting

Found something? Open an issue with the shape of the problem — **not** a working
exploit, and never a real token.
