import assert from "node:assert/strict";
import test from "node:test";

import { main } from "../live-provider-test.mjs";

function liveEnv(overrides = {}) {
  return {
    MODER_LIVE_PROVIDER_KIND: "openai-responses",
    MODER_LIVE_BASE_URL: "https://provider.example.test/v1",
    MODER_LIVE_MODEL: "test-model",
    MODER_LIVE_API_KEY: "synthetic-secret-key",
    MODER_LIVE_TIMEOUT_MS: "5000",
    ...overrides,
  };
}

test("live provider test outputs only whitelisted usage counters", async () => {
  const stdout = [];
  const stderr = [];
  const requests = [];
  const code = await main(liveEnv(), {
    fetch: async (url, init) => {
      requests.push({
        url: String(url),
        headers: init.headers,
        body: init.body,
      });
      return {
        ok: true,
        status: 200,
        text: async () =>
          JSON.stringify({
            id: "resp_1",
            output_text: "OK",
            usage: {
              input_tokens: 12,
              output_tokens: 3,
              total_tokens: 15,
              prompt_tokens: 0,
              unexpected: "synthetic-test-marker",
              negative: -2,
              text: "5",
            },
          }),
      };
    },
    stdout: (line) => stdout.push(line),
    stderr: (line) => stderr.push(line),
  });
  assert.equal(code, 0);
  assert.equal(requests.length, 1);
  assert.match(requests[0].url, /\/v1\/responses$/);
  assert.equal(requests[0].headers.authorization, "Bearer synthetic-secret-key");
  assert.equal(requests[0].headers["content-type"], "application/json");
  const body = JSON.parse(requests[0].body);
  assert.equal(body.model, "test-model");
  assert.deepEqual(body.input, [
    {
      role: "user",
      content: [{ type: "input_text", text: "Reply with the word OK." }],
    },
  ]);
  assert.equal(body.max_output_tokens, 16);
  assert.equal(body.store, false);
  assert.equal(stderr.length, 0);
  const output = stdout.join("\n");
  assert.equal(output.includes("synthetic-test-marker"), false);
  const parsed = JSON.parse(output);
  assert.deepEqual(parsed.usage, {
    input_tokens: 12,
    output_tokens: 3,
    total_tokens: 15,
    prompt_tokens: 0,
  });
});

test("live provider test redacts errors before truncating output", async () => {
  const stdout = [];
  const stderr = [];
  const code = await main(liveEnv(), {
    fetch: async () => ({
      ok: false,
      status: 429,
      text: async () =>
        JSON.stringify({
          error: {
            message:
              "quota exhausted at https://provider.example.test/v1/responses?api_key=synthetic-secret-key&signature=synthetic-url-marker " +
              "Bearer synthetic-bearer-marker\nsynthetic-secret-key " +
              "signature=synthetic-standalone-marker",
          },
        }),
    }),
    stdout: (line) => stdout.push(line),
    stderr: (line) => stderr.push(line),
  });
  assert.equal(code, 1);
  assert.equal(stdout.length, 0);
  const output = stderr.join("\n");
  for (const marker of [
    "synthetic-secret-key",
    "synthetic-url-marker",
    "synthetic-bearer-marker",
    "synthetic-standalone-marker",
    "https://",
  ]) {
    assert.equal(output.includes(marker), false);
  }
  assert.match(output, /\[redacted-url\]/);
  assert.match(output, /Bearer \[redacted\]/);
  assert.match(output, /signature=\[redacted\]/);
  assert.equal(output.includes("\n"), false);
});

test("live provider test sanitizes thrown transport errors", async () => {
  const stdout = [];
  const stderr = [];
  const code = await main(liveEnv(), {
    fetch: async () => {
      throw new Error(
        "connect failed https://provider.example.test/v1/responses?token=synthetic-query-marker " +
          "authorization: Bearer synthetic-bearer-marker key=synthetic-secret-key",
      );
    },
    stdout: (line) => stdout.push(line),
    stderr: (line) => stderr.push(line),
  });
  assert.equal(code, 1);
  const output = stderr.join("\n");
  for (const marker of [
    "synthetic-secret-key",
    "synthetic-query-marker",
    "synthetic-bearer-marker",
    "https://",
  ]) {
    assert.equal(output.includes(marker), false);
  }
});

