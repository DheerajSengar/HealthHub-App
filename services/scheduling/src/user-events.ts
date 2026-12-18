import { Envelope, NonRetryableError } from '@careconnect/eventbus';
import { HOLD_TTL_MS } from './domain/appointment';
import { col } from './infra';
import { log } from './log';

/** Events from Identity that Scheduling reacts to. */
export const USER_EVENT_TYPES = ['UserDeleted'];

/** Visits that are still ahead of a person (or being paid for): the account cannot be closed while any exist. */
export async function openVisitsOf(patientId: string, now: Date = new Date()): Promise<number> {
  return col.appointments().countDocuments({
    patientId,
    $or: [
      { status: { $in: ['CONFIRMED', 'IN_CONSULT'] } },
      { status: 'HELD', heldAt: { $gt: new Date(now.getTime() - HOLD_TTL_MS) } },
    ],
  });
}

/**
 * UserDeleted -> the person's visits stay (the clinic's record of what happened) but lose the name of who they were
 * booked for. The patient id left on them points at nobody. Safe to run twice.
 */
export async function onUserDeleted(evt: Envelope): Promise<void> {
  const userId = evt.payload?.userId;
  if (typeof userId !== 'string') throw new NonRetryableError('malformed UserDeleted event');
  // Anything still unpaid is released: nobody is left to pay for it. (The closing check normally prevents this.)
  await col.appointments().updateMany({ patientId: userId, status: 'HELD' }, { $set: { status: 'CANCELLED', updatedAt: new Date() } });
  const r = await col.appointments().updateMany({ patientId: userId, forMember: { $ne: null } }, { $set: { forMember: null } });
  log.info('user deleted: visits anonymised', { visits: r.modifiedCount });
}