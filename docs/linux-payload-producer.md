# Linux payload producer

`scripts/produce-linux-payload.py` is the tracked bridge from a frozen source tree and reviewed native ML components to the complete `package-linux.py` bundle. It builds the five core executables, stages resources and both local ML components, and invokes the full assembler. The default output is slim: pinned model metadata and worker binaries are included, while weights are omitted. Add `--include-model-weights` and supply both complete local model roots for an offline package. It never installs a package, creates a store/account, starts a service or publishes anything. `VERSION` is unchanged.

The input registry keeps separate reviewed manifest approvals for Kali rolling and Debian 13, per component and architecture. Kali rolling is the default. `produce` requires both the embeddings and documents manifests to be admitted for the selected baseline/architecture; a missing admission stops before source or model work, tool discovery, or compilation. An admission alone is insufficient: the component must also satisfy the current execution-source binding below. Existing Debian 13 approvals retain their historical identities; selecting them does not make their old v1 manifests eligible for a new payload.

```
python3 -B scripts/produce-linux-payload.py plan --arch amd64
python3 -B scripts/produce-linux-payload.py plan --arch amd64 --build-os debian13
```

The registry is packaging input provenance, separate from the finite runtime identity table and actual Setup admission. A reviewed component's stable normalized manifest SHA-256 may later replace its null entry through a source change. A diagnostic receipt containing timestamps, PIDs and temporary paths is not that manifest. Rebuilding identical approved artifacts does not require pinning a new diagnostic run receipt.

## Selected shared runtime

The optional helpers use the [runtime source selector](runtime-sources.md).
Local Linux compilation receives a recursive source snapshot captured under the
shared tree's lock:

```sh
python3 scripts/snapshot-vmlx-source.py
# Transfer the reported snapshot alongside the normal compiler inputs.
# Add to the existing build-linux-ml-component.py invocation:
# --runtime-source local --runtime-snapshot /inputs/runtime-snapshot
```

`--runtime-source public` and `--runtime-source upstream` are explicit URL
alternatives. Normal SwiftPM locks capture exact public commits. Captured source
receipts bind recursive content; a local capture is not a separately maintained
fork. Private runtime patches are not applied on this path.

Source-based components use `tractanda.linux-component-artifacts.v3`, with a
`runtimeSource` record and `tractanda.linux-helper-execution-source.v2` execution
binding. `runtimeRevision` is the actual selected vmlx commit. Stable runtime code
identity excludes repository-routing metadata, so a public publication wrapper
with identical recursive compiler content can share behavior qualification while
retaining its distinct commit provenance. Exact compiler flags, host inputs,
model assets and qualification remain independently bound.

The four Debian 13 manifests in `debian/components/` preserve historical artifact inventories. Kali uses the document supplier commitments to authenticate its private raster libraries. Historical patch filenames and hashes inside those records describe those original bytes. For an older export, use the [historical source revision](linux-component-export.md). Current components require fresh compiler evidence and a matching registry admission.

## Component supply contract

Supply one real artifact directory and a separate JSON manifest for each of the fixed roles `embeddings` and `documents`. The directory contains **only** that manifest's entire final-payload-relative file inventory, including the helper, full private Swift/MLX/runtime closure, resources and notices. Model roots are optional for the standard slim package and required together with `--include-model-weights` for a full offline package; they remain separate read-only inputs. A component cannot replace core executables, models or public documentation. Shared final paths are allowed only with identical bytes, sizes and modes.

The manifest has exactly these fields; JSON object ordering/whitespace is immaterial. Its registry commitment is SHA-256 of UTF-8 JSON with sorted keys, `ensure_ascii=False`, separators `(',', ':')`, and no trailing newline. Duplicate keys, extra fields, unlisted files, links, special files, writable/special modes, oversized/count-exceeding files and normalization collisions are rejected.

