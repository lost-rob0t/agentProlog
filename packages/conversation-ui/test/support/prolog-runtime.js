// Resolve the Prolog-RLM library for native test processes.
// PROLOG_RLM_SOURCE keeps the exact source-checkout test mode. Without it,
// plain swipl must resolve library(rlm) from a pack installed in the standard
// SWI-Prolog pack location.
import { execFileSync } from 'node:child_process';
import { resolve } from 'node:path';

export function runtimeSource() {
  return process.env.PROLOG_RLM_SOURCE || undefined;
}

export function runtimeLibraryArgs() {
  const source = runtimeSource();
  return source ? ['-p', `library=${resolve(source)}/prolog`] : [];
}

export function runtimeCommit() {
  const source = runtimeSource();
  if (!source) return null;
  return execFileSync('git', ['-C', source, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).trim();
}
