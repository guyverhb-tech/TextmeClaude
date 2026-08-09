# TextmeClaude

I kept hitting my Claude Code session limit, walking away, and coming back two
hours after it had already reset. Sometimes the other way round — sat refreshing a
terminal for forty minutes because I had no idea when I'd get my quota back.

So: text messages. It tells me the moment I'm limited and again when I'm back. I
can text it to check what's running, stop a job that's gone wrong, dump an idea
into a queue, or tell it to shut up for a week.

The awkward bit, and the reason this isn't just a script that polls something:
**when you're rate-limited, Claude Code isn't running.** It can't tell you
anything, because it isn't there. Every piece of this is plain shell and the
Twilio REST API, which means it works exactly when the model can't.

```
                    ┌──────────────────────────────────────────┐
   limit hit ──────►│ StopFailure hook — no model involved     │
                    │ limit-notify.sh                          │
                    └──────────────┬───────────────────────────┘
                                   │
                   "limit hit, resets 11:50"  ───────────────►  phone
                   reset SMS queued at Twilio ───────────────►  phone,
                                                                laptop shut

   phone ──────────► Twilio ──────► /api/sms?k=…  (validates, acks)
                        │
                        └─ message sits in Twilio's log
                                   │
                     sms-drain.sh (every 60s) ──── acts ─────►  reply
```

## Three decisions that make it work

**The reset text is queued on Twilio's servers, not mine.** Twilio's
`ScheduleType=fixed` lets you hand over a message now for delivery later, so the
"you're back" text is created the instant I hit the limit and delivered by Twilio
at reset time. A local timer would have been the obvious approach and would have
been wrong — the laptop is asleep at 3am, which is precisely when I'm not there.

**There's no server holding state.** The webhook validates the request, replies
with a one-line ack, and does nothing else. Twilio's own message log is the queue.
A poller on the laptop drains it. That means a text I send while the machine is
shut gets processed on wake, in order, exactly once, with nothing to keep running
and nothing to fall over while I'm out.

**Nothing you can text will ship, merge, or deploy.** Every verb either reads
something or stops something. That's deliberate: SMS sender ID is spoofable in
principle, and any webhook URL leaks eventually. If someone did forge a text at
me, the worst outcome is that my jobs stop and a note appears in a file.
[docs/SECURITY.md](docs/SECURITY.md) has the full reasoning.

## Verbs

| Text | What happens |
| --- | --- |
| `R` | Read-only status run — what ran, what's queued, what needs me |
| `KILL` | Stops any running unattended job |
| `Q myrepo: add cursor pagination` | Files an idea into the work queue as a draft |
| `PAUSE` · `PAUSE 3h` · `2d` · `1w` · `a week` | Mutes alerts, and cancels any reset text already queued |
| `UNPAUSE` | Un-mutes |
| `WHEN` | When does the limit reset |
| `HELP` | The list |
| anything else | Lands in an inbox file, with a desktop notification |

It's `UNPAUSE` rather than `RESUME` because `RESUME` was already taken by the
status run, and quietly redefining a working command is a good way to confuse
yourself at 7am.

`Q` only ever creates a *draft*. A one-line text isn't a specification, and I'd
rather it sat in the queue waiting for me to write acceptance criteria than have
an agent spend a whole reset window guessing what I meant.

## Setup

macOS, `bash`, `curl`, `python3`, Claude Code, and a Twilio account.

```bash
git clone https://github.com/<you>/TextmeClaude.git
cd TextmeClaude
./install.sh
```

That drops the scripts into `~/.claude/`, registers the hook, and loads the
poller. It won't overwrite an existing `~/.claude/.twilio.env`, and `--uninstall`
puts everything back without touching your credentials.

Then the Twilio side, which is the fiddly half:
**[docs/TWILIO-SETUP.md](docs/TWILIO-SETUP.md)**. Twenty minutes, mostly waiting.
It covers the account, the number, the Messaging Service, the webhook, and roughly
what it costs (a number is a dollar or two a month; the messages are rounding
errors).

One warning I'll repeat here because it's the step everyone skips: **you need a
Messaging Service, not just a phone number.** Twilio won't schedule a message for
future delivery from a plain `From` number. Without one you'll get "limit hit,
resets at 11:40" and then nothing at 11:40 — which is the half you set this up for.

Just want the alerts and never plan to text back? `./install.sh --alerts-only`
skips the webhook and the poller entirely.

## Trying it without waiting to get rate-limited

```bash
~/.claude/hooks/limit-notify.sh --dry-run \
  --text "You've hit your session limit · resets 11:40am (Europe/London)"
```

Prints the parsed reset time, whether that time was **read from the message or
estimated**, and what it would send. Drop `--dry-run` for the real thing.

The exact/estimated distinction matters more than it looks. Claude Code's wording
has changed before and will again, so the parser tries four shapes — ISO
timestamps, clock times with a timezone, relative durations, and nothing at all —
and falls back to a guess rather than breaking. But a guess presented as fact is
worse than no message, so it always says which it was.

## Quiet hours

22:00 to 07:00 by default, and it **defers rather than drops**. Get limited at
23:30 with a 02:00 reset and you'll get one text at 07:00 saying both things
happened. Waking up to silence would be worse than waking up to a buzz — you'd
never know it had reset at all.

`QUIET_HOURS_START` / `QUIET_HOURS_END` in `~/.claude/.twilio.env`. Set them equal
to turn it off.

## Things it doesn't do

- **The poller only runs while the machine is awake.** Alerts still arrive — Twilio
  sends those — but a text *to* a sleeping laptop is acted on at wake, not before.
- **It trusts the reset time in the message.** If the banner says 11:40, you get a
  text at 11:40, whether or not the limit actually lifted then.
- **Resets less than 15 minutes out can't be scheduled.** Twilio's floor. You get
  the immediate alert only, and the log says why.
- **`KILL` isn't instant remote control.** Same reason as the first point.

## Contributing

Run the secret scanner before opening a PR:

```bash
./scripts/check-secrets.sh --all
ln -sf ../../scripts/check-secrets.sh .git/hooks/pre-commit
```

It catches Twilio SIDs, credential assignments, real phone numbers (the reserved
fiction ranges are fine), absolute home paths, and base64 blobs that decode to any
of the above.

That last one is the reason it decodes rather than just pattern-matching. This
repo generates `webhook/api/sms.js` with a live capability token compiled in, so
the file is gitignored — but gitignoring a file does nothing about a copy of it
encoded under a different name. Deploy artefacts, backups and `.b64` dumps are all
the same secret wearing a different coat, and a plain grep sails straight past
them.

If you add a verb, keep it read-only or stop-shaped. The security model leans on
that, and a `DEPLOY` verb would make a phone number the only thing standing
between the internet and production.

## Licence

MIT.
