import { MongoServerError } from 'mongodb';
import { Envelope, NonRetryableError } from '@careconnect/eventbus';
import { IllegalTransitionError } from './domain/appointment';
import { col } from './infra';
import { log } from './log';
import { NotFoundError, transition } from './repository';

/** Events from the Billing service that change an appointment. */
export const PAYMENT_EVENT_TYPES = ['PaymentReceived', 'PaymentFailed'];

/**
 * Reacts to Billing's outcome for an appointment: paid -> CONFIRMED, payment finally failed -> EXPIRED (slot released).
 * Safe under at-least-once delivery: the first insert of an eventId wins, a duplicate is ignored.
 *
 * A payment that arrives after the hold already expired or was cancelled is NOT an error here: the state machine
 * refuses the move and we ignore it. Billing sees the same Expired/Cancelled event and refunds the money.
 */
export async function handlePaymentEvent(evt: Envelope): Promise<void> {
  const appointmentId = evt?.payload?.appointmentId;
  if (!evt?.eventId || typeof appointmentId !== 'string') throw new NonRetryableError('malformed payment event');

  try {
    await col.processed().insertOne({ _id: evt.eventId, processedAt: new Date() });
  } catch (e) {
    if (e instanceof MongoServerError && e.code === 11000) return; // already handled
    throw e;
  }

  try {
    if (evt.type === 'PaymentReceived') await transition(appointmentId, 'CONFIRMED', { actorRole: 'system' });
    else if (evt.type === 'PaymentFailed') await transition(appointmentId, 'EXPIRED', { actorRole: 'system', reason: 'PAYMENT_FAILED' });
  } catch (e) {
    if (e instanceof IllegalTransitionError) {
      log.warn('payment event ignored', { type: evt.type, appointmentId, reason: e.message });
      return; // handled: nothing left to do (the marker stays so a duplicate is not logged again)
    }
    await col.processed().deleteOne({ _id: evt.eventId }); // let a retry or a replay run
    if (e instanceof NotFoundError) throw new NonRetryableError(`unknown appointment ${appointmentId}`);
    throw e;
  }
}
