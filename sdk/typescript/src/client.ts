import {
  FrameTooLargeError,
  NdjsonTransport,
  type NdjsonTransportOptions,
  TransportClosedError,
} from "./transport.js";
import type {
  EventHandler,
  EventName,
  JsonObject,
  JsonValue,
  MethodName,
  ParamsByEvent,
  ParamsByMethod,
  ResultByMethod,
  RpcError,
  RpcResponse,
  Schema_id,
  Schema_initialize,
  Schema_initialized,
} from "./types.generated.js";

export interface ModerClientOptions extends NdjsonTransportOptions {
  requestTimeoutMs?: number;
}

export interface RequestOptions {
  timeoutMs?: number;
}

export interface InitializeOptions {
  sendOptional?: boolean;
}

export type ReverseRequestHandler = (
  params: JsonValue,
) => JsonObject | Promise<JsonObject>;

export function parseRpcId(value: unknown): Schema_id | null {
  if (typeof value === "number" && Number.isInteger(value)) {
    return value as Schema_id;
  }
  if (typeof value === "string" && value.length > 0) {
    return value as Schema_id;
  }
  return null;
}

function isJsonObject(value: unknown): value is JsonObject {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    return false;
  }
  const prototype = Object.getPrototypeOf(value);
  return (
    (prototype === Object.prototype || prototype === null) &&
    typeof (value as { toJSON?: unknown }).toJSON !== "function"
  );
}

export class ModerRpcError extends Error {
  public constructor(
    public readonly rpcCode: number,
    message: string,
    public readonly data: JsonValue | undefined,
  ) {
    super(message);
    this.name = "ModerRpcError";
  }
}

export class OutcomeUnknownError extends TransportClosedError {
  public readonly outcomeUnknown = true;

  public constructor(
    public readonly method: MethodName,
    public readonly requestId: string | number,
  ) {
    super(`No response for side-effecting MBP request ${method}; outcome is unknown`);
    this.name = "OutcomeUnknownError";
  }
}

export class RequestTimeoutError extends Error {
  public readonly code = "request_timeout";

  public constructor(
    public readonly method: MethodName,
    public readonly requestId: string | number,
  ) {
    super(`MBP request timed out: ${method}`);
    this.name = "RequestTimeoutError";
  }
}

type Pending = {
  method: MethodName;
  resolve: (result: unknown) => void;
  reject: (error: Error) => void;
  timer: NodeJS.Timeout;
  generation: number;
};

const SAFE_QUERY_METHODS = new Set<MethodName>([
  "capabilities/get",
  "capabilities/list",
  "server/info",
  "session/list",
  "session/load",
]);

export class ModerClient {
  public readonly transport: NdjsonTransport;
  private nextId = 1;
  private readonly pending = new Map<string | number, Pending>();
  private readonly eventHandlers = new Set<(event: unknown) => void>();
  private readonly reverseHandlers = new Map<string, ReverseRequestHandler>();
  private readonly defaultTimeoutMs: number;
  private initialized = false;

  public constructor(options: ModerClientOptions | NdjsonTransport) {
    this.transport = options instanceof NdjsonTransport ? options : new NdjsonTransport(options);
    this.defaultTimeoutMs = options instanceof NdjsonTransport ? 120_000 : options.requestTimeoutMs ?? 120_000;
    this.transport.onFrame((frame) =>
      this.handleFrame(frame, this.transport.connectionGeneration),
    );
    this.transport.on("exit", () => {
      this.initialized = false;
      this.rejectPending(new TransportClosedError());
    });
    this.transport.on("error", (error) => {
      if (error instanceof Error) {
        this.initialized = false;
        this.rejectPending(error, true);
      }
    });
  }

  public start(): void {
    if (this.transport.isOpen) {
      return;
    }
    this.transport.start();
  }

  public close(): void {
    this.initialized = false;
    this.transport.close();
    this.rejectPending(new TransportClosedError());
  }

  public onEvent(handler: (event: unknown) => void): () => void {
    this.eventHandlers.add(handler);
    return () => this.eventHandlers.delete(handler);
  }

  public onTypedEvent<E extends EventName>(
    eventName: E,
    handler: EventHandler<E>,
  ): () => void {
    return this.onEvent((event) => {
      if (
        !event ||
        typeof event !== "object" ||
        (event as { method?: string }).method !== eventName
      ) {
        return;
      }
      const candidate = event as {
        method: E;
        params: ParamsByEvent[E];
      };
      handler({
        jsonrpc: "2.0",
        method: candidate.method,
        params: candidate.params,
      });
    });
  }

  public sendNotification<E extends EventName>(
    method: E,
    params: ParamsByEvent[E],
  ): void {
    this.transport.send({
      jsonrpc: "2.0",
      method,
      params,
    });
  }

  public cancelRequest(requestId: string | number, reason?: string): void {
    const id = parseRpcId(requestId);
    if (id === null) {
      throw new RangeError("invalid RPC request ID");
    }
    this.sendNotification("request/cancel", {
      id,
      ...(reason === undefined ? {} : { reason }),
    });
  }

  public async loadSession(sessionId: string): Promise<ResultByMethod["session/load"]> {
    return this.request("session/load", { sessionId });
  }

  public async readSessionEvents(
    sessionId: string,
    fromSeq = 1,
    limit = 200,
  ): Promise<ResultByMethod["session/events"]> {
    return this.request("session/events", { sessionId, fromSeq, limit });
  }

  public async interruptTurn(
    sessionId: string,
    turnId?: string,
  ): Promise<ResultByMethod["turn/interrupt"]> {
    return this.request("turn/interrupt", {
      sessionId,
      ...(turnId === undefined ? {} : { turnId }),
    });
  }

