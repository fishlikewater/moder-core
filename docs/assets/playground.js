(() => {
  const input = document.getElementById("playground-input");
  const output = document.getElementById("playground-output");
  const runButton = document.querySelector("[data-playground-run]");
  const loadButton = document.querySelector("[data-playground-load]");
  const scenarioSelect = document.getElementById("playground-scenario");
  const scenarioButton = document.querySelector("[data-playground-scenario]");
  const referenceUrl = "assets/mbp-reference.generated.json";

  if (!input || !output || !runButton || !loadButton) {
    return;
  }

  const show = (message, error = false) => {
    output.textContent = message;
    output.classList.toggle("is-error", error);
  };

  const findMethod = (reference, method) =>
    reference?.methods?.find((entry) => entry.name === method) ?? null;

  const findEvent = (reference, method) =>
    reference?.events?.find((entry) => entry.name === method) ?? null;

  const schemaError = (code, path, message) =>
    new Error(`${code} at ${path}: ${message}`);

  const matchesSchema = (value, schema, path) => {
    try {
      validateSchema(value, schema, path);
      return true;
    } catch {
      return false;
    }
  };

  const validateSchema = (value, schema, path) => {
    if (schema === true || schema === undefined) {
      return;
    }
    if (schema === false) {
      throw schemaError("E_SCHEMA", path, "值不允许出现");
    }
    if (schema.const !== undefined && value !== schema.const) {
      throw schemaError("E_CONST", path, `必须是 ${JSON.stringify(schema.const)}`);
    }
    if (Array.isArray(schema.enum) && !schema.enum.includes(value)) {
      throw schemaError("E_ENUM", path, `必须是 ${schema.enum.join(", ")}`);
    }
    if (Array.isArray(schema.type)) {
      if (
        !schema.type.some((type) => {
          try {
            validateSchema(value, { type }, path);
            return true;
          } catch {
            return false;
          }
        })
      ) {
        throw schemaError("E_TYPE", path, `类型必须是 ${schema.type.join(" 或 ")}`);
      }
      return;
    }
    for (const branches of [schema.oneOf, schema.anyOf]) {
      if (Array.isArray(branches) &&
        !branches.some((branch) => matchesSchema(value, branch, path))) {
        throw schemaError("E_SCHEMA", path, "不匹配任何允许的 Schema 分支");
      }
    }
    if (Array.isArray(schema.allOf)) {
      for (const branch of schema.allOf) {
        validateSchema(value, branch, path);
      }
    }
    if (schema.if !== undefined) {
      const conditionMatches = matchesSchema(value, schema.if, path);
      const branch = conditionMatches ? schema.then : schema.else;
      if (branch !== undefined) {
        validateSchema(value, branch, path);
      }
    }
    if (schema.type === "object" || schema.properties || schema.required) {
      if (!value || typeof value !== "object" || Array.isArray(value)) {
        throw schemaError("E_TYPE", path, "必须是 JSON 对象");
      }
      if (schema.maxProperties !== undefined && Object.keys(value).length > schema.maxProperties) {
        throw schemaError("E_MAX_PROPERTIES", path, `字段数量不能超过 ${schema.maxProperties}`);
      }
      for (const key of schema.required || []) {
        if (!Object.prototype.hasOwnProperty.call(value, key)) {
          throw schemaError("E_REQUIRED", `${path}.${key}`, "缺少必填字段");
        }
      }
      const properties = schema.properties || {};
      for (const [key, child] of Object.entries(properties)) {
        if (Object.prototype.hasOwnProperty.call(value, key)) {
          validateSchema(value[key], child, `${path}.${key}`);
        }
      }
      if (schema.additionalProperties === false) {
        for (const key of Object.keys(value)) {
          if (!Object.prototype.hasOwnProperty.call(properties, key)) {
            throw schemaError("E_UNKNOWN_FIELD", `${path}.${key}`, "不是 Schema 声明字段");
          }
        }
      }
    } else if (schema.type === "array") {
      if (!Array.isArray(value)) {
        throw schemaError("E_TYPE", path, "必须是 JSON 数组");
      }
      for (const [index, item] of value.entries()) {
        validateSchema(item, schema.items, `${path}[${index}]`);
      }
    } else if (schema.type === "string") {
      if (typeof value !== "string") {
        throw schemaError("E_TYPE", path, "必须是字符串");
      }
      if (schema.minLength !== undefined && value.length < schema.minLength) {
        throw schemaError("E_MIN_LENGTH", path, `长度不能小于 ${schema.minLength}`);
      }
      if (schema.maxLength !== undefined && value.length > schema.maxLength) {
        throw schemaError("E_MAX_LENGTH", path, `长度不能超过 ${schema.maxLength}`);
      }
      if (schema.pattern !== undefined && !new RegExp(schema.pattern).test(value)) {
        throw schemaError("E_PATTERN", path, "字符串格式不正确");
      }
    } else if (schema.type === "boolean") {
      if (typeof value !== "boolean") {
        throw schemaError("E_TYPE", path, "必须是布尔值");
      }
    } else if (schema.type === "null") {
      if (value !== null) {
        throw schemaError("E_TYPE", path, "必须是 null");
      }
    } else if (
      schema.type === "integer" || schema.type === "number"
    ) {
      if (
        typeof value !== "number" ||
        !Number.isFinite(value) ||
        (schema.type === "integer" && !Number.isInteger(value))
      ) {
        throw schemaError("E_TYPE", path, "必须是数字");
      }
      if (schema.minimum !== undefined && value < schema.minimum) {
        throw schemaError("E_MINIMUM", path, `不能小于 ${schema.minimum}`);
      }
      if (schema.maximum !== undefined && value > schema.maximum) {
        throw schemaError("E_MAXIMUM", path, `不能大于 ${schema.maximum}`);
      }
    }
  };

  const validateFrame = (value, reference) => {
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      throw new Error("E_FRAME_TYPE at $: 输入必须是 JSON 对象");
    }
    if (value.jsonrpc !== "2.0") {
      throw new Error("E_JSONRPC_VERSION at $.jsonrpc: 必须为 2.0");
    }
    if (typeof value.method !== "string" || value.method.trim() === "") {
      throw new Error("E_METHOD_REQUIRED at $.method: 缺少非空 method");
    }
    if (value.id === undefined) {
      throw new Error("E_ID_REQUIRED at $.id: 离线演练只接受带 id 的请求帧");
    }
    const method = findMethod(reference, value.method);
    if (!method) {
      throw new Error(`E_METHOD_UNKNOWN at $.method: 未知方法 ${value.method}`);
    }
    if (!value.params || typeof value.params !== "object" || Array.isArray(value.params)) {
      throw new Error("E_PARAMS_OBJECT at $.params: params 必须是 JSON 对象");
    }
    validateSchema(value.params, method.paramsSchema, "$.params");
    const examples = (method.examples || []).filter((example) => example.frame);
    return { frame: value, method, examples };
  };

  const findExample = (reference, fixture, caseName) => {
    const entries = [
      ...(reference?.methods || []),
      ...(reference?.events || []),
      ...(reference?.errors || []),
    ];
    for (const entry of entries) {
      const example = (entry.examples || []).find(
        (candidate) => candidate.fixture === fixture && candidate.case === caseName,
      );
      if (example) {
        return example;
      }
    }
    return null;
  };

  const scenarioError = (code, path, message, phase) => {
    const error = schemaError(code, path, message);
    error.phase = phase;
    return error;
  };

  const validateEnvelopeRequest = (value, path) => {
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      throw scenarioError("E_FRAME_TYPE", path, "请求必须是 JSON 对象", "request");
    }
    if (value.jsonrpc !== "2.0") {
      throw scenarioError("E_JSONRPC_VERSION", `${path}.jsonrpc`, "必须为 2.0", "request");
    }
    if (value.id === undefined) {
      throw scenarioError("E_ID_REQUIRED", `${path}.id`, "请求必须带 id", "request");
    }
    if (typeof value.method !== "string" || value.method.trim() === "") {
      throw scenarioError("E_METHOD_REQUIRED", `${path}.method`, "缺少非空 method", "request");
    }
    if (!value.params || typeof value.params !== "object" || Array.isArray(value.params)) {
      throw scenarioError("E_PARAMS_OBJECT", `${path}.params`, "params 必须是 JSON 对象", "request");
    }
  };

  const validateResponse = (value, path, expectedErrorCode, method) => {
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      throw scenarioError("E_RESPONSE_TYPE", path, "响应必须是 JSON 对象", "response");
    }
    if (value.jsonrpc !== "2.0") {
      throw scenarioError("E_JSONRPC_VERSION", `${path}.jsonrpc`, "必须为 2.0", "response");
    }
    if (value.id === undefined) {
      throw scenarioError("E_RESPONSE_ID_REQUIRED", `${path}.id`, "响应必须带 id", "response");
    }
    const hasError = value.error !== undefined;
    const hasResult = value.result !== undefined;
    if (hasError === hasResult) {
      throw scenarioError("E_RESPONSE_SHAPE", path, "响应必须恰好包含 result 或 error", "response");
    }
    if (hasError) {
      if (!value.error || typeof value.error !== "object" || !Number.isInteger(value.error.code)) {
        throw scenarioError("E_ERROR_SHAPE", `${path}.error`, "error 必须包含整数 code", "response");
      }
      if (typeof value.error.message !== "string" || value.error.message.trim() === "") {
        throw scenarioError(
          "E_ERROR_MESSAGE",
          `${path}.error.message`,
          "error 必须包含非空 message",
          "response",
        );
      }
      if (expectedErrorCode !== undefined && value.error.code !== expectedErrorCode) {
        throw scenarioError(
          "E_ERROR_CODE",
          `${path}.error.code`,
          `错误码必须是 ${expectedErrorCode}`,
          "response",
        );
      }
    } else if (expectedErrorCode !== undefined) {
      throw scenarioError(
        "E_ERROR_MISSING",
        `${path}.error`,
        `缺少期望错误 ${expectedErrorCode}`,
        "response",
      );
    } else if (method?.resultSchema !== undefined) {
      validateSchema(value.result, method.resultSchema, `${path}.result`);
    }
  };

  const validateNotification = (value, path, reference) => {
    if (!value || typeof value !== "object" || Array.isArray(value)) {
      throw scenarioError("E_NOTIFICATION_TYPE", path, "通知必须是 JSON 对象", "notification");
    }
    if (value.jsonrpc !== "2.0") {
      throw scenarioError("E_JSONRPC_VERSION", `${path}.jsonrpc`, "必须为 2.0", "notification");
    }
    if (value.id !== undefined) {
      throw scenarioError("E_NOTIFICATION_ID", `${path}.id`, "通知不能带 id", "notification");
    }
    if (typeof value.method !== "string" || value.method.trim() === "") {
      throw scenarioError("E_METHOD_REQUIRED", `${path}.method`, "通知缺少非空 method", "notification");
    }
    const event = findEvent(reference, value.method);
    if (!event) {
      throw scenarioError("E_EVENT_UNKNOWN", `${path}.method`, `未知通知 ${value.method}`, "notification");
    }
    if (!value.params || typeof value.params !== "object" || Array.isArray(value.params)) {
      throw scenarioError("E_PARAMS_OBJECT", `${path}.params`, "通知 params 必须是 JSON 对象", "notification");
    }
    validateSchema(value.params, event.paramsSchema, `${path}.params`);
    return event;
  };

  const assertSafeValue = (value, path = "$") => {
    if (Array.isArray(value)) {
      value.forEach((item, index) => assertSafeValue(item, `${path}[${index}]`));
      return;
    }
    if (!value || typeof value !== "object") {
      if (typeof value === "string" && /https?:\/\/|sk-[A-Za-z0-9]/i.test(value)) {
        throw scenarioError("E_SENSITIVE_VALUE", path, "演练数据包含未脱敏凭证或 URL", "safety");
      }
      return;
    }
    for (const [key, child] of Object.entries(value)) {
      if (/^(?:apiKey|authorization|access_token|token|secret|signature|base64|baseUrl|url|objective|prompt|input|newText|providerOptions)$/i.test(key)) {
        throw scenarioError("E_SENSITIVE_FIELD", `${path}.${key}`, "演练数据包含敏感字段", "safety");
      }
      assertSafeValue(child, `${path}.${key}`);
    }
  };

  const runScenario = (reference, scenarioId) => {
    const scenario = (reference?.scenarios || []).find((candidate) => candidate.id === scenarioId);
    if (!scenario) {
      throw scenarioError("E_SCENARIO_UNKNOWN", "$.scenario", `未知场景 ${scenarioId}`, "scenario");
    }
    const stages = [];
    let pendingRequest;
    for (const [index, step] of scenario.steps.entries()) {
      const stepPath = `$.scenarios.${scenario.id}.steps[${index}]`;
      const example = findExample(reference, step.fixture, step.case);
      if (!example) {
        throw scenarioError(
          "E_SCENARIO_FIXTURE",
          `${stepPath}.fixture`,
          `找不到 ${step.fixture}#${step.case}`,
          step.kind,
        );
      }
      const value = step.part === "response" ? example.response : example.frame;
      if (value === undefined) {
        throw scenarioError(
          "E_SCENARIO_STAGE_MISSING",
          `${stepPath}.${step.part}`,
          "fixture 缺少所需阶段数据",
          step.kind,
        );
      }
      assertSafeValue(value, `${stepPath}.${step.part}`);
      if (step.kind === "request") {
        if (pendingRequest !== undefined) {
          throw scenarioError(
            "E_SCENARIO_ORDER",
            stepPath,
            "上一个请求尚未收到响应",
            "request",
          );
        }
        if (step.expectedErrorCode === undefined) {
          const validated = validateFrame(value, reference);
          pendingRequest = { id: value.id, method: validated.method };
        } else {
          validateEnvelopeRequest(value, `${stepPath}.${step.part}`);
          pendingRequest = { id: value.id, method: findMethod(reference, value.method) };
        }
      } else if (step.kind === "response") {
        if (pendingRequest === undefined) {
          throw scenarioError(
            "E_SCENARIO_ORDER",
            stepPath,
            "响应前没有待处理请求",
            "response",
          );
        }
        validateResponse(
          value,
          `${stepPath}.${step.part}`,
          step.expectedErrorCode,
          pendingRequest.method,
        );
        if (value.id !== pendingRequest.id) {
          throw scenarioError(
            "E_RESPONSE_ID",
            `${stepPath}.${step.part}.id`,
            `必须匹配请求 id ${String(pendingRequest.id)}`,
            step.kind,
          );
        }
        pendingRequest = undefined;
      } else if (step.kind === "notification") {
        if (pendingRequest !== undefined) {
          throw scenarioError(
            "E_SCENARIO_ORDER",
            stepPath,
            "通知不能插入尚未完成的请求",
            "notification",
          );
        }
        validateNotification(value, `${stepPath}.${step.part}`, reference);
      } else {
        throw scenarioError("E_SCENARIO_KIND", `${stepPath}.kind`, "未知阶段类型", "scenario");
      }
      stages.push({
        index,
        kind: step.kind,
        status: "ok",
        fixture: step.fixture,
        case: step.case,
        path: stepPath,
        errorCode: example.errorCode,
      });
    }
    if (pendingRequest !== undefined) {
      throw scenarioError(
        "E_SCENARIO_ORDER",
        `$.scenarios.${scenario.id}.steps`,
        "场景结束时仍有请求未收到响应",
        "scenario",
      );
    }
    return {
      id: scenario.id,
      title: scenario.title,
      ok: true,
      stages,
    };
  };

  const fetchReference = async () => {
    const response = await fetch(referenceUrl, { cache: "no-store" });
    if (!response.ok) {
      throw new Error(`协议快照加载失败（HTTP ${response.status}）`);
    }
    const reference = await response.json();
    renderScenarioOptions(reference);
    return reference;
  };

  let referencePromise;
  const loadReference = () => {
    referencePromise ??= fetchReference().catch((error) => {
      referencePromise = undefined;
      throw error;
    });
    return referencePromise;
  };

  const renderScenarioOptions = (reference) => {
    scenarioSelect?.replaceChildren(
      new Option("选择离线场景", ""),
      ...(reference.scenarios || []).map((scenario) => new Option(scenario.title, scenario.id)),
    );
  };

  globalThis.ModerPlayground = {
    findMethod,
    findEvent,
    validateFrame,
    findExample,
    runScenario,
  };

  runButton.addEventListener("click", async () => {
    try {
      const reference = await loadReference();
      const result = validateFrame(JSON.parse(input.value), reference);
      const sample = result.examples[0];
      const sampleText = sample ? `\nfixture: ${sample.fixture}#${sample.case}` : "";
      show(`离线协议校验通过\nmethod: ${result.frame.method}\nid: ${String(result.frame.id)}${sampleText}\n不会联网、读取凭证或执行命令。`);
    } catch (error) {
      show(`输入错误：${error instanceof Error ? error.message : "无法解析 JSON"}`, true);
    }
  });

  loadButton.addEventListener("click", async () => {
    try {
      const reference = await loadReference();
      const method = findMethod(reference, "initialize");
      const item = method?.examples?.find((entry) => entry.case === "initialize_ok" && entry.frame);
      if (!item) {
        throw new Error("协议快照缺少 initialize_ok.frame");
      }
      input.value = JSON.stringify(item.frame, null, 2);
      show(`已加载本地 fixture：${item.fixture}#${item.case}，可点击“离线校验”。`);
    } catch (error) {
      show(`本地协议快照不可用：${error instanceof Error ? error.message : "未知错误"}`, true);
    }
  });

  scenarioButton?.addEventListener("click", async () => {
    try {
      const scenarioId = scenarioSelect?.value;
      const reference = await loadReference();
      if (!scenarioId) {
        throw new Error("请先选择离线场景");
      }
      const result = runScenario(reference, scenarioId);
      show(
        [
          `离线场景通过：${result.title}`,
          ...result.stages.map(
            (stage) =>
              `[${stage.index + 1}] ${stage.kind} · ${stage.fixture}#${stage.case} · ${stage.path}`,
          ),
          "不会联网、读取凭证或执行命令。",
        ].join("\n"),
      );
    } catch (error) {
      const phase = error?.phase ? `阶段=${error.phase} ` : "";
      show(
        `场景失败：${phase}${error instanceof Error ? error.message : "未知错误"}`,
        true,
      );
    }
  });

  if (scenarioSelect && typeof fetch === "function") {
    void loadReference().catch((error) => {
      show(`本地协议快照不可用：${error instanceof Error ? error.message : "未知错误"}。可点击“运行场景”重试加载。`, true);
    });
  }
})();
