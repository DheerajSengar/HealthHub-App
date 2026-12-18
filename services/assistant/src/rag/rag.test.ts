import assert from 'node:assert/strict';
import { test } from 'node:test';
import { guideAnswer, retrieve } from '../chat';
import { ARTICLES, KNOWLEDGE, SECTIONS } from '../knowledge/articles';
import { mentionsDose } from '../llm';
import { DEV, TEST, evaluateRetriever } from './evaluation';

test('the guide: unique ids, every section filled in, no medicine doses, always says when to see a doctor', () => {
  assert.equal(new Set(ARTICLES.map((a) => a.id)).size, ARTICLES.length);
  for (const a of ARTICLES) {
    for (const s of SECTIONS) assert.ok(a[s.key].length > 40, `${a.id}.${s.key}`);
    assert.equal(mentionsDose(guideAnswer(a)), false, `${a.id} mentions a dose`);
    assert.match(a.doctor, /doctor|112|hospital|dentist|medical help|urgent|emergency/i, a.id);
  }
  if (KNOWLEDGE.reviewed) assert.ok(KNOWLEDGE.reviewedBy, 'a reviewed guide must name who reviewed it');
});

test('every label in the evaluation set is a real article', () => {
  const ids = new Set(ARTICLES.map((a) => a.id));
  for (const [q, want] of [...DEV, ...TEST]) for (const id of want) assert.ok(ids.has(id), `${q}: ${id}`);
});

test('retrieval quality does not drop below its measured level', () => {
  const m = evaluateRetriever(TEST);
  assert.ok(m.recallAt1 >= 0.85, `recall@1 ${m.recallAt1}`);
  assert.ok(m.recallAt3 >= 0.95, `recall@3 ${m.recallAt3}`);
  assert.ok(m.mrr >= 0.9, `MRR ${m.mrr}`);
  assert.ok(m.refused >= 0.8, `refused ${m.refused}`);
});

test('a follow-up is understood with the question before it, and a new topic is not dragged back', () => {
  assert.equal(retrieve('how long does it last', 'I have dengue').hits[0].article.id, 'dengue');
  assert.equal(retrieve('what about food?', 'I have diabetes').hits[0].article.id, 'diabetes');
  assert.equal(retrieve('what about dengue?', 'I have malaria').hits[0].article.id, 'dengue');
  assert.equal(retrieve('what is migraine', 'I have diabetes').hits[0].article.id, 'migraine');
});

test('empty or symbol-only questions are not confident and do not crash', () => {
  for (const q of ['', '???', '🙂', 'the the the', '12345', 'x'.repeat(1000)]) assert.equal(retrieve(q).confident, false, q);
});
