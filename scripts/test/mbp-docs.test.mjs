import assert from "node:assert/strict";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

import {
  buildCatalog,
  buildDeveloperReference,
  checkGenerated,
  generatedPaths,
  renderDeveloperReference,
  validateDeveloperPageSources,
  writeGenerated,
} from "../generate-mbp.mjs";

const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
);

function temporaryRoot(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

function copySources(root) {
  mkdirSync(path.join(root, "schema"), { recursive: true });
  mkdirSync(path.join(root, "fixtures", "mbp"), { recursive: true });
  mkdirSync(path.join(root, "docs", "assets"), { recursive: true });
  cpSync(
    path.join(REPOSITORY_ROOT, "schema", "mbp-v1.schema.json"),
    path.join(root, "schema", "mbp-v1.schema.json"),
  );
  for (const name of ["developers.html", "index.html"]) {
    cpSync(
      path.join(REPOSITORY_ROOT, "docs", name),
      path.join(root, "docs", name),
    );
  }
  for (const name of ["app.js", "developers.js", "playground.js", "styles.css"]) {
    cpSync(
      path.join(REPOSITORY_ROOT, "docs", "assets", name),
      path.join(root, "docs", "assets", name),
    );
  }
  for (const name of [
    "config.json",
    "envelopes.json",
    "errors.json",
    "events.json",
    "goal.json",
    "initialize.json",
    "media.json",
    "reverse-requests.json",
    "server.json",
    "session.json",
    "turn.json",
    "workflow.json",
  ]) {
    cpSync(
      path.join(REPOSITORY_ROOT, "fixtures", "mbp", name),
      path.join(root, "fixtures", "mbp", name),
    );
  }
}

test("developer reference is a complete deterministic projection of the MBP catalog", () => {
  const catalog = buildCatalog(REPOSITORY_ROOT);
  const first = buildDeveloperReference(catalog);
  const second = buildDeveloperReference(catalog);

  assert.equal(renderDeveloperReference(first), renderDeveloperReference(second));
  assert.equal(first.protocolVersion, "mbp/1");
  assert.equal(first.source.catalogPath, "schema/mbp-catalog.json");
  assert.equal(first.methods.length, catalog.methods.length);
  assert.equal(first.events.length, catalog.events.length);
  assert.equal(first.errors.length, catalog.errors.length);
  assert.deepEqual(
    first.methods.map((entry) => entry.name),
    catalog.methods.map((entry) => entry.name),
  );
  assert.deepEqual(
    first.events.map((entry) => entry.name),
    catalog.events.map((entry) => entry.name),
  );
  assert.deepEqual(
    first.errors.map((entry) => entry.code),
    catalog.errors.map((entry) => entry.code),
  );
  assert.ok(first.capabilities.some((entry) => entry.id === "capability-discovery"));
  assert.ok(first.quickstarts.some((entry) => entry.id === "minimal-conversation"));
  assert.ok(first.fallbacks.some((entry) => entry.id === "old-core"));
  const expectedErrorTitles = new Map([
    [-32006, "模型配置无效"],
    [-32007, "工具调用失败"],
    [-32009, "请求负载过大"],
    [-32010, "资源繁忙"],
    [-32011, "请求被 Hook 阻断"],
    [-32013, "媒体任务不存在"],
  ]);
  for (const [code, title] of expectedErrorTitles) {
    assert.equal(first.errors.find((entry) => entry.code === code)?.title, title);
  }
  for (const method of first.methods) {
    assert.ok(method.prerequisites.length > 0);
    assert.ok(method.fallback.length > 0);
    assert.ok(Array.isArray(method.errorRefs));
    assert.ok(method.constraints.length > 0);
    assert.ok(Array.isArray(method.examples));
  }
});

test("generated developer reference participates in drift checking", () => {
  const root = temporaryRoot("moder-core-mbp-docs-output-");
  try {
    copySources(root);
    writeGenerated(root);
    const paths = generatedPaths(root);
    assert.equal(existsSync(paths.reference), true);
    assert.equal(checkGenerated(root).ok, true);
    writeFileSync(
      paths.reference,
      `${readFileSync(paths.reference, { encoding: "utf8" })} `,
      { encoding: "utf8" },
    );
    const checked = checkGenerated(root);
    assert.equal(checked.ok, false);
    assert.ok(checked.stale.includes("docs/assets/mbp-reference.generated.json"));
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("developer page is offline, linked to the generated reference, and exposes fallback states", () => {
  const page = readFileSync(
    path.join(REPOSITORY_ROOT, "docs", "developers.html"),
    { encoding: "utf8" },
  );
  const script = readFileSync(
    path.join(REPOSITORY_ROOT, "docs", "assets", "developers.js"),
    { encoding: "utf8" },
  );
  assert.match(page, /assets\/developers\.js/);
  assert.match(script, /assets\/mbp-reference\.generated\.json/);
  assert.match(page, /能力地图/);
  assert.match(page, /最小对话/);
  assert.match(page, /回退/);
  assert.match(page, /<script src="assets\/app\.js" defer><\/script>/);
  assert.match(page, /<nav class="site-nav" id="site-nav"/);
  assert.match(page, /class="nav-toggle"/);
  const hero = page.match(/<section class="developer-hero">([\s\S]*?)<\/section>/)?.[1];
  assert.ok(hero);
  assert.match(hero, /<h1><span>开发者中心<\/span> <span>· MBP v1<\/span><\/h1>/);
  assert.doesNotMatch(hero, /class="eyebrow"/);
  assert.doesNotMatch(page, /class="eyebrow"/);
  for (const title of ["能力地图", "无密钥最小路径", "离线协议演练", "API 参考", "回退与兼容"]) {
    assert.match(page, new RegExp(`<h2>${title}</h2>`));
  }
  assert.doesNotMatch(page, /https?:\/\//);
  const referenceUrlMatch = script.match(/const referenceUrl = "([^"]+)";/);
  assert.ok(referenceUrlMatch);
  assert.match(referenceUrlMatch[1], /^assets\/[A-Za-z0-9._-]+\.json$/);
  assert.match(script, /fetch\(localReferenceUrl\(referenceUrl\),/);
  assert.match(script, /const fixtureHref = \(fixture\) =>/);
  assert.match(script, /return `\.\.\/fixtures\/mbp\/\$\{encodeURIComponent\(fixture\)\}`;/);
  assert.doesNotMatch(script, /\bfetch\s*\(\s*["'`](?!assets\/mbp-reference\.generated\.json)/);
  assert.doesNotMatch(script, /\b(?:child_process|exec|spawn|shell)\b/i);
  assert.doesNotMatch(script, /\b(?:apiKey|Authorization|Bearer)\b/);
  assert.match(script, /加载失败/);
  assert.match(script, /没有匹配结果/);
  assert.match(script, /错误引用/);
  assert.match(script, /错误样例/);
  assert.match(script, /约束/);
  assert.doesNotThrow(() => validateDeveloperPageSources(REPOSITORY_ROOT));
  for (const url of [...page.matchAll(/\b(?:src|href)="([^"]+)"/g)].map((match) => match[1])) {
    assert.doesNotMatch(url, /^(?:[A-Za-z][A-Za-z0-9+.-]*:|\/\/|\/)/);
    assert.doesNotMatch(url, /(?:^|\/)\.\.(?:\/|$)/);
  }
  const reference = JSON.parse(
    readFileSync(path.join(REPOSITORY_ROOT, "docs", "assets", "mbp-reference.generated.json"), {
      encoding: "utf8",
    }),
  );
  for (const example of reference.methods.concat(reference.events).flatMap((entry) => entry.examples || [])) {
    assert.equal(
      existsSync(path.join(REPOSITORY_ROOT, "fixtures", "mbp", example.fixture)),
      true,
      `fixture target is missing: ${example.fixture}`,
    );
  }
  assert.throws(
    () =>
      validateDeveloperPageSources(REPOSITORY_ROOT, {
        page: page.replace("assets/developers.js", "//evil.example/developers.js"),
      }),
    /unsafe asset URL|missing asset/,
  );
  assert.throws(
    () =>
      validateDeveloperPageSources(REPOSITORY_ROOT, {
        script: script.replace(
          'const referenceUrl = "assets/mbp-reference.generated.json";',
          'const referenceUrl = "//evil.example/reference.json";',
        ),
      }),
    /local generated JSON asset/,
  );
  assert.throws(
    () =>
      validateDeveloperPageSources(REPOSITORY_ROOT, {
        script: script.replace(
          'const referenceUrl = "assets/mbp-reference.generated.json";',
          'const referenceUrl = "assets/missing-reference.json";',
        ),
      }),
    /point to the generated reference/,
  );
  assert.throws(
    () =>
      validateDeveloperPageSources(REPOSITORY_ROOT, {
        script: script.replace(
          "return value;",
          'return new URL(value, "https://evil.example").href;',
        ),
      }),
    /helper must return the local reference URL/,
  );
  assert.throws(
    () =>
      validateDeveloperPageSources(REPOSITORY_ROOT, {
        script: script.replace(
          String.raw`if (!/^[A-Za-z0-9._-]+\.json$/.test(fixture))`,
          "if (!/.*/.test(fixture))",
        ),
      }),
    /fixture filename guard is missing/,
  );
});

test("developer entry is reachable from the public documentation home", () => {
  const page = readFileSync(path.join(REPOSITORY_ROOT, "docs", "index.html"), {
    encoding: "utf8",
  });
  const readme = readFileSync(path.join(REPOSITORY_ROOT, "README.md"), {
    encoding: "utf8",
  });
  assert.match(page, /developers\.html/);
  const nav = page.match(/<nav\b[^>]*\bid="site-nav"[^>]*>([\s\S]*?)<\/nav>/)?.[1];
  assert.ok(nav);
  const links = [...nav.matchAll(/<a href="([^"]+)"/g)].map(([, href]) => href);
  assert.equal(links.filter((href) => href === "developers.html").length, 1);
  assert.equal(links.at(-1), "developers.html");
  assert.match(readme, /developers\.html|开发者中心/);
  assert.match(readme, /\]\(docs\/mbp-sdk-playground\.md\)/);
  assert.equal(
    existsSync(path.join(REPOSITORY_ROOT, "docs", "mbp-sdk-playground.md")),
    true,
  );
});

test("home install guides keep all platforms and do not inherit developer card layout", () => {
  const page = readFileSync(path.join(REPOSITORY_ROOT, "docs", "index.html"), "utf8");
  const styles = readFileSync(path.join(REPOSITORY_ROOT, "docs", "assets", "styles.css"), "utf8");
  const section = page.match(/<section\b[^>]*\bid="quickstart"[^>]*>([\s\S]*?)<\/section>/)?.[1];
  assert.ok(section);
  assert.match(section, /class="install-grid"/);
  assert.doesNotMatch(section, /class="quickstart-grid"/);
  assert.doesNotMatch(styles, /(?:^|\n)\s*\.step-index\s*\{/);
  for (const [platform, archiveSuffix] of [["win", "win32-x64"], ["linux", "linux-x64"], ["macos", "darwin-arm64"]]) {
    const panel = section.match(new RegExp(`data-panel="${platform}"[^>]*>([\\s\\S]*?)<\\/pre>`))?.[1];
    assert.ok(panel, platform);
    assert.match(panel, new RegExp(`href="[^"]*-${archiveSuffix}\\.tar\\.gz"`));
    assert.match(panel, new RegExp(`data-copy-target="copy-${platform}"[\\s\\S]*<pre id="copy-${platform}"`));
    assert.match(panel, /\bversion\n[^\n]*\bdoctor --offline\n[^\n]*\bserve --stdio/);
  }
});

test("developer guide shows a coherent Host request sequence before the reference", () => {
  const page = readFileSync(path.join(REPOSITORY_ROOT, "docs", "developers.html"), "utf8");
  const guide = page.match(/<section\b[^>]*\bid="quickstarts"[^>]*>([\s\S]*?)<\/section>/)?.[1];
  assert.ok(guide);
  assert.ok(page.indexOf('id="quickstarts"') < page.indexOf('id="reference"'));
  const requests = [...guide.matchAll(/<pre\b[^>]*\bdata-copy\b[^>]*><code>([\s\S]+?)<\/code><\/pre>/g)]
    .flatMap(([, frames]) => frames.trim().split("\n").map((frame) => JSON.parse(frame)));
  assert.deepEqual(requests.map(({ method }) => method), [
    "initialize", "server/info", "workspace/configure", "config/providers/set", "session/create", "turn/start",
  ]);
  assert.equal(new Set(requests.map(({ id }) => id)).size, requests.length);
  assert.deepEqual(requests[0].params, { protocolVersion: "mbp/1" });
  const [, , workspace, config, session, turn] = requests;
  const [provider] = config.params.providers;
  assert.equal(provider.apiKey, "HOST_SECRET");
  assert.equal(workspace.params.workspaceId, session.params.workspaceId);
  assert.deepEqual(session.params.model, { providerId: provider.id, modelId: provider.models[0].id });
  assert.equal(turn.params.sessionId, session.params.sessionId);
  assert.ok(turn.params.input.text);
});

test("shared documentation controls keep touch targets and focus affordances", () => {
  const styles = readFileSync(
    path.join(REPOSITORY_ROOT, "docs", "assets", "styles.css"),
    { encoding: "utf8" },
  );
  for (const selector of [
    ".site-nav a", ".brand", ".version-link", ".btn", ".copy-button", ".tab",
    ".reference-item", ".select-field select",
  ]) {
    assert.match(
      styles,
      new RegExp(`^${RegExp.escape(selector)} \\{[^{}]*\\bmin-height: 44px;`, "m"),
      `${selector} must have its own touch height declaration`,
    );
  }
  assert.match(styles, /^\.icon-button,\s*\.nav-toggle \{[^{}]*\bwidth: 44px;[^{}]*\bheight: 44px;/m);
  assert.match(styles, /^:focus-visible \{[^{}]*\boutline: 2px solid var\(--accent\);/m);
});

test("developer page switches the saved theme once per click", () => {
  const page = readFileSync(path.join(REPOSITORY_ROOT, "docs", "developers.html"), "utf8");
  const storage = new Map([["moder-theme", "dark"]]);
  const openPage = () => {
    const root = { dataset: {} };
    const button = new EventTarget();
    const attributes = new Map();
    button.setAttribute = (name, value) => attributes.set(name, value);
    const context = vm.createContext({
      document: {
        documentElement: root,
        querySelector: () => null,
        querySelectorAll: (selector) => selector === "[data-theme-toggle]" ? [button] : [],
        getElementById: (id) => id === "site-nav" ? null : Object.assign(new EventTarget(), {
          classList: { toggle() {} },
        }),
        createElement: () => ({ setAttribute() {} }),
        body: { appendChild() {} },
      },
      window: { addEventListener() {}, matchMedia: () => ({ matches: true }) },
      localStorage: {
        getItem: (key) => storage.get(key),
        setItem: (key, value) => storage.set(key, value),
      },
      fetch: async () => ({ ok: false, status: 503 }),
    });
    for (const [, asset] of page.matchAll(/<script src="(assets\/(?:app|developers)\.js)" defer><\/script>/g)) {
      vm.runInContext(readFileSync(path.join(REPOSITORY_ROOT, "docs", asset), "utf8"), context);
    }
    return { root, button, attributes };
  };
  const first = openPage();
  assert.equal(first.root.dataset.theme, "dark");
  first.button.dispatchEvent(new Event("click"));
  assert.equal(first.root.dataset.theme, "light");
  assert.equal(storage.get("moder-theme"), "light");
  assert.equal(first.attributes.get("aria-label"), "切换到深色主题");

  const reopened = openPage();
  assert.equal(reopened.root.dataset.theme, "light");
  assert.equal(reopened.attributes.get("aria-label"), "切换到深色主题");
  reopened.button.dispatchEvent(new Event("click"));
  assert.equal(reopened.root.dataset.theme, "dark");
  assert.equal(storage.get("moder-theme"), "dark");
});
