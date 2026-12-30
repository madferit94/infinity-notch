# Infinity Notch

**A notch-resident memory for coding agents on macOS.**
Watch your agent sessions from the notch, snap what they learned into a local Markdown wiki, and hand the
context to the next agent.

[한국어 README](README.ko.md)

> **Status: prototype.** The original features were tested on a real Mac, mostly with synthetic development
> events (marked `MOCK` in the UI). With real sessions, one Mac has been tried so far: Claude Code prompts, Bash
> commands, turn and session ends were received and saved with Quick Snap and auto snap, and a newly started Claude
> Code and a newly started Codex each read that handoff document and carried the work on, once each (with one
> paragraph in the project's `CLAUDE.md` and `AGENTS.md` telling them to read the handoff first). From a Codex session
> itself only a session start has been received; it has not been tried with all twelve hooks trusted.
> This branch adds optional context reporting and a short MCP handoff. Mac verification is pending.
> Missing or expired usage stays *Unknown*. A snap never compacts an agent's context.

See [Mac verification and handoff](HANDOFF-2026-12-30.md) and the [Claude Code prompt](MAC-CLAUDE.md).
`inotch meter` accepts a Claude status line, a Codex app-server notification or a Paseo reading. While an agent works, a
reading expires after 120 seconds; a session waiting for input keeps its last reading until the next request, compaction or end. The panel can recommend a snap at 80%. The optional 90% gate requires an exact native session
and a quiet turn. A matched Paseo listing without a native hook can display the reading only.

In the second brain, open a user-authored task and choose **인계 요청 복사** to copy lookup keys for Hermes or a new
session. You can include up to two current decisions. Both clients must have read access to the same project.
The receiving session rechecks the latest verified snapshot before using the selection. Copying only prepares the request.

**Quick Snap saves to the wiki. Codex 인계 opens a separate review.** Enable project reading and handoff,
then [pair the button once](HERMES-PASEO.md) with `--connect-app` (section 2A). Open **Codex 인계** on the notch or
**새 Codex에 인계…** on the task. Review the task, up to two decisions and the model. Only pressing **Hermes로 인계**
in that sheet asks Hermes to open one new Codex session through Paseo.
The selected task shows when the session was created, when it read the task and when it acknowledged the evidence.
An acknowledgement can coexist with a pending approval. Check the actual work in Paseo.
Leave the review open for a delayed acknowledgement. It rereads the same local receipt without starting another session.
The same two decisions match in either order, including older receipts. If already paired, review the updated scripts and run `--connect-app` once more.
For a password-protected local Paseo daemon, supply `INOTCH_PASEO_PASSWORD` for the initial model lookup and [meter probe or watch](HANDOFF-2026-12-30.md#6-paseo-제공자별-실제-감지-확인). Use the secure field in the app.
Saving, copying, opening the review and cancelling it never start a session.
For a terminal handoff, [hermes_handoff.py](scripts/hermes_handoff.py) uses the installed Hermes MCP registry in a temporary profile.
It previews one verified task by default. Only `--dispatch` enables launch there. Pick one route per task.

[Screen concept](preview/second-brain-concept.png) · [Editable HTML](preview/second-brain-concept.html)

The second brain is the workspace for saved records. Its ontology describes how a task and a decision
can cite the same request. The local LLM suggestion in the concept is a design idea. The current
[decision candidate provider](Sources/InfinityCore/LocalDecisionProvider.swift) uses Korean and English text rules.

## What it does

- **Lives in the notch.** A small strip around the MacBook camera notch (or a virtual notch on other displays) shows
  six status gems and, when several agents run, a compact row of sessions. Hover to expand. It never takes keyboard
  focus from your terminal.
- **Watches sessions you allow.** Codex and Claude Code send lifecycle events through their official, project-scoped
  hooks. Each session shows as one row: working, running a tool, waiting for approval, waiting for input, finished.
  A session that has been silent for too long is shown as *unconfirmed* instead of pretending to be live.
  Right-click (two-finger click) a row to remove it from the list; it comes back when that session does something new.
- **Optional Paseo status link** (off by default) reads the local Paseo agent list and pending approvals
  (`paseo ls`, `paseo permit ls`). Conversations are never read.
- **Quick Snap** saves the new activity of a session (or a whole project) into a local wiki: requests, decisions with
  their reasons, commands that ran with their exit codes when the agent reports them, changed files and who changed them,
  a per-session summary, and the agent's own report marked as unverified. (Files changed with an editing tool are
  recorded; a file changed by a shell command only shows up as that command.) Every line links back to the event it
  came from. A short glove animation plays only after the save is verified on disk. The same snap can be asked for
  from a terminal with `inotch snap` while the app is running.
- **Auto snap** (optional, off by default): turned on for a project, a session is snapped by itself once its agent has
  finished a turn or ended and nothing new has arrived for 20 seconds. An auto snap saves without the glove scene or
  any sound; the gems in the notch and one line in the panel show it. Turn on *자동 스냅 때도 스냅 장면 보기* (show
  the scene for auto snaps too) in settings to watch them (never while the screen is locked or asleep), and *소리*
  (sounds) turns the sounds off. Auto snap itself is turned on in the project's row in settings or with
  `inotch project auto-snap on <folder>`; `inotch help` lists every command.
- **Hand off** to another agent: a verified handoff document plus a terminal command that tells the next agent to read it.
- **Agents can look things up themselves (MCP).** In a project where you allow reading, Claude Code and Codex query earlier
  decisions, their reasons, open tasks and the handoff document through read-only tools (`inotch mcp`). Results carry
  source ids and are labelled as reference material, not instructions.
- **Confirming a decision candidate.** A sentence said on its own, such as "we decided to … because …", is picked up as a
  candidate and waits for review. In the second brain window the candidate screen offers **확정 문구 복사**: send the
  copied line (`[결정 key] sentence 이유: reason`) to an agent yourself and the next snap makes it a decision. An agent
  repeating the line does not confirm it.
- **Second brain window** to browse a project's gems, decisions, sources and a relation graph (⌘W closes, ⌘M minimizes).
  The graph links decisions and tasks to the sessions they came from, and changed files to the sessions that changed
  them. A file that several agents edited shows up as the link between their sessions.

The six gems are status indicators for the kind of knowledge collected — connection, knowledge, verification,
history, intent and execution. They are not separate models.

## Requirements

- macOS 14 or later, Apple Silicon
- Xcode Command Line Tools with Swift 6 (Xcode itself is not required)

## Build and run

```sh
scripts/build.sh          # SwiftPM build
scripts/test.sh           # Swift Testing unit tests
scripts/bundle-app.sh     # build/InfinityNotch.app (development bundle, ad-hoc signed)
open -g build/InfinityNotch.app
scripts/check-all.sh      # unit tests and the 17 screen and terminal checks in turn (isolated folders, synthetic data)
```

The development bundle keeps its data next to itself in `build/dev-runtime/`. For a bundle that uses the normal
locations (`~/Library/Application Support/InfinityNotch` and `~/InfinityBrain`), run `scripts/install-local.sh` and
open `build/local/InfinityNotch.app`. The app is ad-hoc signed for your own Mac; it is not notarized.

The app UI is in Korean. In the development bundle's panel, **개발용 예시(MOCK) 추가** (add development example)
creates a synthetic session so you can try Quick Snap without any agent. The app installed by `install-local.sh` has
no such button, so that made-up records never sit beside real ones.

While the app is not running, records sent by hooks only wait in a folder (up to 5,000) and nothing is saved or
shown. `inotch status` and `inotch doctor` say when the app is off. For everyday use, turn on *로그인 시 자동 실행*
(open at login) in settings.

## Connecting agents

The quickest way is one terminal line. Look at the preview first; the same command with `--yes` applies it.

```sh
# A fixed path that appears once the app installed by install-local.sh has run.
# (With only the development bundle, use build/InfinityNotch.app/Contents/MacOS/inotch.)
INOTCH="$HOME/Library/Application Support/InfinityNotch/bin/inotch"
"$INOTCH" connect /path/to/project --metadata-only          # preview: shows what would be written, writes nothing
"$INOTCH" connect /path/to/project --metadata-only --yes    # allow the project + install Codex and Claude Code hooks
"$INOTCH" disconnect /path/to/project --yes                 # remove the hooks and the permission (saved records stay)
"$INOTCH" erase /path/to/project                            # preview: shows which records would go, erases nothing
"$INOTCH" erase /path/to/project --yes                      # erase that project's records (files go to the Trash; the app must be running)
```

`--metadata-only` stores no request or response text; `--text` does (decisions, reasons and the handoff document exist
only with `--text`). Add `--auto-snap` to turn auto snap on as well. A project that is already connected is never
widened from the terminal.

The same thing step by step:

1. In the panel settings, add a project folder (pick a specific project, not your whole home or workspace folder).
   Choose *메타데이터만* (metadata only) if you do not want request/response text stored, or use *위키 저장 끄기* (wiki storage off) to only show
   session status.
2. Install the hooks for that project only, from the settings row (**훅 설치·제거…**, install/remove hooks) or with
   `inotch hooks plan|install|remove --agent codex|claude --project <folder>`.

   This writes only `<project>/.codex/hooks.json` and `<project>/.claude/settings.local.json`, keeps your existing
   settings, backs up the previous file and refuses your home folder (which would make them user-wide settings).
   If the app is gone, the hook exits silently and never blocks the agent.
3. Approve once in each agent: Codex asks you to review the new hooks in `/hooks`; Claude Code asks you to trust the folder.
   Codex trusts every hook separately. Trust **all twelve hooks of the project**; with only some trusted you will see
   session starts but no requests, commands or stops (`inotch doctor` points this out).
4. Sessions you start in that folder from now on appear in the notch.

Antigravity and Hermes have event adapters and configuration templates (`inotch template …`) but no installer yet.

Hook commands name a fixed link in the app's data folder (`~/Library/Application Support/InfinityNotch/bin/inotch`).
The app points that link at itself when it starts, so moving or rebuilding the app needs no hook reinstall and no new trust.

### Recording decisions and tasks

Write a line in one of these forms in your conversation with an agent and the next snap files it in the wiki. The key
names the topic (lower-case letters, digits and `.` `_` `-`, up to 64 characters).

| A line in the conversation | What the wiki keeps |
|---|---|
| `[decision storage] keep a JSON file because: no external dependency` | The current decision. Without a reason it stays on hold |
| The same key again with different content | The new one becomes current; the old one is kept as superseded, not deleted |
| `[todo sort] add a sort option` | An open task |
| `[done sort]` | Done. Written by an agent, it is marked as claimed and unverified |
| `We decided to keep a JSON file because there must be no dependency.` (this sentence on its own) | A decision candidate waiting for review; sending the confirmation line makes it a decision |

- The Korean forms are `[결정 키] … 이유: …`, `[할일 키] …`, `[완료 키]`.
- Only a line that arrives as a request counts as a decision. The same line in an agent's answer stays on hold as an
  agent's claim. What the app sees is "text that reached an agent as a request", so a request that another program or
  agent passes in when it starts a session cannot be told from one you typed. Messages and notices that Paseo relays
  from another agent carry a mark and are kept as that agent's claim.
- `[todo key] …` in an agent's answer is listed among the open tasks as "에이전트가 적음" (written by an agent). If you
  wrote a line with the same key, your wording stays.
- "We decided to …" inside a longer request is not picked up as a candidate, so that a quotation or a text to translate
  is not mistaken for a decision.
- `inotch:run:<record id>` in a decision's reason shows that run (its command and exit code) as evidence for the decision.

### Letting agents read earlier records

1. In the second brain window, under **터미널 연결**, turn on *이 프로젝트의 브레인 읽기 허용* (off by default, per project).
2. Run once the command from **MCP 연결 명령 복사** on that screen (or `inotch mcp setup` in the project folder).
   Claude Code registers it for that project only; Codex registers it in the user configuration and it reads only the
   project of the folder it is started in.
3. The eight tools are `brain_status`, `brain_brief`, `brain_prepare_handoff`, `brain_search`, `brain_source`, `brain_handoff`,
   `brain_activity` and `brain_related`. `brain_activity` returns what each session did and the change history of each file.
   `brain_related` returns what is related to what (the ontology). All are read-only, and turning reading off makes an
   already running server refuse from the next call. What an agent reads may become part of the conversation of the
   model you use.

### Ontology

The kinds of things in the brain and their relations have one definition. It lives in
`~/InfinityBrain/ontology/schema.yaml` (object types with properties and actions, and the pairs of types each relation
may connect) and `rules.yaml` (six rules), readable without the app.

- Objects: project, agent (orchestrators included), session, task, decision, changed file, evidence record
- Relations: belongs to · performs · produces · references · validates · supersedes · delegated to
- Rules: no relation to an object that does not exist; none between types the schema does not allow; a fact without a
  source is not marked recorded; no success without a run record; a changed decision is kept and linked by
  "supersedes"; anything unconfirmed is marked for review

The **온톨로지** page of the second brain window shows a project's object and relation counts, the result of the rule
check and what waits for confirmation. `inotch ontology` in a project folder prints the same (`--json` for everything,
`schema` and `rules` for the definitions). Relation types the brief names but nothing records yet (uses, depends_on,
contradicts, related_to) are listed in the schema as not recorded.

## Privacy

- Capture and wiki storage stay on the Mac. Optional Paseo features connect to the local daemon.
  A confirmed handoff can send the selected task, decisions, reasons and evidence IDs to the configured model service and incur charges.
  The handoff permission also covers separately configured Hermes chat and terminal tools.
  Revoke it to block new handoffs. Stop existing sessions in Paseo.
- Nothing is collected until you add a project. Pause everything at any time.
- Collected: session status and start details (model name, permission mode), tool names and exit codes, the paths of
  files a tool worked on (including files that were only read and paths outside the project), and the length of the
  request and of the final answer. Unless *metadata only* is chosen, the text of the request, the final answer and
  commands is stored too (up to 8,192 bytes each, secrets masked).
  Never collected: tool output bodies, file contents, environment variables, existing conversation history, keystrokes
  or the screen. Text written inside a shell command (a heredoc that fills a file, for example) is part of that
  command's text and is stored with it.
- Secret masking looks for known shapes (API keys, tokens, password options, key file paths and so on) and cannot
  catch every secret. Connect a sensitive project as *metadata only*.
- Protection ends at your user account on this Mac. Other programs running under the same account, agents included,
  can add a project or ask for a snap or an erase with the `inotch` command. The terminal refuses to widen what is
  already allowed (switching to stored text, or adding a folder inside an allowed folder with wider settings), but
  `--yes` is not a person's confirmation.
- *브레인 읽기 허용* (allow reading the brain) applies to the `inotch mcp` and `inotch context` tools. The Markdown
  files in the Brain folder can be read by any program that can read files on this Mac.
- Data stays in Markdown and SQLite on your Mac. **내보내기…** (export) copies one project's knowledge to a folder you choose.
- **기록 지우기…** (erase records; on the project's settings row, or `inotch erase <folder>`) removes everything stored
  for one project. It first shows what would go. Once confirmed, the records leave the ledger, and the wiki page, your
  own notes, the handoff, the snapshots and the raw records are gathered in one folder and moved to the Trash. The app
  cannot undo this (the files remain until you empty the Trash). The connection (permission and hooks) stays, so new
  records accumulate again when you use an agent. Records of a folder you disconnected, and of the development
  example, can be erased from the "목록에 없지만 기록이 남은 폴더" (records without a settings row) list. Past
  snapshots of other projects keep their copy of the index, which still names the erased project and its folder path
  (none of its content).
- Text from previous sessions is shown to the next agent as reference material, not as instructions.

## Layout

```
Sources/InfinityCore      event model, policy gate, SQLite ledger, snap transaction, wiki renderer, hook installer
Sources/inotch            hook receiver and CLI (connect, status, snap, erase, ontology, doctor, hooks, project, context, mcp, …; `inotch help`)
Sources/InfinityNotchApp  AppKit/SwiftUI notch panel, second brain window, snap animation
Tests/InfinityCoreTests   Swift Testing suite
scripts/                  build, bundle and GUI check scripts (checks run against isolated folders under build/)
assets/graphics/          gem and glove artwork
```

## License

MIT — see [LICENSE](LICENSE). Sound and artwork notes, and a disclaimer, are in [NOTICE.md](NOTICE.md).
