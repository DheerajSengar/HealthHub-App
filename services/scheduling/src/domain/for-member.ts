// Who a visit is for, when the account holder books on behalf of a family member.
//
// Scheduling does not own family data (Identity does) and must not call Identity on the booking path, so the
// client sends a small snapshot and we store it on the appointment. The snapshot is only ever shown on that
// appointment (to the booking patient and to the treating doctor). Because the account holder is the one
// choosing it, a wrong value can only mislabel their own visit; it grants access to nothing.

export const RELATIONS = ['spouse', 'parent', 'child', 'sibling', 'other'] as const;
export type Relation = (typeof RELATIONS)[number];

export interface ForMember {
  id: string;
  name: string;
  relation: Relation;
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const CONTROL_CHARS = /[\u0000-\u001F\u007F]/;

/** `undefined`/`null` means "for the account holder". Anything else must be a valid snapshot or it is rejected. */
export function parseForMember(raw: unknown): ForMember | null {
  if (raw === undefined || raw === null) return null;
  if (typeof raw !== 'object' || Array.isArray(raw)) throw new Error('forMember must be an object');
  const o = raw as Record<string, unknown>;
  if (typeof o.id !== 'string' || !UUID_RE.test(o.id)) throw new Error('forMember.id must be a UUID');
  if (typeof o.name !== 'string') throw new Error('forMember.name is required');
  const name = o.name.trim().replace(/\s+/g, ' ');
  if (name.length < 1 || name.length > 100 || CONTROL_CHARS.test(name)) throw new Error('forMember.name must be 1-100 characters');
  if (typeof o.relation !== 'string' || !(RELATIONS as readonly string[]).includes(o.relation)) {
    throw new Error(`forMember.relation must be one of: ${RELATIONS.join(', ')}`);
  }
  return { id: o.id.toLowerCase(), name, relation: o.relation as Relation };
}
