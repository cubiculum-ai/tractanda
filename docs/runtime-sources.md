# Selecting the native model runtime

The embedding host and Docling converter use the same vmlx source selection.
This affects how helpers are built; it does not change an installed server, its
models or its indexes. Building a helper is separate from qualifying and admitting
it into an installer.

| Selection | Source | Intended use |
| --- | --- | --- |
| `local` | The configured shared vmlx checkout | Local development; default for the helper driver |
| `public` | `cubiculum-ai/vmlx-swift`, branch `shared` | Reproducible builds with the public patched source |
| `upstream` | `osaurus-ai/vmlx-swift`, branch `main` | Explicit upstream comparison or builds |

For local development, put a `sharedRoot` path in the ignored
`.swiftpm/tractanda-vmlx-source.json`, or supply `--shared-root` to the driver.
The path names the parent directory containing `vmlx-swift`, `stack/shared-lock`
and `work/bin/scratch-root.sh`. Read that directory's consumer instructions.
The driver holds the shared lock while resolving, compiling and recording the
actual source. It never edits, patches, resets or synchronizes the shared tree.
The shared scratch helper chooses disposable build storage and its fallback.

```sh
python3 scripts/build-vmlx-helper.py --component embeddings --source local
python3 scripts/build-vmlx-helper.py --component documents --source local
```

Each command prints the location of its result receipt and executable. Use those
paths rather than assuming a `.build/release` directory in the source checkout.
The snapshot, compiler cache and executable are recreatable output; retain
reviewed source and compact qualification records separately.

Public and upstream modes do not require the local shared checkout:

```sh
python3 scripts/build-vmlx-helper.py --component embeddings --source public
python3 scripts/build-vmlx-helper.py --component documents --source upstream
```

URL builds use ordinary SwiftPM `Package.resolved` files to record exact commits.
An unavailable selected source is an error; the driver does not silently switch
repositories. Local builds use a path dependency and record the actual vmlx and
recursive MLX commits. A stable runtime-code digest covers the complete recursive
source inventory, excluding only `.gitmodules` routing metadata. Operational
receipt details, such as the local path, publication-wrapper commit and held-patch
list, are provenance rather than model identity. New document identities carry
that code digest in `runtimeRevision`; exact Git commits remain in their separate
source metadata. An identical local/public code tree therefore has one identity.

Linux builds consume an immutable recursive source capture made under the shared
lock, or resolve the explicitly selected public source. This is disposable input
for a compiler, not another maintained fork. See [Linux payload production](linux-payload-producer.md).

The selected runtime supplies its own GELU and Linux support. The converter owns
the 258M model-file allowlist, file hashes, processor geometry and resolved EOS
checks. The multi-profile converter also carries separate exact asset receipts for
the Granite Docling V2 500M and original 2B BF16 checkpoints. See
[model selection and provisioning](attachment-cli.md#selecting-a-document-model).
Modern packages record the actual selected runtime and include its
upstream notices. Historical receipts retain their original identities and patch
hashes. The retired patch tree and corresponding notices can be recovered from
Git commit `19314cd869c8d6a37af089221a83eabcd08516b1`.

A source receipt proves which code was selected, not model correctness. Package
admission still requires the reviewed compiler inputs and actual behavior
qualification. Unqualified candidates cannot replace a qualified runtime merely
by reporting a new commit or setting a flag in their receipt. No installation or
public release is performed by these build commands.
