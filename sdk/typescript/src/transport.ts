import { spawn, type ChildProcessWithoutNullStreams } from "node:child_process";
import { EventEmitter } from "node:events";

export interface NdjsonTransportOptions {
  command: string;
  args?: string[];
  cwd?: string;
  env?: NodeJS.ProcessEnv;
  maxFrameBytes?: number;
}

export type FrameHandler = (frame: unknown) => void;

export class TransportClosedError extends Error {
  public readonly code = "transport_closed";

  public constructor(message = "Moder Core transport closed") {
    super(message);
    this.name = "TransportClosedError";
  }
}

export class FrameTooLargeError extends Error {
  public readonly code = "frame_too_large";

  public constructor(public readonly sizeBytes: number, public readonly maxBytes: number) {
    super(`MBP frame exceeds ${maxBytes} bytes`);
    this.name = "FrameTooLargeError";
  }
}

export class NdjsonTransport extends EventEmitter {
  private readonly options: Required<Pick<NdjsonTransportOptions, "maxFrameBytes">>;
  private readonly frameHandlers = new Set<FrameHandler>();
  private child: ChildProcessWithoutNullStreams | undefined;
  private buffer = Buffer.alloc(0);
  private closed = false;
  private generation = 0;

  public constructor(options: NdjsonTransportOptions) {
    super();
    this.options = {
      maxFrameBytes: options.maxFrameBytes ?? 8 * 1024 * 1024,
    };
    this.command = options.command;
    this.args = options.args ?? [];
    this.cwd = options.cwd;
    this.env = options.env;
  }

  public readonly command: string;
  public readonly args: string[];
  public readonly cwd: string | undefined;
  public readonly env: NodeJS.ProcessEnv | undefined;

  public get isOpen(): boolean {
    return this.child !== undefined && !this.closed;
  }

  public get connectionGeneration(): number {
    return this.generation;
  }

  public onFrame(handler: FrameHandler): () => void {
    this.frameHandlers.add(handler);
    return () => this.frameHandlers.delete(handler);
  }

  public start(): void {
    if (this.child !== undefined) {
      return;
    }
    this.closed = false;
    this.buffer = Buffer.alloc(0);
    const child = spawn(this.command, this.args, {
      cwd: this.cwd,
      env: this.env === undefined ? process.env : { ...process.env, ...this.env },
      stdio: ["pipe", "pipe", "pipe"],
      windowsHide: true,
    });
    this.generation += 1;
    this.child = child;
    child.stdout.on("data", (chunk: Buffer | string) => {
      if (this.child !== child || this.closed) {
        return;
      }
      this.consume(chunk instanceof Buffer ? chunk : Buffer.from(chunk));
    });
    child.stderr.on("data", (chunk: Buffer | string) => {
      if (this.child !== child || this.closed) {
        return;
      }
      this.emit("stderr", chunk instanceof Buffer ? chunk.toString("utf8") : chunk);
    });
    child.once("error", (error) => {
      if (this.child !== child || this.closed) {
        return;
      }
      this.emit("error", error);
    });
    child.once("exit", (code, signal) => {
      if (this.child !== child) {
        return;
      }
      this.closed = true;
      this.child = undefined;
      this.emit("exit", code, signal);
    });
  }

  public send(frame: unknown): void {
    if (!this.child || this.closed || !this.child.stdin.writable) {
      throw new TransportClosedError();
    }
    const text = JSON.stringify(frame);
    const bytes = Buffer.byteLength(text, "utf8");
    if (bytes > this.options.maxFrameBytes) {
      throw new FrameTooLargeError(bytes, this.options.maxFrameBytes);
    }
    this.child.stdin.write(`${text}\n`, "utf8");
  }

  public close(): void {
    const child = this.child;
    this.closed = true;
    this.child = undefined;
    if (!child) {
      return;
    }
    child.stdin.end();
    if (!child.killed) {
      child.kill();
    }
  }

  private consume(chunk: Buffer): void {
    this.buffer = Buffer.concat([this.buffer, chunk]);
    while (true) {
      const newline = this.buffer.indexOf(0x0a);
      if (newline < 0) {
        if (this.buffer.length > this.options.maxFrameBytes) {
          const error = new FrameTooLargeError(this.buffer.length, this.options.maxFrameBytes);
          this.emit("error", error);
          this.close();
        }
        return;
      }
      const line = this.buffer.subarray(0, newline);
      this.buffer = this.buffer.subarray(newline + 1);
      const frameBytes = line.length > 0 && line[line.length - 1] === 0x0d
        ? line.subarray(0, line.length - 1)
        : line;
      if (frameBytes.length > this.options.maxFrameBytes) {
        const error = new FrameTooLargeError(frameBytes.length, this.options.maxFrameBytes);
        this.emit("error", error);
        this.close();
        return;
      }
      if (frameBytes.length === 0) {
        continue;
      }
      try {
        const frame = JSON.parse(frameBytes.toString("utf8")) as unknown;
        for (const handler of this.frameHandlers) {
          handler(frame);
        }
        this.emit("frame", frame);
      } catch (error) {
        this.emit("error", error);
        this.close();
        return;
      }
    }
  }
}
