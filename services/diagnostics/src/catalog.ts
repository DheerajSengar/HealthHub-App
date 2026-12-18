// DEMO CATALOGUE. Names, prices and turnaround times are placeholders until a real lab partner supplies theirs.
// Reference ranges are typical published adult ranges, shown only so the demo report looks like a report: they vary
// with age, sex and laboratory, and a doctor interprets them. Nothing here is medical advice.

export interface Param {
  code: string;
  name: string;
  unit: string;
  /** Lower bound of the typical range; 0 means "no lower bound" (only a high value is flagged). */
  low: number;
  high: number;
  decimals: number;
}

export interface LabTest {
  kind: 'test';
  id: string;
  name: string;
  category: string;
  about: string;
  sample: 'Blood' | 'Urine';
  fastingHours: number;
  prepare: string;
  reportHours: number;
  priceMinor: number;
  params: Param[];
}

export interface LabPackage {
  kind: 'package';
  id: string;
  name: string;
  category: 'Packages';
  about: string;
  testIds: string[];
  priceMinor: number;
}

export type CatalogItem = LabTest | LabPackage;

const p = (code: string, name: string, unit: string, low: number, high: number, decimals = 0): Param => ({ code, name, unit, low, high, decimals });

export const TESTS: LabTest[] = [
  {
    kind: 'test', id: 'cbc', name: 'Complete blood count (CBC)', category: 'Blood', sample: 'Blood', fastingHours: 0, reportHours: 12, priceMinor: 35000,
    about: 'Counts the cells in your blood. A common first check for tiredness, infection or anaemia.',
    prepare: 'No special preparation.',
    params: [p('hb', 'Haemoglobin', 'g/dL', 12, 17, 1), p('wbc', 'White blood cells', '/µL', 4000, 11000), p('plt', 'Platelets', '/µL', 150000, 410000), p('rbc', 'Red blood cells', 'million/µL', 4, 5.9, 1)],
  },
  {
    kind: 'test', id: 'fbs', name: 'Blood sugar, fasting', category: 'Diabetes', sample: 'Blood', fastingHours: 8, reportHours: 6, priceMinor: 9000,
    about: 'Sugar in your blood after not eating overnight.',
    prepare: 'Nothing to eat or drink except water for 8 to 10 hours before.',
    params: [p('fbs', 'Glucose, fasting', 'mg/dL', 70, 99)],
  },
  {
    kind: 'test', id: 'ppbs', name: 'Blood sugar, after meal', category: 'Diabetes', sample: 'Blood', fastingHours: 0, reportHours: 6, priceMinor: 9000,
    about: 'Sugar in your blood about two hours after a meal.',
    prepare: 'Eat your usual meal, then give the sample two hours later.',
    params: [p('ppbs', 'Glucose, 2 hours after meal', 'mg/dL', 70, 139)],
  },
  {
    kind: 'test', id: 'hba1c', name: 'HbA1c (3-month sugar average)', category: 'Diabetes', sample: 'Blood', fastingHours: 0, reportHours: 12, priceMinor: 45000,
    about: 'Shows your average blood sugar over the last three months.',
    prepare: 'No special preparation.',
    params: [p('hba1c', 'HbA1c', '%', 4, 5.6, 1)],
  },
  {
    kind: 'test', id: 'lipid', name: 'Lipid profile (cholesterol)', category: 'Heart', sample: 'Blood', fastingHours: 9, reportHours: 12, priceMinor: 60000,
    about: 'Cholesterol and fats in your blood, which relate to heart health.',
    prepare: 'Nothing to eat or drink except water for 9 to 12 hours before. Avoid alcohol the day before.',
    params: [p('tc', 'Total cholesterol', 'mg/dL', 0, 199), p('hdl', 'HDL cholesterol', 'mg/dL', 40, 100), p('ldl', 'LDL cholesterol', 'mg/dL', 0, 99), p('tg', 'Triglycerides', 'mg/dL', 0, 149)],
  },
  {
    kind: 'test', id: 'crp', name: 'C-reactive protein (CRP)', category: 'Heart', sample: 'Blood', fastingHours: 0, reportHours: 12, priceMinor: 50000,
    about: 'A marker that rises with inflammation in the body.',
    prepare: 'No special preparation.',
    params: [p('crp', 'C-reactive protein', 'mg/L', 0, 5, 1)],
  },
  {
    kind: 'test', id: 'lft', name: 'Liver function test', category: 'Organs', sample: 'Blood', fastingHours: 0, reportHours: 12, priceMinor: 55000,
    about: 'Checks how your liver is working.',
    prepare: 'No special preparation. Avoid alcohol for 24 hours before.',
    params: [p('ast', 'AST (SGOT)', 'U/L', 5, 40), p('alt', 'ALT (SGPT)', 'U/L', 7, 56), p('bil', 'Bilirubin, total', 'mg/dL', 0.1, 1.2, 1), p('alb', 'Albumin', 'g/dL', 3.5, 5, 1)],
  },
  {
    kind: 'test', id: 'kft', name: 'Kidney function test', category: 'Organs', sample: 'Blood', fastingHours: 0, reportHours: 12, priceMinor: 55000,
    about: 'Checks how well your kidneys clear waste from the blood.',
    prepare: 'No special preparation. Drink water as usual.',
    params: [p('cre', 'Creatinine', 'mg/dL', 0.6, 1.3, 1), p('urea', 'Blood urea', 'mg/dL', 15, 40), p('ua', 'Uric acid', 'mg/dL', 3.5, 7.2, 1)],
  },
  {
    kind: 'test', id: 'tsh', name: 'Thyroid (TSH)', category: 'Hormones', sample: 'Blood', fastingHours: 0, reportHours: 12, priceMinor: 40000,
    about: 'Checks whether your thyroid gland is making the right amount of hormone.',
    prepare: 'No special preparation. If you take thyroid medicine, ask your doctor whether to take it before the test.',
    params: [p('tsh', 'TSH', 'µIU/mL', 0.4, 4, 2)],
  },
  {
    kind: 'test', id: 'vitd', name: 'Vitamin D (25-OH)', category: 'Vitamins', sample: 'Blood', fastingHours: 0, reportHours: 24, priceMinor: 120000,
    about: 'Checks whether you have enough vitamin D, which your bones need.',
    prepare: 'No special preparation.',
    params: [p('vitd', 'Vitamin D, 25-OH', 'ng/mL', 30, 100, 1)],
  },
  {
    kind: 'test', id: 'b12', name: 'Vitamin B12', category: 'Vitamins', sample: 'Blood', fastingHours: 0, reportHours: 24, priceMinor: 90000,
    about: 'Checks your vitamin B12 level. Low levels can cause tiredness and tingling.',
    prepare: 'No special preparation.',
    params: [p('b12', 'Vitamin B12', 'pg/mL', 200, 900)],
  },
  {
    kind: 'test', id: 'urine', name: 'Urine routine', category: 'Urine', sample: 'Urine', fastingHours: 0, reportHours: 8, priceMinor: 20000,
    about: 'A basic look at your urine. Useful for infections and kidney checks.',
    prepare: 'Use the first morning sample if you can. The collector brings a clean container.',
    params: [p('ph', 'Urine pH', '', 4.6, 8, 1), p('sg', 'Specific gravity', '', 1.005, 1.03, 3)],
  },
];