test("live provider test skips without opt-in configuration", async () => {
  const stdout = [];
  const code = await main(
    {},
    {
      stdout: (line) => stdout.push(line),
      stderr: () => assert.fail("skip must not write stderr"),
    },
  );
  assert.equal(code, 0);
  assert.match(stdout.join("\n"), /^SKIP live provider test:/);
});

test("live provider test covers every supported provider kind", async (t) => {
  const cases = [
    {
      kind: "openai-compatible",
      path: "/v1/chat/completions",
      response: {
        id: "chatcmpl_1",
        choices: [
          {
            message: { role: "assistant", content: "OK" },
            finish_reason: "stop",
          },
        ],
      },
      check: (request) => {
        assert.equal(request.headers.authorization, "Bearer synthetic-secret-key");
        assert.equal(JSON.parse(request.body).stream, false);
      },
    },
    {
      kind: "anthropic",
      path: "/v1/messages",
      response: {
        id: "msg_1",
        content: [{ type: "text", text: "OK" }],
        stop_reason: "end_turn",
      },
      check: (request) => {
        assert.equal(request.headers["x-api-key"], "synthetic-secret-key");
        assert.equal(request.headers["anthropic-version"], "2023-06-01");
        assert.equal(JSON.parse(request.body).max_tokens, 16);
      },
    },
    {
      kind: "openai-image",
      path: "/v1/images/generations",
      response: { data: [{ url: "https://provider.example.test/image.png" }] },
      check: (request) => {
        assert.equal(request.headers.authorization, "Bearer synthetic-secret-key");
        assert.equal(JSON.parse(request.body).size, "1024x1024");
      },
    },
  ];
  for (const entry of cases) {
    await t.test(entry.kind, async () => {
      const stdout = [];
      const stderr = [];
      const requests = [];
      const code = await main(liveEnv({ MODER_LIVE_PROVIDER_KIND: entry.kind }), {
        fetch: async (url, init) => {
          requests.push({
            url: String(url),
            headers: init.headers,
            body: init.body,
          });
          return {
            ok: true,
            status: 200,
            text: async () => JSON.stringify(entry.response),
          };
        },
        stdout: (line) => stdout.push(line),
        stderr: (line) => stderr.push(line),
      });
      assert.equal(code, 0);
      assert.equal(stderr.length, 0);
      assert.equal(requests.length, 1);
      assert.match(requests[0].url, new RegExp(`${entry.path}$`));
      entry.check(requests[0]);
      const parsed = JSON.parse(stdout.join("\n"));
      assert.equal(parsed.ok, true);
      assert.equal(parsed.kind, entry.kind);
      assert.equal(JSON.stringify(parsed).includes("synthetic-secret-key"), false);
    });
  }
});

test("live provider test sanitizes invalid base URL failures", async () => {
  const stdout = [];
  const stderr = [];
  const code = await main(
    liveEnv({
      MODER_LIVE_BASE_URL:
        "https://[invalid?signature=synthetic-url-parse-marker",
    }),
    {
      fetch: async () => {
        assert.fail("invalid URL must not reach fetch");
      },
      stdout: (line) => stdout.push(line),
      stderr: (line) => stderr.push(line),
    },
  );
  assert.equal(code, 1);
  assert.equal(stdout.length, 0);
  const output = stderr.join("\n");
  assert.equal(output.includes("synthetic-url-parse-marker"), false);
  assert.equal(output.includes("synthetic-secret-key"), false);
  assert.match(output, /live provider test:/);
});

