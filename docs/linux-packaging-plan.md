# Linux Debian packaging and apt distribution plan

Status: assembler source implemented; complete Linux delivery remains gated. On 18 October 2026 the user requested proper amd64 and arm64 .deb packages before installing the first cluster. D1/D2 source passed a clean focused Mac73/48 and native x86_64 Linux55/30, using mocked privilege/package/systemd operations and real tiny canonical adoption/disposal fixtures. No complete architecture package or privileged package lifecycle is claimed. Existing release/publication and live-deployment gates remain.

## Hosting answer and recommendation

An apt repository is a generated tree of package files, indexes and signed release metadata served over HTTP(S). It does not require a specialized running package-server application. GitHub Pages can serve such a tree; GitHub Packages currently has no Debian/apt registry. GitHub Releases can store downloadable .deb assets, but merely uploading them does not provide the apt indexes/signatures/update workflow.

Proposed stable public address: https://apt.tractanda.ai/ (not configured). A custom hostname lets the backing static host change later without changing client source definitions. First measure the complete retained package set: GitHub Pages limits a published site to 1 GB and has a 100 GB/month soft bandwidth limit. Core packages might fit; model weights and retained versions can exceed that budget. Keep apt generation independent of hosting, and use a static object store/CDN or existing HTTPS host for the complete repository if needed. A dedicated server is not required. Do not assume arbitrary external release URLs in package Filename entries are a working substitute for a tested archive layout.

Illustrative layout, not a live repository:

```text
dists/preview/InRelease
dists/preview/Release
dists/preview/Release.gpg
dists/preview/main/binary-amd64/Packages.xz
dists/preview/main/binary-arm64/Packages.xz
pool/main/t/tractanda/tractanda_<debian-version>_amd64.deb
pool/main/t/tractanda/tractanda_<debian-version>_arm64.deb
```

Generate metadata with standard Debian tools and retain package/checksum consistency during publication. Use a dedicated archive signing key and a deb822 .sources entry scoped with Signed-By; never disable apt authentication. Public fingerprint/key distribution and protected signing-key custody are publication setup tasks. No key generation or repository publication is authorized by this document alone. GitHub Actions can build both native architectures; official runner labels include ubuntu-24.04 and ubuntu-24.04-arm. Repository generation should work with the same files on Pages, object storage or another static host.

## User decisions confirmed 18 October

Dpkg owns the active Linux binaries. Rollback uses an older .deb, subject to actual canonical-reader compatibility; do not implement a separate Setup-managed active/rollback payload tree. Configured-service package upgrades should follow normal Debian lifecycle, with safe pre-replacement stop/drain, verified restart and truthful failure state. Major version changes signal incompatibility without replacing format or cluster-maintenance checks.

The finished Linux installation set must include the same capabilities and bundled/external dependency boundary as the macOS .pkg, including local embeddings and document extraction workers. Standard packages carry pinned model metadata and retrieve missing weights at runtime; an optional full/offline package can carry verified weights. Do not finish with core-only/embedding-only packages or substitute an externally operated inference service for a bundled runtime. Existing daemon custody is retained for the POC; no automatic new-account provisioning. Apt hosting remains undecided until measured sizes. These choices supersede earlier alternatives in the inventory/D0 proposal.

## Required implementation order

1. **Linux Setup/systemd integration.** Reuse canonical-format checks, protected configuration, receipts, actual loaded-status verification and recoverable upgrade semantics. Implement the currently rejected Linux system installer and lifecycle backend; preserve current admission/ACL/identity rules. Package installation must distinguish unconfigured, first-source and prepared joining replicas, and must not silently bootstrap an unrelated store on a joining host.
2. **Linux package layout and runtime closure.** Build any new native amd64 and arm64 package artifacts on Kali Rolling from reviewed source, the selected Swift toolchain and dependency locks. Debian 13 is not a current or secondary build baseline; its 0.1.0-poc.17.1 package receipts apply only to those historical artifacts and do not qualify the current source. No future Debian build route is promised or selected. Determine package dependencies from each shipped ELF closure and record bundled Swift/private libraries in the manifests and notices.
3. **Lifecycle and architecture verification.** Test package contents/architecture with dpkg-deb and lint checks, then actual installation, configured service boot/start/readiness, compatible upgrade, interrupted upgrade/retry, rollback refusal, remove/reinstall and data preservation in disposable systemd environments on each native architecture. Verify systemd system units, not merely existing user-manager fixtures. No production-store test target.
4. **Signed apt repository generation.** Generate both architecture indexes from actual packages, sign release metadata, verify with an isolated apt client using the scoped key, and test normal updates plus tamper rejection. Add a native architecture CI matrix. Keep publication explicit/batched, separate from build/test jobs and untrusted PR code.
5. **Prepared-target adoption and live cluster installation.** Complete the remaining prepared-replica setup contract with real package paths; only after packaging/lifecycle checks use a separately authorized installation/enrollment on Stash. Raven production conversion, server installation and joining remain explicit live steps.

