# Changelog

## 0.1.0-poc.26 — Granite Docling V2

- Managed Setup defaults fresh extraction-enabled installations to Granite Docling V2 500M. Choose `v2-2b` or `258m` explicitly with `--document-profile`. An upgrade preserves the instance’s existing model or disabled extraction. A model change applies to new extraction jobs.
- V2 pages retain their exact DocLang output, searchable text and producer identity. Workgroups can enable `tractanda.document-doclang.v1` after all peers support it. A receiving peer can use the saved text without a converter. `tractanda inspect-doclang` inspects a transcript locally.
- Document extraction can use a PDF page’s visible, positioned text directly. Large inline scans below selectable headings take the OCR path. Readable, validated blocks from partially supported OCR remain searchable. Saved pages distinguish embedded PDF text and partial OCR under `tractanda.document-searchable-blocks.v1`.
- Creating a new date directory for an item now sets private permissions immediately. A startup check that overlaps the first write can keep serving the committed item and its search results.
- An online index rebuild continues through slow I/O or host suspension. Status reports a quiet interval and administrators can cancel a job explicitly.

## 0.1.0-poc.25 — dense document pages and reproducible Linux OCR

- Durable document jobs use the available model context for each page. When generation fills that context, the converter can divide the page at whitespace and reconstruct up to four regions in page coordinates. Regions that cannot be reconciled are reported in job coverage. For a workgroup, install the new reader on every member before enabling `tractanda.document-contextual-pages.v1`.
- The shared Codex and Claude skill explains how to map an existing OKF wiki and how collaborating agents can share decisions, sources, views and task checkpoints.

- Linux CPU document extraction now uses FP32 arithmetic with the existing Granite Docling weights. The converter records `tractanda.docling-native.v4-linux-fp32` in newly extracted pages. Readers retain the text and provenance of previously saved pages. On the 300-page Linux evaluation, full FP32 produced identical DocTags on ARM64 and amd64 for all 300 pages.
- Recovery of a historical authority-format store now uses its recorded file locations across interrupted transfers and UTC-minute boundaries. Managed personal and workgroup stores use their existing recovery path.

## 0.1.0-poc.24 — rolling cluster features and search recovery

- Peers can install new readers while continuing to write the existing format. Enabling a cluster feature requires support from every current member. Its minimum reader requirement survives a restart or index rebuild.
- Document extraction preserves code blocks and their recognized whitespace. Search and replication use the saved page. Independent OCR runs can still differ: one Linux arm64 fixture reads `ANCHORRIGHT 29` where the original says `ANCHOR RIGHT 29`.
- Semantic-index recovery distinguishes temporary SQLite contention from confirmed corruption. Embedding and document workers record their runtime provenance and can be built from pinned public vMLX sources.
- The install guide starts with a standalone sample store on Apple Silicon macOS or Kali Rolling. Existing users can inspect cluster features before enabling a newer write format.

## 0.1.0-poc.18 — collection edits and startup recovery

- Add TRAC-131 guarded list append and map-key edits, plus bounded list-tail reads, to the native API, Swift client and MCP. Preserve strict revision guards, ordinary complete revisions, permissions and original-intent retries; update the served references and shared agent skill.
- Recover an embedding listener from address-in-use in the same process without a startup deadline, and bind Linux helper reuse to the actual compiler source.
- Avoid applying TCP-only keepalive options to Unix peer sockets; retain the same keepalive settings for both TCP directions, including pre-connect initialization.
- Use Kali Rolling as the Linux package baseline for amd64 and arm64, checking the official AMD64 Swift runtime's CX16 requirement.
- Allow verified external disposable macOS build scratch with an internal fallback; retain release source and final artifacts internally.

## Unreleased

- Add typed scalar/list and current-ACL indexed queries, live seek paging, lazy catalogue reads, streamed recovery, incremental saved-view/category candidates, depth-first canonical verification, and FULL-synchronous WAL with isolated concurrent read leases. Native get/query/history/category results recheck current permissions and state before delivery; unsupported shapes retain exact bounded fallbacks.
- Fix managed `itemID == *` indexed presence, duplicate saved-view staging during catch-up, no-cursor backward TUI page assembly, and metrics-enabled WAL rebuild startup. Add regression coverage and a guarded 128-item mixed fixture; large-store and real multiuser throughput remain unmeasured.
- Keep cross-request query results live: clients restart or reject relevant edits and apply current permissions on every page; internal caches may reconcile incrementally without exposing a frozen cursor.
- Narrow safe conjunctive managed item-ID/date queries before exact Spotlight and ACL evaluation, and use the same proven restrictions to admit bounded parallel custom-sort reads from larger stores. Reject malformed v3 item tables and rebuild the disposable index from canonical records.
- Stream full current heads and catalogue rows during index rebuild, and reuse bounded saved-view results after edits proven irrelevant to parsed clock-independent category rules or the exact FTS corpus.
- Pin the official Swift 6.4.0 multiarch Debian 12 image for Linux CI/test containers and active toolchain instructions.

