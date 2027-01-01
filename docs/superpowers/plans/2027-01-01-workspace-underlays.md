# Workspace Underlays Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Loaded Flesh workspaces act as source underlays for `flesh build`, `check`, `test`, and `run`; remove the `vendor/flesh` submodule from `flesh-examples`.

**Architecture:** `flesh` discovers target packages and resolves dependency closures across the target workspace and active workspaces, copies the needed closure into an ephemeral combined Blood workspace, runs Blood there, and writes generated messages and binaries back to the original target packages. Underlay packages are source-only; underlay checkouts are never modified.

**Tech Stack:** Blood 0.0.28, clang, Python 3 unittest integration tests, GitHub Actions.

**Spec:** `/home/miguel/flesh/docs/superpowers/specs/2027-01-01-workspace-underlays-design.md`

## Global Constraints

- Blood 0.0.28; `flesh` remains std-only.
- Blood resolves workspace members only as real directories inside one workspace root; never use symlinks or `..` members.
- Target workspace packages shadow active workspaces; active workspaces are consulted in their existing `flesh workspace` order.
- Only packages in the command's selected set are built/checked/tested; underlay packages are never outputs.
- `flesh-examples` has no `vendor/` directory, no `.gitmodules`, and no `.Path` dependency on `flesh`.
- Preserve existing behavior exactly when no active workspace is needed.

## Review Focus

- Missing dependency not present in any workspace: command still invokes Blood in the original workspace and reports Blood's normal error, not a staging error.
- Dependency cycle in a loaded workspace: closure traversal terminates and Blood reports the cycle.
- Symlinked entry inside a staged package: command fails before Blood with a clear error and no staging directory is left behind.
- Package rooted at the workspace root (`"."`): staged correctly for both target and underlay without colliding with generated `workspace.blood`.
- No active workspace or no cross-workspace dependency: cwd, arguments, and paths match pre-change behavior.

---

### Task 1: Manifest dependency parsing and underlay build staging

**Files:**
- Modify: `/home/miguel/flesh-tools/flesh/src/main.blood`
- Modify: `/home/miguel/flesh-tools/flesh/src/workspace.blood`
- Create: `/home/miguel/flesh-tools/flesh/src/underlay.blood`
- Test: `/home/miguel/flesh-tools/tests/test_cli.py`

**Interfaces:**
- Produces `PackageInfo.test_deps: Vec<str>` (in `main.blood`) in addition to existing fields.
- Produces `pub fn resolve_workspace_root(input: str) -> Option<str>` in `workspace.blood` (make the existing private function public).
- Produces in `underlay.blood`:
  - `pub struct StagedPackage { pub name: str, pub original_dir: str, pub staged_dir: str, pub staged_rel: str, pub from_underlay: bool }`
  - `pub struct UnderlayContext { pub staged: bool, pub stage_root: str, pub packages: Vec<StagedPackage> }`
  - `pub fn prepare_underlay(target_root: Option<str>, target_packages: Vec<PackageInfo>, selected: Vec<PackageInfo>, include_test_deps: bool, pre_generated: Vec<str>) -> Option<UnderlayContext>`
  - `pub fn staged_package(ctx: UnderlayContext, name: str) -> Option<StagedPackage>`
  - `pub fn work_dir(ctx: UnderlayContext, pkg: PackageInfo) -> str`
  - `pub fn cleanup_underlay(ctx: UnderlayContext)`
- Adds private helper `priv fn package_names(packages: Vec<PackageInfo>) -> Vec<str>` in `main.blood`.

- [ ] **Step 1: Add failing tests for manifest field parsing and staged build**

Add a reusable fixture in `tests/test_cli.py` that creates a package with optional `deps`, `test_deps`, and messages, for example:

```python
def make_package(root: Path, name: str, deps=(), test_deps=(), node="main") -> None:
    pkg = root / name
    (pkg / "src").mkdir(parents=True)
    dep_entries = ", ".join(f'Dep {{ name: "{d}" }}' for d in deps)
    test_entries = ", ".join(f'Dep {{ name: "{d}" }}' for d in test_deps)
    lines = [f'    name: "{name}"', '    src: "."']
    if deps:
        lines.append(f"    deps: [{dep_entries}]")
    if test_deps:
        lines.append(f"    test_deps: [{test_entries}]")
    (pkg / "package.blood").write_text("Package {\n" + "\n".join(lines) + "\n}\n")
    (pkg / "src" / f"{node}.blood").write_text(
        f"namespace {name}.{node}\n\npub fn main() -> i32 {{\n    0\n}}\n"
    )
```