test("live provider test rejects malformed success responses for every provider kind", async (t) => {
  const cases = [
    ["openai-responses", {}],
    ["openai-compatible", {}],
    ["anthropic", {}],
    ["openai-image", { data: [{}] }],
  ];
  for (const [kind, response] of cases) {
    await t.test(kind, async () => {
      const stdout = [];
      const stderr = [];
      const code = await main(liveEnv({ MODER_LIVE_PROVIDER_KIND: kind }), {
        fetch: async () => ({
          ok: true,
          status: 200,
          text: async () => JSON.stringify(response),
        }),
        stdout: (line) => stdout.push(line),
        stderr: (line) => stderr.push(line),
      });
      assert.equal(code, 1);
      assert.equal(stdout.length, 0);
      const output = stderr.join("\n");
      assert.match(output, /unexpected response shape/);
      assert.equal(output.includes("synthetic-secret-key"), false);
    });
  }
});

test("live provider test rejects failed or empty completions on HTTP 200", async (t) => {
  const cases = [
    ["openai-responses status failed", "openai-responses", { id: "resp_1", status: "failed", output_text: "OK" }],
    ["openai-responses status incomplete", "openai-responses", { id: "resp_1", status: "incomplete", output_text: "OK" }],
    ["openai-responses empty output", "openai-responses", { id: "resp_1", status: "completed", output_text: "   ", output: [] }],
    ["openai-responses explicit error", "openai-responses", { id: "resp_1", error: { message: "upstream failed" }, output_text: "OK" }],
    ["openai-compatible empty choices", "openai-compatible", { id: "chatcmpl_1", choices: [] }],
    ["openai-compatible empty message", "openai-compatible", { id: "chatcmpl_1", choices: [{ message: { role: "assistant", content: "" } }] }],
    ["openai-compatible failed finish reason", "openai-compatible", { id: "chatcmpl_1", choices: [{ message: { role: "assistant", content: "OK" }, finish_reason: "error" }] }],
    ["anthropic empty content", "anthropic", { id: "msg_1", content: [] }],
    ["anthropic blank text", "anthropic", { id: "msg_1", content: [{ type: "text", text: "  " }] }],
    ["anthropic incomplete stop reason", "anthropic", { id: "msg_1", content: [{ type: "text", text: "OK" }], stop_reason: "incomplete" }],
    ["anthropic explicit error", "anthropic", { id: "msg_1", error: { message: "upstream failed" }, content: [{ type: "text", text: "OK" }] }],
    ["openai-image empty data", "openai-image", { data: [], status: "failed" }],
  ];
  for (const [label, kind, response] of cases) {
    await t.test(label, async () => {
      const stdout = [];
      const stderr = [];
      const code = await main(liveEnv({ MODER_LIVE_PROVIDER_KIND: kind }), {
        fetch: async () => ({
          ok: true,
          status: 200,
          text: async () => JSON.stringify(response),
        }),
        stdout: (line) => stdout.push(line),
        stderr: (line) => stderr.push(line),
      });
      assert.equal(code, 1);
      assert.equal(stdout.length, 0);
      assert.match(stderr.join("\n"), /unexpected response shape/);
      assert.equal(stderr.join("\n").includes("synthetic-secret-key"), false);
    });
  }
});

test("live provider test reports structured provider errors for every provider kind", async (t) => {
  const kinds = ["openai-responses", "openai-compatible", "anthropic", "openai-image"];
  for (const kind of kinds) {
    await t.test(kind, async () => {
      const stdout = [];
      const stderr = [];
      const code = await main(liveEnv({ MODER_LIVE_PROVIDER_KIND: kind }), {
        fetch: async () => ({
          ok: false,
          status: 401,
          text: async () =>
            JSON.stringify({
              error: {
                message: "synthetic-key failure synthetic-secret-key",
              },
            }),
        }),
        stdout: (line) => stdout.push(line),
        stderr: (line) => stderr.push(line),
      });
      assert.equal(code, 1);
      assert.equal(stdout.length, 0);
      const output = stderr.join("\n");
      assert.match(output, new RegExp(`provider ${kind} returned 401`));
      assert.match(output, /synthetic-key failure/);
      assert.equal(output.includes("synthetic-secret-key"), false);
    });
  }
});
