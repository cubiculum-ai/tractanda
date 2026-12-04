# Tractanda {{VERSION}}

Tractanda is a shared knowledge base for people and AI agents: immutable file-backed items, overlapping categories, reusable or temporary views, and rebuildable search indexes. This is an experimental, source-available preview under the [PolyForm Noncommercial License 1.0.0]({{TAG_URL}}/LICENSE).

## This release

{{CHANGES}}

Use the downloads attached to **this release**. These notes consolidate the still-relevant setup and usage guidance from earlier previews; you do not need their release pages or installers.

## Download and install

**Apple Silicon Mac, macOS 15 or later:** download `Tractanda-{{VERSION}}-arm64.pkg` and open it in macOS Installer. A fresh installation creates a sample database for the logged-in user. An existing installation upgrades its system-default database, preserving its data and settings; read the compatibility guidance below before upgrading an early prototype store.

The package is Developer ID-signed, notarized, stapled and checked by Gatekeeper. `SHA256SUMS` contains checksums for every downloadable release asset, including Linux packages when attached to this release. The slim bundle includes the vmlx-swift embedding host, native document converter, required runtime libraries, pinned model artifact metadata and third-party/model notices. The service provisions the configured models from pinned revisions and verifies file sizes and SHA-256. A peer can read and search a replicated saved page without downloading its OCR model. The core starts independently of model provisioning. No Xcode, Swift or Python installation is needed; offline model import is supported.

**Kali Rolling Linux:** this release's Linux package baseline is Kali Rolling, for amd64 and arm64. Signed APT packages and direct `.deb` assets are available only when listed among this release's verified assets. Follow [signed APT setup]({{TAG_URL}}/docs/apt.md), or verify a direct package against `SHA256SUMS`, then follow the release-specific [Linux installation]({{TAG_URL}}/docs/install.md) and [cluster operations]({{TAG_URL}}/docs/clustering.md). `.deb` is the package format; it does not imply compatibility with every Debian release or derivative. Package installation does not enroll a node or establish synchronization.

For a fresh evaluation installation with explicit choices, unpack `tractanda-{{VERSION}}-macos-arm64.tar.gz` and run from that directory:

```sh
sudo ./install.sh --name demo --sample
tractanda-tui --profile demo
```

Use `--empty` instead of `--sample` for an empty store. Names such as `demo`, `production` or `test` identify separate databases; they are not reserved names. Choose unused service/model ports when installing multiple databases. The archive's bare executables rely on Apple's online notarization lookup; the stapled `.pkg` is the recommended offline-verifiable installer.

See [installation, upgrades and uninstall]({{TAG_URL}}/docs/install.md) for detailed options and the read-only installation plan.

## Start using it

- **Web example:** open <http://127.0.0.1:48728/> on the server Mac and sign in with your macOS account. The current user manual is available at `/manual`; an [online guide](https://cubiculum-ai.github.io/tractanda/) is also available.
- **Terminal client:** run `tractanda-tui`, or `tractanda-tui --profile NAME` for a particular database. Local Unix-socket connections use the OS identity you already logged in with, so the TUI does not request your password again.
- **Profiles:** omit a profile to use the configured default. There is no magic profile named `default`. A profile selects a database, while the web Project selector selects a category within that database.
- **Stable commands:** clients share `/Library/Tractanda/Software/current/bin`. The installer creates `/usr/local/bin/tractanda-tui` as an owned symlink when that path is available; another database does not require another copy of the executables.

An item can belong to several categories without being copied. Project, status, priority, urgency and assignment are category memberships. A Kanban board selects project-and-status membership; reference material without a status remains searchable without appearing on the board. Generic content uses `Item`, and any ordinary item can carry a category or saved-view definition. Templates and category names are optional data.

Views support custom columns, sections and category-based ordering. Full-text search covers eligible owned text; optional semantic retrieval supplements it. Extracted-text diagnostics distinguish canonical source, FTS inputs, semantic chunk parameters and index freshness. Current permissions apply to every client and the item's entire history.

## Connect an agent

Claude Code:

```text
/plugin marketplace add cubiculum-ai/tractanda
/plugin install tractanda@tractanda
```

Codex CLI with plugin support:

```sh
codex plugin marketplace add cubiculum-ai/tractanda
codex plugin add tractanda@tractanda
```

Other Agent Skills-compatible harnesses can install the skill directory with its supporting references. Installing the skill does **not** connect a server or grant permissions; configure MCP separately for the intended database and OS account. An agent running under your account has your account's access.

See [skill installation]({{TAG_URL}}/docs/agent-skill.md), [connection setup]({{TAG_URL}}/plugins/tractanda/skills/tractanda/references/connection.md) and [the API guide]({{TAG_URL}}/docs/api.md). After an upgrade, check the actual adapter/server versions and refresh the harness's tool catalog. Restarting an adapter alone may leave its old tool list cached. Use the server's current discovery and served references for API details.

## Portable memory and migration

This release adds explicit, client-side memory import/export and portable recall, deliberate memory writes and task checkpoints. Import reads a directory the operator selected; supported Codex and Claude inputs are selected Markdown/text notes or exports. It does not search native memory directories, understand framework databases/transcripts, configure harnesses or redirect automatic writers. Export provides readable notes, selected native revisions and verified original attachments; it is a portability aid, not a full-store backup or lossless OKF conversion. Imported authorship and verification remain source claims, and computation declarations remain inert.

