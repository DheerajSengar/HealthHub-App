import { createLogger } from '@careconnect/platform';

/** The service's logger: one line per event, JSON in production. Ids and codes only, never bodies or tokens. */
export const log = createLogger('scheduling');
