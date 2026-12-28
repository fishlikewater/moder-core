import { setTimeout as delay } from "node:timers/promises";
import { pathToFileURL } from "node:url";

export const allowedKinds = new Set([
  "openai-responses",
  "openai-compatible",
  "anthropic",
  "openai-image",
]);

const usageKeys = [
  "input_tokens",
  "output_tokens",
  "total_tokens",
  "prompt_tokens",
  "completion_tokens",
  "cache_read_input_tokens",
  "cache_creation_input_tokens",
];

export function sanitizeDiagnostic(value, secret = "", maxLength = 500) {
  let text = String(value ?? "").replace(/[\u0000-\u001f\u007f]+/g, " ");
  if (secret) {
    const raw = String(secret);
    if (raw) {
      text = text.split(raw).join("[redacted]");
      const encoded = encodeURIComponent(raw);
      if (encoded !== raw) {
        text = text.split(encoded).join("[redacted]");
      }
    }
  }
  text = text
    .replace(/Bearer\s+[^\s"'`,;)}\]]+/gi, "Bearer [redacted]")
    .replace(/https?:\/\/[^\s"'`<>]+/g, "[redacted-url]")
    .replace(/\b(signature|api[_-]?key|access_token|token|secret|key)=[^\s&)\]}"'<>]*/gi, "$1=[redacted]")
    .replace(/([?&][A-Za-z0-9_.~%-]+=)[^&\s)\]}"'<>]*/g, "$1[redacted]")
    .replace(/\bsk-[A-Za-z0-9_-]{8,}\b/g, "[redacted]")
    .replace(/\s+/g, " ")
    .trim();
  const limit = Number.isFinite(maxLength) && maxLength > 0 ? Math.floor(maxLength) : 500;
  return text.slice(0, limit);
}

export function sanitizeUsage(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return null;
  }
  const usage = {};
  for (const key of usageKeys) {
    if (!Object.prototype.hasOwnProperty.call(value, key)) {
      continue;
    }
    const number = value[key];
    if (typeof number === "number" && Number.isFinite(number) && number >= 0) {
      usage[key] = number;
    }
  }
  return usage;
}

function endpoint(baseUrl, pathname) {
  const url = new URL(baseUrl);
  const basePath = url.pathname.replace(/\/$/, "");
  if (url.pathname.endsWith(pathname)) return url;
  url.pathname = `${basePath}${pathname}`;
  return url;
}

const failedTerminalStatuses = new Set([
  "failed",
  "incomplete",
  "cancelled",
  "canceled",
  "error",
]);

const failedTerminalTypes = new Set([
  "error",
  "response.failed",
  "response.incomplete",
]);

function hasExplicitFailure(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return true;
  if (value.error !== undefined && value.error !== null) return true;
  if (value.incomplete_details !== undefined && value.incomplete_details !== null) return true;
  const status = typeof value.status === "string" ? value.status.trim().toLowerCase() : "";
  if (failedTerminalStatuses.has(status)) return true;
  const type = typeof value.type === "string" ? value.type.trim().toLowerCase() : "";
  if (failedTerminalTypes.has(type)) return true;
  for (const key of ["finish_reason", "stop_reason"]) {
    const reason = typeof value[key] === "string" ? value[key].trim().toLowerCase() : "";
    if (failedTerminalStatuses.has(reason)) return true;
  }
  if (Array.isArray(value.choices)) {
    for (const choice of value.choices) {
      const reason =
        choice && typeof choice === "object" && typeof choice.finish_reason === "string"
          ? choice.finish_reason.trim().toLowerCase()
          : "";
      if (failedTerminalStatuses.has(reason)) return true;
    }
  }
  return false;
}

function hasNonEmptyText(value) {
  return typeof value === "string" && value.trim().length > 0;
}

function contentPartsHaveText(content) {
  if (hasNonEmptyText(content)) return true;
  if (!Array.isArray(content)) return false;
  return content.some(
    (part) =>
      hasNonEmptyText(part) ||
      (part &&
        typeof part === "object" &&
        (part.type === "text" || part.type === "output_text" || part.type === "input_text") &&
        hasNonEmptyText(part.text)),
  );
}

function responsesHaveText(value) {
  if (hasNonEmptyText(value.output_text)) return true;
  return (
    Array.isArray(value.output) &&
    value.output.some((item) => item && typeof item === "object" && contentPartsHaveText(item.content))
  );
}

function chatHasText(value) {
  if (!Array.isArray(value.choices) || value.choices.length === 0) return false;
  return value.choices.some(
    (choice) =>
      choice &&
      typeof choice === "object" &&
      choice.message &&
      typeof choice.message === "object" &&
      contentPartsHaveText(choice.message.content),
  );
}

function anthropicHasText(value) {
  return (
    Array.isArray(value.content) &&
    value.content.some(
      (block) =>
        block &&
        typeof block === "object" &&
        block.type === "text" &&
        hasNonEmptyText(block.text),
    )
  );
}

function requestForProvider(kind, baseUrl, model, apiKey) {
  if (kind === "openai-responses") {
    return {
      url: endpoint(baseUrl, "/responses"),
      headers: { authorization: `Bearer ${apiKey}` },
      body: {
        model,
        input: [{ role: "user", content: [{ type: "input_text", text: "Reply with the word OK." }] }],
        max_output_tokens: 16,
        store: false,
      },
      validate: (value) =>
        !hasExplicitFailure(value) &&
        typeof value?.id === "string" &&
        value.id.trim().length > 0 &&
        responsesHaveText(value),
    };
  }
  if (kind === "openai-compatible") {
    return {
      url: endpoint(baseUrl, "/chat/completions"),
      headers: { authorization: `Bearer ${apiKey}` },
      body: {
        model,
        messages: [{ role: "user", content: "Reply with the word OK." }],
        max_tokens: 16,
        stream: false,
      },
      validate: (value) =>
        !hasExplicitFailure(value) &&
        typeof value?.id === "string" &&
        value.id.trim().length > 0 &&
        chatHasText(value),
    };
  }
  if (kind === "anthropic") {
    return {
      url: endpoint(baseUrl, "/messages"),
      headers: { "x-api-key": apiKey, "anthropic-version": "2023-06-01" },
      body: {
        model,
        max_tokens: 16,
        messages: [{ role: "user", content: "Reply with the word OK." }],
      },
      validate: (value) =>
        !hasExplicitFailure(value) &&
        typeof value?.id === "string" &&
        value.id.trim().length > 0 &&
        anthropicHasText(value),
    };
  }
  return {
    url: endpoint(baseUrl, "/images/generations"),
    headers: { authorization: `Bearer ${apiKey}` },
    body: { model, prompt: "A simple red circle on a white background", n: 1, size: "1024x1024" },
    validate: (value) =>
      !hasExplicitFailure(value) &&
      Array.isArray(value?.data) &&
      value.data.length > 0 &&
      value.data.every(
        (item) =>
          item &&
          typeof item === "object" &&
          ((typeof item.url === "string" && item.url.trim().length > 0) ||
            (typeof item.b64_json === "string" && item.b64_json.trim().length > 0)),
      ),
  };
}

export async function main(env = process.env, options = {}) {
  const kind = (env.MODER_LIVE_PROVIDER_KIND ?? "").trim();
  const baseUrl = (env.MODER_LIVE_BASE_URL ?? "").trim();
  const model = (env.MODER_LIVE_MODEL ?? "").trim();
  const apiKey = env.MODER_LIVE_API_KEY ?? "";
  const timeoutMs = Number(env.MODER_LIVE_TIMEOUT_MS ?? "120000");
  const writeOut = options.stdout ?? ((line) => console.log(line));
  const writeErr = options.stderr ?? ((line) => console.error(line));
  if (!kind || !baseUrl || !model || !apiKey) {
    writeOut(
      "SKIP live provider test: set MODER_LIVE_PROVIDER_KIND, MODER_LIVE_BASE_URL, MODER_LIVE_MODEL and MODER_LIVE_API_KEY to opt in.",
    );
    return 0;
  }
  if (!allowedKinds.has(kind)) {
    writeErr(`live provider test: unsupported kind ${sanitizeDiagnostic(kind, apiKey, 80)}`);
    return 2;
  }
  if (!Number.isFinite(timeoutMs) || timeoutMs < 1000 || timeoutMs > 600000) {
    writeErr("live provider test: MODER_LIVE_TIMEOUT_MS must be between 1000 and 600000");
    return 2;
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const request = requestForProvider(kind, baseUrl, model, apiKey);
    const response = await (options.fetch ?? fetch)(request.url, {
      method: "POST",
      headers: { "content-type": "application/json", ...request.headers },
      body: JSON.stringify(request.body),
      signal: controller.signal,
    });
    const text = await response.text();
    let parsed = null;
    try {
      parsed = JSON.parse(text);
    } catch {
      parsed = null;
    }
    if (!response.ok) {
      const providerMessage =
        typeof parsed?.error?.message === "string"
          ? parsed.error.message
          : typeof parsed?.message === "string"
            ? parsed.message
            : `HTTP ${response.status}`;
      throw new Error(
        `provider ${kind} returned ${response.status}: ${sanitizeDiagnostic(providerMessage, apiKey, 240)}`,
      );
    }
    if (!request.validate(parsed)) {
      throw new Error(`provider ${kind} returned an unexpected response shape`);
    }
    const usage = sanitizeUsage(parsed?.usage ?? parsed?.response?.usage ?? null);
    writeOut(JSON.stringify({ ok: true, kind, status: response.status, usage }));
    return 0;
  } catch (error) {
    const message = sanitizeDiagnostic(error?.message ?? error, apiKey, 500);
    writeErr(`live provider test: ${message}`);
    return 1;
  } finally {
    clearTimeout(timer);
    await delay(0);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().then((code) => {
    if (code !== 0) {
      process.exitCode = code;
    }
  });
}
