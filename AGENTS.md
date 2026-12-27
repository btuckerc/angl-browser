# angl

- Use [angl-product](.agents/skills/angl-product/SKILL.md) for browser discovery,
  “find reference, design, implement” and parallel reviews. Start clear fixes at reproduction.
- Keep agent workflow requests scoped to tooling and instructions. For T3 precedents,
  match the request against active and settled parent threads before reading children.

## macOS and core checks

- On a Mac checkout, follow [Build from source](README.md#build-from-source) and run
  `swift test` after building. Run `node --test Tests/*.test.mjs` locally for injection
  tests. Run relevant suites in full and check counts and skips.
- From nous, `scripts/mac CMD` syncs the working tree to
  `~/Library/Caches/angl-build/main` on the Mac and runs CMD there. Keep sources stable
  during sync. Distinct `-d NAME` directories isolate builds and core tests only on the Mac.
- Reader's tests need its Blood tools: run `scripts/mac -d NAME scripts/blood.sh` once before
  `scripts/test-core -d NAME`, or they are skipped. After changing `blood/markdown/extract`, also run
  `blood test` in `blood/markdown`.
- From nous, `scripts/test-core` runs AnglCore on the Mac with stub executables.
  Compile `Sources/angl` with `scripts/mac -d NAME 'scripts/bitwarden.sh && swift build --product angl'`.
  `Resources/web` calls Swift via `angl.call(cmd, args)` → `PageCommands.swift`.
- `scripts/mac -d NAME scripts/bundle.sh` builds a runnable `build/angl.app` with resources
  and launchd signing. Add `--install` only when asked to replace `/Applications/angl.app`.
  Serialize installs. Relaunch with `open -g -a angl` to avoid taking focus.
- Never unlock, lock or sync Tucker's real Bitwarden vault while testing.
  A locked vault showing “Unlock Bitwarden…” is the test.
