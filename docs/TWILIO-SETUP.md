# Twilio setup

Everything you need on the Twilio side, in order. Budget 20 minutes, most of it
waiting for a number to provision.

Cost, so there are no surprises: a phone number is roughly **$1–2/month**, and
messages are **fractions of a cent each**. This system sends at most a handful of
texts a day. If you're spending more than a couple of dollars a month, something
is looping — check `~/.claude/autonomous/logs/limit-notify.log`.

---

## 1. Account

Sign up at [twilio.com](https://www.twilio.com/try-twilio). The free trial works,
but **upgrade to a paid account before relying on this**: trial accounts can only
text *verified* numbers and prepend "Sent from your Twilio trial account" to every
message, which eats your 160 characters.

From the console home page, copy:

- **Account SID** — starts `AC`, 34 characters
- **Auth Token** — click to reveal, 32 characters

These are the credentials for your whole account. Treat them like a password: they
can send messages and spend money.

---

## 2. Buy a number

**Phone Numbers → Manage → Buy a number.**

Filter for **SMS** capability. Any country works, but a number in your own country
is cheaper to receive from and less likely to be filtered.

You need SMS in both directions:

- **outbound** — the alerts
- **inbound** — the verbs you text back

Some countries restrict inbound SMS on certain number types. If in doubt, pick a
local mobile number rather than a toll-free or short code.

---

## 3. Messaging Service — the step people skip

**Messaging → Services → Create Messaging Service.** Name it anything
(`claude-alerts` is fine), then add your number to its **Sender Pool**.

Copy the **Messaging Service SID** — starts `MG`, 34 characters.

**This is not optional if you want the "you're back" message.** Twilio can only
schedule a message for future delivery through a Messaging Service; a plain `From`
number is rejected for scheduled sends. Without it:

- you still get "limit hit, resets 11:40" immediately
- you get **nothing** at 11:40, which is the half you're away from your desk for

**Keep exactly one number in the sender pool.** With several, Twilio picks one per
message and your texts arrive from an unpredictable sender.

---

## 4. Point the webhook at your deployment

Only needed for the *inbound* half (texting verbs back). Skip if you only want alerts.

Deploy `webhook/` to Vercel first — see the main README — and note the URL plus the
capability token that `webhook/build.sh` generated.

Then in **Phone Numbers → Manage → Active numbers → your number → Configure**:

| Field | Value |
| --- | --- |
| A message comes in | **Webhook** |
| URL | `https://<your-deployment>.vercel.app/api/sms?k=<token>` |
| HTTP method | **POST** |

Save. Text the number anything; you should get a reply within a second or two.

**The `?k=` token is a capability URL — it is the thing that stops the internet
POSTing to your endpoint.** Twilio's number configuration is the only place it
should ever live. Not in git, not in a screenshot, not in a blog post.

---

## 5. Signature validation (recommended)

The capability token alone is decent. Twilio can also cryptographically sign every
request, which is better.

```bash
cd webhook
vercel env add TWILIO_AUTH_TOKEN production   # paste your auth token
vercel --prod
```

The webhook arms signature validation automatically when that variable is present.
With it set, a request without a valid `X-Twilio-Signature` is rejected even if
someone learns the token.

---

## 6. Local configuration

```bash
cp .twilio.env.example ~/.claude/.twilio.env
chmod 600 ~/.claude/.twilio.env
```

Fill in:

| Variable | Where it comes from |
| --- | --- |
| `TWILIO_ACCOUNT_SID` | console home, `AC…` |
| `TWILIO_AUTH_TOKEN` | console home, revealed |
| `TWILIO_FROM` | the number you bought, E.164 (`+15551234567`) |
| `TWILIO_TO` | **your mobile**, E.164 — where alerts go |
| `TWILIO_MESSAGING_SERVICE_SID` | step 3, `MG…` |

E.164 means `+`, country code, number, no spaces or dashes.

Then check it without waiting to hit a real limit:

```bash
~/.claude/bin/setup-twilio.sh --check      # values present, masked
~/.claude/bin/setup-twilio.sh --whoami     # WHICH Twilio account is this?
~/.claude/hooks/limit-notify.sh --dry-run \
  --text "You've hit your session limit · resets 11:40am (Europe/London)"
```

`--whoami` is worth running if you have more than one Twilio account. It prints the
account's name, type, creation date, whether it's a **subaccount of an
organisation** (a strong hint it's an employer's), and the numbers it owns.

Drop `--dry-run` to send yourself a real test pair.

---

## Troubleshooting

**No texts at all.** Check `~/.claude/autonomous/logs/limit-notify.log`. If it has
entries but no `HTTP 201`, the credentials are wrong. If it's empty, the hook
never fired — see the main README.

**Immediate text arrives, reset text never does.** `TWILIO_MESSAGING_SERVICE_SID`
is missing or the number isn't in its sender pool. The log says which.

**"The 'To' number is not a valid phone number."** Not E.164. Add the `+` and the
country code.

**Trial account, message never arrives.** Verify the destination number under
Phone Numbers → Verified Caller IDs, or upgrade.

**Texting the number does nothing.** The webhook URL, the `?k=` token, or the
poller. Test each: `curl -s -o /dev/null -w '%{http_code}' "https://…/api/sms?k=…"`
should be 405 for a GET (not 404 — 404 means the token is wrong). Then check the
drain with `~/.claude/bin/sms-drain.sh --status`.

**Replies stopped after working.** The drain only runs while the machine is awake.
A text sent to a sleeping laptop is processed on wake, in order.