Add a fake `blood` helper that logs `cwd`, `args`, walks up from `cwd` to read the nearest `workspace.blood`, and records relative file paths in the staged package:

```json
{"cwd": "...", "args": [...], "workspace": "...", "files": ["package.blood", "src/main.blood", ...]}
```

For a `build` invocation it parses `-o PATH` and writes a marker file at `PATH`.

Tests to add:

1. `test_build_stages_active_workspace_underlay`: target workspace has `app` (`deps=["core"]`, a `Ping.pulse`); underlay workspace has package `core` rooted at `"."` (`workspace.blood` members `["."]`). Run `flesh workspace add <underlay>`, then `flesh build` in target. Assert:
   - exit 0;
   - fake blood `cwd` is `.../app` inside a temporary staging root, not the original target;
   - staged root `workspace.blood` lists `"app"` and `"_underlay/0"` (root underlay package) and no `vendor`;
   - staged `app` contains `src/main.blood`, `build/generated/ping.blood`, and the fake `-o` path is the absolute original `target/app/build/app`;
   - original `target/app/build/generated/ping.blood` and `target/app/build/app` exist;
   - the staging root does not exist after the command.

2. `test_build_does_not_stage_without_needed_underlay`: with no active workspace, a target `app` builds with fake blood `cwd == target/app` and `-o == "build/app"`. With an active workspace unrelated to the dependency (or all deps in the target workspace), behavior is the same: no staging, cwd is original.

3. `test_build_uses_underlay_priority_and_transitive_closure`: two active workspaces both provide `core` (each has a `marker.txt`); `core` depends on `util` available only in the higher-priority workspace. Add lower then higher so higher is priority 0. Assert staged marker files show higher-priority `core` and `util`, and only closure packages are copied.

4. `test_underlay_root_package_and_symlink_rejection`: `core` rooted at `"."` stages to `_underlay/0` with its `src/` files and `package.blood` (and no copied underlay `workspace.blood`). Separately, put a symlink under a staged package; `flesh build` exits nonzero with stderr containing `symbolic link` and leaves no staging directory.

