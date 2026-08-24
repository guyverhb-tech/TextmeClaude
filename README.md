# TextmeClaude

Control Claude Code by SMS. It tells you when you've hit a session limit and when the limit lifts.

Saves you guessing and opens up other session-aware abilities for long-running projects.

Claude can text me, and I can text it too, to ask what's running or to kill a job that's gone wrong, and there are a few other verbs for filing an idea or you can pause notifications/unpause/etc. I've added quiet hours which you can adjust so you're not getting messages when you don't want to.

None of it uses the model - when you're rate-limited Claude Code isn't running, so it can't be the thing that tells you you're rate-limited. This is shell scripts and the Twilio REST API, and it keeps working after Claude Code has stopped.

```text
  limit hit
      |
      v
  StopFailure hook -> limit-notify.sh            (no model involved)
      |
      +--> SMS now:  "limit hit, resets 11:40"
      |
      +--> SMS scheduled at Twilio for 11:40, and delivered
           whether or not the laptop is awake

  my text
      |
      v
  Twilio -> /api/sms?k=...      validates, acks, stores nothing
      |
      v
  message sits in Twilio's log
      |
      v
  sms-drain.sh, every 60s -> acts -> replies
```

## Why it's built this way

The reset text is queued on Twilio's servers rather than mine. `ScheduleType=fixed` lets you hand a message over now for delivery later, so the "you're back" message is created the moment I hit the limit and sent by Twilio when the reset comes round. A local timer can't do that. The laptop is asleep at 3am, which is exactly when I need the message waiting for me in the morning.

Nothing holds state. The webhook validates the request, sends back a one-line ack and stops there. The queue is Twilio's own message log, and a poller on the laptop drains it. Text it while the machine is shut and the message gets picked up on wake, in order and once each. There is no service of mine to keep running and nothing of mine to fall over while I'm out.

Nothing you can text will ship, merge or deploy. Every verb either reads something or stops something. Sender ID is spoofable in principle and webhook URLs leak eventually, so the worst case for a forged text is that my jobs stop and a line appears in a file. Full reasoning in `docs/SECURITY.md`.

## Verbs

| Text | What happens |
|---|---|
| `R` (`RESUME`) | Read-only status run: what ran, what's queued, what needs me |
| `KILL` | Stops any running unattended job |
| `Q myrepo: add cursor pagination` | Files an idea into the work queue as a draft |
| `PAUSE`, `PAUSE 3h`, `2d`, `1w`, `a week` | Mutes alerts, and cancels any reset text already queued |
| `UNPAUSE` | Un-mutes |
| `WHEN` | When the limit resets |
| `HELP` | The list |
| anything else | Lands in an inbox file, with a desktop notification |

Un-muting is `UNPAUSE` rather than `RESUME` because `RESUME` is already the status run. Quietly redefining a command that works is a good way to confuse yourself at 7am.

`Q` only ever creates a draft. A one-line text isn't a specification. I'd rather it sat in the queue until I've written acceptance criteria than have an agent burn a whole reset window guessing what I meant.

## Custom handlers

Anything that isn't a verb can also be offered to your own scripts. Drop an executable into `~/.claude/sms-handlers/` (or point `SMS_HANDLER_DIR` in `~/.claude/.twilio.env` somewhere else) and the drain invokes each one in lexical order with the message body as a single argument and the message SID in `TEXTME_SMS_SID`. Exit 0 means handled — later handlers aren't offered that message. Any other exit, a missing directory, or a non-executable file falls through to the default behaviour, and the message lands in the inbox file first either way, so a broken handler can't lose a text.

Handlers run with stdin closed and their output goes to the drain log. There's no per-handler timeout — bound your own runtime, or a slow handler delays the poll. Verbs are consumed before handlers ever see a message, so a handler can't shadow `KILL`.

## Setup

macOS, bash, curl, python3, Claude Code, and a Twilio account.

```bash
git clone https://github.com/guyverhb-tech/TextmeClaude.git
cd TextmeClaude
./install.sh
```

That puts the scripts in `~/.claude/`, registers the hook and loads the poller. Your Twilio credentials live in `~/.claude/.twilio.env`, which the installer creates and won't overwrite if it's already there. `--uninstall` takes everything back out without touching them.

Then the Twilio side, which is super easy: `docs/TWILIO-SETUP.md`. Twenty minutes, mostly waiting. It covers the account, the number, the Messaging Service, the webhook, and roughly what it costs (a number is a dollar or two a month, and the messages are rounding errors).

One warning worth repeating here, because it's the step people skip. You need a Messaging Service, not just a phone number. Twilio won't schedule a message for future delivery from a plain `From` number. Without one you'll get "limit hit, resets at 11:40" and then nothing at 11:40, which is the half you set this up for.

If you only want the alerts and never plan to text back, `./install.sh --alerts-only` skips the webhook and the poller entirely.

## Trying it without waiting to get rate-limited

```bash
~/.claude/hooks/limit-notify.sh --dry-run \
  --text "You've hit your session limit, resets 11:40am (Europe/London)"
```

That prints the parsed reset time, whether the time was read out of the message or estimated, and what it would send. Drop `--dry-run` for the real thing.

The exact/estimated distinction matters more than it looks. Claude Code's wording has changed before and will change again, so the parser tries four shapes: ISO timestamps, clock times with a timezone, relative durations, and nothing at all. When it can't find a time it guesses rather than breaking. But a guess presented as fact is worse than no message, so it always says which it was.

## Quiet hours

22:00 to 07:00 by default, and it defers rather than drops. Get limited at 23:30 with a 02:00 reset and you'll get one text at 07:00 telling you both things happened. Otherwise you'd wake to silence and never know it had reset at all.

`QUIET_HOURS_START` and `QUIET_HOURS_END` live in `~/.claude/.twilio.env`. Set them equal to turn it off.

## Things it doesn't do

The poller only runs while the machine is awake. Alerts still arrive, because Twilio sends those, but a text to a sleeping laptop is acted on at wake and not before.

It trusts the reset time in the message. If the banner says 11:40 you get a text at 11:40, whether or not the limit actually lifted then.

Resets less than 15 minutes out can't be scheduled, which is Twilio's floor. You get the immediate alert only, and the log says why.

`KILL` isn't instant remote control, for the same reason as the first point.

## Contributing

There's a secret scanner, and it exists because I nearly published my own capability token. The generated webhook file embeds the token, so it's gitignored. What wasn't gitignored was a base64 copy of the same file under a different name.

```bash
./scripts/check-secrets.sh --all
ln -sf ../../scripts/check-secrets.sh .git/hooks/pre-commit
```

It catches Twilio SIDs, credential assignments, real phone numbers (the reserved fiction ranges are fine), absolute home paths, and base64 blobs that decode to any of those. Please run it before opening a PR.

If you add a verb, keep it read-only or stop-shaped. The security model leans on that, and a `DEPLOY` verb would make a phone number the only thing between the internet and production.

## Licence

MIT.
