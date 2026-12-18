import { WindowLimiter } from '@careconnect/platform';
import { ConversationDoc, MessageDoc, ReplyKind, Source, col } from './infra';
import { Article, KNOWLEDGE, SECTIONS } from './knowledge/articles';
import { aiWriter } from './llm';
import { visionAnalyser } from './vision';
import { Retriever } from './rag/retriever';
import { CRISIS_REPLY, EMERGENCY_NUMBERS, checkSafety, emergencyReply } from './safety';

export class ChatError extends Error {
  constructor(public readonly status: number, public readonly code: string, message: string, public readonly retryAfterSec?: number) {
    super(message);
  }
}

export const MAX_TEXT = 1000;
export const MAX_CONVERSATIONS = 100;
const WINDOW = 10; // how many recent messages the AI writer sees
const PAGE = 200; // newest messages returned when a conversation is opened
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const retriever = new Retriever();
const perUser = new WindowLimiter(Number(process.env.MESSAGES_PER_10MIN ?? 30), 600_000);
const aiPerDay = new WindowLimiter(Number(process.env.AI_ANSWERS_PER_DAY ?? 40), 86_400_000);

export const DISCLAIMER = 'General health information, not a diagnosis. In an emergency call 112.';

const uuid = (v: unknown, name: string) => {
  if (typeof v !== 'string' || !UUID.test(v)) throw new ChatError(400, 'INVALID_INPUT', `${name} must be a UUID`);
  return v.toLowerCase();
};
const isDuplicate = (e: unknown) => (e as { code?: unknown })?.code === 11000;
const key = (userId: string, id: string) => `${userId}:${id}`;

const toMessage = (m: MessageDoc) => ({
  id: m.id,
  role: m.role,
  text: m.text,
  at: m.at.toISOString(),
  ...(m.role === 'assistant' ? { kind: m.kind, engine: m.engine, sources: m.sources ?? [], related: m.related ?? [], helpful: m.helpful ?? null } : {}),
});
const toConversation = (c: ConversationDoc) => ({ id: c.id, title: c.title, topics: c.topics.map((t) => t.title), createdAt: c.createdAt.toISOString(), updatedAt: c.updatedAt.toISOString() });

// ------------------------------------------------------------------ settings
export async function info(userId: string) {
  const s = await col.settings().findOne({ _id: userId });
  return {
    aiAvailable: aiWriter() !== null,
    aiConsent: s?.aiConsent ?? null, // null = never asked
    scan: { available: visionAnalyser() !== null, consent: s?.scanConsent ?? null },
    reviewed: KNOWLEDGE.reviewed,
    maxLength: MAX_TEXT,
    disclaimer: DISCLAIMER,
    emergency: EMERGENCY_NUMBERS,
  };
}

/** `ai` is consent to AI-written chat answers, `scan` to sending photos for analysis. Either or both may be sent. */
export async function setConsent(userId: string, body: { ai?: unknown; scan?: unknown } | undefined) {
  const { ai, scan } = body ?? {};
  if (ai === undefined && scan === undefined) throw new ChatError(400, 'INVALID_INPUT', 'ai must be true or false');
  if (ai !== undefined && typeof ai !== 'boolean') throw new ChatError(400, 'INVALID_INPUT', 'ai must be true or false');
  if (scan !== undefined && typeof scan !== 'boolean') throw new ChatError(400, 'INVALID_INPUT', 'scan must be true or false');
  await col.settings().updateOne(
    { _id: userId },
    { $set: { ...(ai !== undefined ? { aiConsent: ai } : {}), ...(scan !== undefined ? { scanConsent: scan } : {}), at: new Date() } },
    { upsert: true },
  );
  return info(userId);
}

// ------------------------------------------------------------------ history
export async function listConversations(userId: string) {
  const all = await col.conversations().find({ userId }).sort({ updatedAt: -1 }).limit(MAX_CONVERSATIONS).toArray();
  return all.map(toConversation);
}

export async function getConversation(userId: string, rawId: string) {
  const id = uuid(rawId, 'id');
  const c = await col.conversations().findOne({ _id: key(userId, id) });
  if (!c) throw new ChatError(404, 'NOT_FOUND', 'Conversation not found');
  const newest = await col.messages().find({ userId, conversationId: id }).sort({ at: -1, role: 1 }).limit(PAGE).toArray();
  return { ...toConversation(c), messages: newest.reverse().map(toMessage) };
}

/** Really deletes, conversation first so that a reply still being written finds nothing to attach to. */
export async function deleteConversation(userId: string, rawId: string) {
  const id = uuid(rawId, 'id');
  const r = await col.conversations().deleteOne({ _id: key(userId, id) });
  await col.messages().deleteMany({ userId, conversationId: id });
  if (!r.deletedCount) throw new ChatError(404, 'NOT_FOUND', 'Conversation not found');
}

export async function deleteAll(userId: string) {
  await col.conversations().deleteMany({ userId });
  await col.messages().deleteMany({ userId });
}

