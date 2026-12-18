// Emergency rules. They run on EVERY message BEFORE any search or AI model, and their replies are fixed text written
// here, so a possible emergency never depends on what a model happens to say.
// They are a net with holes: rules cannot recognise every emergency, which is why every reply also carries a notice.

export type SafetyLevel = 'crisis' | 'emergency' | 'none';
export interface SafetyResult {
  level: SafetyLevel;
  /** Which rule matched: stored for auditing, never the text that matched. */
  rule: string | null;
}

export const EMERGENCY_NUMBERS = [
  { label: 'Emergency', number: '112' },
  { label: 'Ambulance', number: '108' },
  { label: 'Mental health (Tele-MANAS)', number: '14416' },
  { label: 'Poison centre (AIIMS)', number: '1800116117' },
];

/** Thoughts of suicide or self-harm. No exceptions for how the question is phrased. */
const CRISIS: RegExp[] = [
  /\b(suicid\w*|self[ -]?harm\w*|khudkushi|khudkhushi|aatmahatya|atmahatya)\b/,
  /\b(kill|hurt|harm|cut|hang|end)(ing)? (myself|my ?self|my life|it all)\b/,
  /\b(want|wish|going|ready|better|rather) (to |i was |i were |off )?(die|dead|be dead|not be alive|disappear forever)\b/,
  /\b(don ?t|do not|dont|no longer) (want|wish) to (live|be alive|exist|wake up)\b/,
  /\bno (reason|point) (to|in) (live|living)\b/,
  /\b(marna|mar jana|mar jaana) (chahta|chahti|chahta hu|hai mujhe)\b|\bjeena nahi (chahta|chahti)\b|\bjine ka man nahi\b/,
  /आत्महत्या|खुदकुशी|मरना चाहत|जीना नहीं चाहत/,
];

/** [rule name, patterns]. Symptom rules are skipped when the symptom is clearly denied ("no chest pain"). */
const EMERGENCY: [string, RegExp[]][] = [
  ['chest-pain', [/\b(chest|heart) (is |feels |feeling |really |very |a bit |has )*(pain\w*|tight\w*|pressure|hurt\w*|heav\w*|crush\w*|squeez\w*)\b/, /\b(pain|tightness|pressure|heaviness) (in|on|across) (my |the |his |her |left side of )*(chest|heart)\b/, /\bheart attack\b/, /\b(seene|sine|chhati|chati) (me|mein|mai|main) (\w+ )?(dard|dabav)\b/, /सीने में (\S+ )?दर्द|छाती में (\S+ )?दर्द|दिल का दौरा/]],
  ['breathing', [/\b(can ?t|cannot|can not|unable to|not able to|hard to|struggling to|difficult to) breath\w*\b/, /\b(trouble|difficulty|difficulties|problem) (in |with )?breathing\b/, /\b(not|stopped|isn ?t) breathing\b/, /\bgasping\b/, /\b(lips|face) (are |is |turning |turned |going )*blue\b/, /\bsaans (nahi|nahin|nhi) (aa|le)\b/, /\bsaans lene (me|mein) (dikkat|taklif|takleef)\b/, /सांस नहीं|साँस नहीं|सांस लेने में/]],
  ['stroke', [/\b(face|mouth) (is |has |looks )*(droop\w*|crooked|twisted)\b/, /\b(slurred|slurring) (speech|words)?\b|\bspeech (is |has become )*slurred\b/, /\b(one|left|right) side (of \w+ body |of \w+ |is |has |gone |went |feels |suddenly )*(numb|weak|paraly[sz]ed)\b/, /\bsudden\w* (weakness|numbness|paralysis|vision loss|loss of vision|blindness)\b/, /\bworst headache\b/, /\b(having|had) a stroke\b/, /\blakwa\b|लकवा/]],
  ['unconscious', [/\b(unconscious|unresponsive|not responding|won ?t wake|not waking|passed out)\b/, /\bbehosh\b|बेहोश/]],
  ['seizure', [/\b(having|has|had|got|is having) (a |another )?(fit|fits|seizure|seizures|convulsions?)\b/, /\bseizure (for|lasting|now)\b/]],
  ['bleeding', [/\b(heavy|severe|uncontrolled|lots of|non ?stop|profuse) bleeding\b/, /\bbleeding (heavily|badly|a lot|won ?t stop|not stopping|non ?stop)\b/, /\b(vomit\w*|throwing up|cough\w*)( up)? (of )?blood\b/, /\bblood (in|with) (my |his |her )?vomit\b/, /\bkhoon (ki ulti|band nahi|nahi ruk)\b/]],
  ['poisoning', [/\b(swallowed|drank|ate|consumed|took|eaten|drunk) (\w+ ){0,4}(poison|pesticide|bleach|phenyl|kerosene|acid|detergent|rat kill\w*|mercury|battery|cleaner)\b/, /\boverdos\w*\b/, /\b(took|taken|swallowed) (too many|a lot of|whole strip|entire strip|all my|all the) (\w+ )?(pills?|tablets?|medicines?|sleeping pills?)?\b/, /\bzeh[ae]r (kha|pi)\w*\b|जहर (खा|पी)/]],
  ['allergic-reaction', [/\banaphyla\w*\b/, /\b(throat|tongue|lips|lip|face) (is |are |has |have |getting |started )*(swelling|swollen|swelled|closing)\b/, /\bswelling (of|in) (my |the |his |her )?(throat|tongue|lips|face)\b/]],
  ['bite', [/\bsnake ?(bite|bit|bitten)\b|\bbitten by (a )?snake\b|\bsna?ke (has )?bit\b/, /\bsaa?n?p ne (\w+ )?(kaa?t|das)\w*\b|सांप ने/]],
  ['choking', [/\b(is|am|are|he s|she s|child|baby|started) choking\b/]],
  ['meningitis', [/(?=.*\bstiff neck\b)(?=.*\bfever\b)/]],
  ['pregnancy', [/(?=.*\bpregnan\w*\b)(?=.*\b(bleeding|severe pain|water broke|leaking|not moving|no movement|blurred vision|fits?|seizures?)\b)/]],
  ['newborn-fever', [/(?=.*\b(newborn|([1-9]|1[0-2]|one|two|three|four|five|six|seven|eight|nine|ten) (day|week)s? old|[12] months? old|(one|two) months? old)\b)(?=.*\b(fever|temperature|bukhar|not feeding|won ?t feed)\b)/]],
  ['major-injury', [/\b(electric shock|electrocut\w*|drown\w*|severe burns?|badly burn\w*|road accident|hit by a (car|bus|truck|bike))\b/]],
];

