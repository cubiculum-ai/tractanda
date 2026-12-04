# Linux Docling compiler-input provenance

The current `tractanda.linux-docling-compiler-inputs.v4` selection binds the
selected shared, public or upstream runtime through its captured recursive code
identity and exact provenance. The following repository inputs are also captured.

- `Packages/TractandaClient/Package.swift` and the complete `Packages/TractandaClient/Sources/TractandaClient` tree.
- `Packages/TractandaDocuments/Package.swift`, `Packages/TractandaDocuments/Package.resolved`, and the complete `Sources/DoclingRGB`, `Sources/DoclingRaster`, `Sources/TractandaDocumentConverter`, and `Sources/CDoclingRaster` trees under the document package.
- The complete `Packages/TractandaDocuments/ThirdPartyNotices` tree and `config/model-artifacts.json`.
- Exact build and package recipes for the compiler, source selector, source snapshot, helper stamp, package production, model validation, raster building, binding and component assembly. The fixed list lives in `scripts/linux-docling-provenance.py`.

The historical v3 supplier records refer to the former `RuntimePatches` tree.
Those records remain committed by their original artifact hashes. See
[runtime sources](runtime-sources.md) and [Linux payload production](linux-payload-producer.md).

Each selected path must exist as the expected regular file or real directory. Capture descendant files with relative path, size, mode and SHA-256, refuse links and special files, and retain bounded traversal. The two generated Swift files remain in these trees. Validate their finite templates and normalize only the four baseline and architecture digest slots to fixed placeholders. A missing Kali admission uses a nil slot until native qualification. Record actual final file hashes separately. Record the versioned selection rule and exclusions in provenance. The packaging registry and component manifests are bound separately as output indexes.

The standalone Swift build selects `Packages/TractandaDocuments`. That package
uses its own exact lockfile, the local `TractandaClient` package and the selected
runtime graph. The selected receipt binds the generated runtime identity. Kali
preparation verifies the SHA-256 commitments for the historical raster supplier
manifest, native descriptor and build provenance. The native source commitments
cover the raster inputs, including the independent PDFium patch. The prepared
component also binds its actual ELF/provider closure, model assets, toolchain and
CPU flags.

Deliberately outside this converter scope: `Tests` directories, fixture-only verifier scripts, `Packages/TractandaEmbeddings`, standalone raster check targets, root `Package.swift`, root `Package.resolved`, root `VERSION`, packaging registry and generated component manifests. They are not read by the standalone converter compiler invocation. The final product/source and package receipts still independently bind all shipped public files, registry and component manifests. `python3 scripts/test-linux-docling-provenance.py` checks sensitivity across each selected root, stability under unrelated test, verifier and embedding edits, finite digest-literal normalization and link rejection. These checks do not replace native ELF, model, or runtime admission.
