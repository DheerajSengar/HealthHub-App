import { Envelope } from '@careconnect/eventbus';
import { onAppointmentClosedEvent, onAppointmentHeld } from './repository';
import { onUserDeleted } from './user-events';

/** Scheduling events Billing reacts to. */
export const BILLING_EVENT_TYPES = ['AppointmentHeld', 'AppointmentCancelled', 'AppointmentExpired', 'AppointmentNoShow', 'UserDeleted'];

export async function handleAppointmentEvent(evt: Envelope): Promise<void> {
  switch (evt.type) {
    case 'AppointmentHeld':
      return onAppointmentHeld(evt);
    case 'AppointmentCancelled':
    case 'AppointmentExpired':
    case 'AppointmentNoShow': // the visit never happened: a paid appointment is refunded in full, like a cancellation
      return onAppointmentClosedEvent(evt);
    case 'UserDeleted':
      return onUserDeleted(evt);
    default:
      return; // subscribed types only, but ignore anything else rather than fail
  }
}
