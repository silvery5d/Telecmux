// Runs on the Mac, inside Orca's own bundled Node, over the app's SSH session.
// TeleOrca pipes this file to:  ELECTRON_RUN_AS_NODE=1 <Orca> - <base64 JSON request>
//
// It exists for the two things the `orca` command cannot do: show a bot's
// picture, and answer a question or approval card. It loads the module the
// `orca` command itself uses to talk to the running app, so it has the same
// access and identity. That module and these method names are internal to
// Orca (checked with 1.4.301). Anything unexpected ends in an error, and the
// phone then tells the owner to answer in Orca.
//
// It writes no files and never prints the runtime's token.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

const CONTENTS = path.resolve(path.dirname(process.execPath), '..');
const UNPACKED = path.join(CONTENTS, 'Resources', 'app.asar.unpacked', 'out');

class Failure extends Error {
  constructor(code, message) { super(message); this.code = code; }
}
const unsupported = (what) => new Failure('unsupported', 'This Orca version works differently: ' + what);

function orcaVersion() {
  try {
    const plist = fs.readFileSync(path.join(CONTENTS, 'Info.plist'), 'utf8');
    return /<key>CFBundleShortVersionString<\/key>\s*<string>([^<]+)</.exec(plist)[1];
  } catch { return null; }
}

let client;
async function call(method, params) {
  if (!client) {
    let RuntimeClient;
    try { ({ RuntimeClient } = require(path.join(UNPACKED, 'cli', 'runtime', 'client.js'))); } catch { }
    if (typeof RuntimeClient !== 'function') throw unsupported('its command client was not found');
    client = new RuntimeClient(undefined, 20000, null, null);
  }
  const reply = await client.call(method, params);
  if (!reply || typeof reply.result !== 'object' || reply.result === null) throw unsupported(method + ' gave no result');
  return reply.result;
}

// ---- cards -----------------------------------------------------------------

const isCard = (item) => item && typeof item.itemId === 'string' && Number.isInteger(item.revision) &&
  item.body && (item.body.kind === 'question' || item.body.kind === 'approval') &&
  item.body.resolution && typeof item.body.resolution.state === 'string';

/** The cards the agent is stopped on, with what Orca needs to accept an answer to exactly these. */
async function cards({ sessionId }) {
  const { page } = await call('agentSession.history', { sessionId, direction: 'tail', limit: 50 });
  if (!page || !Array.isArray(page.items) || !Array.isArray(page.actionablePromptIds) || !Number.isInteger(page.fence)) {
    throw unsupported('the chat history has another shape');
  }
  const open = [];
  for (const id of page.actionablePromptIds) {
    const item = page.items.find((i) => i.itemId === id) ||
      (await call('agentSession.item', { sessionId, itemId: id })).item;
    if (!isCard(item)) throw unsupported('a card has another shape');
    if (item.body.resolution.state === 'pending') {
      open.push({ itemId: item.itemId, revision: item.revision, body: item.body });
    }
  }
  return { fence: page.fence, cards: open };
}

// Orca recomputes this digest from the request and refuses a mismatch.
function canonical(v) {
  if (typeof v !== 'object' || v === null) return JSON.stringify(v === undefined ? null : v);
  if (Array.isArray(v)) return '[' + v.map(canonical).join(',') + ']';
  return '{' + Object.entries(v).filter(([, x]) => x !== undefined).sort(([a], [b]) => (a < b ? -1 : 1))
    .map(([k, x]) => JSON.stringify(k) + ':' + canonical(x)).join(',') + '}';
}

