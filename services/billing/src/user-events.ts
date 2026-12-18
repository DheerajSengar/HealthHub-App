import { Envelope, NonRetryableError } from '@careconnect/eventbus';
import { col } from './infra';
import { log } from './log';

/**
 * UserDeleted -> the wallet goes. The person agreed to give up what was in it before the account could close; only the
 * amount is logged (no name, nothing else). Payments stay: they are the financial record, and hold ids only.
 */
export async function onUserDeleted(evt: Envelope): Promise<void> {
  const userId = evt.payload?.userId;
  if (typeof userId !== 'string') throw new NonRetryableError('malformed UserDeleted event');
  const gone = await col.wallets().findOneAndDelete({ _id: userId }, { projection: { balanceMinor: 1 } });
  if (gone) log.info('user deleted: wallet removed', { balanceMinor: gone.balanceMinor });
}