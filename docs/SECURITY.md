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
