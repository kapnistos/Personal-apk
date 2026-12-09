import { Agent } from '@mastra/core/agent';
import { chatInstructions, instructions, when } from './prompt.ts';
import { emberTools, type Proposal } from './tools.ts';
import type { Db } from './db.ts';

export type ChatMessage = { role: 'user' | 'assistant'; content: string };

/** `agent` may propose changes; `chat` only reads and answers. */
export type AgentMode = 'agent' | 'chat';

export type AgentAnswer = {
  text: string;
  actions: Proposal[];
  tools: string[];
  inputTokens: number;
  outputTokens: number;
  model: string;
};

/** The model that answers: any provider Mastra knows, as "provider/model". */
export function modelName(): string {
  return process.env.MASTRA_MODEL?.trim() || 'openrouter/anthropic/claude-haiku-4.5';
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
  const model = modelName();

  const agent = new Agent({
    id: 'ember',
    name: 'Ember agent',
    instructions: `${instructions()}\n\n${when(now, currency, opts.name ?? '')}`,
    model,
    tools: emberTools(db, proposals, currency),
  });

  const result = (await agent.generate(
    messages as unknown as Parameters<typeof agent.generate>[0],
    { maxSteps: 8 },
  )) as unknown as Record<string, unknown>;

  const { input, output } = tokens(result.usage);
  return {
    text: typeof result.text === 'string' ? result.text.trim() : '',
    actions: proposals,
    tools: toolNames(result),
    inputTokens: input,
    outputTokens: output,
    model,
  };
}