- Index descending creation-time pages and eligible saved views with exact ItemID ties and authorization-aware totals; advance the disposable checkpoint catalogue to v3, rebuilding older catalogues from canonical records.
- Reuse bounded saved-view IDs after provably irrelevant edits, including manual-only category sections without personal-state overlays. Keep exact fallback and current ACL checks for dynamic or ambiguous views.
- Keep ordinary current-head `body` and replay intent behind verified canonical hydration and a 16 MiB record-byte cache; retain typed ACL/category metadata, use root-relative revision paths, and avoid a full current-catalogue copy when reconciling clean background verification.
- Pair web and TUI query/get pages in one native request. Batch independent web membership queries, and preserve complete TUI 64-item navigation when oversized pages retry in smaller chunks.
- Finish a TUI final partial page at its absolute result position, avoiding an extra empty query while keeping deferred category discovery.
- Evaluate bounded category-free custom-sort queries from immutable, caller-authorized snapshots off the store queue, then recheck current permissions, state and canonical digests before delivery. Other requests retain the serial path.

- Add a versioned disposable SQLite startup catalogue bound to canonical store identity without filesystem device numbers, a prepublication dirty marker, canonical file/ancestor synchronization before marker clearing, and post-readiness background file verification. Clean startup validates current heads and defers historical reads; changed metadata indicators trigger digest checks. Explicit rebuild is required after store restore or unsupported external edits. The repaired guarded 1k × 2 startup comparison and limits are recorded in `outputs/Tractanda-Query-Scaling.md`.

- Pin vmlx-swift directly to upstream after tokenizer fixes #487/#514 merged; support guarded installer-owned Granite runtime upgrades with distinct, retry-safe configuration operation IDs.

- Improve bounded query paging, saved-view repeated reads, category evaluation and historical loading; a guarded 10k-head benchmark showed an ~87× faster first saved-category page. See `outputs/Tractanda-Query-Scaling.md` for measured scope and limits.

- Reduce recovery peak memory while retaining full record validation, add a rebuildable category include-candidate index with indexed source updates and exact ACL/rule checks, and instrument startup phases. Guarded 1k × 2 measurements and limits are recorded in `outputs/Tractanda-Query-Scaling.md`.

- Avoid repeated semantic corpus scans while the store is unchanged; preserve queue progress after edits, deletions and failed jobs. Metadata-only revisions rebind only changed heads.
- Reduce web project-load requests and payloads by reusing the checked category graph within a refresh, projecting category metadata and retrieving IDs alone for membership checks.

## 0.1.0-poc.17 — mandatory layout and record-format bridge

