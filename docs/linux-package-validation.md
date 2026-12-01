# Reproducible Linux package lifecycle validation

`scripts/verify-linux-deb.py` is a fixed package-test sequence for an explicitly isolated disposable systemd guest. Current-source Linux package candidates use Kali Rolling as their build and candidate-test baseline. Debian 13 guest contexts are retained only for exact historical Debian package artifacts such as 0.1.0-poc.17.1; those receipts do not qualify a current-source candidate or promise a future Debian package route. The validator consumes D3 `.deb` artifacts and their adjacent `.deb.inventory.json` receipts; it does not build a package, create an account/guest or change a canonical format. A slim-package run imports separately supplied, read-only pinned models using the shipped CLI into the guest’s isolated model storage. Its default command prints a plan and performs no package/service mutation.

Actual package results belong to the exact artifact-bound receipts from each native guest run. This validator requires complete packages, admitted Linux runtime/model identities and suitable native guests. Its small synthetic metadata and command fixtures verify the harness; package, readiness and installer acceptance require execution in the isolated native guest.

For a fresh-install check, start Setup from the operator’s private home directory.
On a disposable VM that needs an explicit UUID node, supply the node to package
configuration and pass `--uuid-node` to Setup with `TRACTANDA_UUID_NODE` unset
in the Setup process. Verify that the admitted owner can save an item and find
its exact ID by literal search. Restart the managed service and read back the
same revision and body.

Also exercise the previous public APT package on a machine where the operator has
installed the software and has never initialized an instance. In dpkg this is
`install ok installed`; Tractanda has zero registered instances. A fresh install
of the candidate alone cannot exercise the predecessor's maintainer scripts or
manifest reader.

The public qualification floor is poc.24. Supply the previous public package
and the candidate to the disposable guest validator. Its no-instance mode also
covers packaging-only revisions that retain the same server executable.

```sh
python3 scripts/verify-linux-deb.py --package /inputs/previous.deb \
    --upgrade /inputs/candidate.deb --no-instance-upgrade --execute
```

Use the normal bound guest context described below. This mode stops before
store initialization. In a second clean guest, add `--remove-before-upgrade`
to test removing the predecessor without purging its installation record, then
installing the candidate. Configured deployments have separate service, format,
and rolling-upgrade checks. The poc.20 reader predates this floor.

## One owned command after the artifact/resource gate

From the same reviewed source snapshot, copy this script and mount/copy the already approved package files and D3 receipts read-only into the guest. Select one native architecture per invocation. The external controller owns native-host architecture proof, pinned guest image/identity, actual backing-filesystem capacity, memory/CPU limits, and the exact owner/child PID and exit record. Guest virtual free space alone is insufficient. Reuse the existing native-guest controller pattern; this validator does not create another controller framework. Elapsed-time limits remain available for finite CI runs, but a healthy local lifecycle run can opt out of elapsed-time deadlines.

Plan, without reading or installing the unavailable package:

```sh
python3 scripts/verify-linux-deb.py --package /inputs/tractanda_BASE_ARCH.deb
```

Execute only in the admitted guest:

```sh
python3 /inputs/verify-linux-deb.py --execute --no-execution-deadline \
  --package /inputs/tractanda_BASE_ARCH.deb \
  --upgrade /inputs/tractanda_NEW_ARCH.deb \
  --older-refusal /inputs/tractanda_OLD_ARCH.deb \
  --older-manifest /inputs/OLD-bundle-manifest.json
```

The optional upgrade/older arguments are omitted when genuinely distinct complete artifacts do not exist. Their cases are then recorded as **NOT EXERCISED**, rather than passed. An older manifest must be the actual D3 bundle-manifest commitment of that old package. The harness can bind exact historical Debian 13 and Kali artifacts to separate roles, but that is a test capability only; it does not promise or imply a supported Debian-to-Kali upgrade route. Any such run must retain the original artifact provenance, and a historical 17.1 Debian receipt is not current-candidate qualification. A separate Kali-candidate base invocation is required to prove the candidate itself supports a fresh offline installation. A changed package filename, Debian revision or copied capability declaration with identical server bytes is rejected as older/upgrade binary evidence. Debian version ordering identifies the scenario; the actual quiescent canonical requirement and hash-bound reader declaration determine whether a refusal is applicable. The validator never writes a made-up future floor or edits retained history to force refusal.

## Controller contract

