// Retrieval for the assistant (the "R" in RAG). Two different searches over the health guide, fused into one ranking:
//   1. BM25 over word stems: precise when the person uses the guide's words.
//   2. TF-IDF cosine over character trigrams: forgiving with typos, plurals and spelling variants.
//   3. Reciprocal Rank Fusion joins the two by RANK, so their incomparable scores never need weighting by hand.
// A ranking always has a "best" result, even for nonsense, so a separate confidence gate decides whether the guide
// covers the question at all. Below the gate the assistant says it does not know.
// Everything is in memory (a few hundred chunks). A dense-embedding retriever can join the fusion as a third ranking.
import { ARTICLES, Article, SECTIONS, SectionKey } from '../knowledge/articles';

export interface Chunk {
  article: Article;
  section: SectionKey;
  heading: string;
  text: string;
}
export interface Hit {
  article: Article;
  score: number;
  /** 0..1: how much of what was asked (weighted by how rare each word is) this article covers. */
  coverage: number;
  /** A word of the question is in the article's title or its other names. */
  nameHit: boolean;
}
export interface Retrieval {
  hits: Hit[];
  confident: boolean;
}

const STOP = new Set(
  ('a an the and or but if so of to in on at by for from with about as is am are was were be been being it its this that these those i im me my mine we our you your he him his she her they them their ' +
    'do does did doing done have has had having can could should would will shall may might must what which who whom how why when where there here not no yes too very really much many some any all more most ' +
    'get getting got feel feeling feels since please tell know want need give help good bad best thing way use make take happen mean reason cause problem issue doctor health treat treatment cure remedy home symptom sign ' +
    'hai hain ho hu hoon ka ki ke ko se me mein mai main mujhe mera meri mere kya kaise kyu kyon kab raha rahi rahe ho gaya gayi karu karna kare kaun sa liye aur bhi bahut din ' +
    'day week month today yesterday last morning night year old time high low normal level also just like after before during man woman person people s t m ve re ll don').split(/\s+/),
);

/** Light stemming: enough to join "periods"/"period" and "coughing"/"cough" without a library. */
export function stem(w: string): string {
  if (w.length <= 3 || /[^a-z]/.test(w)) return w;
  if (w.length > 7 && w.endsWith('ation')) return w.slice(0, -3); // constipation, constipated -> constipat
  let s = w;
  if (s.endsWith('ies') && s.length > 4) s = s.slice(0, -3) + 'y';
  else if (/(ss|us|is)$/.test(s)) return s;
  else if (s.endsWith('s')) s = s.slice(0, -1);
  if (s.endsWith('ing') && s.length > 5) s = s.slice(0, -3);
  else if (s.endsWith('ed') && s.length > 4) s = s.slice(0, -2);
  if (s.length > 4 && s.endsWith('e')) s = s.slice(0, -1);
  if (s.length > 3 && /([b-df-hj-np-tv-z])\1$/.test(s) && !/(ll|ss)$/.test(s)) s = s.slice(0, -1);
  return s;
}

export function words(text: string): string[] {
  // Plain numbers (ages, readings, days) say nothing about the topic; "b12" and "h1n1" stay.
  return (text.normalize('NFKC').toLowerCase().match(/[\p{L}\p{M}\p{N}]+/gu) ?? [])
    .filter((w) => !STOP.has(w) && w.length > 1 && !/^\p{N}+$/u.test(w))
    .map(stem)
    .filter((w) => !STOP.has(w));
}

export function trigrams(text: string): string[] {
  const out: string[] = [];
  for (const w of words(text)) {
    const p = `^${w}$`;
    for (let i = 0; i + 3 <= p.length; i++) out.push(p.slice(i, i + 3));
  }
  return out;
}

const counts = (xs: string[]) => {
  const m = new Map<string, number>();
  for (const x of xs) m.set(x, (m.get(x) ?? 0) + 1);
  return m;
};

/** Articles written only for children: never the first answer unless the question is about a child. */
const CHILD_ONLY = new Set(['child-fever']);
const CHILD = /\b(child(ren)?|kids?|bab(y|ies)|infants?|toddlers?|newborn|son|daughter|beta|beti|bach+[ae]\w*)\b|बच्च/i;

const K1 = 1.2;
const B = 0.75;
const RRF_K = 60; // the value from the original RRF paper; not tuned
// What an article is CALLED says more about its topic than words it merely mentions.
const TITLE_WEIGHT = 4;
const AKA_WEIGHT = 2;

export class Retriever {
  private readonly chunks: (Chunk & { tf: Map<string, number>; len: number })[] = [];
  private readonly names = new Map<string, Set<string>>();
  private readonly bodies = new Map<string, Set<string>>();
  private readonly df = new Map<string, number>(); // articles containing a word
  private readonly vocabulary = new Map<string, Set<string>>(); // word -> its trigrams, for spelling repair
  private readonly gramVectors = new Map<string, Map<string, number>>();
  private readonly gramDf = new Map<string, number>();
  private readonly avgLen: number;

