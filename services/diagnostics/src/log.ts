import { createLogger } from '@careconnect/platform';

/** Ids, codes and counts only. NEVER names, addresses, phone numbers or results: that is personal health data. */
export const log = createLogger('diagnostics');
