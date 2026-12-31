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
const DEVELOPER_REFERENCE = JSON.parse(
  readFileSync(
    path.join(REPOSITORY_ROOT, "docs", "assets", "mbp-reference.generated.json"),
    { encoding: "utf8" },
  ),
);
const DEVELOPER_SCRIPT = readFileSync(
  path.join(REPOSITORY_ROOT, "docs", "assets", "developers.js"),
  { encoding: "utf8" },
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

const HTML_ENTITIES = new Map([
  ["&amp;", "&"],
  ["&lt;", "<"],
  ["&gt;", ">"],
  ["&quot;", '"'],
  ["&#39;", "'"],
]);

function decodeHtml(value) {
  return String(value).replace(/&(?:amp|lt|gt|quot|#39);/g, (entity) => HTML_ENTITIES.get(entity));
}

function normalizeEvent(event) {
  if (!event.target) {
    event.target = null;
  }
  if (typeof event.preventDefault !== "function") {
    event.preventDefault = () => {
      event.defaultPrevented = true;
    };
  }
  return event;
}

function createDeveloperButton(attributes, owner) {
  const classes = new Set(String(attributes.get("class") || "").split(/\s+/).filter(Boolean));
  const dataset = {};
  for (const [name, value] of attributes) {
    if (name.startsWith("data-")) {
      const property = name
        .slice(5)
        .replace(/-([a-z])/g, (_, letter) => letter.toUpperCase());
      dataset[property] = value;
    }
  }
  const button = {
    tagName: "BUTTON",
    dataset,
    focused: false,
    classList: {
      contains: (name) => classes.has(name),
      toggle: (name, force) => {
        const active = force === undefined ? !classes.has(name) : Boolean(force);
        if (active) {
          classes.add(name);
        } else {
          classes.delete(name);
        }
        return active;
      },
    },
    setAttribute: (name, value) => {
      attributes.set(name, String(value));
    },
    removeAttribute: (name) => {
      attributes.delete(name);
    },
    getAttribute: (name) => (attributes.has(name) ? attributes.get(name) : null),
    closest: (selector) => {
      if (selector === "[data-reference-key]" && dataset.referenceKey) {
        return button;
      }
      if (selector === "[data-capability-entry]" && dataset.capabilityEntry) {
        return button;
      }
      return null;
    },
    focus: () => {
      button.focused = true;
      owner.ownerDocument.activeElement = button;
    },
    click: () => {
      owner.dispatchEvent({ type: "click", target: button });
    },
  };
  return button;
}

function createDeveloperHarness(fetchImpl) {
  const elements = new Map();
  const documentListeners = new Map();
  const fetchCalls = [];
  const document = {
    activeElement: null,
    addEventListener: (type, listener) => {
      const listeners = documentListeners.get(type) || [];
      listeners.push(listener);
      documentListeners.set(type, listeners);
    },
    dispatchEvent: (rawEvent) => {
      const event = normalizeEvent(rawEvent);
      for (const listener of documentListeners.get(event.type) || []) {
        listener(event);
      }
      return !event.defaultPrevented;
    },
  };
  const createElement = (id) => {
    const listeners = new Map();
    const classes = new Set();
    const element = {
      id,
      tagName: id === "reference-kind" ? "SELECT" : id === "reference-search" ? "INPUT" : "DIV",
      value: id === "reference-kind" ? "all" : "",
      textContent: "",
      _innerHTML: "",
      scrollTop: 0,
      focused: false,
      selected: false,
      selectCalls: 0,
      scrollIntoViewCalls: [],
      buttons: [],
      ownerDocument: document,
      classList: {
        contains: (name) => classes.has(name),
        add: (name) => classes.add(name),
        remove: (name) => classes.delete(name),
        toggle: (name, force) => {
          const active = force === undefined ? !classes.has(name) : Boolean(force);
          if (active) {
            classes.add(name);
          } else {
            classes.delete(name);
          }
          return active;
        },
      },
      addEventListener: (type, listener) => {
        const entries = listeners.get(type) || [];
        entries.push(listener);
        listeners.set(type, entries);
      },
      dispatchEvent: (rawEvent) => {
        const event = normalizeEvent(rawEvent);
        if (!event.target || event.target === document) {
          event.target = element;
        }
        for (const listener of listeners.get(event.type) || []) {
          listener(event);
        }
        return !event.defaultPrevented;
      },
      focus: () => {
        element.focused = true;
        document.activeElement = element;
      },
      select: () => {
        element.selectCalls += 1;
      },
      querySelectorAll: (selector) => {
        if (selector === "[data-reference-key]") {
          return element.buttons.filter((button) => button.dataset.referenceKey);
        }
        if (selector === "[data-capability-entry]") {
          return element.buttons.filter((button) => button.dataset.capabilityEntry);
        }
        return [];
      },
      scrollIntoView: (options) => {
        element.scrollIntoViewCalls.push(options ?? null);
      },
    };
    const innerHtml = {
      get: () => element._innerHTML,
      set: (value) => {
        element._innerHTML = String(value);
        element.buttons = [];
        if (id !== "reference-list" && id !== "capability-list") {
          return;
        }
        for (const match of element._innerHTML.matchAll(/<button\b([^>]*)>([\s\S]*?)<\/button>/g)) {
          const attributes = new Map();
          for (const attribute of match[1].matchAll(/([A-Za-z0-9_-]+)="([^"]*)"/g)) {
            attributes.set(attribute[1], decodeHtml(attribute[2]));
          }
          element.buttons.push(createDeveloperButton(attributes, element));
        }
      },
    };
    Object.defineProperty(element, "innerHTML", innerHtml);
    return element;
  };
  for (const id of [
    "reference-list",
    "reference-detail",
    "reference-search",
    "reference-kind",
    "reference-status",
    "reference-meta",
    "capability-list",
    "quickstart-list",
    "fallback-list",
    "reference",
  ]) {
    elements.set(id, createElement(id));
  }
  document.getElementById = (id) => elements.get(id) || null;
  const context = vm.createContext({
    document,
    console: { log() {}, warn() {}, error() {} },
    fetch: async (url, options) => {
      fetchCalls.push({ url, options });
      return fetchImpl(url, options);
    },
  });
  vm.runInContext(DEVELOPER_SCRIPT, context);
  return {
    document,
    fetchCalls,
    ready: new Promise((resolve, reject) => {
      let settled = false;
      const poll = () => {
        const state = elements.get("reference-status").textContent;
        if (state === "没有匹配结果" || state === "加载失败" || /^显示 \d+ 个协议条目$/.test(state)) {
          settled = true;
          resolve();
          return;
        }
        if (!settled) {
          setTimeout(poll, 1);
        }
      };
      setTimeout(() => {
        if (!settled) {
          reject(new Error("developer reference script did not finish rendering"));
        }
      }, 1000);
      poll();
    }),
    byId: (id) => elements.get(id),
  };
}

function tableRows(markup) {
  return [...markup.matchAll(/<tbody>([\s\S]*?)<\/tbody>/g)].map(([, body]) =>
    [...body.matchAll(/<tr>([\s\S]*?)<\/tr>/g)].map(([, row]) =>
      [...row.matchAll(/<td>([\s\S]*?)<\/td>/g)].map(([, cell]) =>
        decodeHtml(cell.replace(/<[^>]+>/g, "")).trim(),
      ),
    ),
  );
}

function completeSchema(markup) {
  const schemas = completeSchemas(markup);
  assert.ok(schemas[0], "complete JSON Schema disclosure is missing");
  return schemas[0];
}

function completeSchemas(markup) {
  return [
    ...markup.matchAll(
      /<details class="inline-details">[\s\S]*?<pre\b[^>]*><code>([\s\S]*?)<\/code><\/pre>/g,
    ),
  ].map((block) => JSON.parse(decodeHtml(block[1])));
}

function collectSchemaFields(node, defs, seen = new Set()) {
  const fields = new Map();
  const required = new Set();
  if (!node || typeof node !== "object") {
    return { fields, required };
  }
  if (typeof node.$ref === "string") {
    const name = node.$ref.slice("#/$defs/".length);
    if (!seen.has(name)) {
      const resolved = collectSchemaFields(defs[name], defs, new Set([...seen, name]));
      resolved.fields.forEach((definition, field) => fields.set(field, definition));
      resolved.required.forEach((field) => required.add(field));
    }
  }
  (Array.isArray(node.required) ? node.required : []).forEach((field) => required.add(field));
  Object.entries(node.properties || {}).forEach(([field, definition]) => {
    fields.set(field, definition);
  });
  (Array.isArray(node.allOf) ? node.allOf : []).forEach((branch) => {
    const collected = collectSchemaFields(branch, defs, seen);
    collected.fields.forEach((definition, field) => fields.set(field, definition));
    collected.required.forEach((field) => required.add(field));
  });
  return { fields, required };
}

function fixtureSample(markup) {
  const block = markup.match(
    /<h4>fixture 样例<\/h4>[\s\S]*?<pre\b[^>]*><code>([\s\S]*?)<\/code><\/pre>/,
  );
  assert.ok(block, "fixture sample code block is missing");
  return JSON.parse(decodeHtml(block[1]));
}

function selectEntry(harness, key, query) {
  const search = harness.byId("reference-search");
  const list = harness.byId("reference-list");
  search.value = query;
  search.dispatchEvent({ type: "input" });
  const button = list
    .querySelectorAll("[data-reference-key]")
    .find((entry) => entry.dataset.referenceKey === key);
  assert.ok(button, `entry ${key} is missing from query ${JSON.stringify(query)}`);
  button.click();
  const current = list
    .querySelectorAll("[data-reference-key]")
    .find((entry) => entry.getAttribute("aria-current") === "true");
  assert.equal(current?.dataset.referenceKey, key);
  return harness.byId("reference-detail").innerHTML;
}

test("developer reference is a complete deterministic projection of the MBP catalog", () => {
  const catalog = buildCatalog(REPOSITORY_ROOT);
  const first = buildDeveloperReference(catalog);
  const second = buildDeveloperReference(catalog);
  const protocolSchema = JSON.parse(
    readFileSync(path.join(REPOSITORY_ROOT, "schema", "mbp-v1.schema.json"), { encoding: "utf8" }),
  );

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
    const canonical = protocolSchema.$defs.method.oneOf.find((branch) => {
      const methodNode = branch.properties?.method;
      return methodNode?.const === method.name || methodNode?.enum?.includes(method.name);
    }).properties;
    for (const [label, canonicalNode, shownSchema] of [
      ["params", canonical.params, method.paramsSchema],
      ["result", canonical.result, method.resultSchema],
    ]) {
      const expected = collectSchemaFields(canonicalNode, protocolSchema.$defs);
      const actual = collectSchemaFields(shownSchema, protocolSchema.$defs);
      assert.deepEqual(
        [...actual.fields.keys()].sort(),
        [...expected.fields.keys()].sort(),
        `${method.name} ${label} fields`,
      );
      assert.deepEqual(
        [...actual.required].sort(),
        [...expected.required].sort(),
        `${method.name} ${label} required fields`,
      );
    }
  }
  for (const event of first.events) {
    const canonical = protocolSchema.$defs.notification.allOf.find(
      (branch) => branch.if?.properties?.method?.const === event.name,
    ).then.properties.params;
    const expected = collectSchemaFields(canonical, protocolSchema.$defs);
    const actual = collectSchemaFields(event.paramsSchema, protocolSchema.$defs);
    assert.deepEqual([...actual.fields.keys()].sort(), [...expected.fields.keys()].sort(), `${event.name} fields`);
    assert.deepEqual([...actual.required].sort(), [...expected.required].sort(), `${event.name} required fields`);
  }
  assert.deepEqual(
    first.methods.find((method) => method.name === "turn/interrupt").resultSchema,
    protocolSchema.$defs.method.oneOf.find(
      (branch) => branch.properties?.method?.const === "turn/interrupt",
    ).properties.result,
  );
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

test("developer reference preserves public constraints and closes schema references", () => {
  const protocolSchema = JSON.parse(
    readFileSync(path.join(REPOSITORY_ROOT, "schema", "mbp-v1.schema.json"), { encoding: "utf8" }),
  );
  const reference = buildDeveloperReference(buildCatalog(REPOSITORY_ROOT));
  const usage = reference.events.find((event) => event.name === "usage/updated");
  assert.ok(usage);
  const usageBranch = usage.paramsSchema.allOf.find((branch) => branch.dependentRequired);
  assert.deepEqual(usageBranch?.dependentRequired, { turnId: ["turnUsage"] });

  const providers = reference.methods.find((method) => method.name === "config/providers/set");
  const mediaModels =
    providers.paramsSchema.properties.providers.items.properties.mediaModels.items.properties;
  assert.equal(mediaModels.kinds.uniqueItems, true);
  assert.equal(mediaModels.kinds.minItems, 1);
  assert.deepEqual(mediaModels.id, {
    maxLength: 128,
    allOf: [protocolSchema.$defs.nonBlank],
  });
  const option = mediaModels.optionsSchema.additionalProperties;
  assert.equal(option.$ref, undefined);
  assert.deepEqual(option.required, ["type"]);
  assert.deepEqual(option.properties.type.enum, ["string", "integer", "boolean"]);
  assert.deepEqual(option.properties.minLength, { type: "integer", minimum: 0 });
  assert.equal(option.properties.description.maxLength, 512);
  assert.equal(option.additionalProperties, false);
  assert.equal(mediaModels.optionsSchema.maxProperties, 16);

  const unresolved = [];
  const visit = (node, at) => {
    if (Array.isArray(node)) {
      node.forEach((child, index) => visit(child, `${at}[${index}]`));
      return;
    }
    if (!node || typeof node !== "object") {
      return;
    }
    if (Object.prototype.hasOwnProperty.call(node, "$ref")) {
      unresolved.push(`${at}=${node.$ref}`);
    }
    for (const [key, child] of Object.entries(node)) {
      visit(child, `${at}.${key}`);
    }
  };
  for (const method of reference.methods) {
    visit(method.paramsSchema, `${method.name}.paramsSchema`);
    visit(method.resultSchema, `${method.name}.resultSchema`);
  }
  for (const event of reference.events) {
    visit(event.paramsSchema, `${event.name}.paramsSchema`);
  }
  for (const [name, schema] of Object.entries(reference.frameSchemas)) {
    visit(schema, `frameSchemas.${name}`);
  }
  assert.deepEqual(unresolved, []);
  assert.deepEqual(reference.frameSchemas.request.properties.result, false);
  assert.deepEqual(reference.frameSchemas.request.properties.error, false);
  assert.deepEqual(reference.frameSchemas.notification.properties.id, false);
  assert.deepEqual(reference.frameSchemas.notification.properties.result, false);
  assert.equal(reference.frameSchemas.response.properties.method, false);
  assert.equal(reference.frameSchemas.response.properties.params, false);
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

test("developer guide uses a compact documentation layout with queryable schema details", () => {
  const page = readFileSync(
    path.join(REPOSITORY_ROOT, "docs", "developers.html"),
    { encoding: "utf8" },
  );
  const script = readFileSync(
    path.join(REPOSITORY_ROOT, "docs", "assets", "developers.js"),
    { encoding: "utf8" },
  );
  const styles = readFileSync(
    path.join(REPOSITORY_ROOT, "docs", "assets", "styles.css"),
    { encoding: "utf8" },
  );
  const sidebar = page.match(/<aside class="dev-sidebar"[\s\S]*?<\/aside>/)?.[0];
  assert.ok(sidebar, "documentation layout must expose a page directory");
  const tocTargets = [...sidebar.matchAll(/href="#([^"]+)"/g)].map(([, target]) => target);
  for (const target of ["quickstarts", "reference", "capabilities", "playground", "fallbacks"]) {
    assert.ok(tocTargets.includes(target), `page directory is missing #${target}`);
    assert.match(page, new RegExp(`\\bid="${target}"`));
  }
  assert.match(page, /class="[^"]*\bdev-layout\b[^"]*"/);
  assert.equal((page.match(/class="integration-step"/g) || []).length, 4);
  for (const legacy of ["developer-callout", "developer-card", "quickstart-card", "quickstart-grid", "developer-grid"]) {
    assert.doesNotMatch(page, new RegExp(`class="(?:[^"]*\\s)?${legacy}(?:\\s[^"]*)?"`));
    assert.doesNotMatch(styles, new RegExp(`^\\.${legacy}\\b`, "m"));
  }
  const heroRule = styles.match(/^\.developer-hero\s*\{([^}]*)\}/m)?.[1];
  assert.ok(heroRule, "developer hero style is missing");
  assert.doesNotMatch(heroRule, /gradient|5\.5rem/);
  assert.match(styles, /^\.dev-layout\s*\{[^}]*display:\s*grid;/m);
  assert.match(styles, /^\.doc-fold summary\s*\{[^}]*min-height:\s*44px;/m);
  assert.match(script, /Schema 字段/);
  assert.match(script, /完整 JSON Schema/);
  assert.match(script, /fixture 样例/);
  assert.match(script, /entry\.paramsSchema/);
  assert.match(script, /entry\.resultSchema/);
  assert.match(script, /frame: firstExample\.frame/);
  assert.match(script, /list\.addEventListener\("click"/);
  assert.match(script, /event\.key === "\/"/);
  assert.match(script, /event\.key === "Escape"/);
  assert.match(script, /ArrowDown/);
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
  const mobileRules = styles.match(
    /@media \(max-width: 900px\) \{([\s\S]*?)\n\}\n\n@media \(max-width: 760px\)/,
  )?.[1];
  assert.ok(mobileRules, "mobile navigation breakpoint is missing");
  const mobileNavRule = mobileRules.match(/^\s*\.site-nav \{([^}]*)\}/m)?.[1];
  assert.match(mobileNavRule, /\bmax-height: calc\(100dvh - 65px\);/);
  assert.match(mobileNavRule, /\boverflow-y: auto;/);
  assert.match(mobileNavRule, /\boverscroll-behavior: contain;/);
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

test("developer reference script renders, filters, selects, and navigates by keyboard", async () => {
  const harness = createDeveloperHarness(async () => ({
    ok: true,
    status: 200,
    json: async () => JSON.parse(JSON.stringify(DEVELOPER_REFERENCE)),
  }));
  await harness.ready;

  const list = harness.byId("reference-list");
  const detail = harness.byId("reference-detail");
  const search = harness.byId("reference-search");
  const kind = harness.byId("reference-kind");
  const status = harness.byId("reference-status");
  const meta = harness.byId("reference-meta");
  const totalEntries =
    DEVELOPER_REFERENCE.methods.length + DEVELOPER_REFERENCE.events.length + DEVELOPER_REFERENCE.errors.length;
  const entries = new Map([
    ...DEVELOPER_REFERENCE.methods.map((entry) => [`method:${entry.name}`, entry]),
    ...DEVELOPER_REFERENCE.events.map((entry) => [`event:${entry.name}`, entry]),
    ...DEVELOPER_REFERENCE.errors.map((entry) => [`error:${entry.code}`, entry]),
  ]);

  assert.equal(harness.fetchCalls.length, 1);
  assert.equal(harness.fetchCalls[0].url, "assets/mbp-reference.generated.json");
  assert.equal(harness.fetchCalls[0].options.cache, "no-store");
  assert.match(meta.textContent, /^mbp\/1 · 目录 v\d+/);
  assert.ok(meta.textContent.includes(`${DEVELOPER_REFERENCE.methods.length} 个方法`));
  assert.equal(
    (harness.byId("capability-list").innerHTML.match(/<details class="doc-fold">/g) || []).length,
    DEVELOPER_REFERENCE.capabilities.length,
  );
  assert.equal(
    (harness.byId("quickstart-list").innerHTML.match(/<details class="doc-fold">/g) || []).length,
    DEVELOPER_REFERENCE.quickstarts.length,
  );
  assert.equal(
    (harness.byId("fallback-list").innerHTML.match(/<details class="doc-fold">/g) || []).length,
    DEVELOPER_REFERENCE.fallbacks.length,
  );
  assert.equal(status.textContent, `显示 ${totalEntries} 个协议条目`);
  assert.equal(status.classList.contains("is-error"), false);

  const initialButtons = list.querySelectorAll("[data-reference-key]");
  assert.equal(initialButtons.length, totalEntries);
  assert.equal(initialButtons.filter((button) => button.getAttribute("aria-current") === "true").length, 1);
  assert.equal(initialButtons[0].dataset.referenceKey, "method:capabilities/get");
  assert.equal(initialButtons[0].getAttribute("aria-current"), "true");
  assert.ok(detail.innerHTML.includes(entries.get("method:capabilities/get").title));

  const secondButton = initialButtons[1];
  secondButton.click();
  assert.equal(secondButton.getAttribute("aria-current"), "true");
  assert.equal(initialButtons[0].getAttribute("aria-current"), null);
  assert.equal(secondButton.classList.contains("is-active"), true);
  assert.ok(detail.innerHTML.includes(entries.get(secondButton.dataset.referenceKey).title));

  const slashEvent = {
    type: "keydown",
    key: "/",
    target: { tagName: "BODY", isContentEditable: false },
    defaultPrevented: false,
  };
  harness.document.dispatchEvent(slashEvent);
  assert.equal(harness.document.activeElement, search);
  assert.equal(search.focused, true);
  assert.equal(search.selectCalls, 1);
  assert.equal(slashEvent.defaultPrevented, true);
  harness.document.dispatchEvent({
    type: "keydown",
    key: "/",
    target: { tagName: "INPUT", isContentEditable: false },
  });
  assert.equal(search.selectCalls, 1);

  search.value = "session/setModel";
  search.dispatchEvent({ type: "input" });
  const filtered = list.querySelectorAll("[data-reference-key]");
  assert.ok(filtered.length >= 1 && filtered.length < totalEntries);
  assert.ok(filtered.some((button) => button.dataset.referenceKey === "method:session/setModel"));
  const setModelButton = filtered.find((button) => button.dataset.referenceKey === "method:session/setModel");
  setModelButton.click();
  assert.equal(
    list
      .querySelectorAll("[data-reference-key]")
      .find((button) => button.getAttribute("aria-current") === "true")?.dataset.referenceKey,
    "method:session/setModel",
  );
  assert.ok(detail.innerHTML.includes(entries.get("method:session/setModel").title));

  search.dispatchEvent({ type: "keydown", key: "Escape" });
  assert.equal(search.value, "");
  assert.equal(list.querySelectorAll("[data-reference-key]").length, totalEntries);
  assert.equal(status.textContent, `显示 ${totalEntries} 个协议条目`);

  const allButtons = list.querySelectorAll("[data-reference-key]");
  const selectedIndex = allButtons.findIndex(
    (button) => button.dataset.referenceKey === "method:session/setModel",
  );
  assert.ok(selectedIndex >= 0);
  const nextIndex = Math.min(allButtons.length - 1, selectedIndex + 1);
  const previousIndex = Math.max(0, selectedIndex - 1);
  const downEvent = { type: "keydown", key: "ArrowDown", defaultPrevented: false };
  list.dispatchEvent(downEvent);
  assert.equal(downEvent.defaultPrevented, true);
  assert.equal(harness.document.activeElement.dataset.referenceKey, allButtons[nextIndex].dataset.referenceKey);
  assert.equal(allButtons[nextIndex].getAttribute("aria-current"), "true");
  assert.equal(allButtons[selectedIndex].getAttribute("aria-current"), null);
  assert.ok(detail.innerHTML.includes(entries.get(allButtons[nextIndex].dataset.referenceKey).title));

  list.dispatchEvent({ type: "keydown", key: "ArrowUp" });
  assert.equal(harness.document.activeElement.dataset.referenceKey, allButtons[selectedIndex].dataset.referenceKey);
  assert.equal(allButtons[selectedIndex].getAttribute("aria-current"), "true");
  assert.equal(allButtons[selectedIndex].getAttribute("aria-current"), "true");
  const boundaryButtons = list.querySelectorAll("[data-reference-key]");
  assert.equal(boundaryButtons[previousIndex].dataset.referenceKey, allButtons[previousIndex].dataset.referenceKey);

  kind.value = "errors";
  kind.dispatchEvent({ type: "change" });
  const errorButtons = list.querySelectorAll("[data-reference-key]");
  assert.equal(errorButtons.length, DEVELOPER_REFERENCE.errors.length);
  assert.ok(errorButtons.every((button) => button.dataset.referenceKey.startsWith("error:")));
  kind.value = "all";
  kind.dispatchEvent({ type: "change" });
  assert.equal(list.querySelectorAll("[data-reference-key]").length, totalEntries);

  search.value = "__no_such_protocol_entry__";
  search.dispatchEvent({ type: "input" });
  assert.equal(status.textContent, "没有匹配结果");
  assert.equal(status.classList.contains("is-error"), true);
  assert.match(list.innerHTML, /没有匹配结果/);
  assert.match(list.innerHTML, /empty-state/);
  assert.match(detail.innerHTML, /empty-state/);
  assert.equal(list.querySelectorAll("[data-reference-key]").length, 0);

  search.value = "";
  search.dispatchEvent({ type: "input" });
  assert.equal(status.textContent, `显示 ${totalEntries} 个协议条目`);
  assert.equal(status.classList.contains("is-error"), false);
  assert.equal(list.querySelectorAll("[data-reference-key]").length, totalEntries);
});

test("developer reference capability map lists every member and jumps to its reference entry", async () => {
  const harness = createDeveloperHarness(async () => ({
    ok: true,
    status: 200,
    json: async () => JSON.parse(JSON.stringify(DEVELOPER_REFERENCE)),
  }));
  await harness.ready;

  const capabilityList = harness.byId("capability-list");
  const blocks = [...capabilityList.innerHTML.matchAll(/<details class="doc-fold">([\s\S]*?)<\/details>/g)].map(
    ([, body]) => body,
  );
  assert.equal(blocks.length, DEVELOPER_REFERENCE.capabilities.length);
  let methodCount = 0;
  let eventCount = 0;
  DEVELOPER_REFERENCE.capabilities.forEach((capability, index) => {
    const block = blocks[index];
    const title = decodeHtml(block.match(/<span class="doc-fold-title">([\s\S]*?)<\/span>/)[1]);
    assert.equal(title, capability.title);
    const members = [...block.matchAll(/<button\b[^>]*data-capability-entry="([^"]*)"/g)].map(
      (match) => decodeHtml(match[1]),
    );
    const expected = [
      ...capability.methods.map((name) => `method:${name}`),
      ...capability.events.map((name) => `event:${name}`),
    ];
    assert.deepEqual(members, expected, capability.title);
    if (capability.events.length === 0) {
      assert.match(block, /不含协议事件/, capability.title);
    }
    methodCount += capability.methods.length;
    eventCount += capability.events.length;
  });
  assert.equal(methodCount, DEVELOPER_REFERENCE.methods.length);
  assert.equal(eventCount, DEVELOPER_REFERENCE.events.length);
  assert.equal(methodCount, 49);
  assert.equal(eventCount, 20);

  const buttons = capabilityList.querySelectorAll("[data-capability-entry]");
  assert.equal(buttons.length, methodCount + eventCount);
  const search = harness.byId("reference-search");
  const kind = harness.byId("reference-kind");
  const referenceList = harness.byId("reference-list");
  const detail = harness.byId("reference-detail");
  const referenceSection = harness.byId("reference");
  const expectJump = (entryKey, query) => {
    const button = buttons.find((entry) => entry.dataset.capabilityEntry === entryKey);
    assert.ok(button, entryKey);
    button.click();
    assert.equal(search.value, query, entryKey);
    assert.equal(kind.value, "all", entryKey);
    const current = referenceList
      .querySelectorAll("[data-reference-key]")
      .filter((entry) => entry.getAttribute("aria-current") === "true");
    assert.equal(current.length, 1, entryKey);
    assert.equal(current[0].dataset.referenceKey, entryKey);
    assert.equal(
      harness.document.activeElement,
      current[0],
      `${entryKey} keeps focus on its API reference entry`,
    );
    const entry = entryKey.startsWith("method:")
      ? DEVELOPER_REFERENCE.methods.find((item) => item.name === query)
      : DEVELOPER_REFERENCE.events.find((item) => item.name === query);
    assert.ok(detail.innerHTML.includes(entry.title), entryKey);
    assert.equal(referenceSection.scrollIntoViewCalls.at(-1)?.block, "start", entryKey);
  };

  kind.value = "errors";
  kind.dispatchEvent({ type: "change" });
  expectJump("method:turn/start", "turn/start");
  expectJump("event:message/delta", "message/delta");
});

test("developer reference script expands composed, empty, branch, and true schemas with fixtures", async () => {
  const harness = createDeveloperHarness(async () => ({
    ok: true,
    status: 200,
    json: async () => JSON.parse(JSON.stringify(DEVELOPER_REFERENCE)),
  }));
  await harness.ready;

  const delta = selectEntry(harness, "event:message/delta", "message/delta");
  assert.match(delta, /<h4>事件字段<\/h4>/);
  assert.match(delta, /<details class="inline-details">/);
  const deltaRows = tableRows(delta)[0];
  assert.deepEqual(
    deltaRows.map(([name, type, required]) => [name, type, required]),
    [
      ["sessionId", "string", "必填"],
      ["seq", "integer", "必填"],
      ["ts", "integer", "必填"],
      ["turnId", "string", "必填"],
      ["partId", "string", "必填"],
      ["channel", 'enum("text" | "reasoning")', "可选"],
      ["delta", "string", "必填"],
    ],
  );
  assert.ok(deltaRows[0][3].includes("minLength: 1"));
  assert.equal(completeSchema(delta).allOf.length, 2);

  const emptyStatus = selectEntry(harness, "method:mcp/status", "mcp/status");
  const emptyStatusRequest = emptyStatus.match(/<h4>请求参数<\/h4>([\s\S]*?)<\/section>/)?.[1];
  assert.ok(emptyStatusRequest);
  assert.equal(tableRows(emptyStatusRequest).length, 0);
  assert.match(emptyStatusRequest, /无参数/);
  assert.match(emptyStatusRequest, /maxProperties: 0/);
  assert.doesNotMatch(emptyStatusRequest, /组合或引用约束/);
  assert.deepEqual(tableRows(emptyStatus)[0].map(([name, , required]) => [name, required]), [
    ["statuses", "必填"],
  ]);
  assert.deepEqual(completeSchema(emptyStatus), { type: "object", maxProperties: 0 });

  const looseObject = selectEntry(harness, "method:media/edit", "media/edit");
  assert.equal(tableRows(looseObject).length, 0);
  assert.match(looseObject, /空对象：未声明固定字段/);
  assert.doesNotMatch(looseObject, /组合或引用约束/);

  const setModel = selectEntry(harness, "method:session/setModel", "session/setModel");
  assert.deepEqual(
    tableRows(setModel)[0].map(([name, , required]) => [name, required]),
    [
      ["sessionId", "必填"],
      ["providerId", "必填"],
      ["modelId", "必填"],
    ],
  );

  const invoke = selectEntry(harness, "method:host/tool/invoke", "host/tool/invoke");
  assert.deepEqual(
    tableRows(invoke)[0].map(([name]) => name),
    ["sessionId", "turnId", "callId", "tool", "input"],
  );
  const branches = [...invoke.matchAll(/<section class="schema-branch">([\s\S]*?)<\/section>/g)].map(
    ([, branch]) => branch,
  );
  assert.equal(branches.length, 2);
  assert.match(invoke, /按 <code>oneOf<\/code> 互斥分支展示/);
  assert.ok(branches[0].includes("分支 1 · 固定值 ok = true，isError = false · 必填 output"));
  assert.ok(branches[1].includes("分支 2 · 固定值 ok = false，isError = true · 必填 error"));
  const successRows = tableRows(branches[0])[0];
  assert.deepEqual(
    successRows.map(([name, , required]) => [name, required]),
    [
      ["ok", "必填"],
      ["isError", "必填"],
      ["output", "必填"],
      ["truncated", "可选"],
      ["artifactPath", "可选"],
    ],
  );
  const errorRows = tableRows(branches[1])[0];
  assert.deepEqual(
    errorRows.map(([name, , required]) => [name, required]),
    [
      ["ok", "必填"],
      ["isError", "必填"],
      ["error", "必填"],
    ],
  );

  const interrupt = selectEntry(harness, "method:turn/interrupt", "turn/interrupt");
  assert.doesNotMatch(interrupt, /无额外约束/);
  assert.equal(tableRows(interrupt).length, 2);
  assert.deepEqual(
    tableRows(interrupt)[0].map(([name, type, required]) => [name, type, required]),
    [
      ["sessionId", "string", "必填"],
      ["turnId", "string", "可选"],
    ],
  );
  assert.deepEqual(
    tableRows(interrupt)[1].map(([name, type, required]) => [name, type, required]),
    [["interrupted", "boolean", "必填"]],
  );
  const interruptSchemas = completeSchemas(interrupt);
  assert.equal(interruptSchemas.length, 2);
  assert.deepEqual(interruptSchemas[0], {
    type: "object",
    required: ["sessionId"],
    properties: {
      sessionId: { type: "string", minLength: 1 },
      turnId: { type: "string", minLength: 1 },
    },
  });
  assert.deepEqual(interruptSchemas[1], {
    type: "object",
    required: ["interrupted"],
    properties: { interrupted: { type: "boolean" } },
  });

  const serverInfo = selectEntry(harness, "method:server/info", "server/info");
  const serverInfoRows = tableRows(serverInfo).at(-1);
  assert.deepEqual(
    serverInfoRows.find(([name]) => name === "uptimeMs"),
    ["uptimeMs", "integer", "必填", "minimum: 0"],
  );
  assert.equal(serverInfoRows.find(([name]) => name === "serverInfo")?.[1], "object");

  const fixture = selectEntry(harness, "method:capabilities/list", "capabilities/list");
  const sample = fixtureSample(fixture);
  assert.equal(sample.fixture, "server.json#capabilities_list");
  assert.equal(sample.frame.method, "capabilities/list");
  assert.ok(sample.response);
  assert.ok(Array.isArray(sample.response.result.capabilities));
  assert.match(fixture, /fixture 样例/);
});

test("developer reference script reports fetch failures with an error state", async () => {
  const failures = [
    ["503", async () => ({ ok: false, status: 503 })],
    ["rejected", async () => {
      throw new Error("offline");
    }],
  ];
  for (const [name, fetchImpl] of failures) {
    const harness = createDeveloperHarness(fetchImpl);
    await harness.ready;
    const list = harness.byId("reference-list");
    const detail = harness.byId("reference-detail");
    const status = harness.byId("reference-status");
    assert.equal(harness.fetchCalls.length, 1, name);
    assert.equal(harness.fetchCalls[0].url, "assets/mbp-reference.generated.json", name);
    assert.equal(harness.byId("reference-meta").textContent, "协议快照加载失败", name);
    assert.equal(status.textContent, "加载失败", name);
    assert.equal(status.classList.contains("is-error"), true, name);
    assert.match(harness.byId("capability-list").innerHTML, /加载失败/, name);
    assert.match(harness.byId("capability-list").innerHTML, /is-error/, name);
    assert.equal(harness.byId("quickstart-list").innerHTML, "", name);
    assert.equal(harness.byId("fallback-list").innerHTML, "", name);
    assert.match(list.innerHTML, /加载失败/, name);
    assert.match(list.innerHTML, /is-error/, name);
    assert.match(detail.innerHTML, /empty-state/, name);
    assert.equal(list.querySelectorAll("[data-reference-key]").length, 0, name);
  }
});

test("developer transport ids and shared footer stay aligned with protocol and home baseline", () => {
  const page = readFileSync(path.join(REPOSITORY_ROOT, "docs", "developers.html"), "utf8");
  const styles = readFileSync(path.join(REPOSITORY_ROOT, "docs", "assets", "styles.css"), "utf8");
  assert.match(
    page,
    /持续读取 stdout 并按 <code>id<\/code> 关联响应；普通请求\/响应 <code>id<\/code> 可为整数或非空字符串，/,
  );
  assert.doesNotMatch(page, /按整数 <code>id<\/code> 关联响应/);
  assert.match(page, /<code>m-&lt;n&gt;<\/code>/);
  assert.match(
    styles,
    /^\.site-footer \{\s*padding: 2rem 0;\s*border-top: 1px solid var\(--border\);\s*\}/m,
  );
  const footerInner = styles.match(/^\.footer-inner \{([^}]*)\}/m)?.[1];
  assert.ok(footerInner, "shared footer-inner rule is missing");
  assert.match(footerInner, /color: var\(--muted\);/);
  assert.doesNotMatch(footerInner, /var\(--text-soft\)/);
  assert.match(
    styles,
    /@media \(max-width: 620px\) \{\s*\.footer-inner \{\s*align-items: stretch;\s*flex-direction: column;/,
  );
});