5. `test_test_deps_only_follow_selected_target_packages`: `app` has `test_deps=["testlib"]` only in an active workspace. `flesh build` does not stage (fake cwd original); `flesh check` stages and its workspace includes `testlib`. An underlay package's own `test_deps` package is not copied into a target build's staging closure.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd /home/miguel/flesh-tools && FLESH_BIN=$(which flesh) python3 -m unittest discover -s tests -v`
Expected: new tests FAIL because underlay staging does not exist yet.

- [ ] **Step 3: Implement manifest parsing and workspace-root helper**

In `main.blood`:
- Add `pub test_deps: Vec<str>` to `PackageInfo` and populate it in `load_package`.
- Replace broad `parse_deps` with field-specific dependency parsing:
  - `parse_dep_field(text, key)` finds the key (`"deps:"` or `"test_deps:"`) only at a field boundary (the preceding byte is not an identifier byte), finds its `[` and matching `]` with bracket-depth and string tracking, then collects `Dep { name: "..." }` names inside that slice.
  - `deps` uses `"deps:"`, `test_deps` uses `"test_deps:"`.

In `workspace.blood`: change `priv fn resolve_workspace_root` to `pub fn resolve_workspace_root`.

- [ ] **Step 4: Implement `underlay.blood` staging**

Implement the published interfaces above with these exact behaviors:

- **Closure:** Build candidate lookup over `target_packages` first, then `active_workspaces()` in order minus any workspace whose resolved root equals `target_root`; first name wins. Start from `selected`. Traverse `deps` transitively; also traverse `test_deps` only for packages whose names are in `selected` when `include_test_deps` is true. Missing names are ignored. `staged` is true only if at least one closure package comes from an active workspace. When false, return `UnderlayContext { staged: false, stage_root: "", packages: Vec.new() }` without creating a temp directory.
- **Staging root:** `std.os.temp_dir("/tmp", "flesh-workspace")`; on failure print a clear error and return `.None`. Clean up the temp directory before returning `.None` on any later error.
- **Layout:** Target packages are placed at their path relative to `target_root` (`"."` → staging root); if `target_root` is `.None`, use `_target/<package-name>`. Underlay package from active workspace index `i` is placed under `_underlay/<i>/<path-relative-to-underlay-root>` (root package `"."` → `_underlay/<i>`). Compute relative paths by resolved path prefix stripping, not string assumptions.
- **Copy:** Recursively copy package files with `std.sys.Fs.list`/`make_dir_all`/`copy_file`, skipping `.git` and `build` directories; skip a package root's `workspace.blood` when the package is rooted at its workspace root. Any `.Symlink` entry fails with stderr containing `symbolic link` and returns `.None`. Copy target `package.lock` to staging root when present.
- **Generated root manifest:** If `target_root` has a `workspace.blood`, preserve its text outside `members` and replace the `members` array content with each staged package's `staged_rel` quoted on its own line. If there is no target manifest, write a minimal `Workspace { members: [ ... ] }`. Always write it after copying package roots.
- **Message generation:** For target closure packages whose name is in `pre_generated`, copy original `<dir>/build/generated` into the staged package when it exists. For every other staged package with a `messages` directory, run `pulsec.compile(name, staged_messages, staged_build_generated)` in the staging tree only.
- **Helpers:** `work_dir` returns the staged package directory when `ctx.staged` and found by name, otherwise `pkg.dir`. `cleanup_underlay` removes `stage_root` with `std.sys.Fs.remove_tree` when `ctx.staged` (ignore missing/errors).

- [ ] **Step 5: Integrate staging into `flesh build`**

In `main.blood` build path:
- After `generate_all(packages)` and before `build_packages`, compute `target_root = resolve_workspace_root(base)`, load `target_packages` from `target_root` (or use `packages` when `.None`), call `prepare_underlay(target_root, target_packages, packages, false, package_names(packages))`, and return 1 if `.None`.
- Pass the context to `build_packages`; call `cleanup_underlay(ctx)` on every result path.
- In `build_packages`, run Blood with cwd `work_dir(ctx, pkg)`. When `ctx.staged`, pass `-o <resolved-original-pkg-dir>/build/<out>`; when not staged, keep the existing relative `build/<out>` and cwd exactly. Keep displayed messages using the original `pkg.dir`/`target`.
- No-entry packages run `blood check` from `work_dir`.

- [ ] **Step 6: Run tests and Blood check**

Run: `cd /home/miguel/flesh-tools && blood check && python3 -m unittest discover -s tests -v`
Expected: all tests PASS. Rebuild the CLI first if tests use a built binary:
`blood build flesh.main -o build/flesh`, then run tests with `FLESH_BIN=$PWD/build/flesh`.

- [ ] **Step 7: Commit**

```bash
cd /home/miguel/flesh-tools
git add flesh/src/main.blood flesh/src/workspace.blood flesh/src/underlay.blood tests/test_cli.py
git commit -m "feat: stage active workspace underlays for flesh build"
```

---

### Task 2: Staged check and test

**Files:**
- Modify: `/home/miguel/flesh-tools/flesh/src/main.blood`
- Test: `/home/miguel/flesh-tools/tests/test_cli.py`

**Interfaces:**
- Consumes `prepare_underlay`, `UnderlayContext`, `cleanup_underlay`, `staged_package`, `work_dir`, `package_names` from Task 1.
- `check_or_test` gains an `UnderlayContext` parameter; behavior for non-staged contexts is unchanged.

- [ ] **Step 1: Add failing tests**

Add `test_check_and_test_target_only_in_staged_workspace`:
- Target workspace has `app` (`deps=["core"]`) and `unrelated`; active workspace has `core` with a `test_deps` package `extra`.
- Run `flesh check` from target workspace root. Assert fake blood received one call with cwd equal to the staging root and args `["check", "app", "unrelated"]` (or whichever topo order; assert set of targets excludes `_underlay`, and order matches package topo order). Workspace manifest includes `_underlay/0`, target packages, and not `extra`.
- Run `flesh test` in the same shell with extra flag `-k smoke`. Assert one call from staging root with `["test", "-k", "smoke", "app", "unrelated"]`.
- Run `flesh check app` from target root (base is a package subdirectory with `workspace.blood` only at ancestor). Assert one call from staging root targeting only `app`; with no active workspace, assert old behavior (cwd original, args `["check"]`).

Add `test_missing_dependency_and_cycle_do_not_break_closure`:
- Target `app` depends `missing` not in any workspace; active workspace has unrelated `other`. Assert staging is not activated for `missing` (fake cwd original, direct args) and command returns Blood/fake status.
- Active workspace packages `core -> util -> core` cycle; target depends `core`. Assert command completes without hanging (fake blood returns success) and staging contains both.

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd /home/miguel/flesh-tools && python3 -m unittest tests.test_cli.CliTests.test_check_and_test_target_only_in_staged_workspace tests.test_cli.CliTests.test_missing_dependency_and_cycle_do_not_break_closure -v`
Expected: FAIL.

