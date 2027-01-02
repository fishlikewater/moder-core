import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const PROTOCOL_VERSION = "mbp/1";
const CATALOG_VERSION = 1;
const SCRIPT_PATH = fileURLToPath(import.meta.url);
const DEFAULT_ROOT = path.resolve(path.dirname(SCRIPT_PATH), "..");

function sha256(content) {
  return createHash("sha256").update(content).digest("hex");
}

function readUtf8(file) {
  return readFileSync(file, { encoding: "utf8" });
}

function readJson(file) {
  return JSON.parse(readUtf8(file));
}

function relative(root, file) {
  return path.relative(root, file).replaceAll(path.sep, "/");
}

function requiredFile(root, relativePath) {
  const file = path.join(root, relativePath);
  if (!existsSync(file)) {
    throw new Error(`required MBP source is missing: ${relativePath}`);
  }
  return file;
}

function developerRuntimeFetchUrl(script) {
  const calls = [];
  const elements = new Map();
  const createElement = () => ({
    classList: { toggle() {} },
    dataset: {},
    innerHTML: "",
    textContent: "",
    value: "",
    addEventListener() {},
    querySelectorAll() {
      return [];
    },
  });
  const document = {
    documentElement: { dataset: {} },
    getElementById(id) {
      if (!elements.has(id)) {
        elements.set(id, createElement());
      }
      return elements.get(id);
    },
    querySelectorAll() {
      return [];
    },
  };
  const sandbox = {
    console,
    document,
    URL,
    localStorage: {
      getItem() {
        return null;
      },
      setItem() {},
    },
    fetch(url) {
      calls.push(url);
      return Promise.resolve({ ok: false, status: 404 });
    },
  };
  vm.runInNewContext(script, sandbox, { timeout: 1000 });
  return calls[0];
}

function refName(value, context) {
  if (typeof value !== "string" || !value.startsWith("#/$defs/")) {
    throw new Error(`invalid schema reference in ${context}: ${value ?? "<missing>"}`);
  }
  return value.slice("#/$defs/".length);
}

function validateAllSchemaRefs(node, defs, context = "$schema") {
  if (!node || typeof node !== "object") {
    return;
  }
  if (node.$ref !== undefined) {
    const ref = refName(node.$ref, context);
    if (!Object.prototype.hasOwnProperty.call(defs, ref)) {
      throw new Error(`dangling schema reference in ${context}: ${ref}`);
    }
  }
  if (Array.isArray(node)) {
    node.forEach((child, index) => validateAllSchemaRefs(child, defs, `${context}[${index}]`));
  } else {
    for (const [key, child] of Object.entries(node)) {
      validateAllSchemaRefs(child, defs, `${context}.${key}`);
    }
  }
}

function directRefs(node, context) {
  if (!node || typeof node !== "object") {
    return [];
  }
  if (node.$ref !== undefined) {
    return [refName(node.$ref, context)];
  }
  if (!Array.isArray(node.allOf)) {
    return [];
  }
  return node.allOf.map((entry, index) => {
    if (!entry || typeof entry !== "object" || entry.$ref === undefined) {
      throw new Error(`non-reference allOf entry in ${context}[${index}]`);
    }
    return refName(entry.$ref, `${context}[${index}]`);
  });
}

function methodNames(node, context) {
  if (node?.const && typeof node.const === "string") {
    return [node.const];
  }
  if (Array.isArray(node?.enum) && node.enum.every((value) => typeof value === "string")) {
    return [...node.enum];
  }
  throw new Error(`method branch has no const or string enum: ${context}`);
}

function ensureUnique(entries, key, label) {
  const seen = new Set();
  for (const entry of entries) {
    const value = entry[key];
    if (seen.has(value)) {
      throw new Error(`duplicate ${label}: ${value}`);
    }
    seen.add(value);
  }
}

function validateRefs(refs, knownRefs, context) {
  for (const ref of refs) {
    if (!knownRefs.has(ref)) {
      throw new Error(`dangling schema reference in ${context}: ${ref}`);
    }
  }
}

function deepEqual(left, right) {
  return JSON.stringify(left) === JSON.stringify(right);
}

function matchesType(value, type) {
  switch (type) {
    case "object":
      return value !== null && typeof value === "object" && !Array.isArray(value);
    case "array":
      return Array.isArray(value);
    case "string":
      return typeof value === "string";
    case "integer":
      return typeof value === "number" && Number.isInteger(value);
    case "number":
      return typeof value === "number" && Number.isFinite(value);
    case "boolean":
      return typeof value === "boolean";
    case "null":
      return value === null;
    default:
      throw new Error(`unsupported JSON Schema type: ${type}`);
  }
}

export function validateSchemaValue(value, node, root, pathName, errors) {
  if (node === true || node === undefined) {
    return;
  }
  if (node === false) {
    errors.push(`${pathName}: schema rejected the value`);
    return;
  }
  if (!node || typeof node !== "object") {
    errors.push(`${pathName}: invalid schema node`);
    return;
  }

  if (node.$ref !== undefined) {
    const ref = refName(node.$ref, pathName);
    const target = root.$defs?.[ref];
    if (target === undefined) {
      errors.push(`${pathName}: dangling schema reference ${ref}`);
    } else {
      validateSchemaValue(value, target, root, pathName, errors);
    }
  }
  if (node.const !== undefined && !deepEqual(value, node.const)) {
    errors.push(`${pathName}: expected const ${JSON.stringify(node.const)}`);
  }
  if (Array.isArray(node.enum) && !node.enum.some((item) => deepEqual(value, item))) {
    errors.push(`${pathName}: value is not in enum`);
  }
  if (node.type !== undefined) {
    const types = Array.isArray(node.type) ? node.type : [node.type];
    if (!types.some((type) => matchesType(value, type))) {
      errors.push(`${pathName}: expected type ${types.join("|")}`);
      return;
    }
  }

  if (Array.isArray(node.allOf)) {
    for (const [index, child] of node.allOf.entries()) {
      validateSchemaValue(value, child, root, `${pathName}.allOf[${index}]`, errors);
    }
  }
  if (Array.isArray(node.anyOf)) {
    const valid = node.anyOf.some((child) => {
      const childErrors = [];
      validateSchemaValue(value, child, root, pathName, childErrors);
      return childErrors.length === 0;
    });
    if (!valid) {
      errors.push(`${pathName}: no anyOf branch matched`);
    }
  }
  if (Array.isArray(node.oneOf)) {
    let matches = 0;
    for (const child of node.oneOf) {
      const childErrors = [];
      validateSchemaValue(value, child, root, pathName, childErrors);
      if (childErrors.length === 0) {
        matches += 1;
      }
    }
    if (matches !== 1) {
      errors.push(`${pathName}: expected exactly one oneOf branch, matched ${matches}`);
    }
  }
  if (node.not !== undefined) {
    const childErrors = [];
    validateSchemaValue(value, node.not, root, pathName, childErrors);
    if (childErrors.length === 0) {
      errors.push(`${pathName}: not condition matched`);
    }
  }
  if (node.if !== undefined) {
    const conditionErrors = [];
    validateSchemaValue(value, node.if, root, pathName, conditionErrors);
    const branch = conditionErrors.length === 0 ? node.then : node.else;
    if (branch !== undefined) {
      validateSchemaValue(value, branch, root, pathName, errors);
    }
  }

  if (typeof value === "string") {
    if (node.minLength !== undefined && value.length < node.minLength) {
      errors.push(`${pathName}: shorter than minLength ${node.minLength}`);
    }
    if (node.maxLength !== undefined && value.length > node.maxLength) {
      errors.push(`${pathName}: longer than maxLength ${node.maxLength}`);
    }
    if (node.pattern !== undefined && !new RegExp(node.pattern).test(value)) {
      errors.push(`${pathName}: does not match pattern ${node.pattern}`);
    }
  }
  if (typeof value === "number") {
    if (node.minimum !== undefined && value < node.minimum) {
      errors.push(`${pathName}: below minimum ${node.minimum}`);
    }
    if (node.maximum !== undefined && value > node.maximum) {
      errors.push(`${pathName}: above maximum ${node.maximum}`);
    }
  }
  if (Array.isArray(value)) {
    if (node.minItems !== undefined && value.length < node.minItems) {
      errors.push(`${pathName}: fewer than minItems ${node.minItems}`);
    }
    if (node.maxItems !== undefined && value.length > node.maxItems) {
      errors.push(`${pathName}: more than maxItems ${node.maxItems}`);
    }
    if (node.uniqueItems) {
      const serialized = value.map((item) => JSON.stringify(item));
      if (new Set(serialized).size !== serialized.length) {
        errors.push(`${pathName}: items are not unique`);
      }
    }
    const prefixItems = Array.isArray(node.prefixItems) ? node.prefixItems : [];
    for (let index = 0; index < prefixItems.length && index < value.length; index += 1) {
      validateSchemaValue(value[index], prefixItems[index], root, `${pathName}[${index}]`, errors);
    }
    if (Array.isArray(node.items)) {
      for (let index = 0; index < node.items.length && index < value.length; index += 1) {
        validateSchemaValue(value[index], node.items[index], root, `${pathName}[${index}]`, errors);
      }
    } else if (node.items !== undefined) {
      for (let index = prefixItems.length; index < value.length; index += 1) {
        validateSchemaValue(value[index], node.items, root, `${pathName}[${index}]`, errors);
      }
    }
  }
  if (value !== null && typeof value === "object" && !Array.isArray(value)) {
    if (Array.isArray(node.required)) {
      for (const key of node.required) {
        if (!Object.prototype.hasOwnProperty.call(value, key)) {
          errors.push(`${pathName}: missing required property ${key}`);
        }
      }
    }
    if (node.maxProperties !== undefined && Object.keys(value).length > node.maxProperties) {
      errors.push(`${pathName}: more than maxProperties ${node.maxProperties}`);
    }
    const properties = node.properties || {};
    for (const [key, child] of Object.entries(properties)) {
      if (Object.prototype.hasOwnProperty.call(value, key)) {
        validateSchemaValue(value[key], child, root, `${pathName}.${key}`, errors);
      }
    }
    if (node.additionalProperties === false) {
      for (const key of Object.keys(value)) {
        if (!Object.prototype.hasOwnProperty.call(properties, key)) {
          errors.push(`${pathName}: unexpected property ${key}`);
        }
      }
    } else if (node.additionalProperties && typeof node.additionalProperties === "object") {
      for (const [key, childValue] of Object.entries(value)) {
        if (!Object.prototype.hasOwnProperty.call(properties, key)) {
          validateSchemaValue(childValue, node.additionalProperties, root, `${pathName}.${key}`, errors);
        }
      }
    }
    if (node.dependentRequired) {
      for (const [key, requiredKeys] of Object.entries(node.dependentRequired)) {
        if (Object.prototype.hasOwnProperty.call(value, key)) {
          for (const requiredKey of requiredKeys) {
            if (!Object.prototype.hasOwnProperty.call(value, requiredKey)) {
              errors.push(`${pathName}: property ${key} requires ${requiredKey}`);
            }
          }
        }
      }
    }
  }
}