| Field | Contract |
| --- | --- |
| `profile` | `tractanda.linux-component-artifacts.v3` |
| `component`, `arch` | Fixed role; `amd64` or `arm64` |
| `baseline` | Exactly `{buildOS: "kali-rolling" or "debian13", minimumCPU: "x86-64" or "armv8-a", swiftABI: "6.4"}`. The OS must match the selected registry and native producer. |
| `modelRevision` | Embeddings `44399559930365213510b1ee2eb15ded83374f0e`; documents `a8b999991fe8c521a0cec749973414eaaf823731` |
| `runtimeRevision` | Exact selected vMLX Git commit from the compiler receipt |
| `runtimeSource` | Selected source receipt identifying the runtime, recursive dependencies and code digest |
| `sourceInputsSHA256` | The component recipe's stable normalized provenance commitment. This hash alone does not establish that the helper was compiled from current source. |
| `executionSource` | `{profile, component, files, filesSHA256, runtimeSource}`; derived from the actual frozen compiler input receipt and compared with current build-relevant source before reuse. |
| `recipe` | `{path, sha256}` of the tracked component build recipe under `scripts/` or `Packages/` |
| `patches` | Additional tracked recipe inputs, each with a path and SHA-256. Current Kali preparation emits an empty array. Native raster recipe and PDFium patch commitments are recorded in the verified supplier provenance. |
| `toolchain` | Exactly `version`, `swiftSHA256`, `swiftFrontendSHA256`, `clangSHA256`; first line of Swift version must start `Swift version 6.4`; hashes are concrete tool bytes |
| `files` | Sorted, unique array of existing manifest entries `{path, sha256, size, mode}`; mode decimal 420 or 493 (0644/0755) |
| `dynamicLoads` | Explicit final-relative runtime `dlopen` roots present in `files`; empty only after actual full-component audit |
| `runtimeNotices` | Nonempty final-relative `licenses/` paths, all in `files` |
| `documentExtraction` | Null for embeddings; the exact approved existing document descriptor for documents |

### Execution-source freshness

`executionSource.profile` is `tractanda.linux-helper-execution-source.v2`; `component` matches the outer role. `files` is the sorted, unique array of `{path, sha256, size, mode}` source rows. `filesSHA256` hashes that array with the same canonical JSON encoding as the component manifest. The source selection binds each helper package's `Package.swift`, any `Package.resolved`, and its `Sources` tree, recursively following literal `.package(path: "relative/path")` dependencies inside the repository's real `Packages` tree. This includes the embedding helper's nested `ListenerRuntime` and the document helper's `TractandaClient`. Dynamic/unreviewed package syntax, missing packages, escaping paths and linked package trees fail closed. It binds the selected runtime receipt and the checked-in build, source-selection, stamping and packaging scripts. On disk, `licenses/RuntimeSources/documents.json` identifies the compiled runtime. The Docling model, Pillow, vMLX and bundled runtime notices remain in the licence inventory.

The selection excludes package tests/documentation, unrelated root application source, root version files and the generated packaging registry. Those edits alone do not force a helper rebuild. Manifest, pin, helper source, local dependency source and selected build-recipe changes do. The closure is conservative: selected package sources/resources are bound even if a particular build condition does not compile every file.

`build-linux-ml-component.py` derives the binding from its copied, frozen source tree and requires every selected row to match its actual original `source-inputs.json.files` receipt. Both the source receipt and successful compiler result carry the binding; the frozen closure is rechecked after compilation. `prepare-kali-linux-component.py` requires agreement between those receipts, the retained frozen source and current source before emitting the v3 component manifest. The payload producer requires the exact admitted descriptor digest and an identical current execution-source closure, then checks that closure against its frozen payload-source receipt before compiling the core. It does not infer compiler provenance from a tag, release date, symbol, or current checkout.

Execution freshness is separate from document-format and peer compatibility. The existing semantic descriptor and its finite generated-digest normalization keep their own authority. The outer execution binding captures the exact generated Swift bytes that the compiler received; it does not normalize them or change a store schema, wire format or cluster identity. A component can remain semantically compatible while its old executable is ineligible for reuse after a listener fix.

Old v1 descriptors and old compiler receipts remain historical evidence. A new reusable component requires a fresh bound compiler result, a new receipt-bound component manifest, the required native/runtime/model qualification and explicit reviewed registry admission before future publication. No script upgrades an old receipt or assigns current-source provenance to an already compiled helper. Matching an old admitted artifact's bytes is not sufficient to satisfy this gate.

The current receipt-bound component preparation route targets Kali rolling. Its Docling bootstrap verifies the exact historical supplier manifest, raster DSO bytes and vendor descriptor/provenance directly as C ABI supplier inputs; it does not accept the supplier's old converter as a current executable. The new converter comes from the bound native compiler result and receives a fresh provider/ELF closure audit. The existing normalized two-pass document descriptor is prepared before the final generated source pin and converter compilation, so the new outer binding creates no descriptor self-reference or requirement to admit an old helper first.

The historical `generate-linux-docling-binding.py` and `assemble-linux-docling-component.py` preparation entrypoints fail closed: their old recomposition interface accepted a replacement converter without its actual compiler input receipt. Shared audited helpers remain available to the current Kali preparation recipe. Creating new Debian 13 components still needs a reviewed receipt-bound preparation route for that secondary baseline and its qualification; historical Debian approvals do not supply that work. This limitation does not prevent current Kali preparation from using its exactly verified native C suppliers.