- [ ] **Step 3: Integrate staging into `check_or_test`**

For build/check/test path in `main`:
- Call `prepare_underlay(target_root, target_packages, packages, command != "build", package_names(packages))`.
- Pass ctx to `check_or_test`; cleanup after the call.
- In `check_or_test`:
  - If `!ctx.staged`, execute exactly the existing code path.
  - If staged and `base/workspace.blood` exists: run Blood once with cwd `ctx.stage_root`, args `[command] + extra + [staged_package(ctx, pkg.name).staged_rel for each selected package in topo order]`.
  - If staged and `base/workspace.blood` does not exist: loop selected packages in topo order and run Blood with cwd `work_dir(ctx, pkg)` and args `[command] + extra` (same as existing per-package behavior).

- [ ] **Step 4: Run all tests**

Run: `cd /home/miguel/flesh-tools && blood check && python3 -m unittest discover -s tests -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd /home/miguel/flesh-tools
git add flesh/src/main.blood tests/test_cli.py
git commit -m "feat: stage active workspace underlays for flesh check and test"
```

---

### Task 3: Staged run

**Files:**
- Modify: `/home/miguel/flesh-tools/flesh/src/main.blood`
- Test: `/home/miguel/flesh-tools/tests/test_cli.py`

**Interfaces:**
- Consumes Task 1 interfaces.
- Adds private helper `priv fn find_package_by_entry(packages: Vec<PackageInfo>, symbol: str) -> Option<PackageInfo>`.
- Adds private helper `priv fn run_program(program: str, args: Vec<str>, cwd: str) -> bool needs { std.sys.Process, std.sys.Stdio }` using `std.sys.Process.run` with Inherit streams.

- [ ] **Step 1: Add failing test**

`test_run_uses_staged_workspace_and_original_cwd`:
- Target workspace has `app` depending on active underlay `core`; app has node `worker` that accepts args.
- Fake `blood` handles `build`: when args are `["build", "app.worker.main", "-o", <path>, ...]`, writes an executable Python script at `<path>` that logs its cwd and argv to a file. It should fail the test if called with `run`.
- Run in shell: `flesh workspace add <underlay>`, then `flesh run app worker -- hello world`.
- Assert:
  - one fake blood `build` call whose cwd is the staged `app` directory;
  - the built temp executable was invoked with cwd equal to the original target workspace root and argv `["hello", "world"]`;
  - staging root is removed afterwards.

Also add `test_run_without_underlay_keeps_blood_run`: target package with no cross-workspace deps; active workspace loaded unrelated; assert fake blood receives `["run", "app.worker.main", "--", "hello"]` with cwd original workspace root (existing behavior).

- [ ] **Step 2: Run test to verify it fails**

Run: `FLESH_BIN=$PWD/build/flesh python3 -m unittest tests.test_cli.CliTests.test_run_uses_staged_workspace_and_original_cwd -v`
Expected: FAIL.

- [ ] **Step 3: Implement staged run**

