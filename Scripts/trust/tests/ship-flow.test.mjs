/**
 * The two places ship meets trust: a base merge that rewrote the branch's diff invalidates the
 * approval, and a trust-recorded approval gets the short marker hint, not the Panel.
 */
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { after, before, test } from 'node:test';

globalThis.__HOOK_ORCHESTRATOR__ = true; // import the hook without running its stdin main
const { assertApprovalFreshAfterBaseMerge, assertShipMarker, shipReviewMarkerPath } = await import(
  '../../../.claude/scripts/create-pr/ops.mjs'
);
const { run: guard } = await import('../../../.cli/hooks/pre-ship-review-guard.mjs');
const { shipMarkerProblem } = await import('../../../.cli/lib/quality-gate-labels.mjs');
const { checkPreShipSteps } = await import('../../../.claude/scripts/mark-pre-ship-confirmed.mjs');
const { recordAnswer, readAnswerStore, answerStorePath } = await import('../../../.claude/scripts/lib/pre-ship-steps.mjs');

let root;
let worktree;
let markerPath;
const branch = `fix/ship-flow-${process.pid}`;
const g = (...args) => execFileSync('git', ['-C', worktree, ...args], { encoding: 'utf-8' }).trim();
const commit = (file) => {
  writeFileSync(join(worktree, file), file);
  g('add', '-A');
  g('-c', 'user.email=t@t', '-c', 'user.name=t', 'commit', '-qm', file);
  return g('rev-parse', 'HEAD');
};
const stateDir = () => join(worktree, '.tmp', `worktree-${branch.replace('/', '__')}`);
const writeState = (name, value) => {
  mkdirSync(stateDir(), { recursive: true });
  writeFileSync(join(stateDir(), name), JSON.stringify(value));
};

before(() => {
  root = realpathSync(mkdtempSync(join(tmpdir(), 'ship-flow-')));
  worktree = join(root, '.worktrees', branch);
  mkdirSync(worktree, { recursive: true });
  g('init', '-q', '-b', branch);
  commit('a');
  commit('b'); // stands in for ship's `git merge origin/main`
  markerPath = shipReviewMarkerPath(worktree);
  mkdirSync(dirname(markerPath), { recursive: true });
  writeFileSync(markerPath, JSON.stringify({ review_diff_id: 'D' }));
});

after(() => {
  rmSync(markerPath, { force: true });
  rmSync(root, { recursive: true, force: true });
});

test('a base-only merge keeps the approval; the CI run the merge waits for certifies the tree', () => {
  assert.doesNotThrow(() => assertApprovalFreshAfterBaseMerge(worktree, () => 'D'));
});

test('a merge that changed the branch diff invalidates the approval', () => {
  assert.throws(() => assertApprovalFreshAfterBaseMerge(worktree, () => 'other'), /approval is stale/);
});

test('an unmeasurable diff does not block (markers predating the stamp)', () => {
  assert.doesNotThrow(() => assertApprovalFreshAfterBaseMerge(worktree, () => null));
});

async function denyText(approval) {
  writeState('pre-ship-answers.json', approval ? { approval } : {});
  const saved = process.env.CLAUDE_PROJECT_DIR;
  process.env.CLAUDE_PROJECT_DIR = root; // no marker exists under this project's .tmp
  try {
    const out = await guard({
      tool_name: 'Bash',
      cwd: root,
      tool_input: { command: `node .claude/scripts/create-pr/ops.mjs ship-worktree --worktree ${worktree} --title t` },
    });
    return JSON.stringify(out);
  } finally {
    if (saved === undefined) delete process.env.CLAUDE_PROJECT_DIR;
    else process.env.CLAUDE_PROJECT_DIR = saved;
  }
}

test('ship without a marker after a trust approval gets the marker hint, not the Panel', async () => {
  const text = await denyText({ value: 'approve', source: 'trust' });
  assert.match(text, /trust recorded the approval/);
  assert.match(text, /mark-pre-ship-confirmed\.mjs/);
  assert.doesNotMatch(text, /Review template/);
});

test('a human-path approval still gets the full Panel instructions', async () => {
  const text = await denyText({ value: 'Approve and proceed', source: 'human' });
  assert.doesNotMatch(text, /trust recorded the approval/);
  assert.match(text, /Review template/);
  assert.match(await denyText(null), /Review template/);
});

