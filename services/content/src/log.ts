import { createLogger } from '@careconnect/platform';

/** Ids, codes and counts only. NEVER anything a person typed. Content here is public to every signed-in user, but admin edits are still only logged by id. */
export const log = createLogger('content');
