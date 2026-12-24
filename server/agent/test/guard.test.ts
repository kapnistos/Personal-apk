import { describe, expect, it } from 'vitest';
import { refusal } from '../src/guard.ts';

describe('who may ask the agent', () => {
  it('lets Ember on this computer in', () => {
    expect(refusal({ host: '127.0.0.1:8791' }, '')).toBeNull();
    expect(refusal({ host: 'localhost:8791' }, '')).toBeNull();
    expect(refusal({ host: '[::1]:8791' }, '')).toBeNull();
    expect(refusal({ host: 'laptop:8791', authorization: 'Bearer secret' }, 'secret')).toBeNull();
  });

  it('keeps web pages out, also one whose name points at this computer', () => {
    expect(refusal({ host: '127.0.0.1:8791', origin: 'https://example.com' }, '')?.status).toBe(403);
    expect(refusal({ host: '127.0.0.1:8791', origin: 'null' }, '')?.status).toBe(403);
    expect(refusal({ host: 'example.com:8791' }, '')?.status).toBe(403);
    expect(refusal({}, '')?.status).toBe(403);
  });

  it('needs the whole token when there is one', () => {
    for (const authorization of [undefined, '', 'secret', 'Bearer secre', 'Bearer secrets']) {
      expect(refusal({ host: '127.0.0.1:8791', authorization }, 'secret')?.status).toBe(401);
    }
  });
});
