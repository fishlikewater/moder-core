(() => {
  const input = document.getElementById("playground-input");
  const output = document.getElementById("playground-output");
  const runButton = document.querySelector("[data-playground-run]");
  const loadButton = document.querySelector("[data-playground-load]");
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

  const loadReference = async () => {
    const response = await fetch(referenceUrl, { cache: "no-store" });
    if (!response.ok) {
      throw new Error(`协议快照加载失败（HTTP ${response.status}）`);
    }
    return response.json();
  };

  globalThis.ModerPlayground = { findMethod, validateFrame };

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
})();