The controller must first verify the native architecture outside the guest, start only its exact disposable image, and prepare existing dependencies. Python3, dpkg, systemd system tools and the package's declared external dependencies must already be available; `dpkg --install` intentionally does not fetch dependencies. Existing `daemon` and the selected owner account must exist. The validator provisions neither users nor groups. It requires systemd as PID1, a `podman`/`other` systemd-container marker and an explicitly selected userspace matching the bound artifact. Use Kali Rolling for current-source candidate tests; use Debian 13 only for the exact historical Debian artifact being tested. The controller binds these checks to its actual isolated guest, not a production machine. The script cannot independently authenticate a root-created marker or prove native rather than emulated CPU execution.

The admission context's `expiresAt` is always checked at launch: it must be in the future and no more than one hour away. This is a short-lived authorization/admission window, not a maximum job duration; it is not rechecked to terminate an already admitted healthy run. `--no-execution-deadline` disables the whole-run and per-command elapsed-time limits while retaining context identity/expiry validation, package and guest bindings, actual filesystem-reserve checks, canonical/model storage guards, the 128 MiB fixture cap, and per-command 4 MiB log caps. Each command's argv and child PID are recorded, and its exit code is recorded when it finishes. The external owner must monitor the exact owner/child PIDs and exit/result state; if explicitly cancelled, signal the exact owner and allow the verifier's child/service cleanup and final receipt to complete. Do not kill a healthy package command merely because it is long-running. Finite CI runs may omit `--no-execution-deadline` and use the positive `--timeout-seconds` / `--command-timeout-seconds` budgets.

Write `/run/tractanda-package-validation.json` as a root-owned, single-link, regular mode0600 file. It contains:

| Field | Meaning |
| --- | --- |
| `schema` | `tractanda.package-validation.v1` |
| `buildOS` | `debian13` (default for historical contexts) or explicit `kali-rolling`; checked against guest OS and bound package manifest |
| `artifactBindings` | Current candidate: exact `package`, optional `upgrade` and `olderRefusal` role objects, each containing `packageSHA256`, absolute `manifest`, `buildOS` (`kali-rolling` for the candidate; `debian13` only for an exact historical artifact) and `payloadMode` (`full` or `slim`). Legacy Debian contexts default to full. A historical Debian artifact does not qualify a current-source Debian package. |
| `offlineModelSource` | Slim only: absolute root/service-owned read-only mount containing both pinned artifact directories |
| `offlineModelCatalog` | Slim only: absolute path to the exact catalog bound by the candidate bundle manifest |
| `runID` | Unique twelve lowercase hex characters; the instance is always `d5-RUNID` |
| `guestMachineID` | Exact `/etc/machine-id` of this controller-owned fresh guest |
| `expiresAt` | Unix admission expiry, in the future by at most one hour |
| `owner` | An existing isolated guest OS user; no password is logged or account created |
| `selection` | `first-source` or `prepared`, chosen explicitly |
| `storeID`, `replicaID` | For prepared mode, independently pinned actual activated/prepared target UUIDv1 identities |
| `port` | Free local fixture port in49152–65535 |
| `softwareAllowanceBytes` | Positive precomputed software/dpkg temporary-unpack allowance, separate from data fixtures |
| `fixtureCapBytes` | Exactly134217728 (128 MiB) |
| `reserveBytes` | Exactly10737418240 (10 GiB genuine available space) |

The external controller estimates installed model/runtime payloads, package files, temporary dpkg replacement, memory and logs before creating the guest. It continuously checks **each actual backing filesystem** for package input/staging, container/VM storage and evidence; differing filesystem devices are measured independently. Do not count purgeable space or attribute concurrent unrelated free-space changes to these fixtures. No new disk allocation, tmpfs workaround, lowered reserve or unrelated cleanup is implied.

For slim validation, the controller must provide a disposable network namespace with loopback as its only interface, a fresh model-storage directory, first-source sample selection, a controller-attested hardware `uuidNode`, and a read-only model mount visible to `daemon`. The validator checks these constraints, verifies each manifest against its package receipt and checks `linuxBuildOS` before installing. Historical manifests without that field are Debian 13 only. It requires an allowance covering package installation plus twice the catalog-declared model bytes for import and staging. It first starts the core without preloaded models, verifies both artifacts are not ready and the document model is awaiting, confirms no embedding health listener is ready, and verifies the sample via local full-text search. It then stops the owned instance so its server and embedding provisioning jobs cannot race the import, uses the shipped `models import` as `daemon` to verify and copy both pinned artifacts offline into guest model storage, checks model status, restarts the owned instance, waits for the embedding health response and verifies its PID and listener belong to the systemd service, checks the document model is configured, and checks the document converter loads. Model source and guest model storage are outside the 128 MiB canonical fixture cap and must be separately budgeted; the source remains untouched. The result binds the offline FTS and import cases to the base package hash; an old Debian base does not prove the Kali candidate supports fresh offline installation. This demonstrates import, core FTS, embedding health and converter load, not document extraction or model output parity.