The manifest's `baseline.minimumCPU` is the compiler/ELF target floor: `x86-64` for amd64 and `armv8-a` for arm64. It is not the whole runtime CPU contract. With the official Swift 6.4.2 runtime, amd64 also requires CX16 (`CMPXCHG16B`) for `libswift_Concurrency`'s lock path. The supported amd64 runtime floor is therefore x86-64 plus CX16; pre-CX16 processors are unsupported. This is a CX16-specific requirement, not a broad x86-64-v2 assertion. Arm64 remains at the existing armv8-a contract. The `.deb` inventory records `runtimeRequiredCPUFeatures` and `runtimeCPUCheckSHA256`; the Debian control file carries `X-Tractanda-Runtime-CPU-Features` as a JSON array. These are package/control receipts, not fields in the native bundle manifest, component manifest, registry, or API schema; `baseline.minimumCPU` is unchanged.

The retained diagnostic evidence records that the same-v1 probe raised SIGILL in both Swift helpers at `cmpxchg16b` in `libswift_Concurrency.so`, while a CX16-enabled, model-free startup/describe/inspect probe passed. The probe isolates runtime startup; it is not a model-inference test. The Debian package's Python preinst gate reads kernel-exposed CPU flags for every online processor before launching a Swift helper, verifies the online CPU set did not change during the read, and skips `abort-upgrade` so recovery is not blocked. It does not use a processor-year/model allowlist or claim x86-64-v2. The gate is based on kernel-reported feature flags, not a CPU model name or direct-CPUID diagnostic. Accepted evidence combines existing native model behavior on CX16-supported hardware with the declared-feature check and model-free startup diagnostic; no model inference on pre-CX16 hardware is required or supported.

Swift, Swift frontend and **Swift toolchain Clang** must match the core compiler and both supplied ML components. PDFium's independent pinned Chromium LLVM24 compiler is behind the private C ABI; its vendor compiler/sysroot/flags belong in the native provenance, not the Swift Clang field. The baseline object identifies build sysroot/ISA. It does **not** claim Debian13 inference or native ARM execution; those need separate actual receipts before registry/runtime admission.

The Docling component owns `bin/tractanda-document-converter`, `lib/tractanda/document-native-closure.json`, and both `lib/tractanda/document-native/libtractanda_docling_{pdf,images}.so.1`. Its private closure schema/authority stays in the reviewed R2 `LinuxNativeAdmission.swift`; the wrapper does not replace it. The versioned DSOs, exact closure bytes, upstream licences, selected-runtime and model provenance, and the admitted descriptor must be included. No `--describe` endpoint is invented for Docling. Converter RUNPATH needs `$ORIGIN/../lib` and `$ORIGIN/../lib/tractanda/document-native`; raster DSO RUNPATH is `$ORIGIN`. The producer does not rewrite approved component bytes.

Native dependencies must be rebuilt or supplied using their reviewed **tracked** recipes and complete normalized artifact/provenance manifests, including `scripts/build-docling-linux-native.py` and the converter and selected-runtime build recipes. Historical archive receipts alone are insufficient: thin archive members, native dependency sources/tools/patches, private/OS provider closure, licenses, and final runtime/model behavior must be accounted for. No downloading, automatic gclient sync or arbitrary input command is performed by this producer. Future approved components must not depend on manually recreating an untracked `work/` layout. A source receipt alone is not runtime approval or current execution-source qualification.

## Native invocation after admission

Run on native Kali rolling once per architecture after its component admission. The producer and component compiler accept `--build-os debian13`, but their flag alone does not provide a bound component preparation/admission route for new Debian 13 work. Assembly and packaging enforce the native baseline bound in the input and receipt. Use a concrete Swift toolchain path. `--mirrors` maps every root `Package.resolved` identity to an absolute, real offline bare Git mirror. Each locked commit and version tag must match. The producer operates offline.

```
python3 -B scripts/produce-linux-payload.py produce --arch amd64 \
  --swift /approved/swift/usr/bin/swift --mirrors /inputs/root-mirrors.json \
  --embeddings-manifest /inputs/embeddings.json --embeddings-root /inputs/embeddings \
  --documents-manifest /inputs/documents.json --documents-root /inputs/documents \
  --work /isolated/tractanda-build-new --output /isolated/tractanda-bundle-new \
  --max-work-bytes OPERATOR_CAP --build-allowance-bytes COMPILER_ESTIMATE
```

