import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { gunzipSync, gzipSync } from "node:zlib";

const BLOCK_SIZE = 512;
const MAX_PACKAGE_BYTES = 256 * 1024 * 1024;
const MAX_FILES = 64;

function encodeOctal(value, width) {
  const octal = value.toString(8);
  if (octal.length > width - 1) {
    throw new Error(`tar value does not fit field: ${value}`);
  }
  return `${octal.padStart(width - 1, "0")}\0`;
}

function decodeOctal(buffer, offset, length, label) {
  const raw = buffer
    .subarray(offset, offset + length)
    .toString("ascii")
    .replace(/\0.*$/, "")
    .trim();
  if (!/^[0-7]+$/.test(raw)) {
    throw new Error(`invalid tar ${label}`);
  }
  const value = Number.parseInt(raw, 8);
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new Error(`tar ${label} out of range`);
  }
  return value;
}

function validateEntryName(name) {
  if (
    typeof name !== "string" ||
    name.length === 0 ||
    name.length > 100 ||
    name.includes("\\") ||
    name.startsWith("/") ||
    /^[A-Za-z]:/.test(name)
  ) {
    throw new Error(`unsafe package entry name: ${String(name)}`);
  }
  const segments = name.split("/");
  if (segments.some((segment) => segment === "" || segment === "." || segment === "..")) {
    throw new Error(`unsafe package entry name: ${name}`);
  }
  return name;
}

function ustarHeader({ name, size, mode, mtime }) {
  const header = Buffer.alloc(BLOCK_SIZE, 0);
  header.write(name, 0, 100, "utf8");
  header.write(encodeOctal(mode, 8), 100, 8, "ascii");
  header.write(encodeOctal(0, 8), 108, 8, "ascii");
  header.write(encodeOctal(0, 8), 116, 8, "ascii");
  header.write(encodeOctal(size, 12), 124, 12, "ascii");
  header.write(encodeOctal(mtime, 12), 136, 12, "ascii");
  header.fill(0x20, 148, 156);
  header.write("0", 156, 1, "ascii");
  header.write("ustar\0", 257, 6, "ascii");
  header.write("00", 263, 2, "ascii");
  header.write("root", 265, 4, "ascii");
  header.write("root", 297, 4, "ascii");
  header.write(encodeOctal(0, 8), 329, 8, "ascii");
  header.write(encodeOctal(0, 8), 337, 8, "ascii");
  let checksum = 0;
  for (const byte of header) {
    checksum += byte;
  }
  header.write(`${checksum.toString(8).padStart(6, "0")}\0 `, 148, 8, "ascii");
  return header;
}

function parseHeader(header) {
  const name = header.subarray(0, 100).toString("utf8").replace(/\0.*$/, "");
  const prefix = header.subarray(345, 500).toString("utf8").replace(/\0.*$/, "");
  const fullName = validateEntryName(prefix.length > 0 ? `${prefix}/${name}` : name);
  const type = String.fromCharCode(header[156] || 0x30);
  if (type !== "0" && type !== "\0") {
    throw new Error(`unsupported tar entry type for ${fullName}`);
  }
  const size = decodeOctal(header, 124, 12, `size for ${fullName}`);
  if (size > MAX_PACKAGE_BYTES) {
    throw new Error(`package entry too large: ${fullName}`);
  }
  const expected = decodeOctal(header, 148, 8, `checksum for ${fullName}`);
  const checksumHeader = Buffer.from(header);
  checksumHeader.fill(0x20, 148, 156);
  let actual = 0;
  for (const byte of checksumHeader) {
    actual += byte;
  }
  if (actual !== expected) {
    throw new Error(`invalid tar checksum for ${fullName}`);
  }
  return { name: fullName, size };
}

export function createTarGz(entries, { mtime = 0 } = {}) {
  if (!Array.isArray(entries) || entries.length === 0 || entries.length > MAX_FILES) {
    throw new Error("package must contain between 1 and 64 files");
  }
  const seen = new Set();
  const chunks = [];
  for (const entry of entries) {
    const name = validateEntryName(entry.name);
    if (seen.has(name)) {
      throw new Error(`duplicate package entry: ${name}`);
    }
    seen.add(name);
    const data = Buffer.isBuffer(entry.data) ? entry.data : Buffer.from(entry.data);
    if (data.length > MAX_PACKAGE_BYTES) {
      throw new Error(`package entry too large: ${name}`);
    }
    const mode = entry.mode ?? 0o644;
    chunks.push(ustarHeader({ name, size: data.length, mode, mtime }));
    chunks.push(data);
    const padding = (BLOCK_SIZE - (data.length % BLOCK_SIZE)) % BLOCK_SIZE;
    if (padding > 0) {
      chunks.push(Buffer.alloc(padding, 0));
    }
  }
  chunks.push(Buffer.alloc(BLOCK_SIZE * 2, 0));
  return gzipSync(Buffer.concat(chunks), { level: 9 });
}

