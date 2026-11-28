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
a model. Converter identity `tractanda.docling-native.v3-shared-source` names the
new source-based implementation; its runtime revision records the selected
recursive runtime-code digest. Exact vmlx and MLX Git commits are separate source
metadata. Source identity does not itself grant package or worker admission.
Model asset hashes, preprocessing, tokenizer, geometry/EOS and input registration
checks remain required, along with behavior qualification.

Historical poc.20 and earlier descriptors retain their
`tractanda.docling-native.v2-idefics3-gelu-f32` identity and exact patch provenance.
Their binaries must not be relabelled as shared-runtime builds. The selected shared
runtime supplies SafeGELU directly; the earlier private patch is not applied.

No build here installs, restarts or modifies the deployed application. Model
configuration remains unchanged until an explicitly authorized deployment.