function validateFixtureSchemas(schema, fixtures, knownMethods) {
  for (const fixture of fixtures) {
    for (const [index, item] of (fixture.document.cases || []).entries()) {
      const context = `${fixture.name}/${item.name || `case-${index + 1}`}`;
      const responseErrorCode = item.response?.error?.code;
      if (item.frame?.id !== undefined && item.response === undefined) {
        throw new Error(`fixture ${context} request with id is missing a response`);
      }
      if (item.frame !== undefined) {
        const frameMethod = item.frame?.method;
        const deliberateUnknown =
          typeof frameMethod === "string" &&
          !knownMethods.has(frameMethod) &&
          responseErrorCode === -32601;
        const intentionallyInvalidRequest =
          responseErrorCode === -32600 ||
          responseErrorCode === -32602 ||
          responseErrorCode === -32009 ||
          responseErrorCode === -32012;
        if (!deliberateUnknown && !intentionallyInvalidRequest) {
          const frameErrors = [];
          validateSchemaValue(item.frame, schema, schema, `${context}.frame`, frameErrors);
          if (frameErrors.length > 0) {
            throw new Error(
              `fixture ${context} frame does not satisfy MBP schema: ${frameErrors.slice(0, 4).join("; ")}`,
            );
          }
        }
      }
      if (item.response !== undefined) {
        const responseErrors = [];
        validateSchemaValue(item.response, schema, schema, `${context}.response`, responseErrors);
        if (responseErrors.length > 0) {
          throw new Error(
            `fixture ${context} response does not satisfy MBP schema: ${responseErrors.slice(0, 4).join("; ")}`,
          );
        }
        if (
          item.frame?.id !== undefined &&
          item.response.id !== undefined &&
          !deepEqual(item.frame.id, item.response.id)
        ) {
          throw new Error(
            `fixture ${context} response id does not match frame id: frame=${JSON.stringify(item.frame.id)} response=${JSON.stringify(item.response.id)}`,
          );
        }
        if (
          item.frame !== undefined &&
          item.response.result !== undefined &&
          typeof item.frame.method === "string" &&
          knownMethods.has(item.frame.method)
        ) {
          const pairErrors = [];
          validateSchemaValue(
            { ...item.frame, result: item.response.result },
            schema.$defs.method,
            schema,
            `${context}.frame+response`,
            pairErrors,
          );
          if (pairErrors.length > 0) {
            throw new Error(
              `fixture ${context} frame/response pair does not satisfy MBP schema: ${pairErrors.slice(0, 4).join("; ")}`,
            );
          }
        }
      }
    }
  }
}

function fixtureFiles(root) {
  const directory = requiredFile(root, "fixtures/mbp");
  const names = readdirSync(directory)
    .filter((name) => name.endsWith(".json"))
    .sort();
  if (names.length === 0) {
    throw new Error("no MBP fixture JSON files found");
  }
  return names.map((name) => {
    const file = path.join(directory, name);
    const content = readUtf8(file);
    const document = JSON.parse(content);
    const expectedFixture = path.basename(name, ".json");
    if (document.fixture !== expectedFixture) {
      throw new Error(
        `fixture ${name} has mismatched fixture identifier: ${document.fixture ?? "<missing>"}`,
      );
    }
    if (document.protocolVersion !== PROTOCOL_VERSION) {
      throw new Error(
        `fixture ${name} has unsupported protocolVersion: ${document.protocolVersion ?? "<missing>"}`,
      );
    }
    if (!Array.isArray(document.cases)) {
      throw new Error(`fixture ${name} must contain a cases array`);
    }
    const caseNames = new Set();
    for (const [index, item] of document.cases.entries()) {
      if (!item || typeof item.name !== "string" || item.name.length === 0) {
        throw new Error(`fixture ${name} case ${index + 1} must have a non-empty name`);
      }
      if (item.direction !== "bridge->core" && item.direction !== "core->bridge") {
        throw new Error(
          `fixture ${name}/${item.name} has invalid direction: ${item.direction ?? "<missing>"}`,
        );
      }
      if (caseNames.has(item.name)) {
        throw new Error(`duplicate fixture case name in ${name}: ${item.name}`);
      }
      caseNames.add(item.name);
    }
    return {
      name,
      sha256: sha256(content),
      document,
    };
  });
}

function exampleRecord(fixture, item, index) {
  return {
    fixture: fixture.name,
    case: item.name || `case-${index + 1}`,
    direction: item.direction || "unknown",
    hasResponse: item.response !== undefined,
    errorCode: item.response?.error?.code ?? null,
    ...(item.frame === undefined ? {} : { frame: redactFixtureValue(item.frame) }),
    ...(item.response === undefined ? {} : { response: redactFixtureValue(item.response) }),
  };
}

function shouldOmitFixtureKey(key) {
  return /^(?:apiKey|authorization|access_token|token|secret|signature|base64|baseUrl|url|objective|prompt|input|newText|providerOptions)$/i.test(
    key,
  );
}

