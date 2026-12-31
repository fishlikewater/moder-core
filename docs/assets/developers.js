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

  const renderCapabilities = () => {
    capabilityList.innerHTML = reference.capabilities
      .map(
        (capability) => `
          <article class="developer-card">
            <div class="developer-card-heading">
              <span class="status-dot" aria-hidden="true"></span>
              <h3>${escapeHtml(capability.title)}</h3>
            </div>
            <p>${escapeHtml(capability.description)}</p>
            <dl class="developer-facts">
              <div><dt>方法</dt><dd>${capability.methods.length}</dd></div>
              <div><dt>事件</dt><dd>${capability.events.length}</dd></div>
            </dl>
            <details>
              <summary>前置与限制</summary>
              <ul>${listItems(capability.prerequisites.concat(capability.constraints))}</ul>
            </details>
            <p class="fallback-note"><strong>回退：</strong>${escapeHtml(capability.fallback)}</p>
          </article>
        `,
      )
      .join("");
  };

  const renderQuickstarts = () => {
    quickstartList.innerHTML = reference.quickstarts
      .map(
        (quickstart, index) => `
          <article class="quickstart-card">
            <span class="step-index">0${index + 1}</span>
            <h3>${escapeHtml(quickstart.title)}</h3>
            <p>${escapeHtml(quickstart.description)}</p>
            <ol>${listItems(quickstart.steps)}</ol>
            <p class="fixture-note"><strong>离线样例：</strong>${fixtureLinks(quickstart.fixtures)}</p>
            <p class="fallback-note"><strong>回退：</strong>${escapeHtml(quickstart.fallback)}</p>
          </article>
        `,
      )
      .join("");
  };

  const renderFallbacks = () => {
    fallbackList.innerHTML = reference.fallbacks
      .map(
        (fallback) => `
          <article class="developer-card">
            <h3>${escapeHtml(fallback.title)}</h3>
            <p>${escapeHtml(fallback.description)}</p>
            <ol>${listItems(fallback.steps)}</ol>
          </article>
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
    const entry = record.entry;
    return JSON.stringify(entry).toLowerCase().includes(query.toLowerCase());
  };

  const renderDetail = (record) => {
    if (!record) {
      detail.innerHTML = '<p class="empty-state">选择左侧条目查看详细合同。</p>';
      return;
    }
    const entry = record.entry;
    const isError = record.kind === "errors";
    const schemaRefs = (entry.paramsRefs || entry.params_refs || [])
      .concat(entry.resultRefs || entry.result_refs || []);
    const errorRefs = entry.errorRefs || entry.error_refs || [];
    const errorExamples = [...new Set(
      (entry.examples || [])
        .map((example) => example.errorCode)
        .filter((code) => Number.isInteger(code)),
    )];
    detail.innerHTML = `
      <div class="detail-kicker">${escapeHtml(record.kind)}</div>
      <h3>${escapeHtml(entry.title || entry.name || entry.code)}</h3>
      <p>${escapeHtml(entry.summary || "")}</p>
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
      <h4>前置</h4>
      <ul>${listItems(entry.prerequisites || [])}</ul>
      <h4>约束</h4>
      <ul>${listItems(entry.constraints || [])}</ul>
      <h4>回退</h4>
      <p class="fallback-note">${escapeHtml(entry.fallback || "")}</p>
      ${
        entry.examples
          ? `<h4>fixture 样例</h4><p class="fixture-note">${fixtureLinks(entry.examples) || "暂无独立样例"}</p>`
          : ""
      }
    `;
  };

  const renderReference = () => {
    const query = search.value.trim();
    const selectedKind = kind.value;
    const visible = records().filter((record) => matches(record, query, selectedKind));
    list.innerHTML = visible
      .map((record) => {
        const entry = record.entry;
        const title = entry.title || entry.name || `错误码 ${entry.code}`;
        return `
          <button class="reference-item ${record.key === selectedKey ? "is-active" : ""}" type="button" data-reference-key="${escapeHtml(record.key)}">
            <span>${escapeHtml(title)}</span>
            <small>${escapeHtml(entry.name || entry.code)}</small>
          </button>
        `;
      })
      .join("");
    if (visible.length === 0) {
      list.innerHTML = '<p class="empty-state">没有匹配结果，请更换关键词或类别。</p>';
      renderDetail(null);
      setStatus("没有匹配结果");
      return;
    }
    const selected = visible.find((record) => record.key === selectedKey) || visible[0];
    selectedKey = selected.key;
    list.querySelectorAll("[data-reference-key]").forEach((button) => {
      button.addEventListener("click", () => {
        selectedKey = button.dataset.referenceKey;
        renderReference();
      });
    });
    renderDetail(selected);
    setStatus(`显示 ${visible.length} 个协议条目`);
  };

  const applyTheme = () => {
    const root = document.documentElement;
    const saved = (() => {
      try {
        return localStorage.getItem("moder-theme");
      } catch {
        return null;
      }
    })();
    if (saved === "light" || saved === "dark") {
      root.dataset.theme = saved;
    }
    document.querySelectorAll("[data-theme-toggle]").forEach((button) => {
      button.addEventListener("click", () => {
        const next = root.dataset.theme === "dark" ? "light" : "dark";
        root.dataset.theme = next;
        try {
          localStorage.setItem("moder-theme", next);
        } catch {}
      });
    });
  };

  applyTheme();
  search.addEventListener("input", renderReference);
  kind.addEventListener("change", renderReference);

  fetch(localReferenceUrl(referenceUrl), { cache: "no-store" })
    .then((response) => {
      if (!response.ok) {
        throw new Error(`reference ${response.status}`);
      }
      return response.json();
    })
    .then((loaded) => {
      reference = loaded;
      meta.textContent = `${loaded.protocolVersion} · 目录 v${loaded.catalogVersion} · ${loaded.methods.length} 个方法 · ${loaded.events.length} 个事件`;
      renderCapabilities();
      renderQuickstarts();
      renderFallbacks();
      renderReference();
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