The two numeric placeholders must be positive byte estimates authorized for that environment, not literal strings. For a full/offline bundle, add `--include-model-weights --embeddings-model /models/granite-embedding-311m-multilingual-r2 --documents-model /models/granite-docling-258m-mlx`; both directories must be complete and pass the fixed manifest checks. Work/output must be fresh and disjoint from each other, the repository, supplied components and any supplied model roots. No active checkout is compiled or altered. The source snapshot includes actual dirty/untracked contents of `Sources`, `Tests`, local `Packages`, all `scripts` (including custom development test paths), root manifest/lock/version/registry and the same reviewed Git-index public assets as macOS. Generated `.build`, `.swiftpm`, `.git` and Python caches are excluded only from source capture. Sources have a 128 MiB logical cap; this does not lower or expand clustering fixture/production limits. Component recipe/patch commitments must agree with that snapshot. The repository source set is rechecked after compilation and final admission.

The fixed recipe builds `tractanda`, `tractanda-tui`, `tractanda-mcp`, `tractanda-auth-helper`, `tractanda-setup`, release configuration, jobs=1, locked versions, skip-update, local dependency URLs, private scratch/cache/config/security/home/module/temp directories and a finite environment. Host compiler/loader injection variables are not inherited. Normalized global C ISA is x86-64/armv8-a and Swift target CPU is generic. Relevant Debian development package versions, concrete compiler/Clang/patcher/Git bytes, source inputs and global flags are recorded. This is build provenance, not a claim that every compiler-used system header was independently captured.

Native SwiftPM release output uses `scratch/x86_64-unknown-linux-gnu/release` or `scratch/aarch64-unknown-linux-gnu/release`. Debian's library tuples (`x86_64-linux-gnu` and `aarch64-linux-gnu`) are used only for OS library resolution. The fixed output mapping is checked with both-architecture tiny fixtures, and the staged executable still undergoes actual ELF architecture validation.

The producer sets RUNPATH on its own freshly built executables and retains before/after hashes and patcher bytes. Supplied components keep their approved bytes. SwiftPM resources, approved component files, optional verified model weights and reviewed public assets follow the existing inventory checks. The `tractanda.linux-bundle-input.v2` commitment binds the native distribution/release, architecture, glibc and tools alongside the source, component, ISA and build environment. Recursive ELF/provider inspection and actual Setup bundle admission remain mandatory.

## Capacity, failure and acceptance

The estimate reserves source, the selected payload copies, compiler allowance, bounded directory allocation and metadata; full/offline mode includes the extra weight bytes in its estimate. Genuine filesystem-available capacity must preserve 10 GiB; purgeable space is not counted. Owned allocation/count/type and genuine reserve are checked before/through/after children and staging; the output allowance is withheld from work's cap and final combined allocation is checked. The soft child guards are not filesystem quotas. Later native execution still needs its environment/resource approval and sole-owner isolation.

`operation.json` is flushed before every child, with its command/log and then PID. The foreground runner owns timeout, termination and wait/reap, including failed/fast children; log growth is limited to 2 MiB. HUP/TERM uses the same failure cleanup. A host/runner SIGKILL is not a guarantee of child termination: retain the checkpoint and inspect the exact process group before recovery. No model/canonical data is erased automatically. Failure retains the exact disposable work/output paths for diagnosis, and no successful `result.json` is produced. After a successful reviewed unit, remove only those exact generated paths while retaining concise receipts and useful approved inputs/caches; measure real reclaimed space separately.

Both actual embedding `--describe` calls (input validation and the final reused D3 assembler probe) use that same owned-child path after capacity checks and private work creation: controlled environment, 60-second timeout, separate stdout capped at 64 KiB, bounded stderr log, durable command/PID checkpoints and process-group termination/wait. The temporary capture is removed after success or failure; an existing capture path is refused and retained. The existing exact pinned worker descriptor validation is unchanged. Standard slim builds validate the worker asset inventory against the checked-in fixed-revision catalog without copying weights; full/offline builds also verify every staged file size and hash. The shared descriptor helper and standalone assembler accept an optional runner solely for this call path; their default invocation behavior remains unchanged. No Docling describe API is introduced.

`result.json`, `source-inputs.json`, `bundle-input.json` and the admitted bundle feed `build-linux-deb.py`. Before releasing Kali packages, qualify the native components and producer on amd64 and arm64, run the required runtime/model checks, and verify actual package lifecycle in an isolated guest. The published poc.17.1 Debian 13 packages retain their original build receipts.

The `--toolchain-probe-timeout-seconds` budget defaults to 1800 seconds and applies to the pre-build and post-build Swift version/hash capture. The producer records the selected budget. Short packaging metadata commands retain their 60-second default.