test('an expired marker after a human approval gets the re-create step, not the Panel again', async () => {
  const marker = join(root, '.tmp', `pre-ship-review-confirmed-${branch.replace('/', '__')}`);
  mkdirSync(dirname(marker), { recursive: true });
  writeFileSync(marker, JSON.stringify({ quality_gate: 'agent_go' }));
  const old = new Date(Date.now() - 12 * 60_000);
  utimesSync(marker, old, old);
  try {
    const text = await denyText({ value: 'Approve and proceed', source: 'human' });
    assert.match(text, /marker expired \(12 min old, limit 10\)/);
    assert.doesNotMatch(text, /Review template/);
  } finally {
    rmSync(marker, { force: true });
  }
});

test('shipMarkerProblem: missing, unlabelled, expired, fresh', () => {
  const p = join(root, 'marker-probe');
  assert.deepEqual(shipMarkerProblem(p), { reason: 'missing' });
  writeFileSync(p, JSON.stringify({ quality_gate: 'nope' }));
  assert.deepEqual(shipMarkerProblem(p), { reason: 'label' });
  writeFileSync(p, JSON.stringify({ quality_gate: 'agent_go' }));
  assert.equal(shipMarkerProblem(p), null);
  assert.deepEqual(shipMarkerProblem(p, { now: Date.now() + 10 * 60_000 + 61_000 }), { reason: 'stale', ageMin: 11 });
});

test('a --force marker is not recorded as a human approval', () => {
  assert.equal(checkPreShipSteps(root, branch, true).approval.mode, 'forced');
});

/** A fresh, labelled marker as a hand-written file would be; restored afterwards. */
function withFreshMarker(payload, fn) {
  writeFileSync(markerPath, JSON.stringify({ quality_gate: 'agent_go', ...payload }));
  try {
    return fn();
  } finally {
    writeFileSync(markerPath, JSON.stringify({ review_diff_id: 'D' }));
  }
}
const pendingApproval = () => ({
  ready: false,
  next: { index: 4, total: 4, title: 'Human or Trust evaluator has approved', status: 'awaiting', evidence: 'No answer recorded' },
});

test('a hand-written marker does not ship without the approval the steps require', () => {
  withFreshMarker({}, () => {
    assert.throws(() => assertShipMarker(worktree, { evaluateFn: pendingApproval }), /does not stand in for the steps/);
    assert.doesNotThrow(() => assertShipMarker(worktree, { evaluateFn: () => ({ ready: true, next: null }) }));
    const broken = () => { throw new Error('boom'); };
    assert.throws(() => assertShipMarker(worktree, { evaluateFn: broken }), /evaluation failed: boom[\s\S]*--force/);
  });
});

test('a --force marker is the human bypass and is not re-evaluated', () => {
  withFreshMarker({ approval_mode: 'forced' }, () => {
    assert.doesNotThrow(() => assertShipMarker(worktree, { evaluateFn: pendingApproval }));
  });
});

test('ship-feature (staged) needs its own marker', (t) => {
  // The staged marker is shared by the real checkout; never touch one another session made.
  if (existsSync(shipReviewMarkerPath(null))) return t.skip('a staged marker exists in this checkout');
  assert.throws(() => assertShipMarker(null), /No Pre-Ship marker[\s\S]*--staged/);
});

test('a human answer replaces a trust approval, so the ledger can record it as human', () => {
  const head = g('rev-parse', 'HEAD');
  writeState('pre-ship-answers.json', { approval: { value: 'approve', source: 'trust', head_sha: head } });
  const done = { next: null, headSha: head, reviewDiffId: null, approvalChoices: undefined };
  const r = recordAnswer({ worktreeAbs: worktree, branch, stepId: 'approval', value: '承認', evaluation: done });
  assert.equal(r.ok, true, r.error);
  const saved = readAnswerStore(answerStorePath(worktree, branch)).approval;
  assert.equal(saved.value, '承認');
  assert.equal(saved.source, undefined);
  // A human answer already there is not overwritten once every step has passed.
  const again = recordAnswer({ worktreeAbs: worktree, branch, stepId: 'approval', value: 'approve', evaluation: done });
  assert.match(again.error, /No steps remaining/);
});

