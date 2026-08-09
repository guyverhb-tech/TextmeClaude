# webhook

The inbound half. It receives Twilio's POST, checks it's really from you, replies
with a one-line acknowledgement, and stops there.

It deliberately does no work. Twilio's message log is the queue, and
`sms-drain.sh` on your laptop drains it. That's why there's nothing to keep
running and nothing to fall over while you're away — and why a text sent to a
sleeping machine is still handled correctly on wake.

## Deploy

```bash
./build.sh                 # reads your numbers from ~/.claude/.twilio.env
vercel --prod
```

`build.sh` generates a fresh 192-bit capability token, hashes both phone numbers,
and writes `api/sms.js` from the template. It prints the URL to paste into
Twilio's number configuration. Both the generated file and `.build-constants`
are gitignored — they contain the live token.

Recommended, once deployed:

```bash
vercel env add TWILIO_AUTH_TOKEN production
vercel --prod
```

That arms `X-Twilio-Signature` validation, which is the layer that still protects
you if the URL leaks.

## Rotating the token

Re-run `./build.sh`, redeploy, and update the `?k=` value in Twilio. The old URL
404s immediately.

## Why the file is generated rather than configured

The token and the number hashes are compiled in rather than read from environment
variables, so the deployed function has no runtime configuration to get wrong and
nothing to leak through a misconfigured env var. The cost is that rotating means
rebuilding, which takes about ten seconds.
