# Parallel sessions

Three Claude Code sessions work on Storage Council at the same time, each in its own git worktree and branch. The rules in `.claude/CLAUDE.md` apply to all of them. This document lists the tracks, who owns which files, what counts as done, and how the work is merged.

## Folders and branches

| Folder | Branch | Who works there |
|---|---|---|
| `~/Projects/Storage Council` | `master` | Nobody writes code here. The user merges here. |
| `~/Projects/Storage Council-app` | `app` | Session 1, Track 1 |
| `~/Projects/Storage Council-cleanup` | `cleanup` | Session 2, Track 2 |
| `~/Projects/Storage Council-alerts` | `alerts` | Session 3, Track 3 |

## File ownership

| Track | Owns |
|---|---|
| 1 app | `App/` (the Xcode project and app sources, plus `project.yml` if XcodeGen is used), `Sources/StorageCouncilUI/`, `Tests/StorageCouncilUITests/`, `README.md`, Xcode entries in `.gitignore` |
| 2 cleanup | `Sources/StorageCouncilCleanup/`, `Tests/StorageCouncilCleanupTests/` |
| 3 alerts | `Sources/StorageCouncilAlerts/`, `Tests/StorageCouncilAlertsTests/` |

Frozen during this round: `Package.swift`, `Sources/StorageCouncilCore/`, `Tests/StorageCouncilCoreTests/`, `.claude/CLAUDE.md` and `docs/`. All targets are already declared in `Package.swift`. A session that needs a change in a frozen file stops and tells the user.

Some Core types cannot be built outside Core: `VolumeCapacity` has no public initializer, `SizeTotal` has internal setters and `FileCategory` is not `Codable`. The cleanup and alerts modules therefore define their own input and record types, and the app converts Core values into them later.

## Track 1: app

Scope:
1. An Xcode macOS app project in `App/` that depends on the local package one level up and shows `ContentView`. The user decides how the project is created (Xcode's New Project window, a hand written project file, or XcodeGen, which needs a Homebrew install and the user's approval) and the bundle identifier.
2. App settings: macOS 27, arm64 only, not sandboxed, Hardened Runtime, signed with the existing Apple Development identity for local runs.
3. The entry point: `@main struct StorageCouncilApp: App` holding `@State private var model = ScanModel()`, with `Window("Storage Council", id: "main") { ContentView(model: model).frame(minWidth: 760, minHeight: 480) }`.

Done when:
* `xcodebuild -project App/StorageCouncil.xcodeproj -scheme StorageCouncil build` succeeds, and the app launches.
* After a full scan, on screen: separate lines for unreadable items and iCloud folders in the sidebar, with correct singular and plural text; the stopped scan notice after Stop during a rescan; right click and double click on a row reveal the file in Finder. The session captures screenshots outside the repo and the user confirms them.
* No main thread hang during a home folder scan. The session records with `xcrun xctrace` and the Hangs template where it can; otherwise the user runs Instruments following the session's steps.
* Sorting 100,000 rows in the table does not hang. The session measures the time and the user sets the target from that number.
* Every control has a VoiceOver label. The session checks the accessibility tree and the user spot checks with Accessibility Inspector.
* Light and dark appearance work. Empty, loading, error and permission states exist. A Full Disk Access explanation has a button that opens the Privacy and Security pane of System Settings and changes nothing itself.
* `swift test` passes.

## Track 2: cleanup engine

The user approved building the engine. Wiring it to any control in the app needs a separate approval.

Scope: `StorageCouncilCleanup` plans and performs moves to the Trash for a list of items, using its own item type (a URL plus the identity recorded at planning time).

Design rules:
* The cleanup policy (protected locations, the allow list of eligible locations, the minimum path depth) is a value passed in. The production policy is a separate named value. The user decides the allow list.
* Moves go through a `TrashMover` protocol. Production uses `FileManager.trashItem`. Tests use a fake mover that moves items within a temporary folder, so no test touches the user's Trash.
* A failed move is reported as a failure. Nothing in the module deletes permanently.
* Each item is revalidated with `lstat`, links not followed, immediately before it moves: device, inode and file type must match the plan, and a file's size must match too. A symbolic link in place of a planned item is refused.
* The production policy refuses volume roots, the home folder itself, `/System`, `/Library`, `/private/var` and other system roots, `~/Library/Mobile Documents`, `~/Library/CloudStorage`, and paths shallower than the minimum depth.
* Paths are compared by resolved path components, never by string prefix. The fixture guards in `Tests/StorageCouncilUITests/ScanModelTests.swift` and `Tests/StorageCouncilCoreTests/DirectoryScannerTests.swift` use `hasPrefix` and are not a model to copy.

Done when:
* Every test that moves or removes anything runs in a temporary fixture. The helper guard rejects anything outside the resolved temporary directory, and a test proves it, including a sibling folder whose name starts with the same characters.
* A test proves the production policy refuses the temporary directory and each protected root.
* Tests with the fake mover cover: a file replaced by a symbolic link after planning; an inode change; a file size change; a protected path; partial failure, where some items move, some fail and all are reported; a mover that reports the Trash as unavailable, which ends as a failure with nothing deleted.
* The result reports the bytes moved to the Trash. Free space before and after may be shown but is not asserted, because the Trash is on the same volume.
* `grep -rn "trashItem\|removeItem" Sources/StorageCouncilCore` finds nothing.
* Deliberately breaking each check makes its test fail.

## Track 3: alerts logic

Scope: the logic for Phase 5 and a history store. Notifications, the menu bar item and the login item need the app target and wait until Track 1 is merged.