The validator separately checks genuine guest availability before/during/after commands, reserves its declared software allowance plus128MiB fixtures at entry, and keeps canonical/index/credential and validator work/command logs within the128MiB fixture cap; system journal bytes are not measured by this cap. Models and immutable package payloads remain software allowance, never data fixtures. These checks are soft monitors, not filesystem quotas. By default the whole sequence and command budgets are 24 hours and can be explicitly reduced; `--no-execution-deadline` removes those elapsed-time budgets for a local healthy-work run. Each captured command log remains capped at4MiB. The external controller still owns process observation and explicit cancellation; a hard kill is not proof that child work was reaped. Preserve the exact work directory, package state and logs before destroying the guest.

Use a fresh guest with no installed Tractanda software/receipts, unrelated canonical store/service, or existing `/usr/sbin/policy-rc.d`. Prepared mode is a separate invocation whose controller supplies a small **already approved and activated** target at `/opt/tractanda/var/lib/tractanda/Stores/d5-RUNID`, with appropriate existing daemon custody and current authority/credential originals. Parent preparation/enrollment tooling must produce it under its own authorization. The validator neither manufactures approval nor bootstraps an existing joining target; missing/pending/disposed/wrong-pin target rejection remains governed by actual Setup. A first-source invocation instead explicitly requests Setup's existing small sample fixture.

## Finite sequence and evidence

For an upgrade from the already installed old15 package, dpkg runs that package's `prerm` before the incoming `preinst`; the legacy hook may stop services before the new compatibility check runs. The first old15-to-new upgrade must therefore complete the candidate's authenticated, read-only compatibility preflight before invoking APT or dpkg. Direct old15-to-new `dpkg` does not provide a pre-stop refusal guarantee. Future package hooks defer their stop until the incoming preflight passes.

1. Hash each `.deb` against its real D3 receipt and require the complete seven-binary inventory, selected full or slim model layout, and native architecture. Compare installed source bundle identity, actual dpkg version/architecture/state and fixed active file ownership. Actual shipped Setup `plan --bundle` remains mandatory; a sidecar assertion cannot admit an unsupported payload. Full package model bytes are verified by package/Setup paths. Slim runs use the separate offline import described above.
2. Install the base package. Require the selected canonical/private paths unchanged, no unrelated store creation and no Tractanda unit registration/start. Explicitly select first-source sample initialization or pinned prepared adoption. Check native `TractandaStore/info` over the real Unix connection, exact executable SHA/version/PID and process instance, administrator/multi-user readiness, and all three system services. The root caller's fixed explicit-socket probe uses the supported `TRACTANDA_SERVER_USER=daemon` environment binding to authenticate the daemon peer; it retains the root caller identity and inherits no ambient environment. Setup's ordinary readiness also checks canonical, peer/document configuration and HTTP. No password/PAM challenge is invented by the test: actual PAM credential-login coverage is an additional test gate, distinct from this existing-UID native/broker service check.
3. When a distinct compatible upgrade is supplied, use real `dpkg --unpack`, check all services quiescent with boot startup blocked, then temporarily occupy only the guest fixture HTTP port. Real `dpkg --configure` must fail, leave the actual new payload/half-configured dpkg state and stopped/boot-blocked services, preserving canonical/private bytes. Release the port and retry the same real configure; require actual new executable/process identity. This checks phase-boundary stop/readiness/retry behavior, not a kernel trace of every replacement write or an abrupt host-kill/reboot test.
4. When a distinct older artifact and its actual manifest are supplied, obtain the real quiescent reader requirement through the shipped daemon-custody helper. If the old declaration can read the actual data, do not force or claim refusal. Otherwise attempt its real installation, require a nonzero status and stopped services with disabled boot startup, and preserve canonical/private inventory. Repair through real current-package reinstall and verify readiness. The failed install is always **REVIEW_REQUIRED**: its log must establish the actual compatibility guard separately, because current hook output has no reliable structured discriminator. Generic words or an echoed package filename never prove a compatibility refusal. The overall result remains REVIEW_REQUIRED and exits2, even when subsequent recovery succeeds; it is not an automatic downgrade-refusal PASS or a claim to restore old program bytes.
5. Remove the package and require active binaries gone, all owned services stopped and exact canonical identity/history/credential file set, bytes and custody retained. Reinstall the same full package under an exclusively created temporary `policy-rc.d` returning101: configuration must remain truthfully stopped. Restore only that exact owned policy file, explicitly start, then verify readiness. Purge, reinstall from the retained state, verify readiness/preservation, and purge again. No canonical/private data is erased by the validator; appended tombstones/history are not treated as preservation merely because old files survived.