function redactFixtureValue(value, key = "") {
  if (key && shouldOmitFixtureKey(key)) {
    return undefined;
  }
  if (Array.isArray(value)) {
    return value
      .filter((item) => key !== "required" || !shouldOmitFixtureKey(item))
      .map((item) => redactFixtureValue(item));
  }
  if (typeof value === "string") {
    return value.replace(/https?:\/\/[^\s"'<>]+/gi, "<redacted-url>");
  }
  if (!value || typeof value !== "object") {
    return value;
  }
  return Object.fromEntries(
    Object.entries(value)
      .filter(([childKey]) => !shouldOmitFixtureKey(childKey))
      .map(([childKey, childValue]) => [childKey, redactFixtureValue(childValue, childKey)]),
  );
}

function combinePublicSchemas(left, right) {
  if (left === false || right === false) {
    return false;
  }
  if (left === true) {
    return right;
  }
  if (right === true) {
    return left;
  }
  const merged = {};
  for (const key of new Set([...Object.keys(left), ...Object.keys(right)])) {
    const leftValue = left[key];
    const rightValue = right[key];
    if (leftValue === undefined) {
      merged[key] = rightValue;
      continue;
    }
    if (rightValue === undefined || deepEqual(leftValue, rightValue)) {
      merged[key] = leftValue;
      continue;
    }
    if (key === "required" && Array.isArray(leftValue) && Array.isArray(rightValue)) {
      merged.required = [...new Set([...leftValue, ...rightValue])];
      continue;
    }
    if (
      key === "properties" &&
      leftValue &&
      rightValue &&
      typeof leftValue === "object" &&
      typeof rightValue === "object"
    ) {
      const properties = {};
      for (const name of new Set([...Object.keys(leftValue), ...Object.keys(rightValue)])) {
        properties[name] =
          leftValue[name] === undefined
            ? rightValue[name]
            : rightValue[name] === undefined
              ? leftValue[name]
              : combinePublicSchemas(leftValue[name], rightValue[name]);
      }
      merged.properties = properties;
      continue;
    }
    return { allOf: [left, right] };
  }
  return merged;
}

function publicSchema(source, defs, seen = new Set()) {
  if (source === true || source === false) {
    return source;
  }
  if (!source || typeof source !== "object") {
    return true;
  }
  const result = {};
  for (const key of [
    "type",
    "const",
    "enum",
    "minLength",
    "maxLength",
    "pattern",
    "format",
    "minimum",
    "maximum",
    "exclusiveMinimum",
    "exclusiveMaximum",
    "multipleOf",
    "minItems",
    "maxItems",
    "uniqueItems",
    "minContains",
    "maxContains",
    "minProperties",
    "maxProperties",
  ]) {
    if (source[key] !== undefined) {
      result[key] = source[key];
    }
  }
  if (Array.isArray(source.required)) {
    result.required = [...source.required];
  }
  if (source.dependentRequired && typeof source.dependentRequired === "object") {
    result.dependentRequired = Object.fromEntries(
      Object.entries(source.dependentRequired).map(([key, required]) => [key, [...required]]),
    );
  }
  if (source.properties && typeof source.properties === "object") {
    result.properties = Object.fromEntries(
      Object.entries(source.properties).map(([key, child]) => [
        key,
        publicSchema(child, defs, seen),
      ]),
    );
  }
  if (source.patternProperties && typeof source.patternProperties === "object") {
    result.patternProperties = Object.fromEntries(
      Object.entries(source.patternProperties).map(([pattern, child]) => [
        pattern,
        publicSchema(child, defs, seen),
      ]),
    );
  }
  if (source.dependentSchemas && typeof source.dependentSchemas === "object") {
    result.dependentSchemas = Object.fromEntries(
      Object.entries(source.dependentSchemas).map(([key, child]) => [
        key,
        publicSchema(child, defs, seen),
      ]),
    );
  }
  if (source.additionalProperties !== undefined) {
    result.additionalProperties = publicSchema(source.additionalProperties, defs, seen);
  }
  if (source.items !== undefined) {
    result.items = Array.isArray(source.items)
      ? source.items.map((child) => publicSchema(child, defs, seen))
      : publicSchema(source.items, defs, seen);
  }
  if (Array.isArray(source.prefixItems)) {
    result.prefixItems = source.prefixItems.map((child) => publicSchema(child, defs, seen));
  }
  if (source.contains !== undefined) {
    result.contains = publicSchema(source.contains, defs, seen);
  }
  if (source.propertyNames !== undefined) {
    result.propertyNames = publicSchema(source.propertyNames, defs, seen);
  }
  for (const key of ["oneOf", "anyOf", "allOf"]) {
    if (Array.isArray(source[key])) {
      result[key] = source[key].map((child) => publicSchema(child, defs, seen));
    }
  }
  if (source.not !== undefined) {
    result.not = publicSchema(source.not, defs, seen);
  }
  if (source.if !== undefined) {
    result.if = publicSchema(source.if, defs, seen);
  }
  if (source.then !== undefined) {
    result.then = publicSchema(source.then, defs, seen);
  }
  if (source.else !== undefined) {
    result.else = publicSchema(source.else, defs, seen);
  }
  if (source.$ref) {
    const name = refName(source.$ref, "public schema");
    const siblingKeys = Object.keys(result);
    if (seen.has(name)) {
      return siblingKeys.length === 0 ? true : result;
    }
    const resolved = publicSchema(defs[name], defs, new Set([...seen, name]));
    if (siblingKeys.length === 0) {
      return resolved;
    }
    return combinePublicSchemas(resolved, result);
  }
  return result;
}

function assertClosedPublicSchema(schema, path) {
  if (!schema || typeof schema !== "object") {
    return;
  }
  if (Object.prototype.hasOwnProperty.call(schema, "$ref")) {
    throw new Error(`public schema contains unresolved reference: ${path}`);
  }
  for (const key of ["properties", "patternProperties", "dependentSchemas", "$defs"]) {
    if (schema[key] && typeof schema[key] === "object") {
      for (const [name, child] of Object.entries(schema[key])) {
        assertClosedPublicSchema(child, `${path}.${key}.${name}`);
      }
    }
  }
  for (const key of ["items", "prefixItems"]) {
    if (Array.isArray(schema[key])) {
      schema[key].forEach((child, index) =>
        assertClosedPublicSchema(child, `${path}.${key}[${index}]`),
      );
    } else if (schema[key] !== undefined) {
      assertClosedPublicSchema(schema[key], `${path}.${key}`);
    }
  }
  for (const key of [
    "additionalProperties",
    "contains",
    "propertyNames",
    "not",
    "if",
    "then",
    "else",
  ]) {
    if (schema[key] !== undefined) {
      assertClosedPublicSchema(schema[key], `${path}.${key}`);
    }
  }
  for (const key of ["oneOf", "anyOf", "allOf"]) {
    if (Array.isArray(schema[key])) {
      schema[key].forEach((child, index) =>
        assertClosedPublicSchema(child, `${path}.${key}[${index}]`),
      );
    }
  }
}

function publicSchemaForRefs(refs, defs) {
  if (!Array.isArray(refs) || refs.length === 0) {
    return true;
  }
  return publicSchema(
    refs.length === 1
      ? { $ref: `#/$defs/${refs[0]}` }
      : { allOf: refs.map((ref) => ({ $ref: `#/$defs/${ref}` })) },
    defs,
  );
}

function sourceExamples(fixtures, knownMethods, knownEvents, errorCodes) {
  const methodExamples = new Map([...knownMethods].map((method) => [method, []]));
  const eventExamples = new Map([...knownEvents].map((event) => [event, []]));
  const errorExamples = new Map(errorCodes.map((code) => [code, []]));
  const negativeExamples = [];

  for (const fixture of fixtures) {
    const cases = fixture.document?.cases;
    if (!Array.isArray(cases)) {
      throw new Error(`fixture ${fixture.name} must contain a cases array`);
    }
    cases.forEach((item, index) => {
      if (!item || typeof item !== "object") {
        return;
      }
      const example = exampleRecord(fixture, item, index);
      if (item.response?.error?.code !== undefined) {
        const code = item.response.error.code;
        if (!Number.isInteger(code) || !errorCodes.includes(code)) {
          throw new Error(`fixture ${fixture.name}/${example.case} uses unknown error code: ${code}`);
        }
        errorExamples.get(code).push(example);
      }
      if (typeof item.frame?.method !== "string") {
        if (item.response?.error?.code === -32600) {
          negativeExamples.push(example);
        }
        return;
      }
      const method = item.frame.method;
      if (item.response?.error?.code === -32600) {
        negativeExamples.push(example);
      } else if (knownMethods.has(method)) {
        methodExamples.get(method).push(example);
      } else if (knownEvents.has(method)) {
        eventExamples.get(method).push(example);
      } else if (item.response?.error?.code === -32601) {
        negativeExamples.push(example);
      } else {
        throw new Error(`fixture ${fixture.name}/${example.case} references unknown method: ${method}`);
      }
    });
  }

  return { methodExamples, eventExamples, errorExamples, negativeExamples };
}

const DEVELOPER_CAPABILITIES = [
  {
    id: "handshake",
    title: "握手与协议",
    description: "建立 mbp/1 会话并确认 Core、Host 和可选能力的兼容边界。",
    prefixes: ["initialize", "server/"],
    eventPrefixes: [],
    prerequisites: ["initialize 必须是首个有效请求"],
    constraints: ["使用 UTF-8 NDJSON", "未知可选字段按兼容规则忽略"],
    fallback: "握手失败时停止发送后续请求，并将结构化错误显示给用户。",
  },
  {
    id: "capability-discovery",
    title: "能力发现",
    description: "在协商后查询平台、配置、会话和模型实际可用的 Core 能力。",
    prefixes: ["capabilities/"],
    eventPrefixes: [],
    prerequisites: ["initialize.capabilities.capabilityDiscovery=true"],
    constraints: ["只读查询不创建任务、不调用 Provider", "按 supported、available、reason 区分结果"],
    fallback: "未协商或不可用时保留旧 Host 路径，按 reason 展示降级说明。",
  },
  {
    id: "sessions",
    title: "会话与历史",
    description: "创建、加载、分叉、压缩和安全回放会话状态。",
    prefixes: ["session/", "job/"],
    eventPrefixes: ["session/", "job/", "summary"],
    prerequisites: ["先完成 initialize", "需要会话的请求携带有效 sessionId"],
    constraints: ["历史游标和稀疏页必须按 resyncRequired 处理", "不要把持久事件当作实时流重复拼接"],
    fallback: "session 不存在或历史需重同步时，保留当前 UI 状态并重新执行 session/load。",
  },
  {
    id: "turns",
    title: "回合执行",
    description: "提交模型回合、接收流式事件，并处理取消、重试和编辑。",
    prefixes: ["turn/"],
    eventPrefixes: ["turn/", "message/", "usage/"],
    prerequisites: ["已配置 Provider 和模型", "已创建 session"],
    constraints: ["accepted 不代表完成", "以 turn/completed 作为终态", "副作用请求不得因断线自动重发"],
    fallback: "失败、拒绝、截断或断流时读取结构化 error 和 completionDetails，不自动重放工具副作用。",
  },
  {
    id: "tools-and-approval",
    title: "工具与审批",
    description: "通过 Host 反向请求承载工具目录、调用和交互审批。",
    prefixes: ["host/"],
    eventPrefixes: ["tool/", "interaction/"],
    prerequisites: ["Host 在 initialize 中声明可响应的反向能力"],
    constraints: ["审批范围由 Host 决定", "工具输入和结果按 Schema 传输", "拒绝不能扩大权限"],
    fallback: "Host 不支持或拒绝时返回结构化失败，不把未执行的工具标记为成功。",
  },
  {
    id: "goals-and-runtime",
    title: "Goal 与运行控制",
    description: "设置目标、预算和运行中控制参数，并观察后台任务。",
    prefixes: ["goal/", "background/"],
    eventPrefixes: ["goal/", "background/", "todo/"],
    prerequisites: ["已创建 session", "Goal 调整需使用 Core 返回的 effectiveLimits"],
    constraints: ["预算只能单调收紧或按合同调整", "后台事件以 jobId 和 sessionId 关联"],
    fallback: "不支持 Goal 或后台能力时保持普通 turn 路径，并显示 capability reason。",
  },
  {
    id: "provider-configuration",
    title: "Provider 配置",
    description: "声明聊天、图片和其他媒体模型，让 Core 进行能力校验和协议映射。",
    prefixes: ["config/providers/set"],
    eventPrefixes: [],
    prerequisites: ["先完成 initialize", "由 Host 持有凭证并传入受控配置"],
    constraints: ["Provider 特有字段不直接扩散到公共协议", "模型声明不等同于上游已开通"],
    fallback: "配置无效或能力未声明时返回结构化错误，不创建回合或媒体任务。",
  },
  {
    id: "media",
    title: "图片与视频媒体",
    description: "提交统一媒体任务并通过状态事件读取文件元数据或失败原因。",
    prefixes: ["media/"],
    eventPrefixes: ["media/"],
    prerequisites: ["先查询 media 能力", "为目标媒体类型配置模型"],
    constraints: ["Core 只返回受控文件元数据", "Provider 特有字段放在受控扩展中", "不把静态能力当作已开通额度"],
    fallback: "媒体适配器不可用时返回 sandbox_unavailable、provider_error 或 unsupported capability，不伪造任务。",
  },
  {
    id: "mcp-and-extensions",
    title: "MCP 与扩展",
    description: "配置 MCP Server、资源、提示词和扩展生命周期状态。",
    prefixes: ["config/mcp/", "mcp/"],
    eventPrefixes: ["hook/"],
    prerequisites: ["显式配置 MCP Server 或扩展来源", "按 capability 和权限策略协商"],
    constraints: ["敏感配置不写入文档或事件", "列表分页和断线恢复遵循各自合同"],
    fallback: "扩展缺失、拒绝或超时时，Core 返回结构化错误，不静默放大权限。",
  },
  {
    id: "workspace-and-safety",
    title: "工作区与安全策略",
    description: "声明工作区、执行策略、沙箱和文件回滚边界。",
    prefixes: ["workspace/"],
    eventPrefixes: ["request/"],
    prerequisites: ["Host 明确传入工作区和执行策略"],
    constraints: ["不可用沙箱 fail-closed", "文件回滚先预检外部冲突", "普通进程不能冒称隔离执行"],
    fallback: "平台能力不可用时保留 sandbox_unavailable，并由 Host 决定是否不执行或换环境。",
  },
];

const DEVELOPER_ERROR_TITLES = new Map([
  [-32700, "解析错误"],
  [-32600, "请求信封无效"],
  [-32601, "方法不存在"],
  [-32602, "参数无效"],
  [-32603, "Core 内部错误"],
  [-32000, "Core 尚未初始化"],
  [-32001, "会话不存在"],
  [-32002, "资源忙或回合冲突"],
  [-32003, "请求已取消"],
  [-32004, "权限被拒绝"],
  [-32005, "Provider 调用失败"],
  [-32006, "模型配置无效"],
  [-32007, "工具调用失败"],
  [-32008, "能力不支持或不可用"],
  [-32009, "请求负载过大"],
  [-32010, "资源繁忙"],
  [-32011, "请求被 Hook 阻断"],
  [-32012, "协议版本不支持"],
  [-32013, "媒体任务不存在"],
  [-32014, "Job 不存在"],
]);

const QUICKSTARTS = [
  {
    id: "handshake",
    title: "无密钥握手",
    description: "只发送 initialize，确认协议版本、Core 能力和可选能力协商结果。",
    fixtures: [{ fixture: "initialize.json", case: "initialize_ok" }],
    steps: ["启动 moder-core --stdio", "发送 initialize", "保存 result.capabilities"],
    fallback: "旧 Core 忽略未知可选能力时，Host 继续使用已有字段；不发送未协商方法。",
  },
  {
    id: "minimal-conversation",
    title: "最小对话",
    description: "先配置模型、创建会话，再启动回合并等待 turn/completed。",
    fixtures: [
      { fixture: "config.json", case: "config_providers_set" },
      { fixture: "session.json", case: "session_create_root" },
      { fixture: "turn.json", case: "turn_start" },
      { fixture: "events.json", case: "turn_completed_end_turn" },
    ],
    steps: ["config/providers/set", "session/create", "turn/start", "按 turnId 等待 turn/completed"],
    fallback: "accepted 只表示受理；失败时显示 turn/completed.error.message，不从 stderr 猜原因。",
  },
  {
    id: "cancel-and-replay",
    title: "取消与恢复",
    description: "使用 request/cancel、session/load 和 session/events 处理断线、取消和历史恢复。",
    fixtures: [
      { fixture: "turn.json", case: "turn_interrupt" },
      { fixture: "session.json", case: "session_load" },
      { fixture: "session.json", case: "session_events" },
    ],
    steps: ["记录 request id、turnId 和 seq", "发送取消或重连后 session/load", "根据 recovery/resyncRequired 继续读取"],
    fallback: "不要因回复丢失而自动重复有副作用的请求；使用 idempotencyKey 或显式查询确认结果。",
  },
];

const PLAYGROUND_SCENARIOS = [
  {
    id: "handshake",
    title: "握手与通知",
    description: "演练 initialize 请求、响应以及随后到达的 session/updated 通知。",
    steps: [
      { kind: "request", fixture: "initialize.json", case: "initialize_ok", part: "frame" },
      { kind: "response", fixture: "initialize.json", case: "initialize_ok", part: "response" },
      { kind: "notification", fixture: "events.json", case: "session_updated", part: "frame" },
    ],
  },
  {
    id: "conversation",
    title: "回合与流式事件",
    description: "演练创建会话、启动回合，以及 turn/message 事件的只读顺序。",
    steps: [
      { kind: "request", fixture: "config.json", case: "config_providers_set", part: "frame" },
      { kind: "response", fixture: "config.json", case: "config_providers_set", part: "response" },
      { kind: "request", fixture: "session.json", case: "session_create_root", part: "frame" },
      { kind: "response", fixture: "session.json", case: "session_create_root", part: "response" },
      { kind: "request", fixture: "turn.json", case: "turn_start", part: "frame" },
      { kind: "response", fixture: "turn.json", case: "turn_start", part: "response" },
      { kind: "notification", fixture: "events.json", case: "turn_started", part: "frame" },
      { kind: "notification", fixture: "events.json", case: "message_delta_text", part: "frame" },
      { kind: "notification", fixture: "events.json", case: "message_completed", part: "frame" },
      { kind: "notification", fixture: "events.json", case: "turn_completed_end_turn", part: "frame" },
    ],
  },
  {
    id: "error",
    title: "结构化错误",
    description: "演练无效参数请求与可直接展示的 JSON-RPC 错误响应。",
    steps: [
      {
        kind: "request",
        fixture: "errors.json",
        case: "invalid_params",
        part: "frame",
        expectedErrorCode: -32602,
      },
      {
        kind: "response",
        fixture: "errors.json",
        case: "invalid_params",
        part: "response",
        expectedErrorCode: -32602,
      },
    ],
  },
  {
    id: "cancel-and-recover",
    title: "取消与恢复",
    description: "演练 turn/interrupt 后通过 session/load 和 session/events 恢复状态。",
    steps: [
      { kind: "request", fixture: "turn.json", case: "turn_interrupt", part: "frame" },
      { kind: "response", fixture: "turn.json", case: "turn_interrupt", part: "response" },
      { kind: "request", fixture: "session.json", case: "session_load", part: "frame" },
      { kind: "response", fixture: "session.json", case: "session_load", part: "response" },
      { kind: "request", fixture: "session.json", case: "session_events", part: "frame" },
      { kind: "response", fixture: "session.json", case: "session_events", part: "response" },
    ],
  },
  {
    id: "capability-fallback",
    title: "能力降级",
    description: "演练未识别方法的结构化失败，Host 可据此停止发送未协商能力。",
    steps: [
      {
        kind: "request",
        fixture: "errors.json",
        case: "method_not_found",
        part: "frame",
        expectedErrorCode: -32601,
      },
      {
        kind: "response",
        fixture: "errors.json",
        case: "method_not_found",
        part: "response",
        expectedErrorCode: -32601,
      },
    ],
  },
];

function developerCapabilityForName(name, event = false) {
  const definitions = DEVELOPER_CAPABILITIES.filter((definition) => {
    const prefixes = event ? definition.eventPrefixes : definition.prefixes;
    return prefixes.some((prefix) => name === prefix || name.startsWith(prefix));
  });
  return definitions[0]?.id || "protocol";
}

function developerFamilyLabel(name) {
  const prefix = name.split("/")[0];
  return new Map([
    ["capabilities", "能力发现"],
    ["config", "配置"],
    ["goal", "Goal"],
    ["host", "Host 反向调用"],
    ["job", "后台 Job"],
    ["media", "媒体"],
    ["mcp", "MCP"],
    ["request", "请求控制"],
    ["server", "Core 服务"],
    ["session", "会话"],
    ["turn", "回合"],
    ["workspace", "工作区"],
  ]).get(prefix) || "MBP v1";
}

function developerPrerequisites(entry) {
  if (entry.direction === "core->bridge") {
    return ["Host 必须在 initialize.capabilities 中声明对应反向响应"];
  }
  if (entry.name === "initialize") {
    return ["必须是首个有效请求"];
  }
  if (entry.name.startsWith("server/")) {
    return ["先完成 initialize"];
  }
  if (entry.name.startsWith("config/")) {
    return ["先完成 initialize"];
  }
  if (entry.name.startsWith("turn/")) {
    return ["已完成 initialize", "已创建 session", "已配置可用模型"];
  }
  return ["先完成 initialize", "按方法参数提供必要的 sessionId 或配置"];
}

function developerFallback(examples) {
  if (examples.length > 0) {
    return "不支持、拒绝或失败时读取结构化错误；不要从未确认的响应推断成功，也不要自动重复有副作用请求。";
  }
  return "当前没有独立 golden fixture；先查询 Schema 和 capabilities，再按 -32601、-32008 或具体错误回退。";
}

function developerMethod(entry, defs) {
  return {
    ...entry,
    paramsSchema: entry.paramsSchema ?? publicSchemaForRefs(entry.paramsRefs, defs),
    resultSchema: entry.resultSchema ?? publicSchemaForRefs(entry.resultRefs, defs),
    capability: developerCapabilityForName(entry.name),
    family: developerFamilyLabel(entry.name),
    title: `${developerFamilyLabel(entry.name)} · ${entry.name}`,
    summary: `${developerFamilyLabel(entry.name)}方法；参数、结果和错误引用以 MBP Schema 为准。`,
    prerequisites: developerPrerequisites(entry),
    constraints: [
      "只发送 Schema 声明的字段",
      entry.direction === "core->bridge" ? "由 Core 反向请求 Host，必须正确响应或拒绝" : "按 bridge->core 方向发送",
    ],
    fallback: developerFallback(entry.examples),
  };
}

function developerEvent(entry, defs) {
  return {
    ...entry,
    paramsSchema: entry.paramsSchema ?? publicSchemaForRefs(entry.paramsRefs, defs),
    capability: developerCapabilityForName(entry.name, true),
    family: developerFamilyLabel(entry.name),
    title: `${developerFamilyLabel(entry.name)}事件 · ${entry.name}`,
    summary: "通知没有 JSON-RPC id；按 sessionId、seq 和事件字段更新本地状态。",
    prerequisites: ["完成 initialize", "按事件携带的 sessionId 和 seq 关联状态"],
    constraints: ["不要把 transient 流事件当作永久历史", "终态事件必须可重放且不可重复确认"],
    fallback: "事件缺失或断线时使用 session/load、session/events 或 job/status 查询恢复，不凭空补造成功状态。",
  };
}

function developerError(entry) {
  const title = DEVELOPER_ERROR_TITLES.get(entry.code) || `错误码 ${entry.code}`;
  return {
    ...entry,
    title,
    summary: "Core 返回的结构化错误；message 可直接展示，data 仅按 Schema 读取。",
    fallback: "保留 code、message 和 data，按错误类别决定重试、降级或停止；未知错误不得当作成功。",
  };
}

function buildFrameSchemas(defs) {
  const callEnvelope = publicSchema(defs.callEnvelope, defs);
  const callProperties = callEnvelope?.properties;
  if (
    !callProperties ||
    typeof callProperties !== "object" ||
    !Array.isArray(callEnvelope.required) ||
    !defs.method?.if ||
    !defs.method?.then?.properties?.id ||
    !defs.method?.else?.properties?.id ||
    defs.request?.properties?.result === undefined ||
    defs.notification?.properties?.id === undefined ||
    defs.notification?.properties?.result === undefined
  ) {
    throw new Error("MBP schema lacks authoritative frame envelope definitions");
  }
  return {
    request: {
      type: "object",
      required: [
        ...new Set([...callEnvelope.required, ...(defs.method.required || ["id"])]),
      ],
      properties: {
        ...callProperties,
        result: publicSchema(defs.request.properties.result, defs),
      },
      if: {
        required: ["method"],
        ...publicSchema(defs.method.if, defs),
      },
      then: {
        properties: {
          id: publicSchema(defs.method.then.properties.id, defs),
        },
      },
      else: {
        properties: {
          id: publicSchema(defs.method.else.properties.id, defs),
        },
      },
    },
    response: publicSchema(defs.response, defs),
    notification: {
      type: "object",
      required: [...callEnvelope.required],
      properties: {
        ...callProperties,
        id: publicSchema(defs.notification.properties.id, defs),
        result: publicSchema(defs.notification.properties.result, defs),
      },
    },
  };
}

function validateDeveloperReference(catalog, reference) {
  for (const [name, schema] of Object.entries(reference.frameSchemas)) {
    assertClosedPublicSchema(schema, `frame ${name} schema`);
  }
  for (const method of reference.methods) {
    assertClosedPublicSchema(method.paramsSchema, `method ${method.name} paramsSchema`);
    assertClosedPublicSchema(method.resultSchema, `method ${method.name} resultSchema`);
  }
  for (const event of reference.events) {
    assertClosedPublicSchema(event.paramsSchema, `event ${event.name} paramsSchema`);
  }
  const claimedMethods = new Set(reference.capabilities.flatMap((entry) => entry.methods));
  const missingMethods = catalog.methods
    .map((entry) => entry.name)
    .filter((name) => !claimedMethods.has(name));
  if (missingMethods.length > 0) {
    throw new Error(`developer reference misses methods: ${missingMethods.join(", ")}`);
  }
  const claimedEvents = new Set(reference.capabilities.flatMap((entry) => entry.events));
  const missingEvents = catalog.events
    .map((entry) => entry.name)
    .filter((name) => !claimedEvents.has(name));
  if (missingEvents.length > 0) {
    throw new Error(`developer reference misses events: ${missingEvents.join(", ")}`);
  }
  const knownExamples = new Set(
    [...catalog.methods, ...catalog.events, ...catalog.errors]
      .flatMap((entry) => entry.examples || [])
      .map((example) => `${example.fixture}#${example.case}`),
  );
  for (const quickstart of reference.quickstarts) {
    for (const fixture of quickstart.fixtures || []) {
      const key = `${fixture.fixture}#${fixture.case}`;
      if (!knownExamples.has(key)) {
        throw new Error(`developer quickstart references unknown fixture: ${key}`);
      }
    }
  }
  const scenarioExamples = new Map(
    [...catalog.methods, ...catalog.events, ...catalog.errors]
      .flatMap((entry) => entry.examples || [])
      .map((example) => [`${example.fixture}#${example.case}`, example]),
  );
  for (const scenario of reference.scenarios || []) {
    if (!Array.isArray(scenario.steps) || scenario.steps.length === 0) {
      throw new Error(`developer scenario has no steps: ${scenario.id}`);
    }
    for (const [index, step] of scenario.steps.entries()) {
      const key = `${step.fixture}#${step.case}`;
      const example = scenarioExamples.get(key);
      if (!example) {
        throw new Error(`developer scenario references unknown fixture: ${scenario.id}/${key}`);
      }
      if (step.part === "frame" && example.frame === undefined) {
        throw new Error(`developer scenario frame is missing: ${scenario.id}/steps[${index}]`);
      }
      if (step.part === "response" && example.response === undefined) {
        throw new Error(`developer scenario response is missing: ${scenario.id}/steps[${index}]`);
      }
      if (!["request", "response", "notification"].includes(step.kind)) {
        throw new Error(`developer scenario has invalid step kind: ${scenario.id}/steps[${index}]`);
      }
      if (!["frame", "response"].includes(step.part)) {
        throw new Error(`developer scenario has invalid step part: ${scenario.id}/steps[${index}]`);
      }
      if (step.expectedErrorCode !== undefined && example.errorCode !== step.expectedErrorCode) {
        throw new Error(
          `developer scenario error mismatch: ${scenario.id}/steps[${index}] expected ${step.expectedErrorCode}`,
        );
      }
      if (step.kind === "notification" && step.part !== "frame") {
        throw new Error(`developer scenario notification must use frame: ${scenario.id}/steps[${index}]`);
      }
    }
  }
}

export function buildDeveloperReference(catalog) {
  const capabilities = DEVELOPER_CAPABILITIES.map((definition) => ({
    id: definition.id,
    title: definition.title,
    description: definition.description,
    methods: catalog.methods
      .filter((entry) => definition.prefixes.some((prefix) => entry.name === prefix || entry.name.startsWith(prefix)))
      .map((entry) => entry.name),
    events: catalog.events
      .filter((entry) => definition.eventPrefixes.some((prefix) => entry.name === prefix || entry.name.startsWith(prefix)))
      .map((entry) => entry.name),
    prerequisites: definition.prerequisites,
    constraints: definition.constraints,
    fallback: definition.fallback,
  }));
  const reference = {
    referenceVersion: 1,
    protocolVersion: catalog.protocolVersion,
    catalogVersion: catalog.catalogVersion,
    source: {
      catalogPath: "schema/mbp-catalog.json",
      schemaPath: catalog.schema.path,
      schemaSha256: catalog.schema.sha256,
      fixtures: catalog.fixtures,
    },
    frameSchemas: buildFrameSchemas(catalog.schemaDefs),
    capabilities,
    methods: catalog.methods.map((entry) => developerMethod(entry, catalog.schemaDefs)),
    events: catalog.events.map((entry) => developerEvent(entry, catalog.schemaDefs)),
    errors: catalog.errors.map(developerError),
    quickstarts: QUICKSTARTS,
    scenarios: PLAYGROUND_SCENARIOS,
    fallbacks: [
      {
        id: "old-core",
        title: "旧 Core / 未协商能力",
        description: "只使用旧 Host 已知字段和方法；新方法、新参数和新通知必须先确认 capability。",
        steps: ["保留 initialize 的旧字段", "忽略未知可选响应字段", "不发送未协商方法"],
      },
      {
        id: "unsupported-capability",
        title: "能力不可用",
        description: "区分 supported、available 和 reason，不把能力声明当作当前 Provider 已开通。",
        steps: ["读取 reason 和 sources", "展示可执行替代路径", "不创建假任务、不静默放大权限"],
      },
    ],
  };
  validateDeveloperReference(catalog, reference);
  return reference;
}

export function renderDeveloperReference(reference) {
  return json(reference);
}

function generatedCatalog(root) {
  const schemaFile = requiredFile(root, "schema/mbp-v1.schema.json");
  const schemaText = readUtf8(schemaFile);
  const schema = JSON.parse(schemaText);
  const defs = schema.$defs;
  if (!defs?.method?.oneOf || !defs?.notification?.allOf || !defs?.error?.properties?.code?.enum) {
    throw new Error("MBP schema lacks method, notification, or error definitions");
  }
  validateAllSchemaRefs(schema, defs);
  const knownRefs = new Set(Object.keys(defs));

  const methodEntries = [];
  for (const [branchIndex, branch] of defs.method.oneOf.entries()) {
    const names = methodNames(branch.properties?.method, `$defs.method.oneOf[${branchIndex}]`);
    const paramsRefs = directRefs(
      branch.properties?.params,
      `$defs.method.oneOf[${branchIndex}].params`,
    );
    const resultRefs = directRefs(
      branch.properties?.result,
      `$defs.method.oneOf[${branchIndex}].result`,
    );
    const errorRefs = directRefs(
      branch.properties?.error,
      `$defs.method.oneOf[${branchIndex}].error`,
    );
    for (const name of names) {
      methodEntries.push({
        name,
        direction: name.startsWith("host/") ? "core->bridge" : "bridge->core",
        paramsRefs,
        resultRefs,
        errorRefs,
        paramsSchema: publicSchema(
          branch.properties?.params === undefined ? true : branch.properties.params,
          defs,
        ),
        resultSchema: publicSchema(
          branch.properties?.result === undefined ? true : branch.properties.result,
          defs,
        ),
      });
    }
  }
  ensureUnique(methodEntries, "name", "method");
  for (const entry of methodEntries) {
    validateRefs(entry.paramsRefs, knownRefs, `method ${entry.name} params`);
    validateRefs(entry.resultRefs, knownRefs, `method ${entry.name} result`);
    validateRefs(entry.errorRefs, knownRefs, `method ${entry.name} error`);
  }

  const eventEntries = [];
  for (const [branchIndex, branch] of defs.notification.allOf.entries()) {
    const name = branch.if?.properties?.method?.const;
    if (typeof name !== "string") {
      throw new Error(`notification branch has no method const: $defs.notification.allOf[${branchIndex}]`);
    }
    const paramsRefs = directRefs(
      branch.then?.properties?.params,
      `$defs.notification.allOf[${branchIndex}].params`,
    );
    eventEntries.push({
      name,
      directions: name === "request/cancel" ? ["bridge->core", "core->bridge"] : ["core->bridge"],
      paramsRefs,
      paramsSchema: publicSchema(
        branch.then?.properties?.params === undefined ? true : branch.then.properties.params,
        defs,
      ),
    });
  }
  ensureUnique(eventEntries, "name", "notification");
  const methodNamesSet = new Set(methodEntries.map((entry) => entry.name));
  for (const event of eventEntries) {
    if (methodNamesSet.has(event.name)) {
      throw new Error(`method and notification share a name: ${event.name}`);
    }
  }
  for (const entry of eventEntries) {
    validateRefs(entry.paramsRefs, knownRefs, `notification ${entry.name} params`);
  }

  const errorCodes = [...defs.error.properties.code.enum].sort((left, right) => left - right);
  if (!errorCodes.every((code) => Number.isInteger(code))) {
    throw new Error("MBP error codes must be integers");
  }
  if (new Set(errorCodes).size !== errorCodes.length) {
    throw new Error("duplicate MBP error code");
  }

  const fixtures = fixtureFiles(root);
  const knownMethods = new Set(methodEntries.map((entry) => entry.name));
  const knownEvents = new Set(eventEntries.map((entry) => entry.name));
  const examples = sourceExamples(fixtures, knownMethods, knownEvents, errorCodes);
  validateFixtureSchemas(schema, fixtures, knownMethods);

  const methods = methodEntries
    .sort((left, right) => left.name.localeCompare(right.name))
    .map((entry) => {
      const { paramsSchema, resultSchema, ...catalogEntry } = entry;
      const method = {
        ...catalogEntry,
        examples: examples.methodExamples.get(entry.name) || [],
      };
      Object.defineProperty(method, "paramsSchema", {
        value: paramsSchema,
        enumerable: false,
      });
      Object.defineProperty(method, "resultSchema", {
        value: resultSchema,
        enumerable: false,
      });
      return method;
    });
  const events = eventEntries
    .sort((left, right) => left.name.localeCompare(right.name))
    .map((entry) => {
      const { paramsSchema, ...catalogEntry } = entry;
      const event = {
        ...catalogEntry,
        examples: examples.eventExamples.get(entry.name) || [],
      };
      Object.defineProperty(event, "paramsSchema", {
        value: paramsSchema,
        enumerable: false,
      });
      return event;
    });
  const errors = errorCodes.map((code) => ({
    code,
    examples: examples.errorExamples.get(code) || [],
  }));
  for (const method of methods) {
    const expected = method.direction;
    for (const example of method.examples) {
      if (example.direction !== expected) {
        throw new Error(
          `direction mismatch for ${method.name}: expected ${expected}, got ${example.direction}`,
        );
      }
    }
  }
  for (const event of events) {
    for (const example of event.examples) {
      if (!event.directions.includes(example.direction)) {
        throw new Error(
          `direction mismatch for notification ${event.name}: ${example.direction}`,
        );
      }
    }
  }

  const catalog = {
    catalogVersion: CATALOG_VERSION,
    protocolVersion: PROTOCOL_VERSION,
    schema: {
      path: relative(root, schemaFile),
      sha256: sha256(schemaText),
    },
    fixtures: fixtures.map(({ name, sha256: digest }) => ({
      path: `fixtures/mbp/${name}`,
      sha256: digest,
    })),
    methods,
    reverseRequests: methods.filter((method) => method.direction === "core->bridge"),
    events,
    errors,
    negativeExamples: examples.negativeExamples,
  };
  Object.defineProperty(catalog, "schemaDefs", {
    value: defs,
    enumerable: false,
  });
  return catalog;
}

function json(value) {
  return JSON.stringify(value, null, 2) + "\n";
}

function mbtString(value) {
  return JSON.stringify(value);
}

function mbtStrings(values) {
  return `[${values.map(mbtString).join(", ")}]`;
}

function renderExample(example) {
  return `{ fixture: ${mbtString(example.fixture)}, case_name: ${mbtString(example.case)}, direction: ${mbtString(example.direction)} }`;
}

function renderExamples(examples) {
  return `[${examples.map(renderExample).join(", ")}]`;
}

function renderMoonbit(catalog) {
  const lines = [
    "// Generated by scripts/generate-mbp.mjs. Do not edit by hand.",
    `pub let catalog_version : Int = ${catalog.catalogVersion}`,
    `pub let catalog_protocol_version : String = ${mbtString(catalog.protocolVersion)}`,
    `pub let catalog_schema_sha256 : String = ${mbtString(catalog.schema.sha256)}`,
    "",
    "pub(all) struct CatalogExample {",
    "  fixture : String",
    "  case_name : String",
    "  direction : String",
    "}",
    "",
    "pub(all) struct CatalogMethod {",
    "  name : String",
    "  direction : String",
    "  params_refs : Array[String]",
    "  result_refs : Array[String]",
    "  error_refs : Array[String]",
    "  examples : Array[CatalogExample]",
    "}",
    "",
    "pub(all) struct CatalogEvent {",
    "  name : String",
    "  directions : Array[String]",
    "  params_refs : Array[String]",
    "  examples : Array[CatalogExample]",
    "}",
    "",
    "pub(all) struct CatalogError {",
    "  code : Int",
    "  examples : Array[CatalogExample]",
    "}",
    "",
    "pub let catalog_methods : Array[CatalogMethod] = [",
  ];
  for (const method of catalog.methods) {
    lines.push(
      `  { name: ${mbtString(method.name)}, direction: ${mbtString(method.direction)}, params_refs: ${mbtStrings(method.paramsRefs)}, result_refs: ${mbtStrings(method.resultRefs)}, error_refs: ${mbtStrings(method.errorRefs)}, examples: ${renderExamples(method.examples)} },`,
    );
  }
  lines.push("]", "", "pub let catalog_events : Array[CatalogEvent] = [");
  for (const event of catalog.events) {
    lines.push(
      `  { name: ${mbtString(event.name)}, directions: ${mbtStrings(event.directions)}, params_refs: ${mbtStrings(event.paramsRefs)}, examples: ${renderExamples(event.examples)} },`,
    );
  }
  lines.push("]", "", "pub let catalog_reverse_requests : Array[CatalogMethod] = [");
  for (const request of catalog.reverseRequests) {
    lines.push(
      `  { name: ${mbtString(request.name)}, direction: ${mbtString(request.direction)}, params_refs: ${mbtStrings(request.paramsRefs)}, result_refs: ${mbtStrings(request.resultRefs)}, error_refs: ${mbtStrings(request.errorRefs)}, examples: ${renderExamples(request.examples)} },`,
    );
  }
  lines.push("]", "", "pub let catalog_errors : Array[CatalogError] = [");
  for (const error of catalog.errors) {
    lines.push(
      `  { code: ${error.code}, examples: ${renderExamples(error.examples)} },`,
    );
  }
  lines.push("]", "");
  return lines.join("\n");
}

export function buildCatalog(root = DEFAULT_ROOT) {
  return generatedCatalog(path.resolve(root));
}

export function renderCatalog(catalog) {
  return json(catalog);
}

export function renderCatalogMoonbit(catalog) {
  return renderMoonbit(catalog);
}

function tsLiteral(value) {
  return JSON.stringify(value);
}

function tsObjectType(node) {
  const properties = node.properties || {};
  const required = new Set(node.required || []);
  const entries = Object.entries(properties).map(([key, child]) => {
    const optional = required.has(key) ? "" : "?";
    return `  ${JSON.stringify(key)}${optional}: ${tsType(child)};`;
  });
  if (node.additionalProperties !== false && Object.keys(properties).length === 0) {
    const valueType =
      node.additionalProperties === true || node.additionalProperties === undefined
        ? "JsonValue"
        : tsType(node.additionalProperties);
    entries.push(`  [key: string]: ${valueType};`);
  }
  return entries.length === 0 ? "Record<string, never>" : `{\n${entries.join("\n")}\n}`;
}

function isObjectShape(node) {
  return (
    node.type === "object" ||
    node.properties !== undefined ||
    node.additionalProperties !== undefined ||
    node.required !== undefined
  );
}

function tsType(node) {
  if (node === true || node === undefined) {
    return "JsonValue";
  }
  if (node === false) {
    return "never";
  }
  if (!node || typeof node !== "object") {
    return "JsonValue";
  }
  if (node.const !== undefined) {
    return tsLiteral(node.const);
  }
  if (Array.isArray(node.enum)) {
    return node.enum.map((value) => tsLiteral(value)).join(" | ") || "never";
  }
  if (Array.isArray(node.type)) {
    return node.type.map((type) => tsType({ type })).join(" | ");
  }
  if (node.type === "array") {
    if (Array.isArray(node.prefixItems)) {
      const prefix = node.prefixItems.map((child) => tsType(child));
      if (prefix.length === 0) {
        return `Array<${tsType(node.items || true)}>`;
      }
      if (node.items === false) {
        return `[${prefix.join(", ")}]`;
      }
      if (node.items === undefined || node.items === true) {
        return `[${prefix.join(", ")}, ...JsonValue[]]`;
      }
      const rest = Array.isArray(node.items) ? "JsonValue" : tsType(node.items);
      return `[${prefix.join(", ")}, ...Array<${rest}>]`;
    }
    return `Array<${tsType(node.items || true)}>`;
  }
  const parts = [];
  if (node.$ref !== undefined) {
    parts.push(`Schema_${refName(node.$ref, "typescript")}`);
  }
  if (Array.isArray(node.allOf)) {
    for (const branch of node.allOf) {
      if (branch && typeof branch === "object" && (branch.if !== undefined || branch.then !== undefined)) {
        continue;
      }
      parts.push(tsType(branch));
    }
  }
  if (isObjectShape(node)) {
    parts.push(tsObjectType(node));
  }
  if (Array.isArray(node.oneOf) || Array.isArray(node.anyOf)) {
    const branches = node.oneOf || node.anyOf;
    parts.push(`(${branches.map((branch) => tsType(branch)).join(" | ") || "never"})`);
  }
  if (parts.length > 0) {
    return [...new Set(parts)].join(" & ");
  }
  switch (node.type) {
    case "string":
      return "string";
    case "integer":
    case "number":
      return "number";
    case "boolean":
      return "boolean";
    case "null":
      return "null";
    default:
      return "JsonValue";
  }
}

function tsErrorType(errorSchema) {
  const properties = errorSchema?.properties || {};
  const codes = Array.isArray(properties.code?.enum) ? properties.code.enum : [];
  const messageType = tsType(properties.message || true);
  const baseDataType = tsType(properties.data || true);
  const branches = [];
  const specializedCodes = new Set();
  let conditional = errorSchema;
  while (conditional?.if) {
    const code = conditional.if?.properties?.code?.const;
    if (typeof code !== "number") {
      break;
    }
    specializedCodes.add(code);
    const dataSchema = conditional.then?.properties?.data;
    let dataType = baseDataType;
    if (dataSchema !== undefined) {
      const specificType = tsType(dataSchema);
      if (specificType !== baseDataType) {
        dataType = `${specificType} & ${baseDataType}`;
      }
    }
    branches.push({ code: tsLiteral(code), dataType });
    conditional = conditional.else;
  }
  const remainingCodes = codes.filter((code) => !specializedCodes.has(code));
  if (remainingCodes.length > 0 || branches.length === 0) {
    branches.push({
      code: remainingCodes.map(tsLiteral).join(" | ") || "number",
      dataType: baseDataType,
    });
  }
  return `(${branches
    .map(
      ({ code, dataType }) =>
        `{\n  "code": ${code};\n  "message": ${messageType};\n  "data": ${dataType};\n}`,
    )
    .join(" | ")})`;
}

function tsResponseShape(defs) {
  const response = defs.response || {};
  const branches = Array.isArray(response.oneOf) ? response.oneOf : [];
  const success = branches.find((branch) => branch?.required?.includes("result")) || {};
  const failure = branches.find((branch) => branch?.required?.includes("error")) || {};
  const failureElseBranches = Array.isArray(failure.else?.oneOf) ? failure.else.oneOf : [];
  const parseErrorCode = failure.if?.properties?.error?.properties?.code?.const;
  const nullIdCodes = [
    ...new Set(
      failureElseBranches.flatMap(
        (branch) => branch?.properties?.error?.properties?.code?.enum || [],
      ),
    ),
  ];
  const failureIdSchema = failureElseBranches
    .map((branch) => branch?.properties?.id)
    .find((schema) => schema !== undefined && schema.type !== "null");
  if (failureIdSchema === undefined) {
    throw new Error("TypeScript emitter cannot locate the non-null failure response ID schema");
  }
  return {
    resultType: tsType(success.properties?.result || true),
    successIdType: tsType(success.properties?.id || { $ref: "#/$defs/id" }),
    failureIdType: tsType(failureIdSchema),
    parseErrorCode,
    nullIdCodes,
  };
}

function tsResponseFailureBranches(defs) {
  const { failureIdType, parseErrorCode, nullIdCodes } = tsResponseShape(defs);
  const errorCodes = defs.error?.properties?.code?.enum || [];
  const nonParseErrorCodes = errorCodes.filter((code) => code !== parseErrorCode);
  const makeBranch = (idTypeText, errorTypeText) =>
    `{\n  "jsonrpc": "2.0";\n  "method"?: never;\n  "params"?: never;\n  "id": ${idTypeText};\n  "result"?: never;\n  "error": ${errorTypeText};\n}`;
  const branches = [];
  if (parseErrorCode !== undefined) {
    branches.push(
      makeBranch(
        "null",
        `Schema_error & { "code": ${tsLiteral(parseErrorCode)} }`,
      ),
    );
  }
  if (nullIdCodes.length > 0) {
    branches.push(
      makeBranch(
        "null",
        `Schema_error & { "code": ${nullIdCodes.map(tsLiteral).join(" | ")} }`,
      ),
    );
  }
  branches.push(
    makeBranch(
      failureIdType,
      nonParseErrorCodes.length > 0
        ? `Schema_error & { "code": ${nonParseErrorCodes.map(tsLiteral).join(" | ")} }`
        : "Schema_error",
    ),
  );
  return branches;
}

function tsResponseType(defs) {
  const { successIdType, resultType } = tsResponseShape(defs);
  const success =
    `{\n  "jsonrpc": "2.0";\n  "method"?: never;\n  "params"?: never;\n  "id": ${successIdType};\n  "result": ${resultType};\n  "error"?: never;\n}`;
  return [success, ...tsResponseFailureBranches(defs)].join(" | ");
}

function tsRpcIdType(idSchema) {
  const branches = idSchema?.oneOf;
  const isInteger = (branch) =>
    branch?.type === "integer" &&
    Object.keys(branch).length === 1;
  const isNonEmptyString = (branch) =>
    branch?.type === "string" &&
    branch.minLength === 1 &&
    Object.keys(branch).length === 2;
  if (
    Array.isArray(branches) &&
    branches.length === 2 &&
    branches.some(isInteger) &&
    branches.some(isNonEmptyString)
  ) {
    return "(number | string) & { readonly [rpcIdBrand]: true }";
  }
  throw new Error("TypeScript emitter cannot encode the $defs.id constraints");
}

function renderTypeScript(root) {
  const schema = readJson(requiredFile(root, "schema/mbp-v1.schema.json"));
  const defs = schema.$defs || {};
  const rpcIdType = tsRpcIdType(defs.id);
  const lines = [
    "// Generated by scripts/generate-mbp.mjs. Do not edit by hand.",
    `export const protocolVersion = ${tsLiteral(PROTOCOL_VERSION)} as const;`,
    "",
    "export type JsonPrimitive = string | number | boolean | null;",
    "export type JsonObject = { [key: string]: JsonValue };",
    "export type JsonValue = JsonPrimitive | JsonValue[] | JsonObject;",
    "",
    "declare const rpcIdBrand: unique symbol;",
    "",
  ];
  for (const name of Object.keys(defs).sort()) {
    if (name === "response") {
      lines.push(`export type Schema_response = ${tsResponseType(defs)};`, "");
    } else if (name === "error") {
      lines.push(`export type Schema_error = ${tsErrorType(defs[name])};`, "");
    } else if (name === "id") {
      lines.push(`export type Schema_id = ${rpcIdType};`, "");
    } else {
      lines.push(`export type Schema_${name} = ${tsType(defs[name])};`, "");
    }
  }

  const methodBranches = defs.method?.oneOf || [];
  const methodParams = new Map();
  const methodResults = new Map();
  for (const branch of methodBranches) {
    const names = methodNames(branch.properties?.method, "$defs.method");
    for (const name of names) {
      methodParams.set(name, tsType(branch.properties?.params || true));
      methodResults.set(name, tsType(branch.properties?.result || true));
    }
  }
  const eventBranches = defs.notification?.allOf || [];
  const eventParams = new Map();
  for (const branch of eventBranches) {
    const name = branch.if?.properties?.method?.const;
    if (typeof name === "string") {
      eventParams.set(name, tsType(branch.then?.properties?.params || true));
    }
  }
  const renderMap = (name, entries) => {
    lines.push(`export interface ${name} {`);
    for (const [key, value] of [...entries].sort(([left], [right]) => left.localeCompare(right))) {
      lines.push(`  ${JSON.stringify(key)}: ${value};`);
    }
    lines.push("}", "");
  };
  lines.push(
    `export type MethodName = ${[...methodParams.keys()].sort().map(tsLiteral).join(" | ")};`,
    `export type EventName = ${[...eventParams.keys()].sort().map(tsLiteral).join(" | ")};`,
    "",
  );
  renderMap("ParamsByMethod", methodParams);
  renderMap("ResultByMethod", methodResults);
  renderMap("ParamsByEvent", eventParams);
  const errorCodes = defs.error?.properties?.code?.enum || [];
  lines.push(
    `export type ErrorCode = ${errorCodes.map(tsLiteral).join(" | ") || "number"};`,
    "export interface RpcRequest<M extends MethodName = MethodName> {",
    "  jsonrpc: \"2.0\";",
    "  id: Schema_id;",
    "  method: M;",
    "  params: ParamsByMethod[M];",
    "}",
    "export interface RpcNotification<E extends EventName = EventName> {",
    "  jsonrpc: \"2.0\";",
    "  method: E;",
    "  params: ParamsByEvent[E];",
    "}",
    "export type RpcError = Schema_error;",
    "export interface RpcSuccess<T extends JsonObject = JsonObject> {",
    "  jsonrpc: \"2.0\";",
    "  method?: never;",
    "  params?: never;",
    "  id: Schema_id;",
    "  result: T;",
    "  error?: never;",
    "}",
    `export type RpcFailure = ${tsResponseFailureBranches(defs).join(" | ")};`,
    "export type RpcResponse<T extends JsonObject = JsonObject> = RpcSuccess<T> | RpcFailure;",
    "export type EventHandler<E extends EventName = EventName> = (",
    "  event: RpcNotification<E>,",
    ") => void;",
    "",
  );
  return lines.join("\n");
}

export function generatedPaths(root = DEFAULT_ROOT) {
  const resolved = path.resolve(root);
  return {
    catalog: path.join(resolved, "schema", "mbp-catalog.json"),
    moonbit: path.join(resolved, "protocol", "catalog.generated.mbt"),
    reference: path.join(resolved, "docs", "assets", "mbp-reference.generated.json"),
    typescript: path.join(resolved, "sdk", "typescript", "src", "types.generated.ts"),
  };
}

export function writeGenerated(root = DEFAULT_ROOT) {
  const catalog = buildCatalog(root);
  const reference = buildDeveloperReference(catalog);
  const paths = generatedPaths(root);
  mkdirSync(path.dirname(paths.catalog), { recursive: true });
  mkdirSync(path.dirname(paths.moonbit), { recursive: true });
  mkdirSync(path.dirname(paths.reference), { recursive: true });
  mkdirSync(path.dirname(paths.typescript), { recursive: true });
  writeFileSync(paths.catalog, renderCatalog(catalog), { encoding: "utf8" });
  writeFileSync(paths.moonbit, renderCatalogMoonbit(catalog), { encoding: "utf8" });
  writeFileSync(paths.reference, renderDeveloperReference(reference), { encoding: "utf8" });
  writeFileSync(paths.typescript, renderTypeScript(root), { encoding: "utf8" });
  return { catalog, reference, paths };
}

export function validateDeveloperPageSources(root = DEFAULT_ROOT, sources = {}) {
  const resolved = path.resolve(root);
  const pageFile = path.join(resolved, "docs", "developers.html");
  const scriptFile = path.join(resolved, "docs", "assets", "developers.js");
  const page = sources.page ?? readUtf8(pageFile);
  const script = sources.script ?? readUtf8(scriptFile);
  const assetUrls = [...page.matchAll(/\b(?:src|href)="([^"]+)"/g)].map(
    (match) => match[1],
  );
  for (const url of assetUrls) {
    if (url.startsWith("#")) {
      continue;
    }
    if (
      /^(?:[A-Za-z][A-Za-z0-9+.-]*:|\/\/|\/)/.test(url) ||
      /(?:^|\/)\.\.(?:\/|$)/.test(url)
    ) {
      throw new Error(`developer page uses unsafe asset URL: ${url}`);
    }
    const target = path.join(path.dirname(pageFile), url);
    if (!existsSync(target)) {
      throw new Error(`developer page references missing asset: ${url}`);
    }
  }
  if (!assetUrls.includes("assets/developers.js")) {
    throw new Error("developer page must load assets/developers.js");
  }
  const referenceMatch = script.match(/const referenceUrl = "([^"]+)";/);
  if (!referenceMatch || !/^assets\/[A-Za-z0-9._-]+\.json$/.test(referenceMatch[1])) {
    throw new Error("developer reference URL must be a local generated JSON asset");
  }
  const referencePath = path.join(path.dirname(pageFile), referenceMatch[1]);
  const expectedReferencePath = path.join(
    resolved,
    "docs",
    "assets",
    "mbp-reference.generated.json",
  );
  if (
    path.normalize(referencePath) !== path.normalize(expectedReferencePath) ||
    !existsSync(referencePath)
  ) {
    throw new Error("developer reference URL must point to the generated reference");
  }
  if (developerRuntimeFetchUrl(script) !== referenceMatch[1]) {
    throw new Error("developer reference helper must return the local reference URL");
  }
  if (!script.includes("fetch(localReferenceUrl(referenceUrl),")) {
    throw new Error("developer reference fetch must use localReferenceUrl");
  }
  if (
    !script.includes(String.raw`if (!/^assets\/[A-Za-z0-9._-]+\.json$/.test(value))`)
  ) {
    throw new Error("developer reference URL guard is missing");
  }
  if (
    !script.includes(String.raw`if (!/^[A-Za-z0-9._-]+\.json$/.test(fixture))`)
  ) {
    throw new Error("fixture filename guard is missing");
  }
  if (!script.includes("return `../fixtures/mbp/${encodeURIComponent(fixture)}`;")) {
    throw new Error("fixture links must stay under ../fixtures/mbp");
  }
  return {
    ok: true,
    assetUrls,
    referenceUrl: referenceMatch[1],
  };
}

