# Workspace underlays for cross-workspace dependencies

## Intent

Make Flesh terminal workspaces behave like a ROS 2 underlay: after

```sh
flesh workspace add /home/miguel/flesh
```

running `flesh build` (and `check`, `test`, `run`) in another workspace such as
`flesh-examples` must resolve dependencies on packages from the loaded
workspace using that live checkout. The examples must no longer need
`vendor/flesh` or `.Path` dependencies.

The immediate example is `flesh-examples` declaring:

```blood
Dep { name: "flesh", caps: [.Clock, .Env, .Fs, .Net, .Scheduler], allow_ffi: true }
```

and building it against whichever `flesh` workspace is active in the terminal.

## Goals

- Active workspaces listed by `flesh workspace` act as underlays for the
  target workspace of `flesh build`, `flesh check`, `flesh test`, and
  `flesh run`.
- The target workspace always wins a package-name collision; active workspaces
  are consulted in their existing priority order (most recently added first).
- Loaded workspaces supply live dependency source. Underlay executables are
  never built, tested, or reported as outputs; their source is available only
  so Blood can compile dependencies of the target packages.
- Generating Pulse messages, building binaries, checking, and testing still
  operate on the original target package directories. The underlay checkouts
  are never modified.
- When no active workspace is needed (no active workspace, or every dependency
  is already a member of the target workspace), all commands keep their
  current behavior, paths, and output.
- Remove the `vendor/flesh` submodule and all `.Path` dependencies from
  `flesh-examples`; update its workspace, README, and CI to check out `flesh`
  separately and load it with `flesh workspace add`.
- Document the workflow in Flesh's user guide and the examples README.

## Non-goals

- Changing the Blood compiler or its workspace rules.
- Supporting cross-workspace dependencies when invoking `blood` directly.
- Building or installing underlay packages into an install tree.
- Reusing prebuilt underlay binaries; Blood compiles needed dependency source.
- Changing per-terminal workspace state storage or `flesh workspace` command
  syntax.
- Merging workspace-level `grants` from underlay `workspace.blood` files.
  Target workspace text is preserved, but underlay workspaces are assumed to
  use only member packages (current Flesh repositories do).
- Windows support (Flesh is Linux-only).

## Constraints

- Blood 0.0.28 resolves workspace dependencies only by member name inside a
  single workspace whose members are real directories inside that workspace
  root. It rejects `..` members and symlinked package paths, and a `.Path`
  dependency outside the workspace root fails with "does not resolve to a
  workspace member".
- `flesh` is a std-only Blood tool built with Blood 0.0.28.
- Existing per-terminal workspace state uses shell identity and must remain
  unchanged.

## Design

### Underlay discovery and triggering

The target base is the directory argument for `build`/`check`/`test` (default
`.`) or the workspace owning the selected package for `run`. Discover packages
using Flesh's existing recursive package scan (`load_packages`), which skips
nested directories containing their own `workspace.blood`; `workspace.blood`
member globs are not parsed. Find the target workspace root by walking up from
the resolved base to the nearest `workspace.blood`; if none exists, treat the
target packages as standalone.

Let _target workspace packages_ be every package discovered under that root,
and _selected packages_ be the ones under the command's base directory (or the
selected package for `run`). Target workspace membership is used for name
lookup and shadowing; only selected packages are built/checked/tested/reported.

Underlay candidates are the active workspaces from `flesh workspace`, in their
existing order, excluding any workspace whose resolved root equals the target
workspace root. For each needed dependency package name, look it up in the
target workspace first, then the underlay candidates in order. Duplicate names
in lower-priority workspaces are ignored.

Compute the dependency closure starting from the selected packages. Follow
`deps` transitively through every package found in the target workspace or an
underlay. For `check` and `test`, also follow `test_deps` of the selected
target packages, but not `test_deps` of dependency or underlay packages.
Include every found package in the closure. Staging is used only when this
closure needs at least one package that exists in an underlay and is not in
the target workspace. Otherwise the existing direct invocation is used
unchanged. A dependency missing everywhere is left for Blood to report
normally.

### Ephemeral combined workspace

When staging is needed, build a temporary workspace tree under a per-invocation
temporary directory and remove it on exit (best effort). It contains:

- The closure's target-workspace packages, copied at their existing paths
  relative to the target workspace root, so compiler diagnostics keep the same
  relative paths users see in their workspace. A package rooted at the
  workspace root (`"."`) is copied to the staging root itself.
- The closure's underlay packages, copied under unique per-workspace prefixes
  (for example `_underlay/0/<path-relative-to-underlay-root>`), avoiding
  collisions.
- The target workspace's root `package.lock`, if present, copied to the staging
  root so pinned/fetched dependencies keep resolving offline.
- A generated root `workspace.blood` listing the staged package paths. The
  target workspace manifest text is preserved where practical (including
  `grants` and `toolchain`); its `members` array is replaced with the staged
  package path list. Any workspace-root `workspace.blood` inside a copied
  package root is excluded before writing the generated one; the package's
  own `package.blood` is preserved.

Package source files are recursively copied without `.git` or `build/`
directories; symbolic links in a package path are rejected with a clear error.
Only the closure packages are copied. The original target and underlay
checkouts remain untouched by the staging itself.

### Running commands against the staged workspace

- Pulse generation still writes generated files for the packages the current
  command already generates into their original target package
  `build/generated/`. Those generated files are also copied into the staged
  copies so Blood can compile there. Any other staged packages that need
  generated message code (sibling target dependencies or underlay packages)
  are generated only inside the staging tree.
- `flesh build` runs `blood build <entry> -o <absolute-original-build-output>`
  from each staged target package directory, so binaries land in the original
  package `build/` directories. Only packages selected by the command are
  built; underlay packages are never built as outputs.
- `flesh check` and `flesh test` run Blood against the staged target packages
  only, never against underlay packages.
- `flesh run` compiles through the staged workspace, then executes with the
  original workspace as its working directory so program-relative paths do not
  change.
- Success and failure messages continue to name the original package directory
  and output paths.

### Examples migration

In `flesh-examples`:

- Remove the `vendor/flesh` submodule, `.gitmodules`, and the vendor workspace
  member.
- Remove `source: .Path { ... }` from each package's `flesh` dependency; keep
  the dependency name, capabilities, and `allow_ffi`.
- Update READMEs and CI: check out the core `flesh` repository separately
  (CI under `.ci/flesh`), load it in the shell with `flesh workspace add`, then
  run `flesh check`, `flesh build`, and run examples. Remove submodule
  checkout instructions and mentions of `vendor/flesh`.

Flesh's README, `docs/USER_GUIDE.md`, and `flesh-tools` README describe the
underlay workflow (`flesh workspace add`, dependency-by-name manifests, and
that direct `blood` invocations do not use terminal workspaces).

## Verification

- Existing `flesh-tools` CLI tests continue to pass without active-workspace
  dependency staging.
- New tests use a fake `blood` executable to verify staging behavior: target
  and underlay package layout, dependency closure, priority/shadowing, target
  packages only, original output paths, check/test/run command targets, and no
  staging when no cross-workspace dependency is needed.
- Real build verification in `flesh-examples` with `flesh workspace add
  /home/miguel/flesh`: `flesh check` and `flesh build` succeed with no vendor
  directory, producing the usual outputs and generated message files.
- Examples CI builds with the core checked out separately and loaded with
  `flesh workspace add`.
