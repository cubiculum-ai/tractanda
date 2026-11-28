# Propagate a completed change

Accumulate related fixes and documentation updates—including feedback from multiple reviewers—and run focused checks as you work. Releases can remain frequent; individual messages or typo fixes are not release boundaries. Start this workflow only when the maintainer explicitly requests a release. Source changes alone do not authorize preparation, signing, installation or publication, and do not start a background release queue. Local deployment also waits for that release request; ordinary development and manual updates remain in the workspace until then.

```sh
python3 scripts/release-macos.py release --notes 'Describe the completed change' --background
python3 scripts/release-macos.py status
```

For a live display, open `http://127.0.0.1:48730/` on the signing Mac. Background releases start or reuse this local observer. Start it independently with `python3 scripts/release-macos.py dashboard`; `status --watch` follows the same state in Terminal and `status --json` returns a concise machine-readable observation. The dashboard shows completed stages as N of M (15 for the public publication-before-update contract; historical candidates retain their recorded plan), elapsed time, controller/child presence, recent log activity and upload stream-read progress when the OS exposes it. The total comes from the release plan, with each candidate retaining its planned stages; upload substeps do not increase it, and stages are not weighted by duration. A live process is not proof of progress; unavailable observations are labelled accordingly. Upload percentages describe local file consumption, with remote acceptance established only when publication verifies the assets. Quiet CI/notarization waits do not by themselves mean a stall. A confirmed missing/reused controller PID is reported as interrupted.

The observer binds only to loopback and exposes filtered status rather than configuration, notes, credentials or raw log contents. It is a native local utility with no model or scheduled agent. Closing the page does not stop a release. A changed observer script takes effect after restarting that observer process; it never requires interrupting the release controller.

`release` prepares the source and runs source tests, release builds, signing and notarization before publishing. Both Linux architectures must be attached before artifact sealing. The current public contract publishes GitHub source and assets plus signed APT metadata, verifies the actual public source tag and combined manual/APT Pages deployment, then downloads the published Mac package for the managed update. Linux nodes update through the published APT source; other Macs use the published package. Cluster health and content/history checks follow those updates. Historical v2 candidates retain their old explicit install/cluster gates and must never be resumed as a new release. `--background` starts a detached local process writing `work/release-pipeline/runner.log`; it uses no agent, tokens or scheduler. Resume the same candidate with `run --background`.

If the release-triggered Pages run is unavailable or fails, the controller may dispatch the existing Pages workflow on `main` only after checking that remote `main` is the exact release commit and the newest published APT-bearing release is the intended release. It records the dispatch intent before the request and will not send another request after an uncertain response. It waits for the matching run and checks the live manual and APT metadata against the published archive. A failed manual run or ambiguous dispatch needs investigation; the controller does not change environment protection rules.

Source review and binary releases are separate. A source-only change can be committed, pushed as a pull request and merged after its checks without running this release workflow, changing `VERSION`, rebuilding packages or deploying services. The installed release and its sealed artifacts remain unchanged until the maintainer requests a release.

`prepare` audits public files, increments `VERSION` and the shared plugin versions, stages and commits the audited source, and creates an isolated checkout for that commit. It refuses another pending release. Finish unrelated or incomplete changes before preparing: this is an explicit completion boundary, not a watcher that publishes keystrokes.

`run` records resumable steps: source tests, optimized native build, Developer ID signing, package signing, Apple notarization/stapling and Gatekeeper, signed APT generation, final checksums, ordinary source push, successful GitHub source CI, prerelease publication, actual public tag/tree/skill verification, combined Pages deployment, then published-package managed update and health. It never installs a private candidate as a prerequisite for this publication. Interrupted steps retain their receipts; changed artifacts stop the run. The dedicated APT key lives outside the repository; configure its private GnuPG home and full fingerprint locally, with only the public export committed under `docs/apt/`. See [APT distribution](apt.md). Set `installAfterPublication` to `false` in the local release configuration for a publication-only run. It verifies the public source, packages and Pages deployment, runs cleanup and records completion. The default also updates the local managed installation.