  constructor(private readonly articles: Article[] = ARTICLES) {
    for (const art of articles) {
      const name = words(`${art.title} ${art.aka}`);
      const title = new Set(words(art.title));
      const all = new Set(name);
      for (const s of SECTIONS) {
        const body = words(`${s.heading} ${art[s.key]}`);
        body.forEach((w) => all.add(w));
        const tf = counts(body);
        for (const w of new Set(name)) tf.set(w, (tf.get(w) ?? 0) + (title.has(w) ? TITLE_WEIGHT : AKA_WEIGHT));
        this.chunks.push({ article: art, section: s.key, heading: s.heading, text: art[s.key], tf, len: body.length });
      }
      this.names.set(art.id, new Set(name));
      this.bodies.set(art.id, all);
      for (const w of all) this.df.set(w, (this.df.get(w) ?? 0) + 1);
    }
    this.avgLen = this.chunks.reduce((n, c) => n + c.len, 0) / this.chunks.length;
    for (const w of this.df.keys()) if (w.length >= 4) this.vocabulary.set(w, new Set(trigrams(w)));

    const raw = articles.map((art) => [art.id, counts(trigrams(`${art.title} ${art.title} ${art.aka}`))] as const);
    for (const [, v] of raw) for (const g of v.keys()) this.gramDf.set(g, (this.gramDf.get(g) ?? 0) + 1);
    for (const [id, v] of raw) this.gramVectors.set(id, this.tfidf(v));
  }

  private idf(w: string) {
    const n = this.df.get(w) ?? 0;
    return Math.log(1 + (this.articles.length - n + 0.5) / (n + 0.5));
  }

  private tfidf(v: Map<string, number>) {
    const out = new Map<string, number>();
    let norm = 0;
    for (const [g, n] of v) {
      const w = (1 + Math.log(n)) * Math.log((1 + this.articles.length) / (1 + (this.gramDf.get(g) ?? 0)) + 1);
      out.set(g, w);
      norm += w * w;
    }
    norm = Math.sqrt(norm) || 1;
    for (const [g, w] of out) out.set(g, w / norm);
    return out;
  }

  /** "diabetis" -> "diabet...": an unknown word becomes its closest known word when their trigrams overlap enough. */
  private repair(w: string): string {
    if (this.df.has(w) || w.length < 5) return w;
    const g = new Set(trigrams(w));
    let best = w;
    let bestScore = 0.5;
    for (const [v, vg] of this.vocabulary) {
      if (Math.abs(v.length - w.length) > 2) continue;
      let same = 0;
      for (const x of g) if (vg.has(x)) same++;
      const dice = (2 * same) / (g.size + vg.size);
      if (dice > bestScore) {
        bestScore = dice;
        best = v;
      }
    }
    return best;
  }

  /** "my 4 year old" is a child, even though the word child never appears. */
  private static understand(q: string) {
    const m = /\b(\d{1,2}) ?-?(years?|yrs?|months?|weeks?|days?)[ -]old\b/i.exec(q);
    return m && (!/^y/i.test(m[2]) || Number(m[1]) <= 14) ? `{q} child` : q;
  }

  private queryWords(q: string) {
    return [...new Set(words(q).map((w) => this.repair(w)))];
  }

  rankBm25(q: string): string[] {
    const qs = this.queryWords(q);
    const best = new Map<string, number>();
    for (const c of this.chunks) {
      let s = 0;
      for (const w of qs) {
        const f = c.tf.get(w);
        if (f) s += (this.idf(w) * f * (K1 + 1)) / (f + K1 * (1 - B + (B * c.len) / this.avgLen));
      }
      if (s > (best.get(c.article.id) ?? 0)) best.set(c.article.id, s);
    }
    return ranked(best);
  }

  rankTrigrams(q: string): string[] {
    const v = this.tfidf(counts(trigrams(q)));
    const out = new Map<string, number>();
    for (const [id, d] of this.gramVectors) {
      let s = 0;
      for (const [g, w] of v) s += w * (d.get(g) ?? 0);
      if (s > 0) out.set(id, s);
    }
    return ranked(out);
  }

  search(question: string, limit = 3): Retrieval {
    const q = Retriever.understand(question);
    const fused = new Map<string, number>();
    for (const list of [this.rankBm25(q), this.rankTrigrams(q)]) {
      list.slice(0, 20).forEach((id, i) => fused.set(id, (fused.get(id) ?? 0) + 1 / (RRF_K + i + 1)));
    }
    if (!CHILD.test(q)) for (const id of CHILD_ONLY) fused.delete(id);
    const qs = this.queryWords(q);
    const total = qs.reduce((n, w) => n + this.idf(w), 0);
    const hits = ranked(fused).slice(0, limit).map((id): Hit => {
      const body = this.bodies.get(id)!;
      const name = this.names.get(id)!;
      const covered = qs.reduce((n, w) => n + (body.has(w) ? this.idf(w) : 0), 0);
      return { article: this.articles.find((x) => x.id === id)!, score: fused.get(id)!, coverage: total ? covered / total : 0, nameHit: qs.some((w) => name.has(w)) };
    });
    const top = hits[0];
    const confident = !!top && ((top.nameHit && top.coverage >= GATE.withName) || top.coverage >= GATE.withoutName);
    return { hits, confident };
  }
}

/** Chosen on the DEV half of the evaluation set only (see evaluation.ts). */
export const GATE = { withName: 0.3, withoutName: 0.65 };

const ranked = (m: Map<string, number>) => [...m].sort((x, y) => y[1] - x[1] || (x[0] < y[0] ? -1 : 1)).map(([id]) => id);
