# Tractanda

**A shared knowledge base for people and AI agents.**

Tractanda keeps versioned items, overlapping categories and reusable views in one local store. The Swift service owns revisions, queries and authorization; the CLI, TUI, stdio MCP adapter, optional shared daemon and browser example all use that service.

The terminal client offers temporary Text/Semantic item search with `F` / `Ctrl-F` from Views or Categories, across all readable items without saving a view. See the [terminal search guide](docs/terminal-search.md).

For a first installation, choose the Apple Silicon `.pkg` from the [GitHub releases](https://github.com/cubiculum-ai/tractanda/releases) or use the [signed APT channel for Kali Rolling](docs/apt.md). The [installation guide](docs/install.md) walks through opening a sample store. The macOS package targets M1 or later with macOS 15 or later. For memory and disk planning, see [system requirements](docs/system-requirements.md).

Optional inline capture resolves authored `#categories` and category-configured dates in one reviewed edit, retaining plain text and stable references. See the [capture guide](docs/inline-capture.md).

## Proof-of-concept status

This is source-available evaluation software. Formats and APIs are experimental; use a dedicated store and keep backups. The core builds with Swift 6.4 on macOS 15+ and Debian-family Linux. The optional embedding host is separately built and model-dependent.

- Immutable canonical revisions and rebuildable SQLite metadata, literal FTS5 and optional Vec1 indexes.
- Current-permission access to current content and item history.
- Categories, saved/transient views, terminal and JSON clients, stdio MCP, and an example browser Kanban.
- A shared daemon with a Unix API and optional loopback HTTP, including authenticated Streamable HTTP MCP.

A standalone store is enough to try the sample Kanban board or connect an MCP client. For a workgroup, full-server peers can sync items and attached documents. The release notes describe the tested platforms and known limitations for each build. See [cluster setup](docs/clustering.md) or [connect an agent](docs/agent-skill.md).

Some older stores require one-time format migrations before they can use newer releases. Follow the exact version-specific instructions in the [release notes](docs/release-notes.md); the `.16.2` to `.17` bridge applies only to stores that have not completed that historical migration.

## Run from source

```sh
swift build
TRACTANDA_BIN="$(swift build --show-bin-path)"
"$TRACTANDA_BIN/tractanda" init "$HOME/Documents/Tractanda/demo"
"$TRACTANDA_BIN/tractanda" serve "$HOME/Documents/Tractanda/demo" /tmp/tractanda-demo.sock
```

The traditional Unix API, CLI, TUI and stdio MCP adapter continue to work with this form. To run the co-located daemon instead, `STORE` and `SOCKET` are positional arguments, separated by a space:

```sh
"$TRACTANDA_BIN/tractanda" daemon "$HOME/Documents/Tractanda/demo" /tmp/tractanda-demo.sock --http-port 48728
```

It binds HTTP only to loopback. `--no-http` keeps the native Unix listener only. Optional board presentation is `--view ID`, or `--project-root ID --status-root ID [--project ID]`; these alternatives cannot be combined. See the [build guide](docs/build.md) for managed user services and the [API guide](docs/api.md) for authentication and MCP.

## Documentation

- [User guide](docs/index.html)
- [Build and test](docs/build.md)
- [API and agent integration](docs/api.md)
- [Inline category and date capture](docs/inline-capture.md)
- [Install the Claude/Codex agent skill](docs/agent-skill.md)
- [Agent access](docs/agent-access.md)
- [Security scope](SECURITY.md)
- [Release notes](docs/release-notes.md)

The bundled web manual is the same guide as `docs/index.html`. Documentation is included locally and can also be published with the manual workflow.

## Data and identity

Canonical data belongs outside the source checkout. One writer owns a store; separate file-synchronized writers are not coordinated. UUIDv1 identifiers intentionally retain time and host-node provenance. A production issuer must use its real host node; the synthetic CI node is only for disposable fixtures.

Raw filesystem access is an administrative boundary. Through the service, every request resolves the caller and rechecks current item permissions; that governs historical reads too.

## License

First-party code and documentation are available under the [PolyForm Noncommercial License 1.0.0](LICENSE). This is source-available software, not an OSI open-source release. Third-party components retain their own terms in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