// Package prices are placeholders: lower than the sum of their tests, as packages usually are.
export const PACKAGES: LabPackage[] = [
  { kind: 'package', id: 'pkg-basic', name: 'Basic health check', category: 'Packages', priceMinor: 99900, testIds: ['cbc', 'fbs', 'lipid', 'kft', 'urine'], about: 'Blood count, sugar, cholesterol, kidney and urine: a sensible yearly check.' },
  { kind: 'package', id: 'pkg-diabetes', name: 'Diabetes care', category: 'Packages', priceMinor: 89900, testIds: ['fbs', 'ppbs', 'hba1c', 'kft', 'urine'], about: 'Sugar tests plus kidney and urine checks, for people with or at risk of diabetes.' },
  { kind: 'package', id: 'pkg-heart', name: 'Heart health', category: 'Packages', priceMinor: 119900, testIds: ['lipid', 'hba1c', 'crp', 'kft'], about: 'Cholesterol, sugar average, inflammation and kidney function.' },
  { kind: 'package', id: 'pkg-full', name: 'Full body check', category: 'Packages', priceMinor: 249900, testIds: ['cbc', 'fbs', 'hba1c', 'lipid', 'lft', 'kft', 'tsh', 'vitd', 'b12', 'urine'], about: 'A wide check across blood, sugar, heart, liver, kidney, thyroid and vitamins.' },
];

const byId = new Map<string, CatalogItem>([...TESTS, ...PACKAGES].map((i) => [i.id, i]));

export const find = (id: string): CatalogItem | undefined => byId.get(id);
export const testsOf = (item: CatalogItem): LabTest[] => (item.kind === 'test' ? [item] : item.testIds.map((t) => byId.get(t) as LabTest));

/** What the app sees: package details carry the tests inside, and the longest fast / turnaround among them. */
export function describe(item: CatalogItem) {
  const tests = testsOf(item);
  return {
    id: item.id,
    kind: item.kind,
    name: item.name,
    category: item.category,
    about: item.about,
    priceMinor: item.priceMinor,
    currency: 'INR',
    sample: [...new Set(tests.map((t) => t.sample))].join(' and '),
    fastingHours: Math.max(...tests.map((t) => t.fastingHours)),
    reportHours: Math.max(...tests.map((t) => t.reportHours)),
    prepare: [...new Set(tests.map((t) => t.prepare))].filter((x) => x !== 'No special preparation.').join(' ') || 'No special preparation.',
    includes: item.kind === 'package' ? tests.map((t) => ({ id: t.id, name: t.name })) : undefined,
    parameterCount: tests.reduce((n, t) => n + t.params.length, 0),
  };
}

export function search(q: string | undefined, category: string | undefined) {
  const needle = (q ?? '').trim().toLowerCase();
  return [...PACKAGES, ...TESTS]
    .filter((i) => !category || i.category === category)
    .filter((i) => !needle || `${i.name} ${i.about} ${i.category}`.toLowerCase().includes(needle))
    .map(describe);
}

export const CATEGORIES = ['Packages', ...new Set(TESTS.map((t) => t.category))];
