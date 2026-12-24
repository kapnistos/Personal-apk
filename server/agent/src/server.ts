import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { openDb, resolveDbPath } from './db.ts';
import { runAgent, modelName, modelConfig, type AgentMode, type ChatMessage } from './agent.ts';
import { parseAccess, restrict } from './access.ts';
import { refusal } from './guard.ts';
import { Turns } from './turns.ts';

/**
 * The Ember agent as a small local service.
 *
 * It listens on 127.0.0.1 only: the app's own server (Ember in Server mode, port
 * 8787) is the door for phones, and it forwards `POST /agent` here after checking
 * the sync key. Everything the agent reads comes from Ember's SQLite on this
 * computer, opened read-only; changes leave as cards the user taps.
 */

const port = Number(process.env.MASTRA_PORT ?? '8791');
const host = process.env.MASTRA_HOST ?? '127.0.0.1';
const token = process.env.MASTRA_TOKEN?.trim() ?? '';
const maxBody = 512 * 1024;
const maxMessages = 30;

const dbPath = resolveDbPath(process.argv[2]);
if (!dbPath) {
  console.error(
    'Ember database not found. Pass the path as the first argument or set EMBER_DB_PATH.\n' +
      'On Windows it is usually %APPDATA%\\com.example\\hub\\hub.sqlite.',
  );
  process.exit(2);
}

// Opened once now, to say at the start when it can't be read. Each question gets a connection of its own.
openDb(dbPath).close();
const model = modelConfig();
console.log(`Ember agent: ${typeof model === 'string' ? model : `${model.modelId} at ${model.url}`}`);
console.log(`Reading ${dbPath}`);
console.log(`Listening on http://${host}:${port}`);

const json = (res: ServerResponse, status: number, body: unknown) => {
  const text = JSON.stringify(body);
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'content-length': Buffer.byteLength(text) });
  res.end(text);
};

const readBody = (req: IncomingMessage): Promise<string | null> =>
  new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    req.on('data', (c: Buffer) => {
      size += c.length;
      if (size > maxBody) {
        resolve(null);
        req.destroy();
        return;
      }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });

const turns = new Turns();

const server = createServer(async (req, res) => {
  try {
    if (req.method === 'GET' && req.url === '/health') {
      json(res, 200, { ok: true, model: modelName(), db: dbPath });
      return;
    }
    if (req.method !== 'POST' || !req.url?.startsWith('/agent')) {
      json(res, 404, { error: 'Nothing here. Use POST /agent.' });
      return;
    }
    const no = refusal(req.headers, token);
    if (no) {
      json(res, no.status, { error: no.error });
      return;
    }

    const raw = await readBody(req);
    if (raw == null) {
      json(res, 413, { error: 'That request is too long.' });
      return;
    }
    let body: Record<string, unknown>;
    try {
      body = JSON.parse(raw) as Record<string, unknown>;
    } catch {
      json(res, 400, { error: 'Send a JSON object.' });
      return;
    }

    // The user pressed Stop, or the phone gave up waiting.
    if (typeof body.stop === 'string') {
      turns.stop(body.stop);
      // The app asks this first, to know that what it switched off is kept to.
      json(res, 200, { stopped: true, obeys_access: true });
      return;
    }

    const messages: ChatMessage[] = [];
    if (Array.isArray(body.messages)) {
      for (const m of body.messages) {
        if (m == null || typeof m !== 'object') continue;
        const msg = m as Record<string, unknown>;
        if (typeof msg.content !== 'string' || msg.content.trim() === '') continue;
        messages.push({ role: msg.role === 'assistant' ? 'assistant' : 'user', content: msg.content });
      }
    }
    if (typeof body.prompt === 'string' && body.prompt.trim() !== '') {
      messages.push({ role: 'user', content: body.prompt });
    }
    const recent = messages.slice(-maxMessages);
    if (recent.length === 0) {
      json(res, 400, { error: 'Nothing to ask.' });
      return;
    }

    const mode: AgentMode = body.mode === 'plain' || body.mode === 'chat' ? body.mode : 'agent';
    const access = parseAccess(body.access);
    const answer = await turns.take(typeof body.ask === 'string' ? body.ask : '', async (signal) => {
      const db = openDb(dbPath);
      try {
        if (access) restrict(db, access);
        return await runAgent(db, recent, {
          currency: typeof body.currency === 'string' ? body.currency : undefined,
          name: typeof body.name === 'string' ? body.name : undefined,
          system: typeof body.system === 'string' ? body.system : undefined,
          gids: body.gids === true,
          access,
          mail: typeof body.mail === 'string' ? body.mail.slice(0, 20_000) : undefined,
          mode,
          signal,
        });
      } finally {
        // A question that was given up on may still be running: without its connection it can read nothing more.
        db.close();
      }
    });
    if (answer == null) {
      json(res, 429, { error: 'The agent is answering another question. Try again in a moment.' });
      return;
    }
    json(res, 200, {
      mode,
      ...(access ? { obeys_access: true } : {}),
      text: answer.text,
      actions: answer.actions,
      ui: answer.blocks,
      tools: answer.tools,
      model: answer.model,
      input_tokens: answer.inputTokens,
      output_tokens: answer.outputTokens,
    });
  } catch (e) {
    json(res, 502, { error: e instanceof Error ? e.message : 'The agent failed on that one.' });
  }
});

server.listen(port, host);