In `main` run branch:
- After the selected workspace packages are loaded and `generate_all(packages)` succeeds, find the selected `PackageInfo` matching `entry_symbol` with `find_package_by_entry`.
- Resolve target workspace root with `resolve_workspace_root(selected_root)`; target packages are `load_packages(target_root)` when available, otherwise `packages`.
- `prepare_underlay(target_root, target_packages, Vec containing only selected package, false, package_names(packages))`.
- If not staged, keep the existing `blood run ...` invocation exactly.
- If staged:
  - Build a temporary executable path inside `ctx.stage_root`, e.g. `join_path(ctx.stage_root, "flesh-run.bin")`.
  - Run `blood build <entry_symbol> -o <temp-bin> <blood_opts...>` from `work_dir(ctx, selected_pkg)`. Return 1 on failure after cleanup.
  - Execute the temp binary with `run_program(temp_bin, prog_args, selected_root)` so cwd is the original workspace root. Return 1 on failure.
  - Always call `cleanup_underlay(ctx)` before returning (including build/run failure).

- [ ] **Step 4: Run all tests**

Run: `cd /home/miguel/flesh-tools && blood check && blood build flesh.main -o build/flesh && FLESH_BIN=$PWD/build/flesh python3 -m unittest discover -s tests -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd /home/miguel/flesh-tools
git add flesh/src/main.blood tests/test_cli.py
git commit -m "feat: stage active workspace underlays for flesh run"
```

---

### Task 4: Remove vendor from flesh-examples and update CI

**Files:**
- Modify: `/home/miguel/flesh-examples/workspace.blood`
- Modify: `/home/miguel/flesh-examples/examples/minimal_node/package.blood`
- Modify: `/home/miguel/flesh-examples/examples/talker_listener/package.blood`
- Modify: `/home/miguel/flesh-examples/examples/two_robot/package.blood`
- Modify: `/home/miguel/flesh-examples/bench/acceptance/flesh_workload/package.blood`
- Delete: `/home/miguel/flesh-examples/.gitmodules`
- Remove gitlink: `/home/miguel/flesh-examples/vendor/flesh`
- Modify: `/home/miguel/flesh-examples/README.md`
- Modify: `/home/miguel/flesh-examples/examples/minimal_node/README.md`
- Modify: `/home/miguel/flesh-examples/examples/talker_listener/README.md`
- Modify: `/home/miguel/flesh-examples/examples/two_robot/README.md`
- Modify: `/home/miguel/flesh-examples/.github/workflows/ci.yml`

**Interfaces:**
- All package manifests depend on `flesh` by name only: `Dep { name: "flesh", caps: [.Clock, .Env, .Fs, .Net, .Scheduler], allow_ffi: true }`.

- [ ] **Step 1: Remove vendor gitlink and update manifests**

```bash
cd /home/miguel/flesh-examples
git rm vendor/flesh
rm -f .gitmodules
rm -rf vendor .git/modules/vendor
```

- Remove the `"vendor/flesh"` entry from `workspace.blood`.
- Remove `source: .Path { path: "../../vendor/flesh" }, ` from the three example package manifests and `source: .Path { path: "../../../vendor/flesh" }, ` from the benchmark manifest.

- [ ] **Step 2: Update example documentation**

In root `README.md`:
- Requirements: replace the submodule requirement with "core Flesh checkout loaded with `flesh workspace add`".
- Replace submodule clone instructions with cloning `flesh` separately (e.g., sibling `../flesh`), then in each terminal that builds/runs:
  ```sh
  flesh workspace add ../flesh
  flesh build
  ```
- Explain loaded workspaces are underlays: target workspace packages win, active workspaces supply missing dependencies by package name, underlay checkouts are not modified.
- Update run commands to note the same terminal must have the workspace loaded (or use `flesh workspace add .` too to run from any directory).

In each example README build section, show `flesh workspace add <path-to-flesh>` before `flesh build` (or note it must already be loaded). Remove any remaining `vendor/flesh` references.

- [ ] **Step 3: Update CI**

