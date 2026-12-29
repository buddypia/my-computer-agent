#!/usr/bin/env node

/**
 * harness-lint-guard.mjs — PostToolUse Edit/Write Hook (CLI-agnostic)
 *
 * Right after an edit to the agent harness — `AGENTS.md`, `CLAUDE.md`, `.agents/skills/**`, `.claude/agents/**`,
 * a hooks file (`.claude/settings.json`, `.codex/hooks.json`, `.agents/hooks.json`), any file under `.cli/hooks/`
 * (including `.cli/hooks/*.mjs` and `error-hints.json`), or the
 * experience ledger (`data/harness/experience.json`) — runs `Scripts/harness/check.mjs`
 * against the repository the file lives in, and blocks with the problems when it fails.
 *
 * Why a hook: the rules (AGENTS.md ≤ 8,000 chars, every skill named by a trigger line, a well-formed
 * hooks file) are the ones Google Research's harness2 found agents break most, and prose asking for them
 * is exactly what gets skipped. A skill without its trigger line is never opened, and a malformed hooks
 * file never fires — both fail silently, so the check has to sit where the write happens.
 * The gate (`Scripts/gate.sh`) runs the same check, so this is the early copy of it, not the only one.
 *
 * `run(data)` is exported and delegated to by `.cli/_cli-dispatch.mjs`.
 * Behavior: other paths / unresolved repository / check error → passthrough. Never blocks on its own failure.
 */

import { existsSync, realpathSync } from 'node:fs';
import { basename, dirname, isAbsolute, join, relative } from 'node:path';
import { HookOutput } from '../lib/hook-output.mjs';
import { readStdin, output, safeHookMain, isDirectInvocation } from '../lib/utils.mjs';
import { extractApplyPatchFilePaths } from '../lib/apply-patch-paths.mjs';
import { checkHarness } from '../../Scripts/harness/check.mjs';

const H = HookOutput.forPostToolUse();

/** Repository-relative paths that make up the harness surface. */
export function isHarnessPath(rel) {
  return (
    rel === 'AGENTS.md' ||
    rel === 'CLAUDE.md' ||
    rel === '.claude/settings.json' ||
    rel === '.codex/hooks.json' ||
    rel === '.agents/hooks.json' ||
    rel.startsWith('.cli/hooks/') ||
    rel === 'data/harness/experience.json' ||
    rel.startsWith('.claude/agents/') ||
    rel.startsWith('.agents/skills/') ||
    rel.startsWith('.claude/skills/')
  );
}

// The Codex adapter rewrites `apply_patch` into an Edit/Write carrying only the patch's first file in
// `file_path`, and keeps the patch in `tool_input.command` — so every file comes from the patch.
function editedPaths(data, baseDir) {
  const toolName = data?.tool_name || '';
  if (!['Edit', 'Write', 'MultiEdit', 'apply_patch'].includes(toolName)) return [];
  const input = data?.tool_input || {};
  const paths = extractApplyPatchFilePaths(input.command, baseDir);
  const raw = input.file_path;
  if (raw && typeof raw === 'string') paths.push(isAbsolute(raw) ? raw : join(baseDir, raw));
  return paths;
}

// The resolved directory (`/tmp` → `/private/tmp`), so the path is compared with a resolved root.
function realDir(file) {
  try {
    return realpathSync(dirname(file));
  } catch {
    return dirname(file);
  }
}

// The nearest directory holding `.git` (a directory in a checkout, a file in a linked worktree).
// Not `git rev-parse`: under load the spawn ran past its timeout, and a hook that cannot find the
// repository passes the edit through unchecked.
export function findRoot(dir) {
  for (let d = dir; ; d = dirname(d)) {
    if (existsSync(join(d, '.git'))) return d;
    if (dirname(d) === d) return null;
  }
}

export async function run(data) {
  try {
    // Relative paths are relative to where the tool ran. Not `resolveProjectDir`: it prefers
    // CLAUDE_PROJECT_DIR and folds `.worktrees/<b>` into main, so a worktree's patch was linted as main's.
    const baseDir = data?.cwd || process.cwd();
    const roots = new Set();
    for (const file of editedPaths(data, baseDir)) {
      const dir = realDir(file);
      const root = findRoot(dir);
      if (!root) continue;
      const rel = relative(root, join(dir, basename(file))).replace(/\\/g, '/');
      if (!rel.startsWith('..') && isHarnessPath(rel)) roots.add(root);
    }
    for (const root of roots) {
      const { errors } = checkHarness(root);
      if (errors.length === 0) continue;
      return H.block(
        `Scripts/harness/check.mjs failed for ${root} after this edit (${errors.length} problem(s)):\n` +
          errors.map((e) => `- ${e}`).join('\n') +
          '\nFix them in the same change. Rules: .agents/skills/harness-design/SKILL.md',
      );
    }
    return H.passthrough();
  } catch (_) {
    return H.passthrough();
  }
}

if (!globalThis.__HOOK_ORCHESTRATOR__ && isDirectInvocation(import.meta.url)) {
  safeHookMain(async () => {
    const data = await readStdin();
    return output(await run(data));
  });
}
