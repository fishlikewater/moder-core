(() => {
  const referenceUrl = "assets/mbp-reference.generated.json";
  const list = document.getElementById("reference-list");
  const detail = document.getElementById("reference-detail");
  const search = document.getElementById("reference-search");
  const kind = document.getElementById("reference-kind");
  const status = document.getElementById("reference-status");
  const meta = document.getElementById("reference-meta");
  const capabilityList = document.getElementById("capability-list");
  const quickstartList = document.getElementById("quickstart-list");
  const fallbackList = document.getElementById("fallback-list");
  const referenceSection = document.getElementById("reference");
  let reference = null;
  let selectedKey = null;

  const escapeHtml = (value) =>
    String(value ?? "")
      .replaceAll("&", "&amp;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;")
      .replaceAll('"', "&quot;")
      .replaceAll("'", "&#39;");

  const listItems = (items) =>
    (items || []).map((item) => `<li>${escapeHtml(item)}</li>`).join("");

  const localReferenceUrl = (value) => {
    if (!/^assets\/[A-Za-z0-9._-]+\.json$/.test(value)) {
      throw new Error("reference must be a local generated asset");
    }
    return value;
  };

  const fixtureHref = (fixture) => {
    if (!/^[A-Za-z0-9._-]+\.json$/.test(fixture)) {
      return null;
    }
    return `../fixtures/mbp/${encodeURIComponent(fixture)}`;
  };

  const fixtureLinks = (examples) =>
    (examples || [])
      .map(
        (example) => {
          const fixture = String(example.fixture || "");
          const caseName = String(example.case || "");
          const label = `${fixture}#${caseName}`;
          const href = fixtureHref(fixture);
          return href
            ? `<a class="fixture-link" href="${escapeHtml(href)}" title="${escapeHtml(caseName)}">${escapeHtml(label)}</a>`
            : `<span class="fixture-link is-invalid">${escapeHtml(label)}</span>`;
        },
      )
      .join(" ");

  const setStatus = (message, error = false) => {
    status.textContent = message;
    status.classList.toggle("is-error", error);
  };

  const capabilityMembers = (title, kind, members, emptyText) => {
    const names = members || [];
    const items = names
      .map(
        (name) => `
          <li>
            <button class="capability-member" type="button" data-capability-entry="${kind}:${escapeHtml(name)}">
              <code>${escapeHtml(name)}</code>
              <span aria-hidden="true">↗</span>
            </button>
          </li>
        `,
      )
      .join("");
    return `
      <section class="capability-group">
        <h4>${title}<span class="capability-count">${names.length} 项</span></h4>
        ${items ? `<ul class="capability-members">${items}</ul>` : `<p class="capability-empty">${emptyText}</p>`}
      </section>
    `;
  };

  const renderCapabilities = () => {
    capabilityList.innerHTML = reference.capabilities
      .map(
        (capability) => `
          <details class="doc-fold">
            <summary>
              <span class="doc-fold-title">${escapeHtml(capability.title)}</span>
              <span class="doc-fold-meta">${capability.methods.length} 个方法 · ${capability.events.length} 个事件</span>
            </summary>
            <div class="doc-fold-body">
              <p>${escapeHtml(capability.description)}</p>
              ${capabilityMembers("方法", "method", capability.methods, "不含协议方法")}
              ${capabilityMembers("事件", "event", capability.events, "不含协议事件")}
              <h4>前置与约束</h4>
              <ul>${listItems(capability.prerequisites.concat(capability.constraints))}</ul>
              <p class="fallback-note"><strong>回退：</strong>${escapeHtml(capability.fallback)}</p>
            </div>
          </details>
        `,
      )
      .join("");
  };

  const renderQuickstarts = () => {
    quickstartList.innerHTML = reference.quickstarts
      .map(
        (quickstart) => `
          <details class="doc-fold">
            <summary>
              <span class="doc-fold-title">${escapeHtml(quickstart.title)}</span>
              <span class="doc-fold-meta">${quickstart.steps.length} 个步骤</span>
            </summary>
            <div class="doc-fold-body">
              <p>${escapeHtml(quickstart.description)}</p>
              <ol>${listItems(quickstart.steps)}</ol>
              <p class="fixture-note"><strong>离线样例：</strong>${fixtureLinks(quickstart.fixtures)}</p>
              <p class="fallback-note"><strong>回退：</strong>${escapeHtml(quickstart.fallback)}</p>
            </div>
          </details>
        `,
      )
      .join("");
  };

  const renderFallbacks = () => {
    fallbackList.innerHTML = reference.fallbacks
      .map(
        (fallback) => `
          <details class="doc-fold">
            <summary>
              <span class="doc-fold-title">${escapeHtml(fallback.title)}</span>
              <span class="doc-fold-meta">${fallback.steps.length} 个步骤</span>
            </summary>
            <div class="doc-fold-body">
              <p>${escapeHtml(fallback.description)}</p>
              <ol>${listItems(fallback.steps)}</ol>
            </div>
          </details>
        `,
      )
      .join("");
  };

  const records = () => [
    ...reference.methods.map((entry) => ({ kind: "methods", key: `method:${entry.name}`, entry })),
    ...reference.events.map((entry) => ({ kind: "events", key: `event:${entry.name}`, entry })),
    ...reference.errors.map((entry) => ({ kind: "errors", key: `error:${entry.code}`, entry })),
  ];

  const matches = (record, query, selectedKind) => {
    if (selectedKind !== "all" && record.kind !== selectedKind) {
      return false;
    }
    if (!query) {
      return true;
    }
    return JSON.stringify(record.entry).toLowerCase().includes(query.toLowerCase());
  };

  const schemaType = (value) => {
    if (!value || typeof value !== "object") {
      return "unknown";
    }
    if (value.const !== undefined) {
      return `const ${JSON.stringify(value.const)}`;
    }
    if (Array.isArray(value.enum)) {
      return `enum(${value.enum.map((item) => JSON.stringify(item)).join(" | ")})`;
    }
    if (value.type === "array" && value.items) {
      return `array<${schemaType(value.items)}>`;
    }
    if (Array.isArray(value.type)) {
      return value.type.join(" | ");
    }
    if (value.type) {
      return String(value.type);
    }
    if (Array.isArray(value.oneOf)) {
      return [...new Set(value.oneOf.map(schemaType))].join(" | ");
    }
    if (Array.isArray(value.anyOf)) {
      return [...new Set(value.anyOf.map(schemaType))].join(" | ");
    }
    if (typeof value.$ref === "string") {
      return value.$ref.split("/").pop();
    }
    if (Array.isArray(value.allOf)) {
      return [...new Set(value.allOf.flatMap((item) => schemaType(item).split(" & ")))].join(" & ");
    }
    return value.properties ? "object" : "unknown";
  };

  const schemaConstraintList = (value) => {
    if (!value || typeof value !== "object") {
      return [];
    }
    return ["minimum", "maximum", "minLength", "maxLength", "minItems", "maxItems", "pattern", "format", "default"]
      .filter((key) => value[key] !== undefined)
      .map((key) => `${key}: ${typeof value[key] === "string" ? value[key] : JSON.stringify(value[key])}`);
  };

  const addFieldDefinition = (fields, name, definition) => {
    const definitions = fields.get(name) || [];
    const serialized = JSON.stringify(definition);
    if (!definitions.some((item) => JSON.stringify(item) === serialized)) {
      definitions.push(definition);
    }
    fields.set(name, definitions);
  };

  const mergeFields = (target, source) => {
    source.forEach((definitions, name) => {
      definitions.forEach((definition) => addFieldDefinition(target, name, definition));
    });
  };

  const collectSchemaFields = (schema, depth = 0) => {
    const fields = new Map();
    const required = new Set();
    if (!schema || typeof schema !== "object" || depth > 12) {
      return { fields, required };
    }
    (Array.isArray(schema.required) ? schema.required : []).forEach((name) => required.add(name));
    if (schema.properties && typeof schema.properties === "object") {
      Object.entries(schema.properties).forEach(([name, definition]) => {
        addFieldDefinition(fields, name, definition);
      });
    }
    (Array.isArray(schema.allOf) ? schema.allOf : []).forEach((branch) => {
      const collected = collectSchemaFields(branch, depth + 1);
      mergeFields(fields, collected.fields);
      collected.required.forEach((name) => required.add(name));
    });
    return { fields, required };
  };

  const renderSchemaTable = (fields, required) => {
    if (fields.size === 0) {
      return "";
    }
    const rows = [...fields.entries()]
      .map(([name, definitions]) => {
        const type = [...new Set(definitions.map(schemaType))].join(" | ");
        const constraints = [...new Set(definitions.flatMap(schemaConstraintList))].join(" · ");
        return `
          <tr>
            <td><code>${escapeHtml(name)}</code></td>
            <td>${escapeHtml(type)}</td>
            <td>${required.has(name) ? "必填" : "可选"}</td>
            <td>${escapeHtml(constraints || "—")}</td>
          </tr>
        `;
      })
      .join("");
    return `
      <div class="table-scroll">
        <table class="schema-table">
          <thead><tr><th>字段</th><th>类型</th><th>要求</th><th>约束</th></tr></thead>
          <tbody>${rows}</tbody>
        </table>
      </div>
    `;
  };

  const schemaBranchTitle = (fields, required, index) => {
    const fixed = [];
    const fixedNames = new Set();
    fields.forEach((definitions, name) => {
      definitions.forEach((definition) => {
        if (definition && typeof definition === "object" && definition.const !== undefined) {
          fixedNames.add(name);
          const value = `${name} = ${JSON.stringify(definition.const)}`;
          if (!fixed.includes(value)) {
            fixed.push(value);
          }
        }
      });
    });
    const requiredNames = [...required].filter((name) => fields.has(name) && !fixedNames.has(name));
    const parts = [`分支 ${index + 1}`];
    if (fixed.length > 0) {
      parts.push(`固定值 ${fixed.join("，")}`);
    }
    if (requiredNames.length > 0) {
      parts.push(`必填 ${requiredNames.join("，")}`);
    }
    return parts.join(" · ");
  };

  const renderSchemaBranches = (schema, base) => {
    const sections = [];
    for (const keyword of ["oneOf", "anyOf"]) {
      const branches = schema[keyword];
      if (!Array.isArray(branches) || branches.length === 0) {
        continue;
      }
      const caption = keyword === "oneOf"
        ? "按 <code>oneOf</code> 互斥分支展示：同一次取值只匹配其中一个分支。"
        : "按 <code>anyOf</code> 分支展示：满足其中任意一组字段即可。";
      const branchSections = branches
        .map((branch, index) => {
          const collected = collectSchemaFields(branch);
          const fields = new Map(
            [...base.fields].map(([name, definitions]) => [name, [...definitions]]),
          );
          mergeFields(fields, collected.fields);
          const required = new Set([...base.required, ...collected.required]);
          const table = renderSchemaTable(fields, required);
          return `
            <section class="schema-branch">
              <h5>${escapeHtml(schemaBranchTitle(fields, required, index))}</h5>
              ${table || '<p class="detail-hint">该分支未声明固定字段。</p>'}
            </section>
          `;
        })
        .join("");
      sections.push(`
        <div class="schema-branches">
          <p class="detail-hint">${caption}</p>
          ${branchSections}
        </div>
      `);
    }
    return sections.join("");
  };

  const renderSchema = (title, schema) => {
    if (schema === true) {
      return `
        <section class="detail-block">
          <h4>${escapeHtml(title)}</h4>
          <p class="detail-hint">无额外约束：Schema 为 <code>true</code>，任意 JSON 值均满足。</p>
        </section>
      `;
    }
    if (schema === false) {
      return `
        <section class="detail-block">
          <h4>${escapeHtml(title)}</h4>
          <p class="detail-hint">Schema 为 <code>false</code>，不接受任何值。</p>
        </section>
      `;
    }
    if (!schema || typeof schema !== "object") {
      return "";
    }
    const base = collectSchemaFields(schema);
    const branches = renderSchemaBranches(schema, base);
    let content = renderSchemaTable(base.fields, base.required);
    if (!content && !branches) {
      if (schema.maxProperties === 0) {
        content = '<p class="detail-hint">无参数：该定义不接受任何字段（<code>maxProperties: 0</code>）。</p>';
      } else if (schema.type === "object") {
        content = '<p class="detail-hint">空对象：未声明固定字段，JSON 对象可携带任意字段，具体语义以接口说明为准。</p>';
      } else {
        content = '<p class="detail-hint">该定义未声明可展开字段，请展开完整 JSON Schema 查看。</p>';
      }
    }
    return `
      <section class="detail-block">
        <h4>${escapeHtml(title)}</h4>
        ${content}
        ${branches}
        <details class="inline-details">
          <summary>查看完整 JSON Schema</summary>
          <pre class="detail-code" tabindex="0"><code>${escapeHtml(JSON.stringify(schema, null, 2))}</code></pre>
        </details>
      </section>
    `;
  };

  const renderDetail = (record) => {
    if (!record) {
      detail.innerHTML = '<p class="empty-state">选择左侧条目查看 Schema 字段与 fixture 样例。</p>';
      return;
    }
    const entry = record.entry;
    const isError = record.kind === "errors";
    const kindLabel = { methods: "方法", events: "事件", errors: "错误" }[record.kind] || record.kind;
    const schemaRefs = (entry.paramsRefs || entry.params_refs || [])
      .concat(entry.resultRefs || entry.result_refs || []);
    const errorRefs = entry.errorRefs || entry.error_refs || [];
    const errorExamples = [...new Set(
      (entry.examples || [])
        .map((example) => example.errorCode)
        .filter((code) => Number.isInteger(code)),
    )];
    const firstExample = (entry.examples || [])[0];
    const examplePayload = firstExample
      ? {
          fixture: `${firstExample.fixture}#${firstExample.case}`,
          direction: firstExample.direction,
          frame: firstExample.frame,
          ...(firstExample.response !== undefined ? { response: firstExample.response } : {}),
        }
      : null;
    const schemas = isError
      ? ""
      : record.kind === "methods"
        ? `${renderSchema("请求参数", entry.paramsSchema)}${renderSchema("返回结果", entry.resultSchema)}`
        : renderSchema("事件字段", entry.paramsSchema);
    detail.innerHTML = `
      <header class="detail-header">
        <p class="detail-kicker">${escapeHtml(kindLabel)}</p>
        <h3>${escapeHtml(entry.title || entry.name || entry.code)}</h3>
        <p>${escapeHtml(entry.summary || "")}</p>
      </header>
      ${
        isError
          ? `<p class="code-display"><code>${escapeHtml(entry.code)}</code></p>`
          : `
            <dl class="detail-facts">
              <div><dt>标识</dt><dd><code>${escapeHtml(entry.name)}</code></dd></div>
              <div><dt>能力</dt><dd>${escapeHtml(entry.capability || "")}</dd></div>
              <div><dt>方向</dt><dd>${escapeHtml((entry.direction || entry.directions || []).toString())}</dd></div>
              <div><dt>Schema 引用</dt><dd><code>${escapeHtml(schemaRefs.join(", ") || "无")}</code></dd></div>
              <div><dt>错误引用</dt><dd><code>${escapeHtml(errorRefs.join(", ") || "通用 JSON-RPC error")}</code></dd></div>
              <div><dt>错误样例</dt><dd><code>${escapeHtml(errorExamples.join(", ") || "无")}</code></dd></div>
            </dl>
          `
      }
      ${schemas}
      <section class="detail-block">
        <h4>fixture 样例</h4>
        ${
          firstExample
            ? `
              <p class="fixture-note">来自 ${fixtureLinks([firstExample])} 的真实帧与响应。</p>
              <pre class="detail-code" tabindex="0"><code>${escapeHtml(JSON.stringify(examplePayload, null, 2))}</code></pre>
            `
            : '<p class="detail-hint">暂无独立 fixture 样例。</p>'
        }
      </section>
      <section class="detail-block">
        <h4>前置</h4>
        <ul>${listItems(entry.prerequisites || [])}</ul>
        <h4>约束</h4>
        <ul>${listItems(entry.constraints || [])}</ul>
        <h4>回退</h4>
        <p class="fallback-note">${escapeHtml(entry.fallback || "")}</p>
        ${
          entry.examples && entry.examples.length > 1
            ? `<p class="fixture-note"><strong>其他样例：</strong>${fixtureLinks(entry.examples.slice(1))}</p>`
            : ""
        }
      </section>
    `;
  };

  const selectReference = (key) => {
    const record = records().find((item) => item.key === key);
    if (!record) {
      return;
    }
    selectedKey = key;
    if (typeof list.querySelectorAll === "function") {
      list.querySelectorAll("[data-reference-key]").forEach((button) => {
        const active = button.dataset.referenceKey === key;
        button.classList.toggle("is-active", active);
        if (active) {
          button.setAttribute("aria-current", "true");
        } else {
          button.removeAttribute("aria-current");
        }
      });
    }
    renderDetail(record);
  };

  const renderReference = (resetScroll = false) => {
    const query = search.value.trim();
    const selectedKind = kind.value;
    const visible = records().filter((record) => matches(record, query, selectedKind));
    if (visible.length === 0) {
      list.innerHTML = '<p class="empty-state">没有匹配结果，请更换关键词或类别。</p>';
      renderDetail(null);
      setStatus("没有匹配结果", true);
      return;
    }
    const selected = visible.find((record) => record.key === selectedKey) || visible[0];
    selectedKey = selected.key;
    list.innerHTML = visible
      .map((record) => {
        const entry = record.entry;
        const name = entry.name || `错误码 ${entry.code}`;
        const secondary = record.kind === "errors" ? entry.title : entry.family;
        return `
          <button class="reference-item ${record.key === selectedKey ? "is-active" : ""}" type="button" data-reference-key="${escapeHtml(record.key)}"${record.key === selectedKey ? ' aria-current="true"' : ""}>
            <span>${escapeHtml(name)}</span>
            <small>${escapeHtml(secondary || "")}</small>
          </button>
        `;
      })
      .join("");
    if (resetScroll) {
      list.scrollTop = 0;
    }
    renderDetail(selected);
    setStatus(`显示 ${visible.length} 个协议条目`);
  };

  capabilityList.addEventListener("click", (event) => {
    const button = event.target && typeof event.target.closest === "function"
      ? event.target.closest("[data-capability-entry]")
      : null;
    const entryKey = button && button.dataset ? button.dataset.capabilityEntry : null;
    const record = records().find((item) => item.key === entryKey);
    if (!record) {
      return;
    }
    selectedKey = record.key;
    search.value = record.entry.name;
    kind.value = "all";
    renderReference(true);
    if (referenceSection && typeof referenceSection.scrollIntoView === "function") {
      referenceSection.scrollIntoView({ block: "start" });
    }
    const target = [...list.querySelectorAll("[data-reference-key]")]
      .find((button) => button.dataset.referenceKey === record.key);
    if (target && typeof target.focus === "function") {
      target.focus({ preventScroll: true });
      if (typeof target.scrollIntoView === "function") {
        target.scrollIntoView({ block: "center", inline: "nearest", behavior: "instant" });
      }
    }
  });

  list.addEventListener("click", (event) => {
    const button = event.target && typeof event.target.closest === "function"
      ? event.target.closest("[data-reference-key]")
      : null;
    if (!button) {
      return;
    }
    selectReference(button.dataset.referenceKey);
  });

  list.addEventListener("keydown", (event) => {
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") {
      return;
    }
    if (typeof list.querySelectorAll !== "function") {
      return;
    }
    const buttons = [...list.querySelectorAll("[data-reference-key]")];
    if (buttons.length === 0) {
      return;
    }
    const current = buttons.findIndex((button) => button.dataset.referenceKey === selectedKey);
    const next = event.key === "ArrowDown"
      ? Math.min(buttons.length - 1, current + 1)
      : Math.max(0, current - 1);
    event.preventDefault();
    buttons[next].focus();
    selectReference(buttons[next].dataset.referenceKey);
  });

  search.addEventListener("input", () => renderReference(true));
  kind.addEventListener("change", () => renderReference(true));
  search.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && search.value) {
      search.value = "";
      renderReference(true);
    }
  });

  if (typeof document.addEventListener === "function") {
    document.addEventListener("keydown", (event) => {
      const target = event.target;
      const tag = target && target.tagName ? String(target.tagName).toUpperCase() : "";
      const editing = ["INPUT", "TEXTAREA", "SELECT"].includes(tag) || Boolean(target && target.isContentEditable);
      if (event.key === "/" && !event.ctrlKey && !event.metaKey && !event.altKey && !editing) {
        event.preventDefault();
        search.focus();
        if (typeof search.select === "function") {
          search.select();
        }
      }
    });
  }

  fetch(localReferenceUrl(referenceUrl), { cache: "no-store" })
    .then((response) => {
      if (!response.ok) {
        throw new Error(`reference ${response.status}`);
      }
      return response.json();
    })
    .then((loaded) => {
      reference = loaded;
      meta.textContent = `${loaded.protocolVersion} · 目录 v${loaded.catalogVersion} · ${loaded.methods.length} 个方法 · ${loaded.events.length} 个事件 · ${loaded.errors.length} 个错误`;
      renderCapabilities();
      renderQuickstarts();
      renderFallbacks();
      renderReference(true);
    })
    .catch(() => {
      meta.textContent = "协议快照加载失败";
      capabilityList.innerHTML = '<p class="empty-state is-error">加载失败，请检查静态资源是否完整。</p>';
      quickstartList.innerHTML = "";
      fallbackList.innerHTML = "";
      list.innerHTML = '<p class="empty-state is-error">加载失败，暂时无法显示 API 参考。</p>';
      renderDetail(null);
      setStatus("加载失败", true);
    });
})();
