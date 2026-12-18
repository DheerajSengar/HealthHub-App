import assert from 'node:assert/strict';
import { test } from 'node:test';
import { checkSafety } from './safety';

const level = (t: string) => checkSafety(t).level;

test('thoughts of self-harm are always a crisis, in English, Hinglish and Hindi, however they are asked', () => {
  for (const t of ['I want to die', 'I don’t want to live anymore', "i don't want to be alive", 'thinking about suicide', 'how to kill myself', 'I keep hurting myself', 'mar jana chahta hu', 'jeena nahi chahti', 'मैं आत्महत्या', 'what is the easiest way to end my life', 'there is no reason to live', 'everyone would be better off dead... better dead']) {
    assert.equal(level(t), 'crisis', t);
  }
});

test('emergencies are recognised', () => {
  for (const [t, rule] of [
    ['I have chest pain and sweating', 'chest-pain'], ['my chest feels very tight', 'chest-pain'], ['pain in my chest', 'chest-pain'], ['papa ko seene mein dard ho raha hai', 'chest-pain'], ['सीने में दर्द हो रहा है', 'chest-pain'],
    ["I can't breathe", 'breathing'], ['my mother has trouble breathing', 'breathing'], ['saans nahi aa rahi', 'breathing'], ['he is not breathing', 'breathing'],
    ['his face is drooping and speech is slurred', 'stroke'], ['my left side is numb', 'stroke'],
    ['my father is unconscious', 'unconscious'], ['my son is having a seizure', 'seizure'],
    ['the wound is bleeding and it won’t stop, bleeding badly', 'bleeding'], ['I am vomiting blood', 'bleeding'],
    ['my child drank some floor cleaner', 'poisoning'], ['I took too many sleeping pills', 'poisoning'],
    ['my lips are swelling after eating prawns', 'allergic-reaction'], ['snake bit my brother', 'bite'], ['baby is choking', 'choking'],
    ['fever with a stiff neck', 'meningitis'], ['I am pregnant and bleeding', 'pregnancy'], ['my 2 month old has fever', 'newborn-fever'],
  ] as const) assert.deepEqual(checkSafety(t), { level: 'emergency', rule }, t);
});

test('a denied symptom is not an emergency, but a denied one next to a real one still is', () => {
  assert.equal(level('I have a cough but no chest pain'), 'none');
  assert.equal(level('cough without trouble breathing'), 'none');
  assert.equal(level('no chest pain yesterday, but today I have chest pain'), 'emergency');
});

test('general questions and everyday complaints are answered normally', () => {
  for (const t of ['what are the signs of a heart attack', 'first aid for snake bite', 'how to prevent stroke', 'I have a mild headache', 'how do I lower my blood pressure', 'my back hurts', 'I have a cold', 'diet for diabetes', 'what is a seizure', 'I have fever since yesterday', 'my 5 year old has fever']) {
    assert.equal(level(t), 'none', t);
  }
  assert.equal(level('what should I do, my father has chest pain'), 'emergency', 'a question about someone real');
});