/** Everything the assistant holds about a person: chats AND their consent setting. Used when the account is deleted. */
export async function forgetPerson(userId: string) {
  await deleteAll(userId);
  await col.settings().deleteOne({ _id: userId });
}

export async function feedback(userId: string, rawId: string, helpful: unknown) {
  const id = uuid(rawId, 'id');
  if (typeof helpful !== 'boolean') throw new ChatError(400, 'INVALID_INPUT', 'helpful must be true or false');
  const r = await col.messages().updateOne({ _id: `${key(userId, id)}:assistant` }, { $set: { helpful } });
  if (!r.matchedCount) throw new ChatError(404, 'NOT_FOUND', 'Message not found');
  return { helpful };
}

// ------------------------------------------------------------------ answering
interface Draft {
  text: string;
  kind: ReplyKind;
  engine: 'guide' | 'ai';
  sources: Source[];
  related: { id: string; title: string }[];
  rule?: string | null;
}
const guide = (kind: ReplyKind, text: string, rule: string | null = null): Draft => ({ text, kind, engine: 'guide', sources: [], related: [], rule });
const brief = (x: Article) => ({ id: x.id, title: x.title });

const GREETING = /^(hi+|hey+|hello+|hii+|namaste|namaskar|good (morning|afternoon|evening)|नमस्ते)( there| ji)?[\s!.]*$/i;
const THANKS = /^(thanks?( you)?( so much| a lot)?|thx|ok(ay)?( thanks?( you)?)?|shukriya|dhanyavaad|dhanyawad|great|got it|धन्यवाद)[\s!.]*$/i;
/** A short message that only makes sense together with the one before it ("what about food?", "is it dangerous"). */
const FOLLOW_UP = /\b(it|this|that|these|those|they|them|its|same|also|iska|isme|ye|yeh|usme)\b|^(and|what about|how about|why|how long|aur|kyu|kyon)\b/i;

/** Broad articles. "What about food?" after diabetes is still about diabetes; "what about dengue?" is a new topic. */
const BROAD = new Set(['healthy-diet', 'food-poisoning', 'exercise', 'medicine-safety', 'check-up', 'vaccination', 'antibiotics']);
const OPENER = /^(and|what about|how about|aur)\b/i;

/** Finds the topic of a message. A follow-up is searched together with the previous question. */
export function retrieve(text: string, previous?: string) {
  const own = retriever.search(text);
  const short = text.trim().split(/\s+/).length <= 12;
  if (previous && short && OPENER.test(text) && own.hits[0] && BROAD.has(own.hits[0].article.id)) {
    const before = retriever.search(previous);
    if (before.confident) return { confident: true, hits: [before.hits[0], ...own.hits.filter((h) => h.article !== before.hits[0].article)].slice(0, 3) };
  }
  if (previous && short && (!own.confident || FOLLOW_UP.test(text))) {
    const joined = retriever.search(`${previous} ${text}`);
    if (joined.confident && !(own.confident && own.hits[0].nameHit)) return joined;
  }
  return own;
}

export const guideAnswer = (x: Article) => `${x.title}\n\n${x.about}\n\nWhat you can do\n${x.care}\n\nWhen to see a doctor\n${x.doctor}`;

async function answer(userId: string, conversation: ConversationDoc, text: string, earlier: MessageDoc[]): Promise<Draft> {
  const safety = checkSafety(text);
  if (safety.level === 'crisis') return guide('crisis', CRISIS_REPLY, safety.rule);
  if (safety.level === 'emergency') return guide('emergency', emergencyReply(safety.rule), safety.rule);
  if (GREETING.test(text.trim())) return guide('smalltalk', 'Hello! Ask me about a symptom, a condition, food, medicines or first aid, and I will share general information from our health guide.');
  if (THANKS.test(text.trim())) return guide('smalltalk', 'You are welcome. Take care, and ask me any time.');

  const previous = [...earlier].reverse().find((m) => m.role === 'user')?.text;
  const found = retrieve(text, previous);
  if (!found.confident) {
    return {
      ...guide('unknown', 'I do not have reliable information on that, and I would rather not guess about your health. Try asking in other words, or book a doctor who can look at your situation.'),
      related: found.hits.filter((h) => h.nameHit).slice(0, 2).map((h) => brief(h.article)),
    };
  }

  const [top, ...rest] = found.hits;
  const related = rest.filter((h) => h.nameHit).map((h) => brief(h.article));
  const writer = aiWriter();
  if (writer && (await col.settings().findOne({ _id: userId }))?.aiConsent && aiPerDay.hit(userId).allowed) {
    const used = [top, ...rest.filter((h) => h.nameHit)];
    const written = await writer.write({
      question: text,
      passages: used.flatMap((h) => SECTIONS.map((s) => ({ title: h.article.title, heading: s.heading, text: h.article[s.key] }))),
      history: earlier.slice(-WINDOW).map((m) => ({ role: m.role, text: m.text })),
      topics: conversation.topics.map((t) => t.title),
    });
    if (written) return { text: written, kind: 'answer', engine: 'ai', sources: used.map((h) => ({ ...brief(h.article), sections: SECTIONS.map((s) => s.key) })), related: [], rule: null };
  }
  return { text: guideAnswer(top.article), kind: 'answer', engine: 'guide', sources: [{ ...brief(top.article), sections: SECTIONS.map((s) => s.key) }], related, rule: null };
}

