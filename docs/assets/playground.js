(() => {
  const input = document.getElementById("playground-input");
  const output = document.getElementById("playground-output");
  const runButton = document.querySelector("[data-playground-run]");
  const loadButton = document.querySelector("[data-playground-load]");
  const scenarioSelect = document.getElementById("playground-scenario");
  const scenarioButton = document.querySelector("[data-playground-scenario]");
  const referenceUrl = "assets/mbp-reference.generated.json";
  const SENSITIVE_FIELD_PATTERN =
    /^(?:apiKey|authorization|access_token|token|secret|signature|base64|baseUrl|url|objective|prompt|input|newText|providerOptions)$/i;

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

  const isJsonObject = (value) =>
    value !== null && typeof value === "object" && !Array.isArray(value);

  const sameJsonValue = (left, right) => {
    if (left === right) {
      return true;
    }
    if (Array.isArray(left) || Array.isArray(right)) {
      return (
        Array.isArray(left) &&
        Array.isArray(right) &&
        left.length === right.length &&
        left.every((item, index) => sameJsonValue(item, right[index]))
      );
    }
    if (!isJsonObject(left) || !isJsonObject(right)) {
      return false;
    }
    const leftKeys = Object.keys(left);
    const rightKeys = Object.keys(right);
    return (
      leftKeys.length === rightKeys.length &&
      leftKeys.every(
        (key) =>
          Object.prototype.hasOwnProperty.call(right, key) &&
          sameJsonValue(left[key], right[key]),
      )
    );
  };

  const matchesType = (value, type) => {
    if (type === "null") {
      return value === null;
    }
    if (type === "object") {
      return isJsonObject(value);
    }
    if (type === "array") {
      return Array.isArray(value);
    }
    if (type === "integer") {
      return typeof value === "number" && Number.isInteger(value);
    }
    if (type === "number") {
      return typeof value === "number" && Number.isFinite(value);
    }
    return typeof value === type;
  };

  const matchesSchema = (value, schema, path, allowRedactedOmissions = false) => {
    try {
      validateSchema(value, schema, path, allowRedactedOmissions);
      return true;
    } catch {
      return false;
    }
  };

  const validateSchema = (value, schema, path, allowRedactedOmissions = false) => {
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
      if (!schema.type.some((type) => matchesType(value, type))) {
        throw schemaError("E_TYPE", path, `类型必须是 ${schema.type.join(" 或 ")}`);
      }
    } else if (
      typeof schema.type === "string" &&
      !matchesType(value, schema.type)
    ) {
      const description = schema.type === "string"
        ? "必须是字符串"
        : schema.type === "array"
          ? "必须是 JSON 数组"
          : schema.type === "object"
            ? "必须是 JSON 对象"
            : schema.type === "boolean"
              ? "必须是布尔值"
              : schema.type === "null"
                ? "必须是 null"
                : "必须是数字";
      throw schemaError("E_TYPE", path, description);
    }
    if (Array.isArray(schema.oneOf)) {
      const matched = schema.oneOf.filter((branch) =>
        matchesSchema(value, branch, path, allowRedactedOmissions));
      if (matched.length !== 1) {
        throw schemaError(
          "E_SCHEMA",
          path,
          matched.length === 0
            ? "不匹配任何允许的 Schema 分支"
            : `oneOf 必须恰好匹配一个分支，实际匹配 ${matched.length} 个`,
        );
      }
    }
    if (Array.isArray(schema.anyOf) &&
      !schema.anyOf.some((branch) =>
        matchesSchema(value, branch, path, allowRedactedOmissions))) {
      throw schemaError("E_SCHEMA", path, "不匹配任何允许的 Schema 分支");
    }
    if (Array.isArray(schema.allOf)) {
      for (const branch of schema.allOf) {
        validateSchema(value, branch, path, allowRedactedOmissions);
      }
    }
    if (
      schema.not !== undefined &&
      matchesSchema(value, schema.not, path, allowRedactedOmissions)
    ) {
      throw schemaError("E_NOT", path, "值匹配了禁止的 Schema");
    }
    if (schema.if !== undefined) {
      const conditionMatches = matchesSchema(
        value,
        schema.if,
        path,
        allowRedactedOmissions,
      );
      const branch = conditionMatches ? schema.then : schema.else;
      if (branch !== undefined) {
        validateSchema(value, branch, path, allowRedactedOmissions);
      }
    }
    const objectSchema =
      schema.type === "object" ||
      schema.properties !== undefined ||
      schema.patternProperties !== undefined ||
      schema.required !== undefined ||
      schema.dependentRequired !== undefined ||
      schema.dependentSchemas !== undefined ||
      schema.additionalProperties !== undefined ||
      schema.propertyNames !== undefined ||
      schema.minProperties !== undefined ||
      schema.maxProperties !== undefined;
    if (objectSchema) {
      if (!isJsonObject(value)) {
        throw schemaError("E_TYPE", path, "必须是 JSON 对象");
      }
      const entries = Object.entries(value);
      if (schema.minProperties !== undefined && entries.length < schema.minProperties) {
        throw schemaError("E_MIN_PROPERTIES", path, `字段数量不能少于 ${schema.minProperties}`);
      }
      if (schema.maxProperties !== undefined && Object.keys(value).length > schema.maxProperties) {
        throw schemaError("E_MAX_PROPERTIES", path, `字段数量不能超过 ${schema.maxProperties}`);
      }
      const missingAllowed = (key) =>
        allowRedactedOmissions && SENSITIVE_FIELD_PATTERN.test(key);
      for (const key of schema.required || []) {
        if (
          !Object.prototype.hasOwnProperty.call(value, key) &&
          !missingAllowed(key)
        ) {
          throw schemaError("E_REQUIRED", `${path}.${key}`, "缺少必填字段");
        }
      }
      for (const [key, requiredKeys] of Object.entries(schema.dependentRequired || {})) {
        if (Object.prototype.hasOwnProperty.call(value, key)) {
          for (const requiredKey of requiredKeys) {
            if (
              !Object.prototype.hasOwnProperty.call(value, requiredKey) &&
              !missingAllowed(requiredKey)
            ) {
              throw schemaError(
                "E_DEPENDENT_REQUIRED",
                `${path}.${requiredKey}`,
                `字段 ${key} 存在时必须提供该字段`,
              );
            }
          }
        }
      }
      for (const [key, dependentSchema] of Object.entries(schema.dependentSchemas || {})) {
        if (Object.prototype.hasOwnProperty.call(value, key)) {
          validateSchema(value, dependentSchema, path, allowRedactedOmissions);
        }
      }
      if (schema.propertyNames !== undefined) {
        for (const key of Object.keys(value)) {
          validateSchema(key, schema.propertyNames, `${path}.${key}`, false);
        }
      }
      const properties = schema.properties || {};
      const patternProperties = Object.entries(schema.patternProperties || {});
      for (const [key, child] of Object.entries(properties)) {
        if (Object.prototype.hasOwnProperty.call(value, key)) {
          validateSchema(
            value[key],
            child,
            `${path}.${key}`,
            allowRedactedOmissions,
          );
        }
      }
      for (const [key, childValue] of entries) {
        let matched = false;
        for (const [pattern, child] of patternProperties) {
          if (new RegExp(pattern).test(key)) {
            matched = true;
            validateSchema(childValue, child, `${path}.${key}`, allowRedactedOmissions);
          }
        }
        if (Object.prototype.hasOwnProperty.call(properties, key) || matched) {
          continue;
        }
        if (schema.additionalProperties === false) {
            throw schemaError("E_UNKNOWN_FIELD", `${path}.${key}`, "不是 Schema 声明字段");
        }
        if (isJsonObject(schema.additionalProperties)) {
          validateSchema(
            childValue,
            schema.additionalProperties,
            `${path}.${key}`,
            allowRedactedOmissions,
          );
        }
      }
    }
    const arraySchema =
      schema.type === "array" ||
      schema.items !== undefined ||
      schema.prefixItems !== undefined ||
      schema.minItems !== undefined ||
      schema.maxItems !== undefined ||
      schema.uniqueItems !== undefined;
    if (arraySchema) {
      if (schema.type === "array" && !Array.isArray(value)) {
        throw schemaError("E_TYPE", path, "必须是 JSON 数组");
      }
      if (Array.isArray(value)) {
        if (schema.minItems !== undefined && value.length < schema.minItems) {
          throw schemaError("E_MIN_ITEMS", path, `数组长度不能小于 ${schema.minItems}`);
        }
        if (schema.maxItems !== undefined && value.length > schema.maxItems) {
          throw schemaError("E_MAX_ITEMS", path, `数组长度不能超过 ${schema.maxItems}`);
        }
        if (schema.uniqueItems === true) {
          value.forEach((item, index) => {
            if (value.slice(0, index).some((previous) => sameJsonValue(previous, item))) {
              throw schemaError("E_UNIQUE_ITEMS", `${path}[${index}]`, "数组元素必须唯一");
            }
          });
        }
        const prefixItems = Array.isArray(schema.prefixItems) ? schema.prefixItems : [];
        for (const [index, child] of prefixItems.entries()) {
          if (index < value.length) {
            validateSchema(value[index], child, `${path}[${index}]`, allowRedactedOmissions);
          }
        }
        if (Array.isArray(schema.items)) {
          for (const [index, item] of value.entries()) {
            if (schema.items[index] !== undefined) {
              validateSchema(item, schema.items[index], `${path}[${index}]`, allowRedactedOmissions);
            }
          }
        } else if (schema.items !== undefined) {
          for (const [index, item] of value.entries()) {
            if (index >= prefixItems.length) {
              validateSchema(item, schema.items, `${path}[${index}]`, allowRedactedOmissions);
            }
          }
        }
      }
    }
    const stringSchema =
      schema.type === "string" ||
      schema.minLength !== undefined ||
      schema.maxLength !== undefined ||
      schema.pattern !== undefined;
    if (stringSchema) {
      if (schema.type === "string" && typeof value !== "string") {
        throw schemaError("E_TYPE", path, "必须是字符串");
      }
      if (typeof value === "string") {
        const length = [...value].length;
        if (schema.minLength !== undefined && length < schema.minLength) {
          throw schemaError("E_MIN_LENGTH", path, `长度不能小于 ${schema.minLength}`);
        }
        if (schema.maxLength !== undefined && length > schema.maxLength) {
          throw schemaError("E_MAX_LENGTH", path, `长度不能超过 ${schema.maxLength}`);
        }
        if (schema.pattern !== undefined && !new RegExp(schema.pattern).test(value)) {
          throw schemaError("E_PATTERN", path, "字符串格式不正确");
        }
      }
    }
    const numericSchema =
      schema.minimum !== undefined ||
      schema.maximum !== undefined ||
      schema.exclusiveMinimum !== undefined ||
      schema.exclusiveMaximum !== undefined ||
      schema.multipleOf !== undefined;
    if (numericSchema && typeof value === "number" && Number.isFinite(value)) {
      if (schema.minimum !== undefined && value < schema.minimum) {
        throw schemaError("E_MINIMUM", path, `不能小于 ${schema.minimum}`);
      }
      if (schema.maximum !== undefined && value > schema.maximum) {
        throw schemaError("E_MAXIMUM", path, `不能大于 ${schema.maximum}`);
      }
      if (schema.exclusiveMinimum !== undefined && value <= schema.exclusiveMinimum) {
        throw schemaError("E_EXCLUSIVE_MINIMUM", path, `必须大于 ${schema.exclusiveMinimum}`);
      }
      if (schema.exclusiveMaximum !== undefined && value >= schema.exclusiveMaximum) {
        throw schemaError("E_EXCLUSIVE_MAXIMUM", path, `必须小于 ${schema.exclusiveMaximum}`);
      }
      if (schema.multipleOf !== undefined && value % schema.multipleOf !== 0) {
        throw schemaError("E_MULTIPLE_OF", path, `必须是 ${schema.multipleOf} 的倍数`);
      }
    }
  };

  const validateFrame = (
    value,
    reference,
    allowRedactedOmissions = false,
    path = "$",
  ) => {
    validateSchema(value, reference.frameSchemas.request, path, allowRedactedOmissions);
    const method = findMethod(reference, value.method);
    if (!method) {
      throw new Error(`E_METHOD_UNKNOWN at ${path}.method: 未知方法 ${value.method}`);
    }
    validateSchema(
      value.params,
      method.paramsSchema,
      `${path}.params`,
      allowRedactedOmissions,
    );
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

  const validateStageSchema = (value, schema, path, allowRedactedOmissions, phase) => {
    try {
      validateSchema(value, schema, path, allowRedactedOmissions);
    } catch (error) {
      if (error && typeof error === "object") {
        error.phase = phase;
      }
      throw error;
    }
  };

  const validateEnvelopeRequest = (value, path, reference) => {
    validateStageSchema(value, reference.frameSchemas.request, path, false, "request");
  };

  const validateResponse = (
    value,
    path,
    expectedErrorCode,
    method,
    reference,
    allowRedactedOmissions = false,
  ) => {
    validateStageSchema(
      value,
      reference.frameSchemas.response,
      path,
      allowRedactedOmissions,
      "response",
    );
    const hasError = value.error !== undefined;
    if (hasError) {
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
      validateStageSchema(
        value.result,
        method.resultSchema,
        `${path}.result`,
        allowRedactedOmissions,
        "response",
      );
    }
  };

  const validateNotification = (value, path, reference) => {
    validateStageSchema(value, reference.frameSchemas.notification, path, false, "notification");
    const event = findEvent(reference, value.method);
    if (!event) {
      throw scenarioError("E_EVENT_UNKNOWN", `${path}.method`, `未知通知 ${value.method}`, "notification");
    }
    validateStageSchema(value.params, event.paramsSchema, `${path}.params`, true, "notification");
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
      if (SENSITIVE_FIELD_PATTERN.test(key)) {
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
          const validated = validateFrame(
            value,
            reference,
            true,
            `${stepPath}.${step.part}`,
          );
          pendingRequest = { id: value.id, method: validated.method };
        } else {
          validateEnvelopeRequest(value, `${stepPath}.${step.part}`, reference);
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
          reference,
          true,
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
    validateResponse,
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
