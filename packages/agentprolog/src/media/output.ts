import { randomBytes } from "node:crypto";
import { mkdir, writeFile } from "node:fs/promises";
import path from "node:path";

import { MediaError, type MediaFile, type MediaKind } from "./types.js";

const MIME_BY_EXT: Readonly<Record<string, string>> = {
  png: "image/png",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  webp: "image/webp",
  gif: "image/gif",
  mp4: "video/mp4",
  webm: "video/webm",
  mov: "video/quicktime",
  mp3: "audio/mpeg",
  wav: "audio/wav",
  ogg: "audio/ogg",
  flac: "audio/flac",
  aac: "audio/aac",
  m4a: "audio/mp4",
  opus: "audio/opus",
};

const EXT_BY_MIME: Readonly<Record<string, string>> = {
  "image/png": "png",
  "image/jpeg": "jpg",
  "image/jpg": "jpg",
  "image/webp": "webp",
  "image/gif": "gif",
  "video/mp4": "mp4",
  "video/webm": "webm",
  "video/quicktime": "mov",
  "audio/mpeg": "mp3",
  "audio/mp3": "mp3",
  "audio/wav": "wav",
  "audio/x-wav": "wav",
  "audio/ogg": "ogg",
  "audio/flac": "flac",
  "audio/aac": "aac",
  "audio/mp4": "m4a",
  "audio/opus": "opus",
};

export interface OutputLocation {
  /** Absolute workspace (or process) root files stay beneath. */
  readonly baseDir: string;
  readonly outputDir: string;
}

/**
 * Resolve the media output directory and keep it confined beneath the session
 * workspace (or process cwd when no workspace was reported). A configured
 * absolute path is accepted only when it already lies inside the base.
 */
export async function resolveOutputLocation(cwd: string | undefined, configured?: string): Promise<OutputLocation> {
  const baseDir = path.resolve(cwd ?? process.cwd());
  const requested = configured ?? "generated/media";
  const outputDir = path.resolve(baseDir, requested);
  if (outputDir !== baseDir && !outputDir.startsWith(`${baseDir}${path.sep}`)) {
    throw new MediaError(
      "invalid_output_dir",
      `media output directory ${JSON.stringify(requested)} escapes the workspace ${baseDir}`,
    );
  }
  await mkdir(outputDir, { recursive: true });
  return { baseDir, outputDir };
}

export function extensionForMime(mimeType: string | undefined, fallback: string): string {
  if (mimeType === undefined) return fallback;
  const base = mimeType.split(";")[0]?.trim().toLowerCase() ?? "";
  return EXT_BY_MIME[base] ?? fallback;
}

export function mimeForExtension(extension: string): string {
  return MIME_BY_EXT[extension.toLowerCase()] ?? "application/octet-stream";
}

export function extensionForUrl(url: string | undefined, fallback: string): string {
  if (url === undefined) return fallback;
  try {
    const pathname = new URL(url).pathname;
    const ext = path.extname(pathname).replace(/^\./u, "").toLowerCase();
    if (ext.length > 0 && ext.length <= 5 && /^[a-z0-9]+$/u.test(ext)) return ext;
  } catch {
    // not a parseable URL; use fallback
  }
  return fallback;
}

/** Sniff common media signatures before trusting a provider's declared format. */
export function sniffExtension(bytes: Buffer, fallback: string): string {
  if (bytes.length >= 8 && bytes.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) {
    return "png";
  }
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "jpg";
  if (bytes.length >= 6) {
    const head = bytes.subarray(0, 6).toString("ascii");
    if (head === "GIF87a" || head === "GIF89a") return "gif";
  }
  if (bytes.length >= 12 && bytes.subarray(0, 4).toString("ascii") === "RIFF" && bytes.subarray(8, 12).toString("ascii") === "WEBP") {
    return "webp";
  }
  if (bytes.length >= 12 && bytes.subarray(4, 8).toString("ascii") === "ftyp") return "mp4";
  if (bytes.length >= 4 && bytes.subarray(0, 4).toString("ascii") === "OggS") return "ogg";
  if (bytes.length >= 4 && bytes.subarray(0, 4).toString("ascii") === "fLaC") return "flac";
  if (bytes.length >= 4 && bytes.subarray(0, 4).toString("ascii") === "RIFF" && bytes.subarray(8, 12).toString("ascii") === "WAVE") {
    return "wav";
  }
  return fallback;
}

function slug(value: string): string {
  const cleaned = value.replace(/[^a-zA-Z0-9._-]+/gu, "-").replace(/^-+|-+$/gu, "");
  return cleaned.length > 0 ? cleaned.slice(0, 48) : "media";
}

export async function writeMediaBytes(
  location: OutputLocation,
  kind: MediaKind,
  model: string,
  bytes: Buffer,
  mimeType: string,
  options: { readonly extension?: string; readonly url?: string } = {},
): Promise<MediaFile> {
  if (bytes.byteLength === 0) {
    throw new MediaError("empty_media", "provider returned an empty media payload");
  }
  const fallback = extensionForMime(mimeType, kind === "image" ? "png" : kind === "video" ? "mp4" : "mp3");
  const extension = sniffExtension(bytes, options.extension ?? fallback);
  const stamp = new Date().toISOString().replace(/[:.]/gu, "-");
  const filename = `${kind}-${slug(model)}-${stamp}-${randomBytes(3).toString("hex")}.${extension}`;
  const absolutePath = path.join(location.outputDir, filename);
  await writeFile(absolutePath, bytes);
  const relative = path.relative(location.baseDir, absolutePath);
  return {
    path: relative.length > 0 && !relative.startsWith("..") ? relative : absolutePath,
    absolutePath,
    bytes: bytes.byteLength,
    mimeType: mimeType === "application/octet-stream" ? mimeForExtension(extension) : mimeType,
    ...(options.url === undefined ? {} : { url: options.url }),
  };
}

export function decodeBase64Payload(value: string): Buffer {
  const cleaned = value.replace(/^data:[^,]+,/u, "").replace(/\s+/gu, "");
  try {
    return Buffer.from(cleaned, "base64");
  } catch (error) {
    throw new MediaError("invalid_base64", `provider returned invalid base64 media: ${error instanceof Error ? error.message : String(error)}`);
  }
}
