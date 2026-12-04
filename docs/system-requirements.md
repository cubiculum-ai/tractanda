# System requirements

## Downloaded macOS preview

The macOS application targets **Apple Silicon (M1 or later) and macOS 15 or later**. Mac packages are arm64-only. Older bundled-model packages contain their selected assets; check the particular release notes. Packages built from the current source still include the server, clients, model workers and their pinned catalog, but omit large model weights by default. When a configured worker starts, it fetches missing files from the exact pinned revision and checks each size and SHA-256. Installation and core service startup do not wait for network model downloads; semantic indexing may show partial coverage until the embedding model is ready, while ordinary item reads, keyword search and synchronization remain available. A full offline package can include verified weights with `--include-model-weights`. Packaged macOS installations require no separate Xcode, Swift, Python or Java installation to run; installation requires normal macOS administrator authorization. See the [model runtime guide](embedding-runtime.md) for storage, status, prefetch and offline import.

## Memory planning

There is **no validated hard minimum for RAM**. As a provisional recommendation for running Tractanda alongside ordinary desktop applications, use a Mac with **16 GiB of unified memory**. Treat 8 GiB as constrained and untested, not as a certified minimum. 24–32 GiB provides additional room for heavier multitasking, imports and agent workloads; that is a comfort tier, not a measured requirement.

This recommendation applies to a Mac running the Tractanda server and bundled embedding service. Remote clients do not host that model. If you also run a local generative model, budget its memory separately.

The included model has 311 million parameters. Its on-disk weight file is BF16; the serving host converts model parameters to FP32. Storing all parameter values in FP32 alone is roughly 1.2 GiB, before tokenizer data, inference activations, MLX/Metal workspaces, allocator caches, the operating system and other applications. This arithmetic is not a peak-memory measurement. We do not have controlled 8 or 16 GiB tests or a measured MLX/Metal peak. A process RSS snapshot does not capture the complete unified-memory footprint, so it should not be used as the model's RAM requirement.

The application indexes stored text in 384-byte passages with 64-byte overlap. The host accepts up to 16 inputs per request and caps the aggregate batch at 32,768 tokens; it evaluates each input separately. These are serving limits, not a promise to index a 32,768-token document in one passage. See [embedding runtime details](embedding-runtime.md).

## Storage planning

The signed installer and tar archive for the historical `0.1.0-poc.13` Apple Silicon release were each about 499 MiB; its installed release directory was about 736 MiB, including roughly 627 MiB of model assets. Those bundled-release measurements do not size packages built from the current slim source, and the old **5 GiB** storage suggestion does not include the current model-provisioning reserve.

Model provisioning preserves **10 GiB of genuine filesystem-available space** in addition to the files it stages. Embedding requires 0.66 GB of assets. Document extraction requires 1.10 GB for the default V2 500M profile, 5.38 GB for V2 2B, or 0.64 GB for 258M. Plan for about 1.76 GB of model storage for a fresh default instance. Previously installed revisions, document working files, canonical stores, indexes, logs and backups need their own space.

Attachment support copies originals into the canonical store. Its runtime payload/export writes retain a 1 GiB reserve of genuine filesystem-available bytes, in addition to the bytes being written. That working-data guard is separate from model provisioning's 10 GiB reserve. Development attachment fixtures retain their own conservative 10 GiB reserve; this is not an additional product disk requirement. That attachment workflow was absent from the historical poc.13 release.

In the native single-page controls, the 500M converter peaked at about 2.4 GiB on Apple Silicon and 4.3 GiB on Linux CPU. The 2B merged-table control peaked at about 7.3 GiB and 12.5 GiB respectively. These are transient process measurements; larger pages, other services and model caches affect total memory demand. Use available memory under your normal workload when choosing a profile. [Model configuration](attachment-cli.md#selecting-a-document-model)

## Linux package CPU requirements

Linux amd64 packages that use the official Swift 6.4.2 runtime require the **CX16**
(`CMPXCHG16B`) CPU feature on every online processor. A pre-CX16 AMD64 processor is unsupported.
This is a feature-based runtime requirement, not a processor-year/model rule or a broad
x86-64-v2 requirement. The compiler/ELF target remains `x86-64`; the supplemental package
metadata is `runtimeRequiredCPUFeatures: ["cx16"]`. ARM64 keeps its existing `armv8-a`
baseline and has no CX16 requirement.

On install or upgrade, the Debian preinst check reads Linux kernel flags from `/proc/cpuinfo`
for each online CPU and verifies that the online CPU set remains stable during the check. It
runs before any Swift helper; a missing feature, inconsistent CPU records, or changing online
set fails the package action before Swift startup. `abort-upgrade` deliberately skips this gate
so dpkg recovery remains possible. The Debian control field is
`X-Tractanda-Runtime-CPU-Features`; it describes the package's runtime feature contract, not a
CPU model or release date. The check uses kernel-exposed flags rather than a direct CPUID
instruction or model/stepping allowlist. Accepted evidence combines existing native model
behavior on CX16-supported hardware with the declared-feature check and model-free startup
diagnostic. No model inference run on a pre-CX16 machine is required or supported.

## Source builds and Linux

Building the core from source requires Swift 6.4. The packaged Linux workers use a CPU backend. The signed APT channel targets Kali Rolling on amd64 and arm64. Consult the release assets for available architectures. A Debian-format package still requires the library versions declared in its dependency list. The public poc.20-1 package installed on Kali Rolling arm64; Debian 13.7 arm64 could verify its signature but could not satisfy its dependencies. See the [signed APT setup](apt.md) and [model runtime guide](embedding-runtime.md).

On 1 October 2026, a separate source validation passed on Debian 12 ARM64 with Swift 6.4.0: the package build, 93 focused Core tests, all 189 TUI tests, 20 portable client tests, and native attachment lifecycle and UTF-8 extraction checks. This run did not rebuild or exercise the currently selected `osaurus-ai/vmlx-swift` embedding host. That historical run did not qualify the Linux installer, managed runtime or x86_64 platform.

On 2 October 2026, the current portable source passed a second validation on Debian 13 (Trixie) ARM64 with official Swift 6.4.0. It built the package and passed 98 focused Core tests, 23 MCP tests, all 189 TUI tests, 20 portable client tests, and guarded native attachment and extracted-text CLI fixtures. The pinned official multiarch image index is `sha256:c90a484cbd45ff768e05bfdb2a73c4cc8978de0d940d8eb2cf68fcede6bad8f8`; only its ARM64 variant was executed. This validates the portable source toolchain, not the `osaurus-ai/vmlx-swift` embedding host or Linux installer/managed-runtime packaging. That historical run did not qualify Linux x86_64.