- Rename attachment staging and placement directories to `attachments/staging` and `attachments/placements`. Flatten revision paths to `items/YYYY/MM/DD/HH/mm/<itemID>.<revisionID>.tractanda` and rewrite item files to the readable `message-v1` format. Preserve item and revision IDs, logical content and history, permissions, and attachment filenames and payload bytes.
- The one-time installer bridge supports existing personal `.16.2` stores. It runs automatically for standalone upgrades. Clusters must prepare and stop all members before upgrading, and start them only after all members have upgraded. Complete or recover older enterprise/bootstrap maintenance on `.16.2` before the bridge. Subsequent releases require the completed layout and encoding, with canonical reader floor 20 and both format capabilities. See the [migration instructions](docs/release-notes.md#010-poc17--mandatory-layout-and-record-format-bridge).

## 0.1.0-poc.11

- Bundle Granite Embedding 311M multilingual R2 (768 dimensions, CLS/L2) through the pinned vmlx-swift runtime with tokenizer fixes #487/#514. Rebuild the helper from each sealed release source and verify every model asset before packaging.
- Upgrade installer-owned Qwen profiles with guarded semantic reconfiguration and recovery; rebuild derived vectors while preserving canonical records. Include Granite and Gemma tokenizer notices.
- Fit the web Kanban board to the available viewport height, keeping column scrolling and a usable layout in short windows.
- Add Tractanda → About Tractanda to the terminal client, showing its actual client version without losing an open draft.

External indexes use a private canonical-store UUID instead of treating filesystem device numbers as permanent identity. This fixes startup failures after device renumbering during an OS update or reboot while retaining wrong-store, private-path and writer-lock checks. Rebuilding an index preserves the store UUID. Earlier bindings migrate only on an exact identity match; mismatches still require an explicit index rebuild.

The web integration check waits for the CLI's completed-startup record before inspecting the session file, avoiding a race with final permission setup while retaining the privacy assertion.

## 0.1.0-poc.10

This consolidated preview supersedes the early distributions. Its release page contains current installation, client/agent usage, storage, backup and compatibility guidance without depending on earlier release notes. The unpublished poc.9 candidate was superseded before installation or publication.

TRAC-094 adds read-only extracted-text diagnostics through the native API and MCP. Source, FTS-input and summary projections identify current revisions, extraction rules, byte counts and independent index freshness. Large results use explicit continuation/oversized IDs; current permissions apply before text or index metadata is returned. The extraction profile and embedding model are unchanged.

The web project selector refreshes correctly after removal of the old task-kind filter. Clearing a nonempty description or working-notes field removes its key. The user manual now covers current installation, categories, views, TUI controls, learning and recovery; agent guidance distinguishes cached harness tool lists from adapter processes and documents mutually exclusive retrieval options.

Release tooling reclaims completed local build trees while preserving active candidates, current downloads, compact receipts and installed rollback versions. The observer recognizes paused releases. Publication and local deployment now follow explicitly requested batches rather than individual edits.

## 0.1.0-poc.8

Category membership defines priority and other classifications. Native category-axis sorting, category-backed columns, effective-membership projection and generic Kanban category controls replace parallel classification fields. Source samples follow the same conventions. The experimental native capability advances to `/4`; clients must update and reconnect.


## 0.1.0-poc.7

Notarization records every upload attempt and retries a proven pre-upload Xcode account-discovery failure once through the CLI. Uncertain outcomes still require reconciliation, and the release observer reports a concise failure cause.

The release dashboard and CLI show completed stages out of the planned total. The workflow and observer share one stage definition, and each prepared candidate records its plan. Upload substeps do not inflate the count. Foreground CLI releases launched with a relative script path are recognized using their verified working directory.

The Kanban sidebar displays the connected server's reported version beneath the Tractanda name and above Workspace. Default cards within each column now sort by priority, with blank priorities last; explicit saved-view sorting is preserved in both browser and native exports.

Agent guidance covers stale session adapters, exact-payload imports, operation-ID limits/rejections/replays, required unset arrays, local field conventions and thin project skills. Native protocol rejections are distinguishable from unavailable services, mutation validation errors give corrective retry advice, and the property catalogue includes workingNotes.

## 0.1.0-poc.6

`Item` is now the concrete generic root. The empty `NoteItem` subclass is removed from the registry, client defaults, templates, examples and agent guidance. Specialized subclasses remain. The experimental native API advances to capability `/3`; older clients must be updated and reconnected.

Fresh samples and saved-view templates use ordinary `Item` records. Release checks now load the shipped examples and category template, verify exact retries, then rebuild the sample database from canonical files and compare records and views.

## 0.1.0-poc.5

Release progress is visible through a local dashboard and live status/watch commands, distinguishing verified controller presence from measurable activity. Agent guidance clarifies saved-view ordering, manual category criteria and shared/personal assignments; the property catalogue exposes categoryOrder.

## 0.1.0-poc.4

The property catalogue and agent guidance now describe timestamp tags explicitly, including activity-entry dates and original source creation/modification times. Nested element descriptions document field conventions without implying nested-array query support.

## 0.1.0-poc.3

Ordinary actions use notes and category assignments for to-do and waiting states. The redundant action subclasses are removed from the type catalog and terminal editor. `waitingOn` remains available on any item; the served API guidance and shared agent skill explain the category-based workflow.

The macOS release script uses Xcode's signed-in developer account for automatic notarization, with resumable uploads, package ticket stapling and Gatekeeper verification before installation or publication. A separate notarytool credential profile is unnecessary.

## 0.1.0-poc.1

Initial source-available proof of concept: immutable item revisions, rebuildable SQLite/FTS5 indexes, overlapping categories and views, terminal/JSON clients, stdio MCP, optional semantic retrieval, and an example browser client.

This checkpoint also documents the implemented co-located shared daemon: Unix API plus optional loopback HTTP and Streamable HTTP MCP, session/authentication boundaries, user-level managed registration, system-administrator policy, and opt-in semantic `item-text-utf8-v2` input. Dedicated service-account deployment, privileged Linux PAM-helper installation/testing, and managed-startup verification remain pending.

See [release notes](docs/release-notes.md) for limits and verification scope.
