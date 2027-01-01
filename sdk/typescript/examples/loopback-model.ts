import { createServer, type IncomingMessage, type ServerResponse } from "node:http";

export const LOOPBACK_MODEL_ID = "loopback-model";
export const QUICKSTART_PROMPT = "请只回复：环回模型已连接";
export const QUICKSTART_REPLY = "环回模型已连接";

export interface RecordedLoopbackRequest {
  readonly model: string | null;
  readonly prompt: string | null;
  readonly stream: boolean;
}

export interface LoopbackModelServer {
  readonly baseUrl: string;
  readonly requests: readonly RecordedLoopbackRequest[];
  close(): Promise<void>;
}

function asObject(value: unknown): Record<string, unknown> | undefined {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown>
    : undefined;
}

function lastUserPrompt(messages: unknown): string | null {
  if (!Array.isArray(messages)) {
    return null;
  }
  let prompt: string | null = null;
  for (const item of messages) {
    const message = asObject(item);
    if (message?.role === "user" && typeof message.content === "string") {
      prompt = message.content;
    }
  }
  return prompt;
}

function sendJson(res: ServerResponse, status: number, payload: unknown): void {
  res.writeHead(status, { "content-type": "application/json; charset=utf-8" });
  res.end(`${JSON.stringify(payload)}\n`, "utf8");
}

function sendData(res: ServerResponse, payload: unknown): void {
  const data = typeof payload === "string" ? payload : JSON.stringify(payload);
  res.write(`data: ${data}\n\n`, "utf8");
}

function streamReply(res: ServerResponse, text: string): void {
  res.writeHead(200, {
    "content-type": "text/event-stream; charset=utf-8",
    "cache-control": "no-cache",
  });
  const base = {
    id: "chatcmpl-mbp-loopback",
    object: "chat.completion.chunk",
    created: Math.floor(Date.now() / 1000),
    model: LOOPBACK_MODEL_ID,
  };
  sendData(res, {
    ...base,
    choices: [{ index: 0, delta: { role: "assistant", content: text.slice(0, 4) }, finish_reason: null }],
  });
  sendData(res, {
    ...base,
    choices: [{ index: 0, delta: { content: text.slice(4) }, finish_reason: null }],
  });
  sendData(res, {
    ...base,
    choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
  });
  sendData(res, {
    ...base,
    choices: [],
    usage: { prompt_tokens: 12, completion_tokens: 6, total_tokens: 18 },
  });
  sendData(res, "[DONE]");
  res.end();
}

function handleCompletion(req: IncomingMessage, res: ServerResponse, requests: RecordedLoopbackRequest[]): void {
  const chunks: Buffer[] = [];
  req.on("data", (chunk: Buffer) => chunks.push(chunk));
  req.on("error", () => sendJson(res, 400, { error: { message: "request stream failed" } }));
  req.on("end", () => {
    let payload: Record<string, unknown> | undefined;
    try {
      payload = asObject(JSON.parse(Buffer.concat(chunks).toString("utf8")));
    } catch {
      payload = undefined;
    }
    if (!payload) {
      sendJson(res, 400, { error: { message: "expected a JSON completion request" } });
      return;
    }
    const record: RecordedLoopbackRequest = {
      model: typeof payload.model === "string" ? payload.model : null,
      prompt: lastUserPrompt(payload.messages),
      stream: payload.stream === true,
    };
    requests.push(record);
    if (
      record.model !== LOOPBACK_MODEL_ID ||
      record.prompt !== QUICKSTART_PROMPT ||
      !record.stream
    ) {
      sendJson(res, 400, { error: { message: "unexpected loopback completion request" } });
      return;
    }
    streamReply(res, QUICKSTART_REPLY);
  });
}

export async function startLoopbackModelServer(): Promise<LoopbackModelServer> {
  const requests: RecordedLoopbackRequest[] = [];
  const server = createServer((req, res) => {
    const pathname = new URL(req.url ?? "/", "http://127.0.0.1").pathname;
    if (req.method !== "POST" || pathname !== "/v1/chat/completions") {
      sendJson(res, 404, { error: { message: "POST /v1/chat/completions only" } });
      return;
    }
    handleCompletion(req, res, requests);
  });
  await new Promise<void>((resolve, reject) => {
    const onError = (error: Error) => reject(error);
    server.once("error", onError);
    server.listen(0, "127.0.0.1", () => {
      server.off("error", onError);
      resolve();
    });
  });
  const address = server.address();
  if (address === null || typeof address === "string") {
    server.close();
    throw new Error("loopback model did not bind a TCP port");
  }
  return {
    baseUrl: `http://127.0.0.1:${address.port}/v1`,
    requests,
    close: () =>
      new Promise<void>((resolve) => {
        server.closeAllConnections();
        server.close(() => resolve());
      }),
  };
}