Read [the migration guide]({{TAG_URL}}/docs/memory-migration.md) before importing, and [the portable memory guide]({{TAG_URL}}/docs/portable-memory.md) for bindings and recall/checkpoint commands. Keep source files, native memories and existing settings through the real Raven-to-Starlet fresh-session handoff. Upgrading a v8 store rebuilds its derived text/vector index for text profile v9 on first open and invalidates prior Item-change cursors; canonical Items, IDs, model configuration and conversation history are preserved.

## Data, startup and recovery

The installer registers boot-time system LaunchDaemons for the server and bundled embedding host, reusing the existing `daemon` account without creating users or groups. Installing an update repins and restarts the managed services, with rollback if startup fails. Dedicated service/agent accounts remain future work.

Default parent directories:

| Content | Location |
| --- | --- |
| Canonical records and durable settings | `/Library/Tractanda/Stores/NAME` |
| Rebuildable metadata, text and vector indexes | `/Library/Tractanda/StoreIndices/NAME` |
| Software, connection registry and installation receipts | `/Library/Tractanda/{Software,Configuration,Installation}` |

Back up the **complete canonical store**, including durable settings and ownership/permissions. SQLite and semantic indexes are derivatives, not the only copy of your information. Use the supplied uninstall tool: it removes the owned service registrations/software while preserving canonical data and indexes, and retains software needed by other databases. Do not synchronize independently writable copies of a store as if that provided supported clustering.

## Compatibility and current limits

- **Pre-1.0 formats and APIs can change.** Start with a fresh sample/evaluation database when exploring this release. Before using an older store, keep a complete backup and verify its format against the current release. The installer preserves files; it is not a universal migration tool for early prototype formats. An index rebuild cannot by itself convert incompatible canonical records. Do not install an older binary against a newer store.
- Historical retained peer-package recovery preserves a validated durable original locator over a later rebuild path hint, including across an arrival-minute boundary. Malformed locator metadata still fails closed. Current personal/workgroup synchronization uses its separate revision-DAG intake; this repair adds no historical-ledger prerequisite.
- Source verification distinguishes numbered compiler-warning source excerpts from error diagnostics while retaining test-failure, nonempty-run and process-exit checks. Fixture capacity scans retry atomic reader-metadata promotion within a bounded inventory budget; missing durable records and unknown paths still fail closed.
- The Tractanda vendor capability is `https://tractanda.ai/ns/jmap/1`; update and reconnect older clients and discover the Session/account context before dataset methods. The obsolete action/note-specific classes and duplicate classification fields are not the current data model. Timestamp properties use date tags. Applications should discover the current type/property catalogue and feature declarations.
- The ordinary network JMAP binding requires authenticated HTTPS and a verified server certificate. The separately documented private peer binding uses PSK authentication and does not claim certificate-validation conformance. The preview's shared `daemon` identity does not isolate its files from another service running under that same account.
- Linux packages use the Kali Rolling build baseline, with amd64 and arm64 artifacts listed only when included and verified for this release. The official Swift runtime on amd64 requires the CX16 (`CMPXCHG16B`) CPU feature; package setup checks the kernel-reported feature on every online CPU before invoking a Swift helper. This checks the host's exposed capability and cannot establish the behavior of a user-mode emulator that masks CPU features. The arm64 package declares no additional runtime CPU feature beyond its arm64 architecture; the compiler baseline is armv8-a. The signed preview APT channel uses a dedicated archive key and per-source `Signed-By`. Package installation does not establish peer membership. See [Linux installation]({{TAG_URL}}/docs/install.md) and the [Linux package validation procedure]({{TAG_URL}}/docs/linux-package-validation.md).
- The bundled embedding model is Granite Embedding 311M multilingual R2: 768 dimensions, CLS pooling and normalization. Upgrading an installer-managed Qwen or earlier Granite runtime profile creates a new Granite profile and rebuilds derived vectors; canonical item files are preserved. Custom semantic configurations are not overwritten.
- Attachments preserve immutable originals and support bounded transfer, durable page-by-page document jobs, saved page reads, full-text and semantic retrieval, citations and complete export. See [attachment commands]({{TAG_URL}}/docs/attachment-cli.md), [document content]({{TAG_URL}}/docs/document-content.md) and [document jobs]({{TAG_URL}}/docs/document-jobs.md).
- Small PNG and PDF fixtures exercise the document path; they do not establish long-document quality or OCR accuracy. Dense pages and complex tables remain limitations, and structural DocTags validation does not guarantee recognition accuracy. Changed runtime/model configurations can leave retained jobs paused and require explicit recovery. The Debian package includes the Linux Docling runtime; model readiness remains separately observable.
- Cluster exchange and managed enrollment are documented in [cluster operations]({{TAG_URL}}/docs/clustering.md). Use the release qualification notes for tested peer configurations; installing a `.deb` does not enroll a node. This release description makes no failover claim. Item edits support offline multiwriter operation within current permissions; a native SwiftUI GUI, scheduled automations and broader feed integrations remain future work. Category learning provides suggestions.

The release workflow tests sealed source, builds and checks package signatures, notarization and Gatekeeper, pushes source for GitHub CI, then publishes after CI succeeds. It verifies the actual public tag and signed APT site. Managed node updates follow publication and use downloaded published packages. Canonical stores, identities, credentials and selected models are preserved. Earlier private install and synchronization receipts cover their stated snapshots; they do not constitute formal interoperability or production-readiness certification. The broader Linux lifecycle matrix remains deferred.

Source commit: `{{SOURCE_COMMIT}}`. See [the changelog]({{TAG_URL}}/CHANGELOG.md) and commit history for development details. Private stores, credentials, research materials and model weights are excluded from Git; the download carries its required dependency and model notices.