## Packaging contracts to settle during implementation

- Approved target paths (migration and package-hook work in progress): dpkg owns `/opt/tractanda/current` and fixed `/usr/bin` wrappers. Persistent data lives outside that tree at `/opt/tractanda/var/lib/tractanda/{Stores,StoreIndices,Work}/<store>` plus `Installation`; `/var/lib/tractanda` aliases the private data root. Configuration lives at `/opt/tractanda/etc/tractanda`, with `/etc/tractanda` aliasing it. Logs live at `/var/log/tractanda` with the corresponding `/opt/tractanda/var/log/tractanda` alias. Runtime state lives at `/run/tractanda` with `/opt/tractanda/run/tractanda` alias; the protected `/run/tractanda-auth-<instance>` helper remains separate. Setup owns mutable receipts and instance registrations. Keep fixed trusted helper resolution and canonical/index separation. These are target paths, not proof of a completed migration on Stash.
- The Linux stub's tractanda service-account name is superseded: use the existing daemon account with explicit custody checks and no account provisioning.
- Package core binaries and CPU inference runtime with full macOS package parity. Standard packages include the shared hash-bound `models/manifest.json` and omit weights; an explicit full/offline build may include complete verified weights from that same manifest. Any split into multiple .debs must preserve the complete installation set and verified bundle composition. Models are architecture-independent only if the exact files/format are genuinely shared. Do not silently drop Linux embeddings/document extraction or claim the existing macOS bundle restrictions are lifted.
- Ordinary verified compatible upgrades may roll. Breaking format/authorization/merge upgrades require coordinated maintenance across all active nodes before writes resume. apt/unattended-upgrades cannot be treated as cluster approval; package lifecycle must enforce or explicitly block activation accordingly, with truthful status. dpkg downgrade is not proof of canonical-data compatibility.
- Map POC versions into Debian prerelease ordering (for example, 0.1.0~poc.15-1) and test transitions with dpkg version comparison; do not silently let a preview sort newer than its intended stable release.
- Removal must preserve canonical stores, identities, private keys and history. Purge semantics must not become an implicit database erasure. Fresh install, unconfigured join and existing-service upgrade require separate tests. Use idempotent noninteractive maintainer hooks and respect service-start policy in disposable install environments.

## Current inventory and limits

See [Linux packaging inventory](../outputs/verification/cluster-2026-10-18/LINUX-DEB-PACKAGING-INVENTORY.md) for historical file pointers and [D2 result](../work/linux-deb-20261018/D2-LINUX55-RESULT.md) for current bounded source coverage. The systemd backend, package transaction and explicit prepared-target adoption are implemented in source. Production full-payload admission stays closed while Linux runtime/Docling identity and feature parity are unfinished. Stash source validation remains x86_64-specific and CI has no accepted ARM64 package job. Passing source mocks do not establish privileged installation, either complete package or ARM64 inference.

## D3 complete bundle and Debian assembler

`scripts/package-linux.py` assembles a producer-prepared payload using the `tractanda.linux-bundle-input.v2` specification. It commits the checked-in model catalog as `models/manifest.json` and verifies any staged weights against it. Standard assembly omits weights, while offline assembly requires both complete model directories. `scripts/build-linux-deb.py` consumes the admitted bundle and creates one complete architecture-specific package. The published Debian 13 qualification applies only to its original 0.1.0-poc.17.1 artifacts, not this current source. The Kali registry binds reviewed native component manifests per architecture; a missing component admission stops the producer before source/model work. Registry admission does not establish complete package, lifecycle or publication qualification.

Both commands require the actual native build OS and architecture named in the input receipt. The compiler/ELF baseline remains `minimumCPU: x86-64` for AMD64 and `minimumCPU: armv8-a` for ARM64; the fixed build flags use `-march` at that baseline and Swift `-target-cpu generic`. The runtime contract is separate: the official Swift 6.4.2 AMD64 runtime uses `cmpxchg16b` (CX16) in `libswift_Concurrency.so`, so supported AMD64 processors must provide CX16 in addition to the x86-64 baseline. Pre-CX16 AMD64 is unsupported. This does not imply x86-64-v2. ARM64 remains on the existing armv8-a contract. The package inventory records `runtimeRequiredCPUFeatures` and `runtimeCPUCheckSHA256`, and Debian control emits `X-Tractanda-Runtime-CPU-Features` as a JSON array. These are package/control fields; the native bundle/component manifest, registry, and API schema retain their current shape and `minimumCPU` value.