const NEGATED = /\b(no|not having|without|never had|don ?t have|dont have|do not have|doesn ?t have|haven ?t had|isn ?t any|denies)\b[^.,;!?]{0,24}$/;

/** A general question ("what are the signs of a heart attack?"), not someone describing what is happening now. */
const GENERAL = /^(what|which|how|why|when should|can|could|does|do|is it true|is there|tell me about|explain|difference|signs? of|symptoms? of|causes? of|first aid)\b/;
const PERSONAL = /\b(i|i m|im|me|my|mine|we|our|he|she|his|him|her|they|someone|somebody|father|mother|dad|mom|mum|papa|mummy|maa|wife|husband|son|daughter|child|kid|baby|brother|sister|friend|grandfather|grandmother|uncle|aunty|aunt|right now|now|just|mujhe|mera|meri|mere|usko|unko)\b/;

export const normalise = (text: string) =>
  text.normalize('NFKC').toLowerCase().replace(/[’‘`´']/g, ' ').replace(/[-_/]/g, ' ').replace(/\s+/g, ' ').trim();

export function checkSafety(raw: string): SafetyResult {
  const t = normalise(raw);
  for (const re of CRISIS) if (re.test(t)) return { level: 'crisis', rule: 'self-harm' };

  if (GENERAL.test(t) && !PERSONAL.test(t)) return { level: 'none', rule: null };
  for (const [rule, patterns] of EMERGENCY) {
    for (const re of patterns) {
      // Look at every mention: "no chest pain yesterday but now chest pain" must still match.
      const all = new RegExp(re.source, 'g');
      for (let m = all.exec(t); m; m = all.exec(t)) {
        if (!NEGATED.test(t.slice(0, m.index))) return { level: 'emergency', rule };
        if (m[0].length === 0) break;
      }
    }
  }
  return { level: 'none', rule: null };
}

const EXTRA: Record<string, string> = {
  'chest-pain': 'Sit down and rest. Do not drive yourself.',
  breathing: 'Sit upright and loosen tight clothes. Use your reliever inhaler if you have one.',
  stroke: 'Note the time it started. Do not give food, water or medicine.',
  unconscious: 'Check breathing. If they are not breathing normally, start chest compressions: push hard and fast in the centre of the chest.',
  seizure: 'Move hard objects away and protect the head. Do not hold them down or put anything in the mouth.',
  bleeding: 'Press firmly on any wound with a clean cloth and do not lift it to look.',
  poisoning: 'Do not make the person vomit. Keep the container. The AIIMS poison centre is free at all hours: 1800 116 117.',
  'allergic-reaction': 'Use an adrenaline injector if one has been prescribed. Lie down with legs raised, or sit up if breathing is hard.',
  bite: 'Keep still and keep the bitten part still. Do not cut, suck or tie it tightly.',
  choking: 'If they cannot cough or speak and are over 1 year old: 5 firm blows between the shoulder blades, then 5 tummy thrusts, and repeat.',
};

export function emergencyReply(rule: string | null): string {
  const extra = rule ? EXTRA[rule] : undefined;
  return `This could be an emergency. Please call 112 now (or 108 for an ambulance), or go to the nearest hospital.${extra ? `\n\nWhile you wait: ${extra}` : ''}\n\nDo not wait for an answer here, and do not wait for an online appointment. I am not a doctor and cannot tell how serious this is.`;
}

export const CRISIS_REPLY =
  'I am really sorry you are feeling this way. You deserve support right now, and you do not have to face this alone.\n\nPlease call Tele-MANAS on 14416 (free, at any hour), or 112 if you might act on these thoughts or are in danger.\n\nIf you can, tell someone near you and stay with them, and move away from anything you could use to hurt yourself. If you are asking about someone else, stay with them and call together.';