In `.github/workflows/ci.yml`:
- Keep examples checkout with `submodules: false`.
- Replace the "Check out core submodule" step with an action checkout of `flesh-robotics/flesh` using `token: ${{ env.REPO_TOKEN }}` and `path: .ci/flesh`; remove the `git submodule update` block/config.
- In "Check examples" and "Build examples" steps, run:
  ```sh
  flesh workspace add "$GITHUB_WORKSPACE/.ci/flesh"
  flesh check   # or flesh build
  ```
  in the same shell step.
- Keep tools checkout `.ci/flesh-tools` and tool build unchanged.

- [ ] **Step 4: Verify manifests contain no vendor references**

Run: `cd /home/miguel/flesh-examples && grep -Rni "vendor/flesh\|\.gitmodules" --exclude-dir=.git .`
Expected: no output (except perhaps historical `.git` ignored).

- [ ] **Step 5: Commit**

```bash
cd /home/miguel/flesh-examples
git add -A
git commit -m "build: depend on loaded flesh workspace instead of vendor submodule"
```

---

### Task 5: Documentation and end-to-end verification

**Files:**
- Modify: `/home/miguel/flesh/docs/USER_GUIDE.md`
- Modify: `/home/miguel/flesh/README.md`
- Modify: `/home/miguel/flesh-tools/README.md`

**Interfaces:**
- Documents `flesh workspace add <path>` as underlay activation for `build`, `check`, `test`, and `run`; dependencies without `source` resolve by package name; direct `blood` commands do not use terminal workspaces.

- [ ] **Step 1: Update documentation**

In `/home/miguel/flesh/docs/USER_GUIDE.md`:
- Replace the package setup example's `.Path` source with dependency-by-name:
  ```blood
  Dep { name: "flesh", caps: [.Clock, .Env, .Fs, .Net, .Scheduler], allow_ffi: true }
  ```
- Replace text about `vendor/flesh` `.Path` dependencies with: check out core Flesh separately and run `flesh workspace add /path/to/flesh` in the terminal; loaded workspaces act as source underlays for `flesh build/check/test/run`; target packages win name collisions; underlay packages are not built; direct `blood` commands do not see loaded workspaces.
- Update the "Run the examples" section to show `flesh workspace add ../flesh` before `flesh build`/`flesh run`.
- Update the per-terminal workspaces section with a short "Underlay builds" paragraph.

In `/home/miguel/flesh/README.md`:
- Under Toolchain/check/test or a new short paragraph, document that dependent workspaces are built by loading the core workspace with `flesh workspace add` and that `flesh-examples` uses this instead of a vendor checkout.

In `/home/miguel/flesh-tools/README.md`:
- Extend "Per-terminal workspaces" to state that active workspaces are also underlays for `flesh build/check/test/run`: missing package dependencies are staged from the active workspaces by name, target workspace wins conflicts, and only target outputs are produced.

- [ ] **Step 2: Build the new CLI and run flesh-tools tests**

```bash
cd /home/miguel/flesh-tools
blood build flesh.main -o build/flesh
FLESH_BIN=$PWD/build/flesh python3 -m unittest discover -s tests -v
```
Expected: PASS.

- [ ] **Step 3: Verify examples end to end without vendor**

Use a fresh shell with per-terminal state:

```bash
cd /home/miguel/flesh-examples
test ! -e vendor
export PATH="/home/miguel/flesh-tools/build:$PATH"
bash -c '
  set -eu
  flesh workspace add /home/miguel/flesh
  flesh check
  flesh build
'
test -x examples/minimal_node/build/minimal_node
test -x examples/talker_listener/build/talker
test -x examples/talker_listener/build/listener
test -x examples/two_robot/build/two_robot
test -x bench/acceptance/flesh_workload/build/bench_flesh
```

Also run a bounded talker/listener smoke test from the examples workspace with the workspace loaded and confirm messages flow (use explicit `FLESH_*` ports and static peer as in CI).

- [ ] **Step 4: Commit documentation**

```bash
cd /home/miguel/flesh
git add README.md docs/USER_GUIDE.md docs/superpowers/specs/2027-01-01-workspace-underlays-design.md docs/superpowers/plans/2027-01-01-workspace-underlays.md
git commit -m "docs: document workspace underlays for dependent builds"

cd /home/miguel/flesh-tools
git add README.md
git commit -m "docs: document workspace underlay builds"
```
