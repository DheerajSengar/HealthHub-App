import { Envelope } from '@careconnect/eventbus';
import { onAppointmentClosedEvent, onAppointmentHeld } from './repository';

/** Scheduling events Billing reacts to. */
export const BILLING_EVENT_TYPES = ['AppointmentHeld', 'AppointmentCancelled', 'AppointmentExpired', 'AppointmentNoShow'];

export async function handleAppointmentEvent(evt: Envelope): Promise<void> {
  switch (evt.type) {
    case 'AppointmentHeld':
      return onAppointmentHeld(evt);
    case 'AppointmentCancelled':
    case 'AppointmentExpired':
    case 'AppointmentNoShow': // the visit never happened: a paid appointment is refunded in full, like a cancellation
      return onAppointmentClosedEvent(evt);
    default:
      return; // subscribed types only, but ignore anything else rather than fail
  }
}
