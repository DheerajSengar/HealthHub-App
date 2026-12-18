import { Envelope, NonRetryableError } from '@careconnect/eventbus';
import { log } from './log';
import { MalformedEvent, VISIT_EVENT_TYPES, applyVisitEvent, forgetPatient } from './prescriptions';

/** Everything this service listens for: how visits go (Scheduling) and which accounts were deleted (Identity). */
export const EVENT_TYPES = [...VISIT_EVENT_TYPES, 'UserDeleted'];

export async function handleEvent(e: Envelope): Promise<void> {
  if (e.type === 'UserDeleted') {
    const id = e.payload?.userId;
    if (typeof id !== 'string') throw new NonRetryableError('malformed UserDeleted event');
    const r = await forgetPatient(id);
    log.info('user deleted: prescriptions detached from the person', r);
    return;
  }
  try {
    await applyVisitEvent(e.type, e.payload as Record<string, unknown> | undefined);
  } catch (err) {
    if (err instanceof MalformedEvent) throw new NonRetryableError(err.message); // retrying cannot fix a bad event
    throw err;
  }
}