/** Sends one answer, bound to the card, revision and fence the owner was looking at. */
async function answer({ sessionId, kind, itemId, revision, fence, optionId, answers }) {
  if (kind !== 'question' && kind !== 'approval') throw new Failure('invalid', 'Unknown card kind');
  if (!itemId || !Number.isInteger(revision) || !Number.isInteger(fence)) throw new Failure('invalid', 'Incomplete answer');
  // Orca refuses an old card id or revision itself, but 1.4.301 accepts an
  // old fence, so the fence the owner saw is compared here.
  const now = await cards({ sessionId });
  if (now.fence !== fence || !now.cards.some((c) => c.itemId === itemId && c.revision === revision && c.body.kind === kind)) {
    return { accepted: false, code: 'card_changed', reason: null, message: null };
  }
  const fields = { itemId, expectedRevision: revision, optionId, answers };
  const envelope = {
    sessionId,
    clientOperationId: String(Date.now()).padStart(13, '0') + '-' + crypto.randomBytes(16).toString('hex'),
    expectedRuntimeFence: fence,
    payloadFingerprint: crypto.createHash('sha256')
      .update(canonical({ method: 'agentSession.respondTo:' + kind, sessionId, fields })).digest('hex'),
  };
  const method = kind === 'question' ? 'agentSession.respondToQuestion' : 'agentSession.respondToApproval';
  const reply = await call(method, { envelope, ...fields });
  if (reply.ok === true) return { accepted: true };
  if (reply.ok === false && reply.refusal && typeof reply.refusal.code === 'string') {
    const { code, details, message } = reply.refusal;
    return { accepted: false, code, reason: (details && details.reason) || null, message: message || null };
  }
  throw unsupported('the answer got another kind of reply');
}

// ---- avatars ---------------------------------------------------------------

/** Every bot's picture, leaving out the bytes of pictures the phone already has. */
async function avatars({ known = {} }) {
  const root = path.join(os.homedir(), '.orca', 'bots');
  const assets = path.join(UNPACKED, 'renderer', 'assets');
  const art = {};
  try {
    for (const name of fs.readdirSync(assets)) {
      const m = /^([A-Z][0-9]+)-[\w-]{8}\.webp$/.exec(name);
      if (m) art[m[1]] = name;
    }
  } catch { }
  const out = [];
  for (const folder of fs.readdirSync(root)) {
    let bot;
    try { bot = JSON.parse(fs.readFileSync(path.join(root, folder, 'bot.json'), 'utf8')); } catch { continue; }
    if (typeof bot.id !== 'string' || typeof bot.avatar !== 'string') continue;
    const mascot = /^mascot:([A-Z][0-9]+)$/.exec(bot.avatar);
    const color = /^#[0-9a-f]{6}$/i.test(bot.avatarColor || '') ? bot.avatarColor : null;
    const file = mascot && art[mascot[1]];
    const key = crypto.createHash('sha256')
      .update(JSON.stringify([bot.avatar, file || null, bot.avatarRevision || 0, bot.avatarRevisionEpoch || null]))
      .digest('hex').slice(0, 16);
    const entry = { id: bot.id, key, mascot: !!mascot, color };
    if (known[bot.id] !== key) {
      try {
        entry.image = mascot
          ? (file ? fs.readFileSync(path.join(assets, file)).toString('base64') : null)
          : (await call('bots.avatar.read', { botId: bot.id })).png || null;
      } catch { entry.image = null; }
    }
    out.push(entry);
  }
  return { avatars: out };
}

// ----------------------------------------------------------------------------

(async () => {
  const reply = { orcaVersion: orcaVersion() };
  try {
    const request = JSON.parse(Buffer.from(process.argv[2] || '', 'base64').toString('utf8'));
    const run = { cards, answer, avatars }[request.op];
    if (!run) throw new Failure('invalid', 'Unknown request');
    reply.result = await run(request);
    reply.ok = true;
  } catch (e) {
    const code = e && typeof e.code === 'string' ? e.code : 'failed';
    reply.ok = false;
    reply.error = { code: code === 'method_not_found' || code === 'invalid_argument' ? 'unsupported' : code,
                    message: String((e && e.message) || e).slice(0, 400) };
  }
  process.stdout.write(JSON.stringify(reply) + '\n', () => process.exit(0));
})();