* A capacity reading type of the module's own (total bytes, available bytes, date), which the app fills from `VolumeCapacity` later.
* Threshold evaluation as a pure function.
* A rule against repeats: the same condition does not notify twice until it clears.
* Scan history: one record per scan (date, totals, per category totals keyed by the category's raw value), stored as JSON in a folder the caller passes in. No database.
* The user decides the default thresholds and how long history is kept.

Done when:
* Tests cover crossing a threshold, staying below it, clearing it, crossing it again, and a missing reading.
* The store round trips, survives a missing or damaged file and never writes outside its folder. Tests use a temporary folder.
* `swift test` passes.

## Setting up the worktrees

Run once, after the commit that added this document has been pushed:

```
cd "/Users/yab_tesfu/Projects/Storage Council"
git worktree add -b app "../Storage Council-app"
git worktree add -b cleanup "../Storage Council-cleanup"
git worktree add -b alerts "../Storage Council-alerts"
git worktree list
for folder in app cleanup alerts; do
  mkdir -p "../Storage Council-$folder/.claude"
  cp .claude/CLAUDE.md "../Storage Council-$folder/.claude/CLAUDE.md"
done
```

`.claude/CLAUDE.md` is kept out of git on purpose (it is listed in `.git/info/exclude`, which is never pushed), so the loop copies it into each new folder. After changing the rules, run the loop again.

Open each new folder in its own VS Code window (File > New Window, then File > Open Folder), start Claude Code there and paste the kickoff prompt for that track. Name the sessions with `/rename app`, `/rename cleanup` and `/rename alerts`.

## Kickoff prompts

Track 1:
> Read .claude/CLAUDE.md and docs/parallel-sessions.md. You are the app session: this folder, branch `app`, Track 1. Start by checking `git status --short --branch`, then ask me how to create the Xcode project.

Track 2:
> Read .claude/CLAUDE.md and docs/parallel-sessions.md. You are the cleanup engine session: this folder, branch `cleanup`, Track 2. Start by checking `git status --short --branch`. Build the engine only, with no app wiring, and ask me before deciding which locations are eligible for cleanup.

Track 3:
> Read .claude/CLAUDE.md and docs/parallel-sessions.md. You are the alerts session: this folder, branch `alerts`, Track 3. Start by checking `git status --short --branch`. Build the logic and history store only, and ask me for the default thresholds and history retention.

## Daily workflow

1. Each session ends a step with a commit table for its own folder. Commit in that folder; the commit lands on its branch. The first push is `git push -u origin <branch>`, later ones `git push`.
2. To bring a finished branch into master, work in two halves. First, in the branch folder (cleanup as the example), after committing:
   ```
   cd "/Users/yab_tesfu/Projects/Storage Council-cleanup"
   git merge --no-edit master
   ```
   If git reports a conflict, tell that session. It fixes the files in its own folder, runs `swift test` and gives you the exact `git add` command for the fixed files. Run that command, then finish the merge with:
   ```
   git commit --no-edit
   ```
   To back out of the merge instead, run `git merge --abort`.

   Then, in the main folder:
   ```
   cd "/Users/yab_tesfu/Projects/Storage Council"
   git merge --no-edit cleanup
   swift test
   git push
   ```
   The branch already contains master, so this merge has no conflicts, provided nothing else was merged into master after the first half. If something was, repeat the first half before this one.

   If `swift test` fails here, do not push. Undo the merge with `git reset --hard ORIG_HEAD`, which returns master to where it was before the merge and leaves the branch untouched, then tell the branch's session about the failure. Run this only right after the merge, because it discards any uncommitted changes in the main folder.
3. To pass merged work to another session, commit in its folder, run `git merge --no-edit master` there, then tell that session what came in.

`--no-edit` keeps git from opening a text editor for the merge message. Branches can be merged in any order; merge each one when its track is done.

## Skills

* At the start of a track: `/oh-my-claudecode:omc-plan` with the track name. It asks its questions and writes nothing until you approve.
* Before each commit list, the session runs a separate reviewer. `/oh-my-claudecode:verify` is available as an extra check.
* Do not use `autopilot` or `ralph` on the cleanup track. They continue without stopping for your decisions.

## Removing a worktree

```
cd "/Users/yab_tesfu/Projects/Storage Council"
git worktree remove "../Storage Council-cleanup"
git branch -d cleanup
git push origin --delete cleanup
```

`git worktree remove` refuses while the folder has uncommitted changes, and `git branch -d` refuses while the branch has work that is not merged into master. The last command removes the branch from GitHub too; skip it if the branch was never pushed.

## Roadmap criteria behind the tracks

From the original Storage Council plan:

* Phase 3, read only app: the Hangs instrument shows no main thread hangs during a home folder scan. Sorting 100k rows stays responsive, with the target set after a first measurement. Every control has a VoiceOver label, verified with Accessibility Inspector. Light and dark appearance, plus empty, loading, error and permission states, all exist.
* Phase 4, cleanup to Trash: all removal tests run in temporary fixtures, and a guard in the test helpers rejects any path outside the temporary directory. Regression tests cover a file replaced by a symbolic link after planning, an inode change, a size change, rejection of a protected path, partial failure, and a volume without Trash support. In that last case the app reports the failure and never falls back to permanent deletion. Free space is measured again after cleanup and the change is shown.
* Phase 5, history, notifications, menu bar, login item: threshold logic is a pure function covered by unit tests, including the rule against repeating a notification for the same condition. The login item can be registered and removed, and the app behaves correctly when the user disables it in System Settings.
