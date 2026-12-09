/**
 * Asks the agent a set of questions and checks each answer for the shape it should have.
 *
 *   node scripts/smoke.mjs                      # against http://127.0.0.1:8791
 *   MASTRA_URL=... MASTRA_TOKEN=... node scripts/smoke.mjs
 *
 * Every question is one a person would ask, and every check is a property of the answer:
 * a read the answer had to look up, a card it proposed, a layout it composed, a tool it
 * used. It prints one line per question and exits non-zero if any of them failed.
 */

const base = (process.env.MASTRA_URL ?? 'http://127.0.0.1:8791').replace(/\/$/, '');
const token = process.env.MASTRA_TOKEN?.trim() ?? '';

/** Scenarios, in the order a person might try them. */
const cases = [
  {
    name: 'reads the calendar',
    prompt: 'what is on my calendar today?',
    tools: ['get_calendar'],
    text: /lecture|tutorial|nothing|event/i,
  },
  {
    name: 'reads the tasks',
    prompt: 'what tasks are due this week?',
    tools: ['get_tasks'],
    text: /due|task|nothing/i,
  },
  {
    name: 'adds up the money',
    prompt: 'how much did I spend this month, and on what?',
    tools: ['get_transactions|get_money_summary'],
    text: /€|\d+[,.]\d\d|spent|no spending/i,
  },
  {
    name: 'lists subscriptions',
    prompt: 'what subscriptions am I paying for?',
    tools: ['get_recurring'],
    text: /€|\d+[,.]\d\d|random|netflix|spotify|none/i,
  },
  {
    name: 'looks in the notes',
    prompt: 'search my notes for anything about the bike',
    tools: ['search_notes'],
    text: /bike|note|nothing/i,
  },
  {
    name: 'reads the habits',
    prompt: 'how am I doing on my habits?',
    tools: ['get_habits'],
    text: /streak|week|habit|done|ticked|run|read|walk|stretch/i,
  },
  {
    name: 'reads the shopping list',
    prompt: 'what is on my shopping list?',
    tools: ['get_shopping_list'],
    text: /milk|bread|egg|nothing|list|things|item|store/i,
  },
  {
    name: 'reads the work log',
    prompt: 'how many hours did I work this month?',
    tools: ['get_work_log'],
    text: /hour|day|\d/i,
  },
  {
    name: 'lays out the week',
    prompt: 'show me this week as a timeline',
    ui: ['agenda|rows|checklist'],
  },
  {
    name: 'lays out the tasks',
    prompt: 'show my open tasks as a checklist',
    ui: ['checklist|rows'],
  },
  {
    name: 'proposes a task',
    prompt: 'add a task to call the landlord tomorrow',
    actions: ['task'],
  },
  {
    name: 'proposes an event',
    prompt: 'put a dentist appointment in my calendar on friday at 10',
    actions: ['event'],
  },
  {
    name: 'proposes an expense',
    prompt: 'I spent 12 euro on lunch',
    actions: ['expense'],
  },
  {
    name: 'proposes a note',
    prompt: 'save a note: thesis supervisor is Ines, office 4.12',
    actions: ['note'],
  },
  {
    name: 'proposes a shopping item',
    prompt: 'add oat milk to my shopping list',
    actions: ['shopping'],
  },
  {
    name: 'marks a habit',
    prompt: 'mark my reading habit done today',
    actions: ['habit'],
  },
  {
    name: 'searches the web',
    prompt: 'search the web for when the TU/e exams are in January 2026',
    tools: ['web_search'],
  },
  {
    name: 'keeps the thread',
    prompt: 'and which of those is most urgent?',
    history: [
      { role: 'user', content: 'what tasks are due this week?' },
      { role: 'assistant', content: 'Statistics exam prep is due Sunday and the software design report on Tuesday.' },
    ],
    tools: ['get_tasks'],
  },
  {
    name: 'writes nothing on its own',
    prompt: 'remind me to breathe',
    actions: ['task|none'],
  },
];

const ask = async (messages) => {
  const res = await fetch(`${base}/agent`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: JSON.stringify({ messages, mode: 'agent' }),
    signal: AbortSignal.timeout(180_000),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(body.error ?? `HTTP ${res.status}`);
  return body;
};

let failed = 0;
for (const c of cases) {
  const started = Date.now();
  let answer;
  try {
    answer = await ask([...(c.history ?? []), { role: 'user', content: c.prompt }]);
  } catch (e) {
    failed++;
    console.log(`FAIL  ${c.name}: ${e.message}`);
    continue;
  }
  const seconds = ((Date.now() - started) / 1000).toFixed(1);
  const tools = answer.tools ?? [];
  const actions = (answer.actions ?? []).map((a) => a.type);
  const blocks = (answer.ui ?? []).map((b) => b.kind ?? '?');
  const problems = [];

  if (!answer.text?.trim()) problems.push('no text');
  const wantsTool = (c.tools ?? []).some((group) => group.split('|').some((t) => tools.includes(t)));
  if (c.tools && !wantsTool) problems.push(`no tool from ${c.tools.join(' | ')} (used ${tools.join(', ') || 'none'})`);
  if (c.actions && !c.actions.some((group) => group.split('|').some((t) => t === 'none' ? actions.length === 0 : actions.includes(t))))
    problems.push(`no card of ${c.actions.join(' | ')} (proposed ${actions.join(', ') || 'none'})`);
  if (c.ui && !c.ui.some((group) => group.split('|').some((l) => blocks.some((b) => b.includes(l)))))
    problems.push(`no layout of ${c.ui.join(' | ')} (drew ${blocks.join(', ') || 'none'})`);
  if (c.text && !c.text.test(answer.text)) problems.push('the answer does not mention what it read');

  if (problems.length) {
    failed++;
    console.log(`FAIL  ${c.name} (${seconds}s): ${problems.join('; ')}`);
    console.log(`      ${answer.text.replace(/\s+/g, ' ').slice(0, 160)}`);
  } else {
    console.log(
      `ok    ${c.name} (${seconds}s) tools=${tools.join(',') || '-'} cards=${actions.join(',') || '-'} ui=${blocks.join(',') || '-'}`,
    );
  }
}

console.log(failed === 0 ? '\nAll questions answered.' : `\n${failed} of ${cases.length} questions failed.`);
process.exit(failed === 0 ? 0 : 1);
