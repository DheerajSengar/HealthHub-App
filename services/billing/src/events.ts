import { Envelope } from '@careconnect/eventbus';
import { onAppointmentClosedEvent, onAppointmentHeld } from './repository';

/** Scheduling events Billing reacts to. */
export const BILLING_EVENT_TYPES = ['AppointmentHeld', 'AppointmentCancelled', 'AppointmentExpired'];

export async function handleAppointmentEvent(evt: Envelope): Promise<void> {
  switch (evt.type) {
    case 'AppointmentHeld':
      return onAppointmentHeld(evt);
    case 'AppointmentCancelled':
    case 'AppointmentExpired':
      return onAppointmentClosedEvent(evt);
    default:
      return; // subscribed types only, but ignore anything else rather than fail
  }
}
