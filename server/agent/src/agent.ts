import { Agent } from '@mastra/core/agent';
import { chatInstructions, instructions, when } from './prompt.ts';
import { emberTools, type Block, type Proposal } from './tools.ts';
import type { Db } from './db.ts';

export type ChatMessage = { role: 'user' | 'assistant'; content: string };

/** `agent` may propose changes; `chat` only reads and answers. */
export type AgentMode = 'agent' | 'chat';

export type AgentAnswer = {
  text: string;
  actions: Proposal[];
  blocks: Block[];
  tools: string[];
  inputTokens: number;
  outputTokens: number;
  model: string;
};

/** The model that answers, as "provider/model" for the routers Mastra knows. */
export function modelName(): string {
  return process.env.MASTRA_MODEL?.trim() || 'openrouter/anthropic/claude-haiku-4.5';
}

/**
 * The model to hand the agent: a "provider/model" string for the built-in routers,
 * or any OpenAI-compatible endpoint when MASTRA_BASE_URL is set (SubQ, a local
 * server, a gateway of your own).
 */
export function modelConfig(): string | { providerId: string; modelId: string; url: string; apiKey: string } {
  const url = process.env.MASTRA_BASE_URL?.trim() ?? '';
  if (url === '') return modelName();
  return {
    providerId: process.env.MASTRA_PROVIDER?.trim() || 'custom',
    modelId: modelName(),
    url,
    apiKey: process.env.MASTRA_API_KEY?.trim() ?? '',
  };
}

/** Token counts come back in more than one shape, depending on the provider. */
function tokens(usage: unknown): { input: number; output: number } {
  const u = (usage ?? {}) as Record<string, unknown>;
  const n = (v: unknown) => (typeof v === 'number' && Number.isFinite(v) ? v : 0);
  return {
    input: n(u.inputTokens ?? u.promptTokens),
    output: n(u.outputTokens ?? u.completionTokens),
  };
}

/** Names of the tools the model called on the way. */
function toolNames(result: Record<string, unknown>): string[] {
  const calls = Array.isArray(result.toolCalls) ? result.toolCalls : [];
  const names: string[] = [];
  for (const c of calls) {
    const chunk = (c ?? {}) as Record<string, unknown>;
    const payload = (chunk.payload ?? {}) as Record<string, unknown>;
    const name = chunk.toolName ?? payload.toolName;
    if (typeof name === 'string' && name !== '') names.push(name);
  }
  return names;
}

/** How long one question may take before the answer is given up on, in ms. */
export function answerTimeoutMs(): number {
  const set = Number(process.env.MASTRA_TIMEOUT_MS ?? '');
  return Number.isFinite(set) && set > 0 ? set : 120_000;
}

/**
 * Answers one request: the agent reads Ember's database with its tools and
 * proposes changes, which come back as cards the app shows for the user to tap.
 */
export async function runAgent(
  db: Db,
  messages: ChatMessage[],
  opts: { currency?: string; name?: string; now?: Date; mode?: AgentMode } = {},
): Promise<AgentAnswer> {
  const now = opts.now ?? new Date();
  const currency = opts.currency ?? 'EUR';
  const mode = opts.mode ?? 'agent';
  const proposals: Proposal[] = [];
  const blocks: Block[] = [];
  const model = modelConfig();
  const modelLabel = modelName();

  const agent = new Agent({
    id: 'ember',
    name: 'Ember agent',
    instructions: `${instructions()}\n\n${when(now, currency, opts.name ?? '')}`,
    model,
    tools: emberTools(db, proposals, blocks, currency),
  });

  // A model that never comes back must not hold the one slot the service has: the
  // question is dropped, the phone is told, and the next question gets through.
  const stop = new AbortController();
  const late = 'The agent took too long and the question was given up on. Ask again.';
  const timer = setTimeout(() => stop.abort(), answerTimeoutMs());
  // The race is what guarantees an answer: a provider that ignores the abort would
  // otherwise keep the service busy forever.
  const giveUp = new Promise<never>((_, fail) => setTimeout(() => fail(new Error(late)), answerTimeoutMs()));
  let result: Record<string, unknown>;
  try {
    result = (await Promise.race([
      agent.generate(messages as unknown as Parameters<typeof agent.generate>[0], {
        maxSteps: 8,
        abortSignal: stop.signal,
      }),
      giveUp,
    ])) as unknown as Record<string, unknown>;
  } catch (e) {
    if (stop.signal.aborted) throw new Error(late);
    throw e;
  } finally {
    clearTimeout(timer);
  }

  const { input, output } = tokens(result.usage);
  return {
    text: typeof result.text === 'string' ? result.text.trim() : '',
    actions: proposals,
    blocks,
    tools: toolNames(result),
    inputTokens: input,
    outputTokens: output,
    model: modelLabel,
  };
}
