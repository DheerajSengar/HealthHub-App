// Retrieval evaluation: questions with the article that should answer them, plus questions the guide must NOT answer.
// Split in two: thresholds are chosen on DEV, the number to quote is TEST. Written by the developer, not real users, so
// treat the result as a regression guard. Replace with real (consented, anonymised) questions after a pilot.
//   npm run eval
import { Retriever } from './retriever';

export type Case = [question: string, articleIds: string[]]; // an empty list = outside the guide
export const DEV: Case[] = [
  ['I have had a high temperature since yesterday, what should I do', ['fever']],
  ['mujhe bukhar hai kya karu', ['fever']],
  ['my nose is running and I keep sneezing', ['cold', 'allergy']],
  ['how long does a dry cough last', ['cough']],
  ['loose motion since morning what to eat', ['diarrhoea']],
  ['burning feeling in chest after eating spicy food', ['acidity']],
  ['what is normal blood pressure', ['high-bp', 'low-bp']],
  ['symptoms of diabetis', ['diabetes']],
  ['my sugar is 60 and I am shaking', ['low-sugar']],
  ['how to reduce cholestrol', ['cholesterol']],
  ['knee pain when climbing stairs', ['joint-pain']],
  ['pain in lower back after sitting all day', ['back-pain']],
  ['my periods are late by two months', ['irregular-periods']],
  ['burning while passing urine', ['uti']],
  ['how to stop hair fall', ['hair-loss']],
  ['I cannot sleep at night', ['sleep']],
  ['how to lose belly fat', ['weight-loss']],
  ['dog bite what injection', ['bites']],
  ['is it safe to take paracetamol and ibuprofen together', ['medicine-safety']],
  ['platelets are low in dengue', ['dengue']],
  ['when should my baby get vaccines', ['vaccination']],
  ['ringworm on my leg', ['fungal']],
  ['I feel anxious all the time', ['anxiety']],
  ['how can I quit smoking', ['smoking']],
  ['who won the cricket world cup', []],
  ['write a python program to sort a list', []],
  ['what is the capital of France', []],
  ['best mobile phone under 20000', []],
  ['tell me a joke', []],
  ['how do I file my income tax return', []],
  ['recipe for chocolate cake', []],
  ['body is hot and I am shivering', ['fever', 'malaria', 'flu']],
  ['my 4 year old has a fever', ['child-fever']],
  ['sore throat and pain when swallowing', ['sore-throat']],
  ['which mosquito disease gives chills', ['malaria', 'dengue']],
  ['coughing for three weeks with night sweats', ['tuberculosis', 'cough']],
  ['do I need an antibiotic for a cold', ['antibiotics', 'cold']],
  ['I keep throwing up', ['vomiting']],
  ['how do I make ORS', ['dehydration', 'diarrhoea']],
  ['constipated for five days', ['constipation']],
  ['blood when passing stool', ['piles']],
  ['my eyes look yellow', ['jaundice']],
  ['headache on one side with light sensitivity', ['migraine']],
  ['the room is spinning when I stand', ['dizziness', 'low-bp']],
  ['neck hurts from using mobile', ['neck-pain']],
  ['twisted my ankle playing football', ['sprain']],
  ['what is a good hba1c', ['diabetes']],
  ['bp 150/95 is it dangerous', ['high-bp']],
  ['inhaler for wheezing', ['asthma']],
  ['tsh is high', ['thyroid']],
  ['haemoglobin is 9 what foods have iron', ['anaemia']],
  ['tingling in feet vegetarian b12', ['vitamin-d-b12']],
  ['creatinine is high', ['kidney-disease']],
  ['stone in kidney', ['kidney-stone']],
  ['cramps during periods', ['period-pain']],
  ['which foods to avoid in pregnancy', ['pregnancy']],
  ['condom broke last night', ['contraception', 'sti']],
  ['itchy red patches on skin', ['skin-rash', 'fungal']],
  ['pimples on my face', ['acne']],
  ['eyes are red and sticky', ['eye-redness']],
  ['eyes tired from laptop', ['eye-strain']],
  ['kaan mein dard', ['ear-pain']],
  ['tooth pain at night', ['toothache']],
  ['muh mein chhale', ['mouth-ulcer']],
  ['I feel sad and have lost interest in everything', ['depression']],
  ['how much exercise per week', ['exercise']],
  ['what should I eat to stay healthy', ['healthy-diet']],
  ['hot water fell on my hand', ['burns']],
  ['nose is bleeding', ['nosebleed']],
  ['stepped on a rusty nail', ['cuts']],
  ['how to do cpr', ['choking-cpr']],
  ['lump in breast', ['cancer-signs']],
  ['which blood tests should I do every year', ['check-up']],
  ['diarhea in kids', ['diarrhoea']],
  ['astma attack triggers', ['asthma']],
  ['translate this sentence into german', []],
  ['latest news about elections', []],
  ['how to invest in stocks', []],
  ['what is the weather in delhi tomorrow', []],
  ['fix my car engine', []],
  ['who is the prime minister', []],
  ['solve 23 x 47', []],
  ['suggest a movie to watch', []],
];
/** Written after the rules above were fixed and never used to tune anything. */
export const TEST: Case[] = [
  ['my head hurts after long meetings', ['headache', 'eye-strain']],
  ['baby is hot, thermometer says 101', ['child-fever']],
  ['pet mein gas aur jalan', ['acidity', 'stomach-pain']],
  ['how can I bring down my BP without medicine', ['high-bp']],
  ['prediabetes diet', ['diabetes', 'healthy-diet']],
  ['water to drink during loose motions', ['diarrhoea', 'dehydration']],
  ['thyriod medicine empty stomach', ['thyroid']],
  ['always tired and looking pale', ['anaemia']],
  ['pus in my wound', ['cuts']],
  ['can I get rabies from a cat scratch', ['bites']],
  ['how to stop snoring', ['sleep']],
  ['missed my period am I pregnant', ['irregular-periods', 'pregnancy']],
  ['white fluid with itching down there', ['vaginal-discharge']],
  ['gums bleed when brushing', ['toothache']],
  ['my ears feel blocked', ['ear-pain']],
  ['blocked nose and pain in forehead', ['sinusitis', 'cold']],
  ['what to do if someone faints', ['fainting']],
  ['working outside in hot sun feeling weak', ['heat-stroke', 'dehydration']],
  ['dandruf solution', ['hair-loss']],
  ['is one beer a day ok', ['alcohol']],
  ['swollen big toe uric acid', ['joint-pain']],
  ['peanut allergy', ['allergy']],
  ['heart beats very fast at night', ['palpitations']],
  ['newborn not latching for milk', ['baby-care']],
  ['typhod test', ['typhoid']],
  ['mood swings and hot flashes at 48', ['menopause']],
  ['how to write a resume', []],
  ['cheap flights to goa', []],
  ['explain quantum physics', []],
  ['when is diwali this year', []],
  ['change my wifi password', []],
  ['ipl score', []],
];

