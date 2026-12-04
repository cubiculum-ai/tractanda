# Third-party components

Tractanda's first-party license does not replace dependency licenses. Package sources are fetched through SwiftPM at pinned revisions; model weights are not part of this repository. Keep applicable notices when distributing derived binaries.

## Core package

| Component | Pinned version | License reference |
| --- | --- | --- |
| SwiftNIO | 2.101.3 | [Apache-2.0 and bundled notices](LICENSES/swift-nio/) |
| Swift Log | 1.15.1 | [Apache-2.0](LICENSES/swift-log/) |
| Swift Crypto | 4.5.2 | [Apache-2.0 and bundled notices](LICENSES/swift-crypto/) |
| Swift ASN.1 | 1.7.2 | [Apache-2.0](LICENSES/swift-asn1/) |
| Swift Atomics | 1.3.1 | [Apache-2.0 with Swift exception](LICENSES/swift-atomics/) |
| Swift Collections | 1.6.0 | [Apache-2.0 with Swift exception](LICENSES/swift-collections/) |
| Swift System | 1.8.1 | [Apache-2.0 with Swift exception](LICENSES/swift-system/) |
| MCP Swift SDK | 0.12.1 | [Upstream licensing-transition notice and terms](LICENSES/swift-sdk/); the pinned source describes Apache-2.0 and retained MIT contributions |
| EventSource | 1.5.1 | [MIT](LICENSES/eventsource/) |
| Yams / bundled libYAML | 6.2.2 | [MIT notices](LICENSES/Yams/) |
| Swift Markdown | 0.9.0 | [Apache-2.0 with Swift exception and notices](LICENSES/swift-markdown/) |
| Swift cmark | 0.9.0 | [Bundled BSD/component terms](LICENSES/swift-cmark/) |

Exact revisions and repository URLs are in `Package.resolved`. The complete upstream license/notice texts copied from these dependency checkouts are retained under `LICENSES/`; the table is a navigation aid, not a replacement for those terms.

## Standalone peer TLS package

`Packages/TractandaPeerTLS` contains tracked production sources from Apple SwiftNIO SSL revision `15e0b9e495786807272dd4891fa4bac76aa43034`, bundling BoringSSL `8eb25be6fa18d475291122887a7bccd3762ff236`. It preserves the upstream Apache-2.0 LICENSE/NOTICE and component source headers; exact copies and provenance are in [LICENSES/swift-nio-ssl](LICENSES/swift-nio-ssl/). Three marked Swift additions expose package-only imported-PSK configuration and authentication facts; the diff and file hashes are in the package's `Vendor/` directory. BoringSSL C/C++ sources are unchanged. The first-party wrapper/tests/scripts retain Tractanda's root license. This standalone package is not yet a dependency of the root application or an enabled peer listener.

## SQLite and Vec1

SQLite is supplied by the operating system/package manager. Its FTS5 facility and SQLite-origin Vec1 are under SQLite's public-domain dedication. `Sources/CTractandaVec1/Vendor/vec1.c` retains its original public-domain statement and provenance comment. The surrounding portability wrapper is Tractanda code. No database or vector/model index is distributed as source content.

System PAM/UUID libraries are dynamically supplied by the platform and have their own package terms. The source package does not bundle those system libraries.

## Optional embedding host

The optional embedding and document helpers select the shared local vmlx tree,
public patched `cubiculum-ai/vmlx-swift`, or explicit upstream
`osaurus-ai/vmlx-swift`. URL builds record the selected revision in their normal
`Package.resolved`; all helpers record exact vmlx and recursive MLX source
provenance. See [runtime sources](docs/runtime-sources.md). Runtime license/notice
copies are retained under [LICENSES/optional-embedding-host](LICENSES/optional-embedding-host/).
Those copies must be reconciled with the selected dependency graph before a new
binary is packaged; a historical lockfile or notice set is not proof of new inputs.

Model weights must be obtained separately under the selected model's terms. Do not assume the runtime's license covers a model, tokenizer dataset or unrelated application material. Recheck the applicable notice set when updating a dependency or packaging a binary.


## Native Docling converter and model

New native converter builds use the selected vmlx source directly, including its
SafeGELU implementation, without applying a Tractanda-private runtime patch. vmlx
is MIT licensed; the collected MLX/runtime dependency notices are retained under
[LICENSES/optional-embedding-host](LICENSES/optional-embedding-host/).
Historical poc.20 binaries used upstream `61a4b20d4ad01b10466e8fc94c50402a9f994430`
plus the first-party `idefics3-vision-gelu-f32-v1` patch. Git commit `19314cd869c8d6a37af089221a83eabcd08516b1` preserves the old patch sources and manifests alongside that release’s notices. The patch’s PolyForm Noncommercial terms and the upstream and model licences retain their original scope.

Model assets are IBM Granite Docling 258M MLX, `ibm-granite/granite-docling-258M-mlx` revision `a8b999991fe8c521a0cec749973414eaaf823731`. The pinned Hugging Face revision declares Apache 2.0; IBM's [model card](https://huggingface.co/ibm-granite/granite-docling-258M) identifies IBM Research as developer and also states Apache 2.0. The pinned model revision, attribution, later conversion-provenance note and license copy are described in [the model notice](Packages/TractandaDocuments/ThirdPartyNotices/Granite-Docling-MODEL-NOTICE.md) and [Granite-Docling-LICENSE](Packages/TractandaDocuments/ThirdPartyNotices/Granite-Docling-LICENSE). No upstream `NOTICE` file was present in the pinned model snapshot. Its 14-file size/SHA-256 manifest is `Packages/TractandaDocuments/Sources/TractandaDocumentConverter/Resources/ModelAssets.json`.

The RGB resampler is Tractanda's Swift implementation derived from Pillow 12.3.0 resampling behavior, not copied Pillow C code. The Pillow MIT-CMU attribution and full license are in [the package notice](Packages/TractandaDocuments/ThirdPartyNotices/Pillow-LICENSE); this notice is separate from both the IBM model and vmlx runtime licenses.

## Bundled Granite embedding model

The preview bundles IBM Granite Embedding 311M Multilingual R2 at revision
`44399559930365213510b1ee2eb15ded83374f0e`. Model weights use Apache License 2.0.
IBM identifies its tokenizer as derived from Gemma 3, subject to the separate
Gemma Terms of Use, including the use restrictions in Section 3.2. Those component
terms apply to use and redistribution of the bundled tokenizer. The distribution
includes attribution, the model card, the Gemma terms and prohibited-use policy
under `licenses/Granite/`; their source copies are in [LICENSES/Granite](LICENSES/Granite/).
The model weights themselves are not in the source repository.