export function readTarGz(buffer) {
  if (!Buffer.isBuffer(buffer) || buffer.length === 0 || buffer.length > MAX_PACKAGE_BYTES) {
    throw new Error("invalid package size");
  }
  let data;
  try {
    data = gunzipSync(buffer);
  } catch {
    throw new Error("package is not valid gzip data");
  }
  if (data.length < BLOCK_SIZE * 2 || data.length % BLOCK_SIZE !== 0) {
    throw new Error("package is not a valid tar archive");
  }
  const files = new Map();
  let offset = 0;
  let ended = false;
  while (offset + BLOCK_SIZE <= data.length) {
    const header = data.subarray(offset, offset + BLOCK_SIZE);
    if (header.every((byte) => byte === 0)) {
      ended = true;
      break;
    }
    if (files.size >= MAX_FILES) {
      throw new Error(`package has too many files (limit ${MAX_FILES})`);
    }
    const parsed = parseHeader(header);
    if (files.has(parsed.name)) {
      throw new Error(`duplicate package entry: ${parsed.name}`);
    }
    offset += BLOCK_SIZE;
    if (offset + parsed.size > data.length) {
      throw new Error(`truncated package entry: ${parsed.name}`);
    }
    files.set(parsed.name, Buffer.from(data.subarray(offset, offset + parsed.size)));
    offset += parsed.size;
    const padding = (BLOCK_SIZE - (parsed.size % BLOCK_SIZE)) % BLOCK_SIZE;
    offset += padding;
  }
  if (!ended) {
    throw new Error("package is missing end-of-archive marker");
  }
  return files;
}

export function sha256Buffer(buffer) {
  return createHash("sha256").update(buffer).digest("hex");
}

export function packCorePackage({
  binaryPath,
  binaryName,
  manifest,
  archivePath,
  mtime = 0,
}) {
  const binary = readFileSync(binaryPath);
  const normalizedManifest = {
    ...manifest,
    binary: binaryName,
    binarySha256: sha256Buffer(binary),
  };
  const manifestBuffer = Buffer.from(`${JSON.stringify(normalizedManifest, null, 2)}\n`, "utf8");
  const archive = createTarGz(
    [
      { name: "manifest.json", data: manifestBuffer, mode: 0o644 },
      { name: binaryName, data: binary, mode: 0o755 },
    ],
    { mtime },
  );
  writeFileSync(archivePath, archive);
  return {
    archive,
    archiveSha256: sha256Buffer(archive),
    archiveSize: archive.length,
    manifest: normalizedManifest,
    manifestBuffer,
  };
}

export function unpackCorePackage(buffer) {
  const files = readTarGz(buffer);
  const manifestBuffer = files.get("manifest.json");
  if (!manifestBuffer) {
    throw new Error("package is missing manifest.json");
  }
  let manifest;
  try {
    manifest = JSON.parse(manifestBuffer.toString("utf8"));
  } catch {
    throw new Error("manifest.json is not valid JSON");
  }
  if (!manifest || typeof manifest !== "object" || Array.isArray(manifest)) {
    throw new Error("manifest.json must be an object");
  }
  const binaryName = validateEntryName(manifest.binary);
  if (binaryName === "manifest.json") {
    throw new Error("manifest binary must not be manifest.json");
  }
  const binary = files.get(binaryName);
  if (!binary) {
    throw new Error(`package is missing declared binary: ${binaryName}`);
  }
  if (files.size !== 2) {
    throw new Error("package must contain exactly manifest.json and one binary");
  }
  if (manifest.binarySha256 !== sha256Buffer(binary)) {
    throw new Error("binary sha256 does not match manifest");
  }
  return { manifest, binaryName, binary, binarySha256: manifest.binarySha256 };
}