The fixed result path is `/var/tmp/tractanda-package-validation-RUNID/RESULT.json`, beside bounded numbered command logs. It includes each real command/status/PID, native runtime identity, protected file digests/custody, applicable/not-exercised/review-required cases and verified service-stop cleanup. Secret bytes are never copied into the receipt. Snapshot comparison covers the selected canonical root including hidden identity/bootstrap/activation/history and credentials, plus the actual regular `/opt/tractanda/etc/tractanda/peer-runtime/d5-RUNID.json` leaf and its parent. Regular-file bytes/size and file/directory mode, UID and GID must match; explicit absence is recorded so creation or deletion is detected. Inodes, timestamps and directory sizes are excluded from equality because normal use may change them. Derived indexes, logs and runtime state are outside the preservation snapshot. `privateCoverage` reports whether the managed configuration and canonical credential files actually existed; an absent configuration/key is not credential-retention coverage. Externally referenced credentials must be placed within that fixture scope or separately verified by the parent. Initial/final artifact hashes, context, guest image, software/resource estimates and OS/tool/provider versions belong in the parent receipt.

On failure the child process group is killed/reaped, owned services are stopped and checked where possible, and the exact data/package/log state is retained. A cleanup failure makes the result fail; it never authorizes deleting the guest's only evidence. After evidence capture the parent removes only its exact disposable guest/generated fixtures, confirms no owned process/guest remains and records measured actual available capacity without a speculative reclaimed-space claim. No production, live enrollment, host account/service, signing/DNS/hosting, release or publication action is part of this command.

Actual full runtime/model inference/extraction parity, both native architectures, PAM credential login, policy/boot behavior across actual restart, abrupt configure-owner loss, multi-instance/fleet coordination and real incompatible/older artifacts remain separate acceptance evidence where this bounded invocation has not exercised them. Preserve these limitations rather than promoting source mocks or a missing optional scenario into finished Linux delivery.

## Installer-owned uuidd normal clock

The Debian package requires `uuid-runtime` and `init-system-helpers`. During `postinst configure`, after fixed Setup-helper admission and before Setup can resume Tractanda, its embedded hook removes continuous-clock mode through `/etc/systemd/system/uuidd.service.d/90-tractanda-normal-clock.conf`. It retains the effective supported executable, socket activation and other unambiguous command arguments. Quoted/escaped/custom executable forms and ambiguous continuous-clock arguments require administrator review. An already normal configuration is left unowned. Vendor units, unrelated administrator drop-ins, `uuidd.socket`, OS accounts and libuuid clock/state files are preserved. Existing item IDs and history are never rewritten.

The root-owned mode0600 `/etc/tractanda/uuidd-normal-clock.json` receipt records exact owned content before publication. Protected-directory/file checks, atomic unique temporary files and parent fsync order allow configure retries after owner loss. A reload/restart failure retains owned intent for retry and prevents Setup configure; it does not report a working clock. Restart uses `deb-systemd-invoke try-restart`, honoring `policy-rc.d` without starting an inactive daemon. A still-running continuous-clock process is refused even if policy returned success. A higher-priority conflicting drop-in is also refused. `TRACTANDA_UUIDD_TIMEOUT_SECONDS` sets the finite service-operation budget (default1800seconds; maximum604800seconds).

Upgrade retains the policy; remove, purge and package disappearance remove only the exact receipt-matching leaf and reload/try-restart the active daemon against the remaining host configuration. Cleanup failures retain the ownership receipt for retry. Administrator-modified content is retained and reported for review. Shared parent directories remain in place. If Python/systemd is unavailable and an owned leaf/receipt remains, postrm fails with retained policy instead of falsely reporting cleanup. An ordinary postrm upgrade/failed-upgrade/abort does not discard installed policy.

Focused private checks: `python3 scripts/test-uuidd-package-policy.py`, `python3 scripts/test-linux-package-hooks.py`, and `python3 scripts/test_build_linux_deb.py`. These doubles establish policy/lifecycle behavior; installed CLI UUID timestamps and normal API peer recovery must still be checked after a separately authorized native package upgrade.