test('direct gh pr merge targeting this repo is blocked, while help and other repos pass', async () => {
  const saved = process.env.CLAUDE_PROJECT_DIR;
  const repoDir = join(root, 'fake-repo');
  const gitDir = join(repoDir, '.git');
  mkdirSync(gitDir, { recursive: true });
  writeFileSync(join(gitDir, 'config'), '[remote "origin"]\n\turl = https://github.com/buddypia/my-computer-agent.git\n');
  process.env.CLAUDE_PROJECT_DIR = repoDir;
  const runGuard = async (command, cwd = repoDir, extra = {}) => {
    const out = await guard({ tool_name: 'Bash', cwd, tool_input: { command }, ...extra });
    return out;
  };
  const isDenied = (out) => out?.hookSpecificOutput?.permissionDecision === 'deny';

  try {
    // Blocked invocations targeting this repo (or unresolved target, fail-closed).
    for (const cmd of [
      'gh pr merge 91 --squash',
      'FOO=1 gh pr merge 91',
      'true && gh pr merge 91',
      `env -C ${repoDir} gh pr merge 91`,
      'env -- gh pr merge 91',
      `cd ${join(repoDir, '.worktrees', 'fix', 'a')} && gh pr merge 91`,
      `cd ${root} && env -C fake-repo gh pr merge 91`,
      'cd /tmp/other-repo && gh pr merge 91 -R buddypia/my-computer-agent',
      'env -C /tmp/other-repo gh pr merge 91 --repo buddypia/my-computer-agent',
      'cd /tmp/other-repo || gh pr merge 91',
      'cd /tmp/other-repo | gh pr merge 91',
      'cd /tmp/other-repo & gh pr merge 91',
      'cd /tmp/other-repo && GH_REPO=buddypia/my-computer-agent gh pr merge 91',
      'env -C /tmp/other-repo GH_REPO=buddypia/my-computer-agent gh pr merge 91',
      'export GH_REPO=buddypia/my-computer-agent; cd /tmp/other-repo && gh pr merge 91',
      'env -uFOO gh pr merge 91',
      'env -S "gh pr merge 91"',
      'cd /nonexistent; gh pr merge 91',
      'false && cd /tmp/other-repo; gh pr merge 91',
      'true || cd /tmp/other-repo; gh pr merge 91',
      'true || cd /tmp/other-repo && gh pr merge 91',
      'if false; then cd /tmp/other-repo; fi; gh pr merge 91',
      'cd /nonexistent && cd /tmp/other-repo || gh pr merge 91',
      'command gh pr merge 91',
      'exec gh pr merge 91',
      'nohup gh pr merge 91',
      'time gh pr merge 91',
      'if true; then gh pr merge 91; fi',
      'for i in 1; do gh pr merge 91; done',
      '>/dev/null gh pr merge 91',
      '2>&1 gh pr merge 91',
      'echo `gh pr merge 91`',
      'echo "$(gh pr merge 91)"',
      'X="$(gh pr merge 91)"',
      'echo "$(cd /tmp/other-repo && gh pr merge 91 -R buddypia/my-computer-agent)"',
      'echo "`echo hi` $(gh pr merge 91)"',
      "echo \"$(bash -c 'gh pr merge 91')\"",
      'cd /tmp && cd ~/dev/buddypia/my-computer-agent && gh pr merge 91',
      'env -C ~/dev/buddypia/my-computer-agent gh pr merge 91',
      `cd /tmp/other-repo && command cd ${repoDir} && gh pr merge 91`,
      `cd /tmp/other-repo && builtin cd ${repoDir} && gh pr merge 91`,
      `cd /tmp/other-repo && eval "cd ${repoDir}" && gh pr merge 91`,
      'env -iS "gh pr merge 91"',
      `env -iC ${repoDir} gh pr merge 91`,
      'env -C /tmp/other-repo -S "GH_REPO=buddypia/my-computer-agent" gh pr merge 91',
      'CMD="gh pr merge 91"; eval "$CMD"',
      'timeout 10 gh pr merge 91',
      'sudo gh pr merge 91',
      'nice -n 5 gh pr merge 91',
      'bash -c "gh pr merge 91"',
      'eval "gh pr merge 91"',
      `cd /tmp/other-repo && pushd ${repoDir} && gh pr merge 91`,
      'R=other/repo; unset R; gh pr merge 91 -R "$R"',
      "R=other/repo; gh pr merge 91 -R '$R'",
      `{ cd ${repoDir}; } && gh pr merge 91`,
      '(cd /tmp/other-repo && gh pr merge 10) && gh pr merge 91',
      '(gh pr merge 91)',
      '{ gh pr merge 91; }',
      'gh pr merge 91 -R buddypia/my-computer-agent',
      'gh -R buddypia/my-computer-agent pr merge 91',
      'gh pr -R git@github.com:buddypia/my-computer-agent merge 91',
      'gh pr merge 91 --body "a -R other/repo b"',
      'gh pr merge 91 --body "see -h for details"',
      'gh pr merge 91 --body "see --help text"',
      'gh pr merge 91 # --help',
      'gh pr merge 91 # -R other/repo',
      'env -C "$REPO" gh pr merge 91',
      'env -C /tmp/other-repo gh pr merge 10 && gh pr merge 91',
    ]) {
      const cwd = cmd.startsWith(`cd ${root} &&`) || cmd.startsWith(`{ cd ${repoDir}; }`) ? '/tmp' : repoDir;
      const out = await runGuard(cmd, cwd);
      assert.equal(isDenied(out), true, `expected deny for: ${cmd}, got ${JSON.stringify(out)}`);
      assert.match(JSON.stringify(out), /ship-worktree/, cmd);
    }

    // Linked worktree (`.git` file + `commondir`) resolves origin slug and protects main checkout too.
    const wtDir = join(root, 'linked-wt');
    const wtGitDir = join(gitDir, 'worktrees', 'linked-wt');
    mkdirSync(wtDir, { recursive: true });
    mkdirSync(wtGitDir, { recursive: true });
    writeFileSync(join(wtDir, '.git'), `gitdir: ${wtGitDir}\n`);
    writeFileSync(join(wtGitDir, 'commondir'), '../..\n');
    process.env.CLAUDE_PROJECT_DIR = wtDir;
    assert.equal(
      isDenied(await runGuard('cd /tmp/other-repo && gh pr merge 91 -R buddypia/my-computer-agent', wtDir)),
      true,
      'linked worktree must still block -R matching origin',
    );
    assert.equal(
      isDenied(await runGuard(`cd ${repoDir} && gh pr merge 91`, wtDir)),
      true,
      'linked worktree must still protect main checkout via cd',
    );
    assert.equal(
      isDenied(await runGuard(`env -C ${repoDir} gh pr merge 91`, wtDir)),
      true,
      'linked worktree must still protect main checkout via env -C',
    );
    assert.equal(
      isDenied(await runGuard('gh pr merge 10 -R other/repo', wtDir)),
      false,
      'linked worktree must allow -R targeting another repo',
    );
    process.env.CLAUDE_PROJECT_DIR = repoDir;
    assert.equal(
      isDenied(await runGuard(`cd ${wtDir} && gh pr merge 91`, repoDir)),
      true,
      'main checkout must still protect external linked worktree via cd',
    );
    assert.equal(
      isDenied(await runGuard(`env -C ${wtDir} gh pr merge 91`, repoDir)),
      true,
      'main checkout must still protect external linked worktree via env -C',
    );

    // Antigravity `commandCwd` takes precedence over workspace `cwd` for relative `cd`.
    assert.equal(
      isDenied(await runGuard('cd sub && gh pr merge 91', '/tmp/other', { commandCwd: repoDir })),
      true,
      'commandCwd inside repo must deny relative cd staying inside repo',
    );
    assert.equal(
      isDenied(await runGuard('cd sub && gh pr merge 10', repoDir, { commandCwd: '/tmp/other' })),
      false,
      'commandCwd outside repo must allow relative cd staying outside repo',
    );

    // Allowed invocations: help, non-merge, quoted/heredoc data, or explicitly targeting another repo.
    for (const cmd of [
      'gh pr merge --help',
      'gh pr merge 91 -h',
      'gh pr view 91',
      'gh pr comment 91 --body "please merge"',
      'echo "gh pr merge 91"',
      'echo "$(echo ok)"',
      'cat <<EOF\ngh pr merge 91\nEOF',
      'env -C /tmp/other-repo gh pr merge 10',
      'env -C=/tmp/other-repo gh pr merge 10',
      'env -iC /tmp/other-repo gh pr merge 10',
      'REPO=/tmp/other-repo && env -C "$REPO" gh pr merge 10',
      'cd /tmp/other-repo && gh pr merge 10',
      'cd /tmp/other-repo && GH_REPO=buddypia/my-computer-agent gh pr merge 10 -R other/repo',
      'gh pr merge 10 -R other/repo',
      'gh -R other/repo pr merge 10',
      'gh pr --repo https://github.com/other/repo.git merge 10 --squash',
    ]) {
      const out = await runGuard(cmd);
      assert.equal(isDenied(out), false, `expected passthrough for: ${cmd}, got ${JSON.stringify(out)}`);
    }
  } finally {
    if (saved === undefined) delete process.env.CLAUDE_PROJECT_DIR;
    else process.env.CLAUDE_PROJECT_DIR = saved;
  }
});
