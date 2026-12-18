import { createLogger } from '@careconnect/platform';

/** Ids, codes and counts only. NEVER a diagnosis, a medicine, advice or anything else a doctor typed: that is medical information. */
export const log = createLogger('prescriptions');