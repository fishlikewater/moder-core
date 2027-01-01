import { existsSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

import { ModerClient } from "../src/client.js";
import type { Schema_message } from "../src/types.generated.js";
import {
  LOOPBACK_MODEL_ID,
  QUICKSTART_PROMPT,
  QUICKSTART_REPLY,
  startLoopbackModelServer,
  type LoopbackModelServer,
} from "./loopback-model.js";

const PROVIDER_ID = "local-loopback";
const WORKSPACE_ID = "ws_quickstart";
const SESSION_ID = "sess_quickstart";
const PLATFORM_DIRECTORIES: Readonly<Record<string, string>> = Object.freeze({
  "win32-x64": "win32-x64",
  "linux-x64": "linux-x64",
  "darwin-arm64": "darwin-arm64",
});

export interface QuickstartResult {
  readonly coreBinary: string;
  readonly coreName: string;
  readonly sessionId: string;
  readonly stopReason: string;
  readonly streamedText: string;
  readonly completedText: string;
  readonly loopbackRequests: number;
  readonly requestedModel: string | null;
  readonly requestedPrompt: boolean;
  readonly requestedStream: boolean;
}

function expect(condition: boolean, message: string): asserts condition {
  if (!condition) {
    throw new Error(message);
  }
}

function resolveCoreBinary(): string {
  const configured = process.env.MODER_CORE?.trim();
  if (configured) {
    return configured;
  }
  const repositoryRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../../..");
  const platformDirectory = PLATFORM_DIRECTORIES[`${process.platform}-${process.arch}`];
  const binaryName = process.platform === "win32" ? "moder-core.exe" : "moder-core";
  const candidates = [
    ...(platformDirectory ? [path.join(repositoryRoot, "dist", platformDirectory, binaryName)] : []),
    path.join(repositoryRoot, "dist", binaryName),
  ];
  return candidates.find((candidate) => existsSync(candidate)) ?? "moder-core";
}

function messageText(message: Schema_message): string {
  const parts: string[] = [];
  for (const part of message.parts) {
    if ("text" in part && typeof part.text === "string") {
      parts.push(part.text);
    }
  }
  return parts.join("");
}

async function waitFor(predicate: () => boolean, description: string, timeoutMs = 20_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) {
      return;
    }
    await new Promise<void>((resolve) => setTimeout(resolve, 10));
  }
  throw new Error(`timed out waiting for ${description}`);
}