The retained same-v1 probe failed with SIGILL in both Swift helpers at `cmpxchg16b`; an explicitly CX16-enabled probe passed startup and model-free describe/inspect. That diagnostic isolates startup and is not itself a model-inference run. Compiler flags, ELF notes, and the architecture field alone are not runtime CPU checks. Before a Swift helper is launched on install/upgrade, the Debian preinst check reads the Linux kernel's `cx16` flags for every online processor and verifies the online-CPU set did not change during the read. A missing/malformed flag or changing CPU set fails before the Swift helper starts; `abort-upgrade` skips the gate for recovery. The gate uses kernel-exposed flags, not a CPU model/year allowlist or direct-CPUID diagnostic. Accepted evidence combines the existing native model behavior proof on CX16-supported hardware with the declared-feature check and model-free startup diagnostic; no model inference on pre-CX16 hardware is required or supported. The current Kali ABI ceiling is glibc 2.43; the Debian 13 ceiling remains 2.41. Assembly checks ELF headers, interpreters, GNU ISA notes, symbol versions and recursive dependency edges. Private libraries must resolve through confined `$ORIGIN` paths. System libraries must belong to uniquely identified, configured dpkg providers of the correct architecture. Runtime Depends records actual provider version minima. [Debian release notes](https://www.debian.org/releases/trixie/release-notes/whats-new.html), [GNU readelf](https://sourceware.org/binutils/docs/binutils/readelf.html).

