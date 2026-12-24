/**
 * One question at a time, so two chats do not fight over tokens. The device that asked can stop its own question, and
 * a new one waits a moment for a stopped one to be cleared away before it is told to come back later.
 */
export class Turns {
  private current: { id: string; stop: AbortController; done: Promise<void> } | null = null;

  private readonly waitMs: number;

  // Written out: Node runs these files as they are, and does not know the short form.
  constructor(waitMs = 4000) {
    this.waitMs = waitMs;
  }

  /** Ends the question called [id], when that is the one being answered. */
  stop(id: string): void {
    if (id !== '' && this.current?.id === id) this.current.stop.abort();
  }

  /** Runs [answer], or returns null when another question is still being answered. */
  async take<T>(id: string, answer: (signal: AbortSignal) => Promise<T>): Promise<T | null> {
    if (this.current) {
      let timer: NodeJS.Timeout | undefined;
      await Promise.race([this.current.done, new Promise<void>((ok) => (timer = setTimeout(ok, this.waitMs)))]);
      clearTimeout(timer);
    }
    if (this.current) return null;
    const stop = new AbortController();
    let free = () => {};
    this.current = { id, stop, done: new Promise<void>((ok) => (free = ok)) };
    try {
      return await answer(stop.signal);
    } finally {
      this.current = null;
      free();
    }
  }
}