function cleanupDirectory(directory: string): void {
  try {
    rmSync(directory, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
  } catch {}
}

export async function runQuickstart(): Promise<QuickstartResult> {
  const tempRoot = mkdtempSync(path.join(tmpdir(), "moder-quickstart-"));
  const workspaceRoot = path.join(tempRoot, "workspace");
  const sessionRoot = path.join(tempRoot, "sessions");
  mkdirSync(workspaceRoot, { recursive: true });
  const coreBinary = resolveCoreBinary();
  let coreStderr = "";
  let loopback: LoopbackModelServer | undefined;
  const unsubscribers: Array<() => void> = [];
  const client = new ModerClient({
    command: coreBinary,
    args: ["serve", "--stdio"],
    env: {
      MODER_SESSION_ROOT: sessionRoot,
      MODER_WORKSPACE_ROOT: workspaceRoot,
    },
  });
  client.transport.on("stderr", (chunk: string) => {
    coreStderr = (coreStderr + chunk).slice(-4096);
  });
  try {
    loopback = await startLoopbackModelServer();
    client.start();
    const initialized = await client.initialize(
      {
        protocolVersion: "mbp/1",
        clientInfo: { name: "moder-quickstart", version: "1.0.0" },
        workspace: { id: WORKSPACE_ID, root: workspaceRoot.replaceAll("\\", "/") },
        capabilities: { capabilityDiscovery: true },
      },
      { sendOptional: true },
    );
    expect(initialized.serverInfo.name === "moder-core", "initialize did not identify moder-core");
    const configured = await client.request("config/providers/set", {
      providers: [
        {
          id: PROVIDER_ID,
          kind: "openai-compatible",
          baseUrl: loopback.baseUrl,
          models: [{
            id: LOOPBACK_MODEL_ID,
            contextWindow: 8192,
            maxOutput: 256,
            capabilities: ["text", "tools"],
          }],
        },
      ],
    });
    expect(configured.applied && configured.providers.includes(PROVIDER_ID), "provider configuration was not applied");
    const created = await client.request("session/create", {
      workspaceId: WORKSPACE_ID,
      sessionId: SESSION_ID,
      title: "MBP loopback quickstart",
      titleGenerationEnabled: false,
      model: { providerId: PROVIDER_ID, modelId: LOOPBACK_MODEL_ID },
      mode: "yolo",
      kind: "root",
    });
    expect(created.session.sessionId === SESSION_ID, "session was not created");

    const deltas: Array<{ turnId: string; delta: string }> = [];
    const messages: Array<{ turnId: string; text: string }> = [];
    let completedTurn: { turnId: string; stopReason: string; error?: string } | undefined;
    unsubscribers.push(
      client.onTypedEvent("message/delta", (event) => {
        if (event.params.sessionId !== SESSION_ID || (event.params.channel ?? "text") !== "text") {
          return;
        }
        deltas.push({ turnId: event.params.turnId, delta: event.params.delta });
      }),
      client.onTypedEvent("message/completed", (event) => {
        if (event.params.sessionId !== SESSION_ID) {
          return;
        }
        messages.push({ turnId: event.params.turnId, text: messageText(event.params.message) });
      }),
      client.onTypedEvent("turn/completed", (event) => {
        if (event.params.sessionId === SESSION_ID) {
          const failure = event.params.error;
          completedTurn = {
            turnId: event.params.turnId,
            stopReason: event.params.stopReason,
            ...(failure ? { error: `${failure.code ?? "provider_error"}: ${failure.message}` } : {}),
          };
        }
      }),
    );
    const accepted = await client.request("turn/start", {
      sessionId: SESSION_ID,
      input: { text: QUICKSTART_PROMPT },
    });
    await waitFor(() => completedTurn?.turnId === accepted.turnId, "turn/completed");
    const completed = completedTurn;
    if (!completed) {
      throw new Error("turn/completed was not observed");
    }
    const streamedText = deltas.filter((item) => item.turnId === accepted.turnId).map((item) => item.delta).join("");
    const completedText = [...messages].reverse().find((item) => item.turnId === accepted.turnId)?.text ?? "";
    expect(
      completed.stopReason === "end_turn",
      `turn ended with ${completed.stopReason}${completed.error ? `: ${completed.error}` : ""}`,
    );
    expect(streamedText === QUICKSTART_REPLY, `streamed text mismatch: ${JSON.stringify(streamedText)}`);
    expect(completedText === QUICKSTART_REPLY, `completed message mismatch: ${JSON.stringify(completedText)}`);
    expect(loopback.requests.length === 1, `expected one model request, got ${loopback.requests.length}`);
    const request = loopback.requests[0];
    if (!request) {
      throw new Error("loopback model did not receive a request");
    }
    expect(request.model === LOOPBACK_MODEL_ID, `unexpected model: ${String(request.model)}`);
    expect(request.prompt === QUICKSTART_PROMPT, `unexpected prompt: ${JSON.stringify(request.prompt)}`);
    expect(request.stream, "model request did not enable streaming");
    return {
      coreBinary,
      coreName: initialized.serverInfo.name,
      sessionId: SESSION_ID,
      stopReason: completed.stopReason,
      streamedText,
      completedText,
      loopbackRequests: loopback.requests.length,
      requestedModel: request.model,
      requestedPrompt: request.prompt === QUICKSTART_PROMPT,
      requestedStream: request.stream,
    };
  } catch (error) {
    const detail = error instanceof Error ? error.message : String(error);
    const stderr = coreStderr.trim();
    throw new Error(stderr ? `${detail}\nCore stderr:\n${stderr}` : detail, { cause: error });
  } finally {
    for (const unsubscribe of unsubscribers) {
      unsubscribe();
    }
    client.close();
    if (loopback) {
      await loopback.close();
    }
    cleanupDirectory(tempRoot);
  }
}

const invokedPath = process.argv[1];
if (invokedPath !== undefined && pathToFileURL(path.resolve(invokedPath)).href === import.meta.url) {
  try {
    const result = await runQuickstart();
    process.stdout.write(`${JSON.stringify(result)}\n`, "utf8");
  } catch (error) {
    const detail = error instanceof Error ? error.stack ?? error.message : String(error);
    process.stderr.write(`${detail}\n`, "utf8");
    process.exitCode = 1;
  }
}
