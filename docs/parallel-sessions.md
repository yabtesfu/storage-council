# Parallel sessions

Four Claude Code sessions work on Storage Council at the same time, each in its own git worktree and branch. The rules in `.claude/CLAUDE.md` apply to all of them. This document lists the tracks, who owns which files, what counts as done, and how the work is merged.

## Folders and branches

| Folder | Branch | Who works there |
|---|---|---|
| `~/Projects/Storage Council` | `master` | No track code is written here. The user merges here, and frozen files change here only with the user's approval. |
| `~/Projects/Storage Council-app` | `app` | Session 1, Track 1 |
| `~/Projects/Storage Council-cleanup` | `cleanup` | Session 2, Track 2 |
| `~/Projects/Storage Council-alerts` | `alerts` | Session 3, Track 3 |
| `~/Projects/Storage Council-advisor` | `advisor` | Session 4, Track 4 |

## File ownership

| Track | Owns |
|---|---|
| 1 app | `App/` (the Xcode project and app sources, plus `project.yml` if XcodeGen is used), `Sources/StorageCouncilUI/`, `Tests/StorageCouncilUITests/`, `README.md`, Xcode entries in `.gitignore` |
| 2 cleanup | `Sources/StorageCouncilCleanup/`, `Tests/StorageCouncilCleanupTests/` |
| 3 alerts | `Sources/StorageCouncilAlerts/`, `Tests/StorageCouncilAlertsTests/` |
| 4 advisor | `Sources/StorageCouncilAdvisor/`, `Tests/StorageCouncilAdvisorTests/` |

Frozen during this round: `Package.swift`, `Sources/StorageCouncilCore/`, `Tests/StorageCouncilCoreTests/`, `.claude/CLAUDE.md` and `docs/`. All targets are already declared in `Package.swift`. A session that needs a change in a frozen file stops and tells the user.

Some Core types cannot be built outside Core: `VolumeCapacity` has no public initializer, `SizeTotal` has internal setters and `FileCategory` is not `Codable`. The cleanup, alerts and advisor modules therefore define their own input and record types, and the app converts Core values into them later.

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

## Track 4: advisor engine

The advisor explains, for an item the scan found, what it is, which app uses it, whether it can be downloaded or rebuilt later, and what removing it would cost. Decided by the user on 2026-12-23:

* Built-in rules first, locally and without network. An AI provider is asked only when the user requests it.
* Only metadata is sent: item name, folder path, size, type and dates. Never file contents.
* Before every AI request the app shows exactly what will be sent (the rows, the instruction text and the model) and to which provider; nothing is sent until the user presses Send.
* Private app data is never sent and is judged by built-in rules only. It is everything inside these folders, matched by resolved path components, plus the folders themselves:
  * `~/Library/Mail`, `~/Library/Messages`, `~/Library/Safari`, `~/Library/Calendars` and `~/Library/Application Support/AddressBook`
  * `~/Library/Keychains` and `/Library/Keychains`
  * `~/Library/Containers` and `~/Library/Group Containers` (every app's private storage, including Notes and Reminders)
  * `~/Library/Mobile Documents` and `~/Library/CloudStorage`
  * any `.photoslibrary` bundle, wherever it is
  * every home folder under `/Users` other than the current user's
* Paths inside the current user's home folder are sent in the `~/` form, so the account name never leaves the Mac. The confirmation sheet shows that form, exactly as sent.
* The verdict is the risk of removal: high (data that may exist nowhere else, or an app or the system breaks), medium (an app must rebuild or download it again, or a setting or session is lost), low impact (recreated automatically at little cost). Every verdict carries its reason, its source (a named built-in rule, or the provider and model with the date) and, for AI answers, a confidence. When a built-in rule and an AI answer disagree, the higher risk is shown, with a note that the sources disagree and both reasons. Nothing is ever called safe to delete.
* Providers in this round: Anthropic Claude and OpenAI, both with an API key the user pastes once, stored in the macOS Keychain. Sign in with ChatGPT is added only after OpenAI's official documentation for third party apps is confirmed. Anthropic does not allow third party apps to offer Claude.ai login or to use Free, Pro, Max or Ultra plan credentials (https://code.claude.com/docs/en/legal-and-compliance, checked 2026-12-23), so Claude stays API key only.

Scope: `StorageCouncilAdvisor`, with its own input type (path, folder or file, size, dates, category name), so it does not depend on Core. The category name is used locally and is not sent.

Design rules:
* Built-in rules are data plus small matchers by resolved path components, each with an identifier, the risk, the reason, whether the item is rebuildable or downloadable, and the owning app where known. Examples to cover: `~/Library/Caches/*`, Xcode `DerivedData`, Homebrew `Cellar` and its download cache, `~/.cargo/registry`, `~/.gradle/caches`, `~/.npm`, `~/.cache/uv`, `~/.rustup/toolchains`, Ollama models, `Docker.raw` (high: holds every container, image and volume), `MobileSync/Backup` (high), a `.git` folder (high: history may include unpushed work). The user sets the risk of every built-in rule: the session proposes a risk and a reason for each and asks before writing it.
* Whether the owning app is running comes from an injected protocol; the app fills it from `NSWorkspace`.
* Preparing a request and sending it are separate steps. Preparing returns the complete request: the rows, the instruction text, the provider and the model, plus the items excluded as private. Sending takes only a prepared request and transmits its serialization and nothing else.
* Providers sit behind a protocol, with an Anthropic Messages API client and an OpenAI client. HTTP goes through an injected transport; production uses `URLSession`. Model identifiers come from configuration, checked against each provider's current documentation when the client is written. Answers are parsed into the verdict type; a malformed or incomplete answer is an error, never a guess. Risk is read only from the fixed values high, medium and low. The provider's reason is shown as its own words, labeled with its source. File names are untrusted input to the model, and the instruction text says so.
* API keys go through an injected key store; production uses the Keychain. Keys never appear in logs, errors or test output.

Done when:
* Each built-in rule has a test that it matches its location and a test that a look alike elsewhere does not match.
* Tests prove private paths never enter a prepared request, including other spellings of the same folder: different letter case, the `/System/Volumes/Data` form, `.` and `..` components, a trailing slash, a symbolic link to the folder or to an ancestor, and NFC and NFD Unicode forms. Further tests prove home paths are sent in the `~/` form and that the higher risk is shown when a rule and an AI answer disagree.
* A fake transport records the body; a test proves the body equals the serialization of the prepared request and contains nothing else, and nothing read from inside files.
* Each error case runs with a sentinel key, and a test proves the sentinel never appears in an error description or in recorded log output.
* Tests cover a missing key, an HTTP error, being offline, a timeout and a malformed answer, each reported as an error.
* No test opens a network connection or touches the real Keychain: `URLSession` and `SecItem` appear only in the production transport and key store files, and no test constructs those types.
* `swift test` passes, and deliberately breaking the privacy filter or the payload check makes a test fail.

The advisor screens belong to Track 1 once its current step is done: a risk column with glyph and label in the item table, an inspector with the full advice, the confirmation sheet showing exactly what will be sent, loading and error states, connection settings for the providers, and a per category summary of high, medium and low impact sizes. Before that work starts, the user runs `git merge --no-edit master` in the app folder to bring in this module, then tells the app session.

## Setting up the worktrees

Run once, after the commit that added this document has been pushed:

```
cd "/Users/yab_tesfu/Projects/Storage Council"
git worktree add -b app "../Storage Council-app"
git worktree add -b cleanup "../Storage Council-cleanup"
git worktree add -b alerts "../Storage Council-alerts"
git worktree list
for folder in app cleanup alerts advisor; do
  [ -d "../Storage Council-$folder" ] || continue
  mkdir -p "../Storage Council-$folder/.claude"
  cp .claude/CLAUDE.md "../Storage Council-$folder/.claude/CLAUDE.md"
done
```

`.claude/CLAUDE.md` is kept out of git on purpose (it is listed in `.git/info/exclude`, which is never pushed), so the loop copies it into each worktree that exists and skips the others. After changing the rules, run the loop again.

Open each new folder in its own VS Code window (File > New Window, then File > Open Folder), start Claude Code there and paste the kickoff prompt for that track. Name the sessions with `/rename app`, `/rename cleanup` and `/rename alerts`.

The advisor worktree was added later. Run this once, after the commit that added Track 4 has been pushed:

```
cd "/Users/yab_tesfu/Projects/Storage Council"
git worktree add -b advisor "../Storage Council-advisor"
mkdir -p "../Storage Council-advisor/.claude"
cp .claude/CLAUDE.md "../Storage Council-advisor/.claude/CLAUDE.md"
```

Then start it with `.omc/start-session.sh advisor` or open the folder and paste the Track 4 prompt, and name it with `/rename advisor`.

## Kickoff prompts

Track 1:
> Read .claude/CLAUDE.md and docs/parallel-sessions.md. You are the app session: this folder, branch `app`, Track 1. Start by checking `git status --short --branch`, then ask me how to create the Xcode project.

Track 2:
> Read .claude/CLAUDE.md and docs/parallel-sessions.md. You are the cleanup engine session: this folder, branch `cleanup`, Track 2. Start by checking `git status --short --branch`. Build the engine only, with no app wiring, and ask me before deciding which locations are eligible for cleanup.

Track 3:
> Read .claude/CLAUDE.md and docs/parallel-sessions.md. You are the alerts session: this folder, branch `alerts`, Track 3. Start by checking `git status --short --branch`. Build the logic and history store only, and ask me for the default thresholds and history retention.

Track 4:
> Read .claude/CLAUDE.md and docs/parallel-sessions.md. You are the advisor session: this folder, branch `advisor`, Track 4. Start by checking `git status --short --branch`. Build the advisor engine only, with no app screens, and ask me before any decision the guide leaves open.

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
* Do not use `autopilot` or `ralph` on the cleanup or advisor track. They continue without stopping for your decisions.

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
