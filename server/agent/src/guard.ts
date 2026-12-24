import { createHash, timingSafeEqual } from 'node:crypto';
import type { IncomingHttpHeaders } from 'node:http';

const digest = (s: string) => createHash('sha256').update(s).digest();

/**
 * Why a request is turned away, or null when it may go on.
 *
 * Listening on 127.0.0.1 keeps other devices out, but not the web pages open in this computer's own browser: any of
 * them can send a question here. Ember never sends an Origin, browsers always do with a POST. Without a token the Host
 * has to be this computer as well, or a page could point its own name at 127.0.0.1 and pass for the same origin.
 */
export function refusal(headers: IncomingHttpHeaders, token: string): { status: number; error: string } | null {
  if (headers.origin != null) return { status: 403, error: 'Web pages cannot use the agent.' };
  if (token !== '') {
    // Digests, so that both sides are as long and a nearly right token takes as long as a wrong one.
    const right = timingSafeEqual(digest(headers.authorization ?? ''), digest(`Bearer ${token}`));
    return right ? null : { status: 401, error: 'Wrong token.' };
  }
  const name = (headers.host ?? '').replace(/:\d+$/, '').toLowerCase();
  if (['127.0.0.1', 'localhost', '[::1]'].includes(name)) return null;
  return { status: 403, error: 'Set MASTRA_TOKEN to use the agent under another name.' };
}