Source CI pins the official Kali rolling OCI image digest and verifies the upstream Swift 6.4.2 Ubuntu 26.04 toolchain archive against the Swift release signing key. The compiler distribution and the build OS are separate inputs. The container uses signed Kali APT packages, and the job records the observed native ABI before running source verification. Review the image digest, toolchain and actual provider/ABI changes when refreshing the rolling baseline. [Official Kali images](https://www.kali.org/docs/containers/official-kalilinux-docker-images/), [Swift 6.4.2 toolchains](https://www.swift.org/install/linux/ubuntu/26_04/).

The machine-readable producer input has exactly these fields:

| Field | Producer contract |
| --- | --- |
| `profile` | Literal `tractanda.linux-bundle-input.v2` |
| `version`, `arch` | Actual artifact version; `amd64` or `arm64`. Packaging never edits VERSION. |
| `buildOS` | `kali-rolling` by default, or `debian13` for an explicitly selected secondary build. |
| `minimumCPU` | `x86-64` or `armv8-a`, matching the architecture. |
| `sourceInputsSHA256` | SHA256 of the producer's complete frozen source/resource/build-input inventory; not an inferred Git HEAD for a dirty build. |
| `buildFlags` | Actual normalized global compiler arguments, including C/Swift forwarding and CPU selection. Host/native or stronger ISA flags, opaque response files and unreviewed backend forwarding are refused. |
| `semanticProfile` | Current reviewed software profile `tractanda.peer-exchange.v2`; no claim of cluster maintenance approval. |
| `documentExtraction` | Exact generated descriptor from the accepted converter/runtime identity table. No prefix or arbitrary closure hash grants admission. |
| `dynamicLoads` | Unique relative paths of every additional private ELF root opened dynamically; static DT_NEEDED scanning alone cannot discover all such loads. |
| `runtimeNotices` | Explicit relative `licenses/` paths for all bundled private runtime components. |

The producer must stage all seven binaries (`tractanda`, `tractanda-tui`, `tractanda-mcp`, `tractanda-setup`, `tractanda-auth-helper`, `tractanda-embeddings`, `tractanda-document-converter`), web resources, the complete reviewed public asset set, all private libraries and resource bundles, and notices. Model weights are optional: standard assembly omits them; an offline build stages complete pinned Granite and Docling directories. The public asset selection, Git-index modes and LICENSES-to-licenses projection match macOS packaging; prepare it from an audited clean public asset index. Granite uses the existing real helper's pinned asset/profile declaration; Docling verifies its fourteen-file model manifest and the compiled helper’s selected-runtime receipt. R2's approved Linux closure/identity is still a prerequisite, not a fabricated producer field. There is no new converter `--describe` API.

The assembler writes the closed BundleManifest and hash inventory, including the source manifest path and SHA-256, plus `lib/tractanda/linux-bundle-build.json` containing input, baseline and dependency evidence. It always invokes the actual shipped Setup's `plan --bundle` validator. Consequently the current unapproved Linux document/runtime path fails closed; a descriptor assertion or a synthetic test cannot turn it into a supported package. Any offline model files, binaries, licenses and resources remain in the same closed manifest; links or writable/special payload entries are rejected. Copies are bounded and checked against the captured bytes, with a genuine10GiB reserve and explicit staging budget. Deliberately dispatched per-file optimized kernels require separate producer/ISA proof; they are not permission for stronger global compilation flags.

The `.deb` builder stages fixed dpkg-owned `/opt/tractanda/current` and four `/usr/bin` wrappers. It installs no preconfigured instance, service account or canonical store. Per-instance systemd registrations remain generated mutable state under D2's ownership/recovery contract. The builder embeds the reviewed fallback source and exact one-line canonical compatibility declaration into the four control scripts and rejects unresolved tokens. `--upgrade-class` is mandatory and does not bypass actual canonical/semantic/coordination checks. POC version `0.1.0-poc.14` becomes Debian `0.1.0~poc.14-1`; packaging revision is explicit and VERSION remains unchanged.

The default package `Maintainer` is `rcfa - Cubiculum-AI <1831995+rcfa@users.noreply.github.com>`, matching an existing local Git author identity; `--maintainer` remains available for an explicit override. The noreply address is identity metadata, not a support mailbox. The `Bugs` field points to `https://github.com/cubiculum-ai/tractanda/issues`. Distribution will use our own APT repository. The copyright notice and SOURCE_DATE_EPOCH remain explicit inputs. One bounded immutable manifest capture supplies the staged bytes and compatibility/result commitments; source drift is refused, and the completed stage is admitted against that snapshot. Root-owner archive metadata, fixed compression settings and deterministic inventory are used; the resulting control and data archives are streamed and compared to the complete stage without extracting model files again. Actual storage includes directories and private compressor temporary files, with checks after staging, after even an immediately completed compressor and before final publication. The final package name is published only after those checks. Actual package bytes/SHA256, installed-size estimate and every content row are recorded in a neighboring inventory JSON. No signing, apt hosting, installation or release occurs. [Debian control fields](https://www.debian.org/doc/debian-policy/ch-controlfields), [dpkg-deb reproducibility and rootless metadata](https://manpages.debian.org/trixie/dpkg/dpkg-deb.1.en.html).

Illustrative operator commands, to be run only after the producer/R2/native/resource gates are satisfied:

```sh
python3 scripts/package-linux.py --arch amd64 --payload "$PREPARED_PAYLOAD" \
  --input-spec "$PRODUCER_SPEC" --output "$COMPLETE_BUNDLE" --max-stage-bytes "$BUNDLE_BUDGET"
python3 scripts/build-linux-deb.py --arch amd64 --bundle "$COMPLETE_BUNDLE" \
  --output "$DEB_OUTPUT" --copyright-file "$COPYRIGHT_NOTICE" \
  --source-date-epoch "$SOURCE_DATE_EPOCH" --upgrade-class compatible \
  --debian-revision 1 --max-stage-bytes "$PACKAGE_BUDGET"
```

The command uses the project Maintainer identity by default. Pass `--maintainer 'Name <email>'` only when the package should carry a different maintainer identity; keep the support URL in the package's `Bugs` field distinct from that email. For a full/offline build, stage both complete model directories in the producer payload, pass `--include-model-weights` to `produce-linux-payload.py`, and pass the same option to `package-linux.py`; standard builds omit the model roots and the option.

Kali package acceptance still requires approved native components and producer outputs on both architectures, actual runtime and minimum-CPU evidence, measured packages, and package lifecycle checks in isolated systemd guests. Published Debian 13 packages keep their original receipts.

Retain 128 MiB clustering fixture allowance and 10 GiB genuine free-space reserve. Package/runtime/model build estimates may exceed fixture sizes and must be budgeted before staging; never lower the reserve or copy model weights twice merely to populate both architecture archives. Prefer suitable native remote/CI workers for large builds. No release or host installation was performed in this planning pass.

## Primary references checked 18 October 2026

- [GitHub Pages limits](https://docs.github.com/en/pages/getting-started-with-github-pages/github-pages-limits)
- [GitHub Packages supported registries](https://docs.github.com/en/packages/learn-github-packages/introduction-to-github-packages)
- [GitHub Releases assets and limits](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases)
- [GitHub Pages custom domains](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/about-custom-domains-and-github-pages)
- [GitHub native runner architectures](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)
- [APT archive authentication and signing](https://manpages.debian.org/trixie/apt/apt-secure.8.en.html)
- [apt-ftparchive index generation](https://manpages.debian.org/trixie/apt-utils/apt-ftparchive.1.en.html)
- [Debian maintainer-script lifecycle](https://www.debian.org/doc/debian-policy/ch-maintainerscripts.html)
