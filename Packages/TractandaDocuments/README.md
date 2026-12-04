# Native Docling package

Build the converter through the source-selecting entry point:

```sh
python3 scripts/build-vmlx-helper.py --component documents --source local
```

Configure the shared parent directory as described in
[Runtime source selection](../../docs/runtime-sources.md). The driver uses the
shared lock, records actual vmlx/MLX source identities and writes only a disposable
consumer snapshot and compiler output. `--source public` selects the public
patched branch; `--source upstream` explicitly selects upstream. There is no
silent fallback and no patch application to the shared checkout.

`--runtime-source-v1` reports a compiled helper's source metadata without loading
a model. `--document-identity-v1` prints the exact execution identity. Linux CPU
conversion uses FP32 arithmetic with the original BF16 checkpoint. Each worker
widens the weights once per model load and widens the normally prepared pixels
before inference. Its converter ID is `tractanda.docling-native.v4-linux-fp32`.
macOS retains `tractanda.docling-native.v3-shared-source`. The runtime revision
records the selected recursive runtime-code digest. Exact vmlx and MLX Git commits are separate source
metadata. Source identity does not itself grant package or worker admission.
Model asset hashes, preprocessing, tokenizer, geometry/EOS and input registration
checks remain required, along with behavior qualification.

Historical poc.20 and earlier descriptors retain their
`tractanda.docling-native.v2-idefics3-gelu-f32` identity and exact patch provenance.
Their binaries must not be relabelled as shared-runtime builds. The selected shared
runtime supplies SafeGELU directly. The historical patches, manifests and notices are
available at Git commit `19314cd869c8d6a37af089221a83eabcd08516b1`.

No build here installs, restarts or modifies the deployed application. Model
configuration remains unchanged until an explicitly authorized deployment.