Notarization is a required gate, using the developer account already signed into Xcode. The script puts the exact signed package inside a disposable app archive, calls `xcodebuild -exportArchive` with automatic Developer ID signing and upload, then retrieves the notarized archive using `-exportNotarizedApp`. Apple's service scans nested containers. The wrapper is only a submission carrier: it is never installed or distributed. The package itself must staple successfully and pass signature, ticket and Gatekeeper checks before it can be published.

The private archive and Xcode distribution ID are recorded for restart; a timeout does not cause another upload. A fresh upload intent is persisted before every attempt. If owned, protected Xcode logs prove that account discovery failed before the upload step and the archive has no distribution entries, the helper retries the CLI once after two seconds. Persistent account failure stops with a specific observer message. Unknown outcomes remain blocked for reconciliation; an older failure cannot authorize repeating a later interrupted attempt. No account settings or credentials are changed. An interrupted upload is reconciled against the saved archive's successful distribution record; ambiguous results stop for inspection. The signed input is kept separate from the stapled final package. Checksums cover final bytes, and installation/publication require the notarization receipt. Temporary archives are removed after success. Standalone Mach-O executables in the tarball rely on Apple's online ticket lookup; tickets cannot be stapled to bare executables, so the native package is the recommended offline-verifiable distribution.

The GitHub release body is rendered from the sealed `docs/github-release-template.md`, with current filenames and version-pinned installation/API/skill links. Maintain the still-relevant setup, usage, backup and compatibility guidance there so each release remains usable when older distributions are removed. The changelog and commit history retain development detail.

System installation uses the ordinary macOS administrator dialog; the controller creates no persistent privileged helper or authorization exception. It stages the verified payload in a private temporary directory so root activation does not depend on privacy access to the developer's Documents directory. The native setup engine owns drain/stop, software replacement, startup/readiness and fail-closed recovery. Compatible binary upgrades preserve the existing canonical store, credentials and pending work in place; they do not copy the canonical store, prove a restore, reinitialize the cluster or reenroll peers. The release helper checks the candidate's reader declaration against the bounded existing canonical requirement, then verifies its monotonic identity and the unchanged installation properties after Setup succeeds. Normal storage backups remain an administrator policy separate from binary updates. It never uninstalls production. A failed publication resumes before any live update. A failed post-publication update resumes against the same verified published assets.

If a source repair is required before a candidate has been installed or pushed, use `revise --notes 'Describe the repair'`. It commits the audited repair, updates the isolated checkout and invalidates prior validation/artifacts. An installed candidate can retain its unpublished version only through the guarded terminal CI-repair path or an explicit revision while paused before cluster acceptance. The cluster path requires valid installation authorization, a closed runner, the exact installed manifest/executable, and conclusive remote tag/release absence. Accepted or published candidates are excluded. Previous candidate evidence remains available; failed staging outputs are removed after successful publication.

The default database is upgraded through the generated native package, so macOS package receipts advance too. Other databases use the explicit setup command. Old installed versions are pruned only when their ownership receipt and full inventory match, retaining the active release, its immediate predecessor, and every version still recorded by another database. Canonical stores and indexes are never cleanup targets. Cleanup warnings are recorded when an unexpected file or ownership mismatch needs inspection.

Local build retention is separate from installed rollback retention. Before preparing another release and after a verified publication completes, the script removes older completed release folders under `work/release-pipeline`. It keeps the pending candidate and the newest published downloads. The newest completed release sheds its sealed source worktree, SwiftPM build output and unpacked bundle. Within its artifact and delivery history, only older candidate packages and archives whose names and hashes match the recorded receipts are removed. The latest downloads, checksums and historical evidence remain. Older versions leave JSON receipts in `work/release-pipeline/receipts`; published source and downloads remain available on GitHub.

Use `python3 scripts/release-macos.py prune` to apply the same policy manually. It takes the workflow lock and refuses to race an active release. Missing version folders are harmless, and their stale linked-worktree registrations are removed only within this release tree. Unpublished and failed releases, malformed receipts, dirty or locked checkouts and symlinked version folders are preserved. The automatic run writes its report to the release state's `retention` field, and the manual command prints the report. Maintenance warnings leave the completed release eligible for use.