  public onReverseRequest(method: string, handler: ReverseRequestHandler): () => void {
    this.reverseHandlers.set(method, handler);
    return () => {
      if (this.reverseHandlers.get(method) === handler) {
        this.reverseHandlers.delete(method);
      }
    };
  }

  public async initialize(
    params: Schema_initialize,
    options: InitializeOptions = {},
  ): Promise<Schema_initialized> {
    const initializeParams: Schema_initialize = options.sendOptional
      ? params
      : {
          protocolVersion: params.protocolVersion,
          ...(params.clientInfo === undefined ? {} : { clientInfo: params.clientInfo }),
        };
    const result = await this.request("initialize", initializeParams);
    this.initialized = true;
    return result as Schema_initialized;
  }

  public async request<M extends MethodName>(
    method: M,
    params: ParamsByMethod[M],
    options: RequestOptions = {},
  ): Promise<ResultByMethod[M]> {
    const id = this.nextId++;
    const timeoutMs = options.timeoutMs ?? this.defaultTimeoutMs;
    const generation = this.transport.connectionGeneration;
    const frame = {
      jsonrpc: "2.0" as const,
      id,
      method,
      params,
    };
    const result = new Promise<unknown>((resolve, reject) => {
      const timer = setTimeout(() => {
        const pending = this.pending.get(id);
        if (!pending) {
          return;
        }
        this.pending.delete(id);
        if (SAFE_QUERY_METHODS.has(method)) {
          reject(new RequestTimeoutError(method, id));
        } else {
          reject(new OutcomeUnknownError(method, id));
        }
      }, timeoutMs);
      this.pending.set(id, { method, resolve, reject, timer, generation });
    });
    try {
      this.transport.send(frame);
    } catch (error) {
      const pending = this.pending.get(id);
      if (pending) {
        clearTimeout(pending.timer);
        this.pending.delete(id);
      }
      throw error;
    }
    return result as Promise<ResultByMethod[M]>;
  }

  public async reconnect(initializeParams: Schema_initialize): Promise<Schema_initialized> {
    this.close();
    this.start();
    return this.initialize(initializeParams);
  }

  public get isInitialized(): boolean {
    return this.initialized;
  }

  private handleFrame(frame: unknown, generation: number): void {
    if (!frame || typeof frame !== "object") {
      return;
    }
    const candidate = frame as {
      id?: string | number;
      method?: string;
      result?: unknown;
      error?: RpcError;
    };
    if (candidate.method !== undefined && candidate.id !== undefined) {
      void this.handleReverseRequest(
        candidate.id,
        candidate.method,
        (candidate as { params?: JsonValue }).params,
        generation,
      ).catch((error) => this.failTransport(error));
      return;
    }
    if (candidate.method !== undefined) {
      for (const handler of this.eventHandlers) {
        handler(frame);
      }
      return;
    }
    if (candidate.id === undefined) {
      return;
    }
    const pending = this.pending.get(candidate.id);
    if (!pending || pending.generation !== generation) {
      return;
    }
    clearTimeout(pending.timer);
    this.pending.delete(candidate.id);
    if (candidate.error) {
      pending.reject(
        new ModerRpcError(candidate.error.code, candidate.error.message, candidate.error.data),
      );
      return;
    }
    pending.resolve(candidate.result);
  }

  private async handleReverseRequest(
    id: string | number,
    method: string,
    params: JsonValue | undefined,
    generation: number,
  ): Promise<void> {
    const responseId = parseRpcId(id);
    if (responseId === null) {
      this.sendResponse({
        jsonrpc: "2.0",
        id: null,
        error: { code: -32600, message: "invalid_request_id", data: { field: "id" } },
      }, generation);
      return;
    }
    const handler = this.reverseHandlers.get(method);
    if (!handler) {
      this.sendResponse({
        jsonrpc: "2.0",
        id: responseId,
        error: {
          code: -32601,
          message: `method_not_found: ${method}`,
          data: {},
        },
      }, generation);
      return;
    }
    let response: RpcResponse;
    try {
      const result = await handler(params ?? {});
      response = isJsonObject(result)
        ? { jsonrpc: "2.0", id: responseId, result }
        : {
            jsonrpc: "2.0",
            id: responseId,
            error: {
              code: -32603,
              message: "reverse handler returned a non-object result",
              data: {},
            },
          };
    } catch (handlerError) {
      response = {
        jsonrpc: "2.0",
        id: responseId,
        error: {
          code: -32603,
          message: handlerError instanceof Error ? handlerError.message : "reverse request failed",
          data: {},
        },
      };
    }
    this.sendResponse(response, generation);
  }

  private sendResponse(
    response: RpcResponse,
    generation = this.transport.connectionGeneration,
  ): void {
    if (generation !== this.transport.connectionGeneration || !this.transport.isOpen) {
      return;
    }
    try {
      this.transport.send(response);
    } catch (sendError) {
      if (!(sendError instanceof TransportClosedError)) {
        this.failTransport(sendError);
      }
    }
  }

  private failTransport(error: unknown): void {
    const failure = error instanceof Error ? error : new Error("MBP transport failed");
    this.transport.close();
    this.initialized = false;
    this.rejectPending(failure, true);
    try {
      this.transport.emit("error", failure);
    } catch {}
  }

  private rejectPending(error: Error, outcomeUnknown = false): void {
    for (const [id, pending] of this.pending) {
      clearTimeout(pending.timer);
      this.pending.delete(id);
      if ((outcomeUnknown || error instanceof TransportClosedError) && !SAFE_QUERY_METHODS.has(pending.method)) {
        pending.reject(new OutcomeUnknownError(pending.method, id));
      } else {
        pending.reject(error);
      }
    }
  }
}

export {
  FrameTooLargeError,
  NdjsonTransport,
  TransportClosedError,
};