export interface Metrics {
  inScope: number;
  recallAt1: number;
  recallAt3: number;
  mrr: number;
  answered: number;
  refused: number;
  misses: string[];
}

export function evaluate(cases: Case[], rank: (q: string) => { ids: string[]; confident: boolean }): Metrics {
  const inScope = cases.filter((c) => c[1].length);
  const out = cases.filter((c) => !c[1].length);
  let r1 = 0;
  let r3 = 0;
  let rr = 0;
  let answered = 0;
  let refused = 0;
  const misses: string[] = [];
  for (const [q, want] of inScope) {
    const { ids, confident } = rank(q);
    const pos = ids.findIndex((id) => want.includes(id));
    if (pos === 0) r1++;
    if (pos >= 0 && pos < 3) r3++;
    if (pos >= 0) rr += 1 / (pos + 1);
    if (confident) answered++;
    if (pos !== 0 || !confident) misses.push(`"${q}" -> ${ids.slice(0, 3).join(', ') || 'nothing'}${confident ? '' : ' (not confident)'}; wanted ${want.join(' or ')}`);
  }
  for (const [q] of out) {
    const { ids, confident } = rank(q);
    if (!confident) refused++;
    else misses.push(`"${q}" should be refused, got ${ids[0]}`);
  }
  const n = inScope.length || 1;
  return { inScope: inScope.length, recallAt1: r1 / n, recallAt3: r3 / n, mrr: rr / n, answered: answered / n, refused: out.length ? refused / out.length : 1, misses };
}

export function evaluateRetriever(cases: Case[], r = new Retriever()) {
  return evaluate(cases, (q) => {
    const s = r.search(q, 10);
    return { ids: s.hits.map((h) => h.article.id), confident: s.confident };
  });
}

if (require.main === module) {
  const r = new Retriever();
  const pct = (x: number) => `${(x * 100).toFixed(0)}%`;
  for (const [name, cases] of [['DEV', DEV], ['TEST', TEST]] as const) {
    const row = (label: string, m: Metrics, gate: boolean) =>
      console.log(`${name.padEnd(5)} ${label.padEnd(18)} recall@1 ${pct(m.recallAt1).padStart(4)}  recall@3 ${pct(m.recallAt3).padStart(4)}  MRR ${m.mrr.toFixed(2)}${gate ? `  answered ${pct(m.answered)}  off-topic refused ${pct(m.refused)}` : ''}`);
    row('BM25 only', evaluate(cases, (q) => ({ ids: r.rankBm25(q).slice(0, 10), confident: true })), false);
    row('trigrams only', evaluate(cases, (q) => ({ ids: r.rankTrigrams(q).slice(0, 10), confident: true })), false);
    const fused = evaluateRetriever(cases, r);
    row('fused (in use)', fused, true);
    fused.misses.forEach((m) => console.log(`        ${m}`));
  }
}
