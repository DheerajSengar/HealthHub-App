import { createLogger } from '@careconnect/platform';

/** Ids, codes and counts only. NEVER what a person asked or what was answered: that is health data. */
export const log = createLogger('assistant');
