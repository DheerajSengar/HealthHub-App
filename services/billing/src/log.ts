import { createLogger } from '@careconnect/platform';

/** The service's logger: one line per event, JSON in production. Ids and codes only: never card data, tokens or bodies. */
export const log = createLogger('billing');
