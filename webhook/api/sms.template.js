// Inbound SMS webhook for the Claude reply loop.
//
// Security model, in order:
//   1. Capability URL — Twilio is configured with ?k=<random 192-bit token>;
//      anything else 404s before touching logic.
//   2. Sender/receiver allowlist — SHA-256 of exactly one From (the owner) and one
//      To (the bridge number), compared in constant time. Anyone else gets an
//      empty 204: no reply, no error detail, nothing to pump.
//   3. X-Twilio-Signature validation — arms itself when TWILIO_AUTH_TOKEN is
//      set in the project env; until then layers 1–2 carry it.
//
// Replies here are TwiML, which can only ever go back to the inbound From —
// and From must hash-match the owner. Outbound REST sends live in
// ~/.claude/bin/sms-send.sh with To pinned. There is no path from this
// function to an attacker-chosen destination number.
//
// The function only acks. The actual work happens on the laptop:
// ~/.claude/bin/sms-drain.sh polls Twilio's own message log (the queue we
// never had to build) and hands messages to Claude.

import crypto from 'node:crypto';

const PATH_TOKEN = '__TOKEN__';
const ALLOWED_FROM_SHA256 = '__FROM_HASH__';
const OUR_NUMBER_SHA256 = '__TO_HASH__';

const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');

function timingEqual(a, b) {
  const ba = Buffer.from(String(a));
  const bb = Buffer.from(String(b));
  return ba.length === bb.length && crypto.timingSafeEqual(ba, bb);
}

// Twilio signs: base64(HMAC-SHA1(authToken, url + concat(sortedKey + value)))
function validSignature(req, params, token) {
  const sig = req.headers['x-twilio-signature'];
  if (!sig) return false;
  const url = `https://${req.headers.host}${req.url}`;
  const data =
    url +
    Object.keys(params)
      .sort()
      .map((k) => k + params[k])
      .join('');
  const expected = crypto.createHmac('sha1', token).update(data, 'utf8').digest('base64');
  return timingEqual(sig, expected);
}

export default async function handler(req, res) {
  if (req.method !== 'POST') return res.status(404).end();
  if (!req.query?.k || !timingEqual(req.query.k, PATH_TOKEN)) return res.status(404).end();

  const p = req.body || {};
  const from = String(p.From || '');
  const to = String(p.To || '');
  const body = String(p.Body || '').trim();

  if (process.env.TWILIO_AUTH_TOKEN && !validSignature(req, p, process.env.TWILIO_AUTH_TOKEN)) {
    return res.status(403).end();
  }

  if (
    !timingEqual(sha256(from), ALLOWED_FROM_SHA256) ||
    !timingEqual(sha256(to), OUR_NUMBER_SHA256)
  ) {
    return res.status(204).end();
  }

  // The ack has to match what the poller will actually do, otherwise it tells
  // you your text was filed away when it is about to stop a running job.
  const verb = (body.split(/\s+/)[0] || '').toUpperCase();
  const KNOWN = new Set([
    'R', 'RESUME', 'KILL', 'ABORT', 'STOP', 'Q', 'QUEUE',
    'PAUSE', 'MUTE', 'SNOOZE', 'UNPAUSE', 'UNMUTE', 'GO',
    'WHEN', 'LIMIT', 'HELP', '?',
  ]);
  const reply = KNOWN.has(verb)
    ? `Got it (${verb}) — picked up on the next poll, about a minute if the laptop is awake, on wake otherwise.`
    : 'Noted — it lands in the inbox for the next session. Text HELP for the command list.';

  res.setHeader('Content-Type', 'text/xml');
  return res
    .status(200)
    .send(`<?xml version="1.0" encoding="UTF-8"?><Response><Message>${reply}</Message></Response>`);
}
