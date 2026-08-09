# TextmeClaude

Text messages between you and Claude Code. It tells you when your session limit
resets; you text back to check status, stop a runaway job, queue an idea, or mute
it for a week.

The point is the half you can't get any other way: **when you're rate-limited,
Claude Code isn't running, so it cannot tell you anything.** Every part of this is
plain shell and the Twilio REST API, so it works precisely when the model can't.

```
                    ┌─────────────────────────────────────────┐
   limit hit ──────►│ StopFailure hook   (no model involved)  │
                    │ limit-notify.sh                          │
                    └───────────────┬─────────────────────────┘
                                    │
                    "limit hit, resets 11:50"  ──────────────► your phone
                    reset SMS queued at Twilio ──────────────► your phone,
                                                                laptop shut

   your phone ─────► Twilio ─────► /api/sms?k=…  (Vercel, validates + acks)
                        │
                        └─ message sits in Twilio's log
                                    │
                      sms-drain.sh (launchd, 60s) ─── acts ──► replies
```

## Why it's built this way

**No server holds state.** The webhook only validates and acknowledges; Twilio's
own message log is the queue. A text sent while your laptop was shut is processed
on wake, in order, exactly once. Nothing to keep running, nothing to break while
you're away.

**The reset message is queued server-side.** Twilio's `ScheduleType=fixed` means
the "you're back" text is handed over the moment you hit the limit and delivered by
Twilio at reset time — with your laptop closed. A local timer would sleep when the
machine does, which is exactly when you're out.

**Every verb is read-only or stop-shaped.** Nothing you can text will ship, merge,
or deploy. SMS sender ID is spoofable in principle, so the blast radius is capped
at "stops work" or "writes a note". See [docs/SECURITY.md](docs/SECURITY.md).

## Verbs

Text these to your Twilio number:

| Text | Effect |
| --- | --- |
| `R` | Bounded read-only status run, texted back |
| `KILL` | Stop any running unattended job |
| `Q <repo>: <task>` | Capture an idea as a queue draft |
| `PAUSE` / `PAUSE 3h` / `2d` / `1w` / `a week` | Mute alerts, and cancel any queued reset SMS |
| `UNPAUSE` | Un-mute |
| `WHEN` | When does the session limit reset |
| `HELP` | This list |
| anything else | Lands in an inbox file with a desktop notification |

`UNPAUSE`, not `RESUME` — `RESUME` already means "status run".

## Install

Requires macOS (launchd), `bash`, `curl`, `python3`, and Claude Code.

```bash
git clone https://github.com/<you>/TextmeClaude.git
cd TextmeClaude
./install.sh
```

That copies the scripts into `~/.claude/`, registers the hook in
`~/.claude/settings.json`, and loads the launchd poller. It does not overwrite an
existing `~/.claude/.twilio.env`.

Then do the Twilio side — **[docs/TWILIO-SETUP.md](docs/TWILIO-SETUP.md)** walks
through the account, the number, the Messaging Service, and the webhook, with the
cost and the trip hazards.

### Outbound only

If you just want the alerts and never want to text back, you can skip the webhook
and the poller entirely. `./install.sh --alerts-only` installs the hook alone.

## Verify without waiting for a real limit

```bash
~/.claude/bin/setup-twilio.sh --check       # what's configured, values masked
~/.claude/bin/setup-twilio.sh --whoami      # which Twilio account is this?
~/.claude/hooks/limit-notify.sh --dry-run \
  --text "You've hit your session limit · resets 11:40am (Europe/London)"
```

The dry run prints the parsed reset time, whether it was **exact or estimated**,
and the quiet-hours routing decision. Drop `--dry-run` to send real texts.

## Quiet hours

Defaults to 22:00–07:00, and **defers rather than drops**. A limit at 23:30 that
resets at 02:00 becomes one combined text at 07:00 — you wake up knowing what
happened, rather than to silence or to a buzz at 2am.

Change `QUIET_HOURS_START` / `QUIET_HOURS_END` in `~/.claude/.twilio.env`. Set them
equal to disable.

## What it can't do

- **The poller needs the machine awake.** Alerts still arrive (Twilio sends those),
  but a text you send to a sleeping laptop is acted on at wake.
- **It schedules for the time the banner states**, and doesn't verify the limit
  actually lifted. If the banner says 11:40, the text arrives at 11:40.
- **Reset times under 15 minutes away can't be scheduled** — that's Twilio's
  minimum. You get the immediate alert only, and the log says so.
- **If Claude Code changes its rate-limit wording**, the parser falls back to an
  estimate rather than breaking, and labels it `estimated`. Check
  `~/.claude/autonomous/logs/limit-notify.log` after a real limit.

## Contributing

Run the secret scanner before every push. It exists because the trap here is
specific and easy to fall into: the generated webhook file embeds a live token, so
it's gitignored — but a base64 copy of it under another name is the same secret in
a different coat.

```bash
./scripts/check-secrets.sh --all
ln -sf ../../scripts/check-secrets.sh .git/hooks/pre-commit   # optional
```

It catches Twilio SIDs, credential assignments, real phone numbers (reserved
fiction ranges are allowed), absolute home paths, and base64 blobs that decode to
any of the above.

## Licence

MIT — see [LICENSE](LICENSE).