After verified publication, the same maintenance run can remove registered one-release Apple build containers and project-built images. It uses `container clean` to issue guest filesystem discard in registered reusable containers that are already running and idle. Eligibility is limited to the guest root filesystem, with optional read-only VirtioFS input mounts. Busy, stopped, unsupported or changed resources are reported. Unregistered project-named runtime entries are reported for review. The discard result records the runtime response. Host free space is measured separately. [Apple Container command reference](https://github.com/apple/container/blob/1.6.1/docs/command-reference.md#container-clean)

Client launch configurations should point to the shared `current/bin` commands. A running stdio MCP session belongs to its client harness; replacing an executable does not change its loaded code or cached tool schemas. Reconnect that MCP server using the harness's control when required. Do not kill the surrounding conversation or discard unsaved terminal edits. HTTP clients reconnect to the restarted service.

After an explicit release request, the development task starts this deterministic script for the reviewed accumulated changeset. There is no scheduled agent follow-up, and no partially edited working tree is published. Failed operations stop with a recorded error rather than being retried indefinitely.

## Local maintainer configuration

Use Python 3.11+ on the signing Mac. Keep machine-specific paths and signing identities in ignored `work/release-pipeline/config.json`:

```json
{
  "repository": "OWNER/REPOSITORY",
  "branch": "main",
  "instance": "production",
  "softwareRoot": "/Library/Tractanda/Software",
  "applicationIdentity": "Developer ID Application certificate SHA-1",
  "installerIdentity": "Developer ID Installer certificate SHA-1",
  "developerTeamID": "ABCDEFGHIJ",
  "modelDirectory": "/absolute/path/to/pinned/Granite/model",
  "documentModelDirectory": "/absolute/path/to/pinned/Granite-Docling/model"
}
```

For a large Mac build, the three optional disposable-storage entries may be added together:

```json
{
  "disposableVolumeMount": "/Volumes/BUILD-VOLUME",
  "disposableRoot": "/Volumes/BUILD-VOLUME/tractanda-build-cache",
  "disposableVolumeUUID": "REPLACE-WITH-THE-36-CHARACTER-VOLUME-UUID"
}
```

Replace all three example values with the actual mounted volume, a private directory beneath that mount, and its UUID. The root must be a real current-user-owned directory with mode `0700`; if its leaf is missing, the script creates it only under an existing verified parent on the configured volume. It never creates the mountpoint. The script creates a fresh private per-run directory inside the root. These entries are optional as a set. If omitted, or if the configured volume is absent, the run uses a fresh private `disposable-fallback` directory under its internal release folder. A present volume with the wrong UUID, a symlink anywhere in the configured paths, or a root that overlaps the source/release control tree is rejected; it does not silently fall back. Both selected locations must retain at least 10 GiB free.

The selected per-run directory holds verification scratch, both SwiftPM graphs, the Clang module cache, Docling scratch/cache/config/security, child-process temporary files, and the bundle while it is assembled. The signed bundle is then copied to the internal candidate directory and checked for matching paths, modes, symlinks, and file hashes; promotion also checks the internal 10 GiB reserve. The signed package, notarized package, package/archive/checksum outputs, release state, logs, receipts, source worktree, and Git objects stay in internal release storage. Model directories are validated inputs and are not copied into disposable storage by this option.

The internal handoffs are intentional: administrator activation stages its verified payload under `/private/var/tmp`, and publication snapshots pending uploads under `/private/tmp`. Do not redirect these paths to the disposable volume. If the volume disappears before bundle promotion, the child build process is stopped and the derived release-build step is invalidated for a retry using the internal fallback. Once the bundle step is recorded, the controller drops the disposable-volume dependency and continues from the internally promoted bundle in the same invocation; a resumed `run` also verifies and uses internal candidate files without selecting the disposable root again. The controller retires the recorded run and cleans it only after checking its exact identity. Unavailable or changed runs stay in an internal cleanup queue for a later retry; no unrecorded directories are broadly pruned.

The macOS controller builds the core executables, embedding host and native document converter from the sealed source. Each helper has its own SwiftPM graph and uses the same selected vMLX source. Set `TRACTANDA_VMLX_SOURCE=public` for the build and any resumed `run` to use the public `cubiculum-ai/vmlx-swift` fork at the revision pinned by the helper lockfiles. The default `local` selection uses the configured shared checkout. Use `upstream` only to select `osaurus-ai/vmlx-swift` explicitly. Each build records its exact source provenance. Package admission checks that provenance against the helper and requires a matching qualification for its recursive runtime code identity. See [runtime source selection](runtime-sources.md).

The macOS build uses local copies of the pinned Granite Embedding and Granite Docling directories for validation. Standard release packages carry the workers, notices and hash-bound `models/manifest.json`. The installed service provisions missing model files from IBM's fixed upstream revisions and verifies each file's size and SHA-256 before use. An offline package can include both verified model directories through the lower-level `--include-model-weights` option. See [model provisioning](embedding-runtime.md#model-files-and-status).

This preview supports a guarded upgrade from an installer-owned Qwen or prior Granite runtime profile to the pinned Granite profile and rebuilds its derived vector index. Unrelated or custom semantic configurations require explicit reconfiguration. Apple Developer ID signing identities stay in Keychain. The APT OpenPGP private key remains encrypted in the protected local GnuPG home, with its passphrase stored in Apple Keychain. The APT public key and fingerprint are published. Release logs, prepared payloads, configuration and checkpoint state stay under ignored `work/release-pipeline`. The bundle manifest records the source commit so source, packages and the active release can be reconciled.

Select the full Xcode installation with `xcode-select`, sign into its Accounts settings, and make the team's valid Developer ID Application and Installer certificates available. The script checks those identities before preparing a release; Xcode manages account authentication during upload. No separate `notarytool` profile, app-specific password, or credential extraction is used. Account renewal and acceptance of changed Apple agreements remain account-holder actions in Xcode or Apple's developer site. See [Apple's notarization overview](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

The build probes the Metal compiler. If Xcode's default shim fails but Xcode reports an installed Metal component, the script selects that component only in the build process's environment, after verifying that the Swift compiler, clang and macOS SDK paths remain unchanged. It records the choice in `metal-toolchain-selection.json`. This fallback neither downloads components nor changes global Xcode settings; missing or unusable tools still fail with diagnostics.

## Persistent Linux build resources on the signing Mac

Linux artifact assembly runs separately from the Mac release controller. When the native builder creates a persistent Apple container, register it while it is stopped and before the first job. Use the same release-control directory as `release-macos.py`. The builder supplies a reviewed image by digest and may attach read-only bind mounts for inputs. Register project-built image tags only if the builder owns them and can retire them after the release.

```sh
# Run from the release-controller checkout after prepare. Set guest to a new
# tractanda-* name and image to the reviewed OCI reference including its digest.
control="$PWD/work/release-pipeline"
version=$(cat VERSION)
container create --name "$guest" --entrypoint /bin/sleep "$image" infinity
python3 scripts/release-resource-maintenance.py --control "$control" \
  --version "$version" --policy retain "$guest"
```

Use `--policy retire` for a single-release guest. For an owned image built specifically for that release, use `--image --policy retire` with its `tractanda-*` tag in place of the guest name. Registration records the runtime identity. It applies only to the instance or tag registered at creation, and the runtime identity is checked again before maintenance.

Hold the exclusive advisory lock at `$control/resource-$guest.lock` for each whole job, including runtime start/stop when needed and all build or export commands. A job using a registered image also holds that image's `resource-<tag>.lock` throughout. Use `fcntl.flock(..., LOCK_EX)` in the builder. A reusable guest that stays running should return to its idle `sleep infinity` process when the job completes. [Apple Container command reference](https://github.com/apple/container/blob/1.6.1/docs/command-reference.md#container-create)


## Linux artifacts and historical v2 acceptance

The artifact-admission format below applies to current releases. The later manual installation and cluster-acceptance templates describe retained historical v2 candidates. Current v3 publication uses the publication-before-update sequence above, without a private-candidate installation or historical acceptance pause.

These source changes do not start a release. After the explicit release boundary, use `prepare` to seal the final version/commit, build the real slim amd64 and arm64 packages from that sealed checkout, then attach them before running the artifact stage. Current native runtime/component builds are verification inputs; they are not final versioned Linux core payloads. Keep useful warm objects, but do not rename an older package or change a receipt to make it match a new version.

```sh
python3 scripts/release-macos.py prepare --notes 'Concrete completed changeset'
python3 scripts/release-macos.py attach-linux --linux-assets /absolute/linux-release-inputs.json
python3 scripts/release-macos.py run --background
```

The input JSON uses profile `tractanda.release-linux-input.v1` and an `assets` list containing exactly these six fields for **each** of `amd64` and `arm64`:

```json
{
  "profile": "tractanda.release-linux-input.v1",
  "assets": [
    {
      "arch": "amd64",
      "package": "/absolute/amd64/tractanda.deb",
      "bundleManifest": "/absolute/amd64/bundle/bundle-manifest.json",
      "bundleBuildReceipt": "/absolute/amd64/bundle/lib/tractanda/linux-bundle-build.json",
      "producerSourceInputs": "/absolute/amd64/work/source-inputs.json",
      "producerResult": "/absolute/amd64/work/result.json"
    },
    {
      "arch": "arm64",
      "package": "/absolute/arm64/tractanda.deb",
      "bundleManifest": "/absolute/arm64/bundle/bundle-manifest.json",
      "bundleBuildReceipt": "/absolute/arm64/bundle/lib/tractanda/linux-bundle-build.json",
      "producerSourceInputs": "/absolute/arm64/work/source-inputs.json",
      "producerResult": "/absolute/arm64/work/result.json"
    }
  ]
}
```

Each package requires its adjacent `.deb.inventory.json` from the native builder. Admission checks package version, architecture, bytes, manifest and inventory commitments. It reconstructs the producer's normalized source commitment from `files`, `componentManifests`, `toolchain`, `buildEnvironment`, fixed build flags and the observed native baseline. New release admission requires Kali rolling on both architectures. The producer, bundle and result must agree on the baseline, and the components must match the candidate's Kali registry approvals. Historical Debian 13 artifacts retain their original receipts. Actual runtime and lifecycle qualification remain separate gates.

The controller keeps bound candidate-owned copies and small receipts. The published names are `tractanda_DEBIANVERSION_amd64.deb` and `tractanda_DEBIANVERSION_arm64.deb` (for example `tractanda_0.1.0~poc.15-1_amd64.deb`). Both join the same `SHA256SUMS`, private `/private/tmp` upload snapshot, GitHub asset-digest verification and interrupted-upload resume used by the Mac downloads. The current public v3 contract also publishes the signed APT site asset using the dedicated existing archive key; historical v2 candidates did not create an APT channel. Missing/duplicate architectures, altered inputs, wrong source/manifest commitments and conflicting remote assets fail closed.

New candidates use delivery contract v2 with fourteen planned stages. `install-authorization` stops after the sealed/notarized Mac and both Linux artifacts exist, **before** managed Mac installation. Its two checks cover candidate compatibility/maintenance and current installation identity. Existing pending v1 candidates must be explicitly revised and resealed; they cannot run, install or publish through the new contract. Completed historical receipts remain readable.

The compatibility check must classify canonical reader/writer requirements, authorization/merge semantics and required peer capabilities. Verified compatible releases may upgrade one node at a time. A breaking canonical, semantic or peer-runtime change requires explicit coordinated maintenance: all active members must be reachable and upgraded before writes resume. An offline member delays that update. The frozen private poc.22 package that introduced saved code blocks requires member hello `tractanda.personal-sync.v4` and enrollment hello `tractanda.personal-enrollment.v2`. Its canonical write declaration includes `tractanda.document-doctags-code.v1`. Previous readers cannot validate those new pages. Coordinate the poc.21 to poc.22 package transition across all members before resuming writes. Later reader-first bridges can preserve the previous operating mode until an administrator enables the feature across the current membership. Qualify each claimed pair on its actual binaries, including mixed-version writes, offline catch-up, activation and downgrade refusal. The JMAP method URIs, frame version 4 and existing item format are unchanged. See [the binding contract](private-peer-jmap-binding.md). Operator evidence must record the actual applicable maintenance decision; signing or a matching version cannot substitute for it.

```sh
python3 scripts/release-macos.py install-template > /absolute/install-authorization.json
# Verify candidate compatibility/maintenance and current installation identity.
python3 scripts/release-macos.py allow-install \
  --candidate EXACT_CANDIDATE_ID --evidence /absolute/install-authorization.json
python3 scripts/release-macos.py run --background
```

The install template requires the actual Raven StoreID/ReplicaID UUIDv1 pins and two explicit PASS verifications (`candidate-compatibility-and-maintenance`, `current-installation-identity`) with persistent nonsecret receipt hashes. Its candidate binding includes the configured Mac software root and instance, source commit/tree and all sealed artifacts, so changing the target or candidate invalidates it. Repeating `run` without `allow-install` cannot install anything. Signing, notarization, actual canonical reader admission, administrator authentication and live readiness remain required.

After installation and fresh Mac health, `cluster-acceptance` pauses separately before push, CI and publication. The runner records `status=paused` and the corresponding exact candidate ID/reason. Repeating `run` rechecks the applicable evidence and local health; it never turns missing evidence into approval. The existing completed poc.14 state and its historical twelve-step plan are unchanged. An unfinished legacy candidate must be explicitly revised into this delivery contract.

Cluster acceptance verifies the existing deployment: `raven-candidate-runtime`, `stash-candidate-runtime`, `current-membership-and-peer-runtime`, then `bidirectional-verification`. It never requires empty-target preparation, historical authority adoption, initial conversion or enrollment. Fresh installation/join and explicit recovery/import are separate administrator operations with their own applicable gates; historical initial-delivery receipts do not certify a later binary update.

```sh
python3 scripts/release-macos.py cluster-template > /absolute/cluster-acceptance.json
# Complete the actual ordered checks and fill their retained nonsecret evidence references.
python3 scripts/release-macos.py accept-cluster \
  --candidate EXACT_CLUSTER_CANDIDATE_ID --evidence /absolute/cluster-acceptance.json
python3 scripts/release-macos.py run --background
```

The template is deliberately unaccepted: all checks start `PENDING`, identity pins and evidence lists are empty. Supply the actual distinct lowercase UUIDv1 StoreID and Raven/Stash ReplicaIDs, keeping Raven's pins identical to the install authorization, and exactly the listed runtime/verification checks in order. Each check needs explicit `PASS`, a timezone-qualified verification completion time in chronological order, and retained absolute nonsecret receipt paths with exact SHA256 values. Never put private keys, target envelopes or passwords into this JSON. Preserve evidence unchanged after acceptance; if it changes or disappears, resume stops. These receipts attest actual results; a failed installation cannot be marked ready.

`accept-cluster` is a deliberate local operator action recording candidate/version/commit/tree, the signed Mac bundle and all Mac/Linux artifact/producer commitments. It records the caller UID and acceptance time. It is an operator attestation backed by retained receipt hashes, not independent cryptographic proof that a remote cluster converged. A subsequent `run` still rechecks local live health, artifact bytes and evidence before advancing. Acceptance does not itself push or publish.

Revising a candidate archives its Linux inputs/install authorization/cluster acceptance evidence and clears all delivery bindings; build and attach the real revised packages and repeat acceptance. Changed version/source/tree/manifest/assets also invalidate the candidate ID. A guarded unpublished cluster repair preserves the previous installation and evidence as history while invalidating all candidate-bound artifacts, install authorization and cluster acceptance. Initial conversion and enrollment receipts remain historical facts and are not recurring release prerequisites. Revision changes source only; rebuild and explicitly install the revised signed packages through their normal gates. Published versions and accepted cluster candidates cannot use this repair path.

An uninstalled descendant of an archived, unpublished cluster-repair candidate may also be revised after its native runner has stopped. The workflow rechecks the actual installed ancestor manifest and executable, retained installation authorization bytes, source ancestry, and authenticated absence of the version’s remote release and tag. It retains failed intermediate artifacts and invalidates every new delivery authorization; it does not install the failed descendant or repeat conversion or enrollment.