export function checkGenerated(root = DEFAULT_ROOT) {
  const catalog = buildCatalog(root);
  const reference = buildDeveloperReference(catalog);
  validateDeveloperPageSources(root);
  const paths = generatedPaths(root);
  const expected = [
    [paths.catalog, renderCatalog(catalog)],
    [paths.moonbit, renderCatalogMoonbit(catalog)],
    [paths.reference, renderDeveloperReference(reference)],
    [paths.typescript, renderTypeScript(root)],
  ];
  const stale = expected
    .filter(([file, content]) => !existsSync(file) || readUtf8(file) !== content)
    .map(([file]) => relative(path.resolve(root), file));
  return { ok: stale.length === 0, stale, catalog, reference };
}

function main(argv) {
  const root = DEFAULT_ROOT;
  if (argv.length === 0) {
    writeGenerated(root);
    return;
  }
  if (argv.length === 1 && argv[0] === "--check") {
    const result = checkGenerated(root);
    if (!result.ok) {
      throw new Error(`MBP generated files are stale: ${result.stale.join(", ")}`);
    }
    return;
  }
  throw new Error("usage: node scripts/generate-mbp.mjs [--check]");
}

if (process.argv[1] && path.resolve(process.argv[1]) === SCRIPT_PATH) {
  try {
    main(process.argv.slice(2));
  } catch (error) {
    console.error(error instanceof Error ? error.message : error);
    process.exitCode = 1;
  }
}