const titleOf = (text: string) => {
  const t = text.replace(/\s+/g, ' ').trim();
  return t.length > 60 ? `${t.slice(0, 57).trimEnd()}...` : t;
};

/** Messages being answered right now, so an impatient retry waits for the first attempt instead of answering twice. */
const inFlight = new Map<string, Promise<unknown>>();

export async function send(userId: string, body: { conversationId?: unknown; messageId?: unknown; text?: unknown }) {
  const conversationId = uuid(body?.conversationId, 'conversationId');
  const messageId = uuid(body?.messageId, 'messageId');
  if (typeof body.text !== 'string') throw new ChatError(400, 'INVALID_INPUT', 'text is required');
  // Control characters have no place in a question (line breaks and tabs do).
  const text = body.text.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, '').trim();
  if (!text) throw new ChatError(400, 'INVALID_INPUT', 'Type a question first');
  if (text.length > MAX_TEXT) throw new ChatError(400, 'TOO_LONG', `Please keep your question under ${MAX_TEXT} characters`);

  const k = key(userId, messageId);
  const running = inFlight.get(k);
  if (running) await running.catch(() => undefined);
  const work = sendOnce(userId, conversationId, messageId, text);
  inFlight.set(k, work);
  try {
    return await work;
  } finally {
    if (inFlight.get(k) === work) inFlight.delete(k);
  }
}

async function sendOnce(userId: string, conversationId: string, messageId: string, text: string) {
  const cKey = key(userId, conversationId);
  const mKey = key(userId, messageId);

  const asked = await col.messages().findOne({ _id: `${mKey}:user` });
  if (asked && (asked.text !== text || asked.conversationId !== conversationId)) throw new ChatError(422, 'MESSAGE_ID_REUSED', 'This message id was already used for another message');
  const replied = asked && (await col.messages().findOne({ _id: `${mKey}:assistant` }));
  if (replied) return result(cKey, asked, replied);

  // Emergencies are answered even over the limit: a counter must never stand between a person and "call 112".
  const limit = perUser.hit(userId);
  if (!limit.allowed && checkSafety(text).level === 'none') throw new ChatError(429, 'RATE_LIMITED', 'Too many messages. Please wait a few minutes.', limit.retryAfterSec);

  const now = new Date();
  let conversation = await col.conversations().findOne({ _id: cKey });
  if (!conversation) {
    if ((await col.conversations().countDocuments({ userId })) >= MAX_CONVERSATIONS) throw new ChatError(409, 'TOO_MANY_CONVERSATIONS', 'Please delete an old conversation first');
    conversation = { _id: cKey, id: conversationId, userId, title: titleOf(text), topics: [], createdAt: now, updatedAt: now };
    try {
      await col.conversations().insertOne(conversation);
    } catch (e) {
      if (!isDuplicate(e)) throw e; // created by another message a moment ago
    }
  }
  const earlier = (await col.messages().find({ userId, conversationId, id: { $ne: messageId } }).sort({ at: -1, role: 1 }).limit(WINDOW).toArray()).reverse();

  const question: MessageDoc = asked ?? { _id: `${mKey}:user`, id: messageId, conversationId, userId, role: 'user', text, at: now };
  if (!asked) {
    try {
      await col.messages().insertOne(question);
    } catch (e) {
      if (!isDuplicate(e)) throw e;
    }
  }

  const draft = await answer(userId, conversation, text, earlier);
  const reply: MessageDoc = { _id: `${mKey}:assistant`, id: messageId, conversationId, userId, role: 'assistant', at: new Date(), ...draft };

  // Deleted while the answer was being written? Then nothing of it may come back.
  const topics = draft.sources.slice(0, 1).map((s) => ({ id: s.id, title: s.title }));
  const still = await col.conversations().updateOne({ _id: cKey }, { $set: { updatedAt: reply.at }, ...(topics.length ? { $pull: { topics: { id: topics[0].id } } } : {}) });
  if (!still.matchedCount) {
    await col.messages().deleteMany({ userId, conversationId });
    throw new ChatError(404, 'NOT_FOUND', 'This conversation was deleted');
  }
  if (topics.length) await col.conversations().updateOne({ _id: cKey }, { $push: { topics: { $each: topics, $slice: -8 } } });
  try {
    await col.messages().insertOne(reply);
  } catch (e) {
    if (!isDuplicate(e)) throw e;
    return result(cKey, question, (await col.messages().findOne({ _id: reply._id })) ?? reply);
  }
  return result(cKey, question, reply);
}

async function result(cKey: string, question: MessageDoc, reply: MessageDoc) {
  const c = await col.conversations().findOne({ _id: cKey });
  if (!c) throw new ChatError(404, 'NOT_FOUND', 'This conversation was deleted');
  return { conversation: toConversation(c), message: toMessage(question), reply: toMessage(reply) };
}
