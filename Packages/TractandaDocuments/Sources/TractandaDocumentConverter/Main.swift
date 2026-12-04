import DoclingRaster
import Foundation
import MLX
import MLXLMCommon
import MLXNN
import MLXVLM
import TractandaClient

func verifyModel(
    _ directory: URL, profile: DocumentModelProfile = .granite258M,
    progress: ((Int64, Int64) throws -> Void)? = nil
) throws {
    try require(
        RuntimeBuildIdentity.vmlxRevision.count == 40
            && RuntimeBuildIdentity.mlxRevision.count == 40
            && RuntimeBuildIdentity.receiptSHA256.count == 64,
        "Runtime source was not captured by the build driver.")
    #if os(Linux)
        _ = try LinuxNativeAdmission.active(profile: profile)
    #else
        try require(
            selectedDocumentIdentity().converter == DocumentConverterIdentity.currentConverterName,
            "Required converter identity is missing.")
    #endif
    if profile.isDocLang {
        try PinnedDocLangAssets.verify(in: directory, profile: profile, progress: progress)
    } else {
        let assets = try PinnedDocumentAssets.bundled()
        try assets.verify(
            in: directory, revision: selectedDocumentIdentity().modelRevision, progress: progress)
    }
}

func expectedWeights(_ directory: URL) throws -> [String: [Int]] {
    let configurationData = try Data(contentsOf: directory.appendingPathComponent("config.json"))
    let dictionary = try JSONSerialization.jsonObject(with: configurationData) as? [String: Any]
    try require(
        dictionary?["model_type"] as? String == "idefics3" && dictionary?["quantization"] == nil
            && dictionary?["quantization_config"] == nil && dictionary?["weight_format"] == nil
            && dictionary?["mtp"] == nil,
        "Only the pinned unquantized Idefics3 document profile is supported.")
    let decoder = JSONDecoder()
    let config = try decoder.decode(Idefics3Configuration.self, from: configurationData)
    try require(
        config.visionConfig.imageSize == 512 && config.visionConfig.patchSize == 16
            && config.scaleFactor == 4 && config.imageTokenIndex == 100270, "Pinned model geometry differs.")
    let generation = try decoder.decode(
        GenerationConfigFile.self,
        from: Data(contentsOf: directory.appendingPathComponent("generation_config.json")))
    try PinnedDocumentAssets.verifyEndTokens(
        ModelTokenConfigurationResolver.resolvedEOSTokenIds(
            baseConfig: decoder.decode(BaseConfiguration.self, from: configurationData),
            configurationData: configurationData, generationConfig: generation))
    let model = Idefics3(config)
    let expected = Dictionary(uniqueKeysWithValues: model.parameters().flattened().map { ($0.0, $0.1.shape) })
    let file = try FileHandle(forReadingFrom: directory.appendingPathComponent("model.safetensors"))
    defer { try? file.close() }
    let prefix = try file.read(upToCount: 8) ?? Data()
    try require(prefix.count == 8, "Missing weight header.")
    let count = prefix.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
    try require(count <= 4 * 1024 * 1024, "Weight header exceeds its limit.")
    let bytes = try file.read(upToCount: Int(count)) ?? Data()
    let header = try JSONSerialization.jsonObject(with: bytes) as! [String: [String: Any]]
    let shapes = header.filter { $0.key != "__metadata__" }.mapValues { $0["shape"] as! [Int] }
    try require(expected.count == 471 && expected == shapes, "Pinned weight keys/shapes differ.")
    return expected
}

@main struct TractandaDocumentConverter {
    static func main() async {
        #if os(Linux)
            await runOnLinux()
        #else
            await run()
        #endif
    }
    #if os(Linux)
        // Keep the task-local CPU scope outside the main actor. The pinned MLX
        // async wrapper runs concurrently under Swift 6.4; run() retains its isolation.
        nonisolated private static func runOnLinux() async {
            await Device.withDefaultDevice(.cpu) { await run() }
        }
    #endif
    private static func run() async {
        var args = Array(CommandLine.arguments.dropFirst())
        var profile = DocumentModelProfile.granite258M
        if args.first == "--document-profile" {
            guard args.count > 2, let selected = DocumentModelProfile(rawValue: args[1]) else {
                FileHandle.standardError.write(Data("Unsupported or missing document profile.\n".utf8))
                exit(1)
            }
            if selected.isDocLang, !NativeDocLangGeneration.isSupported {
                FileHandle.standardError.write(
                    Data("This helper was built without Granite Docling V2 inference.\n".utf8))
                exit(1)
            }
            profile = selected
            args.removeFirst(2)
        }
        if args == ["--document-identity-v1"] {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(selectedDocumentIdentity(profile))
                try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
            } catch { exit(1) }
            return
        }
        if args == ["--runtime-source-v1"] {
            let metadata: [String: Any] = [
                "schema": "tractanda.compiled-runtime-source.v1",
                "vmlxRevision": RuntimeBuildIdentity.vmlxRevision,
                "mlxRevision": RuntimeBuildIdentity.mlxRevision,
                "receiptSHA256": RuntimeBuildIdentity.receiptSHA256,
                "runtimeCodeSHA256": RuntimeBuildIdentity.runtimeCodeSHA256,
                "qualified": RuntimeBuildIdentity.qualified,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys]) {
                try? FileHandle.standardOutput.write(contentsOf: data + Data([10]))
            } else {
                exit(1)
            }
            return
        }
        if profile.isDocLang, selectedDocumentIdentity(profile) != profile.identity {
            FileHandle.standardError.write(
                Data("Required Granite Docling V2 runtime identity is missing.\n".utf8))
            exit(1)
        }
        #if os(Linux)
            do { _ = try LinuxNativeAdmission.active(profile: profile) } catch {
                FileHandle.standardError.write(Data(("Unadmitted Linux document runtime: \(error)\n").utf8))
                exit(1)
            }
        #endif
        if args == ["protocols-v1"] {
            do {
                let metadata = try JSONSerialization.data(
                    withJSONObject: [
                        "workerProtocol": NativeWorkerProtocol.name,
                        "workerPoolProtocol": NativeWorkerProtocol.poolName,
                    ], options: [.sortedKeys])
                try FileHandle.standardOutput.write(contentsOf: metadata + Data([10]))
            } catch { exit(1) }
            return
        }
        if let mode = args.first, ["inspect-v1", "worker-v1", "pool-v1"].contains(mode) {
            await NativeDocumentWorker.main(args, profile: profile)
            return
        }
        if profile.isDocLang {
            await runDocLang(args, profile: profile)
            return
        }
        guard (5...6).contains(args.count),
            ["prepare", "convert", "convert-legacy", "diagnose"].contains(args[0])
        else {
            FileHandle.standardError.write(
                Data(
                    "usage: converter prepare|convert|convert-legacy MODEL INPUT MEDIA OUTPUT [PREPARATION]\n"
                        .utf8))
            exit(1)
        }
        let modelDirectory = URL(fileURLWithPath: args[1], isDirectory: true)
        let inputURL = URL(fileURLWithPath: args[2])
        let preparing = args[0] == "prepare"
        let output = URL(fileURLWithPath: args[4], isDirectory: preparing || args[0] == "diagnose")
        let contextual = args[0] == "convert" && args.count == 5
        do {
            let input = try readOriginal(at: inputURL)
            let rasters = try DoclingRasterizer.rasterize(input, mediaType: args[3])
            var embedded: [Int: DocumentGeneratedPage] = [:]
            if contextual && args[3] == "application/pdf" {
                for raster in rasters {
                    if case .candidate(let candidate) = DoclingRasterizer.inspectPDFText(
                        input, pageNumber: raster.pageNumber),
                        let page = embeddedPDFPage(candidate, raster: raster)
                    {
                        embedded[raster.pageNumber] = page
                    }
                }
                if embedded.count == rasters.count {
                    let pages = rasters.compactMap { embedded[$0.pageNumber] }
                    for page in pages { try writeEmbeddedEvidence(page, output: output) }
                    try writeConversion(pages, input: input, output: output)
                    return
                }
            }
            try verifyModel(modelDirectory)
            let expected = try expectedWeights(modelDirectory)
            var context = try await NativeDocumentModel.load(from: modelDirectory, expectedWeights: expected)
            if args[0] == "diagnose" {
                try require(rasters.count == 1, "Diagnostic requires one page.")
                try await diagnoseInference(
                    context: context, raster: rasters[0], output: output,
                    cached: args.count == 6 && args[5] == "cached")
                return
            }
            let nativeModel = context.model
            let generation = contextual ? try NativePageGeneration(modelDirectory: modelDirectory) : nil
            var pages: [DocumentGeneratedPage] = []
            if preparing {
                try require(
                    !FileManager.default.fileExists(atPath: output.path),
                    "Preparation directory already exists.")
                try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            }
            for raster in rasters {
                if let page = embedded[raster.pageNumber] {
                    try writeEmbeddedEvidence(page, output: output)
                    pages.append(page)
                    continue
                }
                let pageName = "page-\(raster.pageNumber)"
                if let generation {
                    let directory = output.deletingLastPathComponent()
                    try writeJSON(
                        ["pageNumber": raster.pageNumber],
                        directory.appendingPathComponent("page-progress.json"))
                    let rawURL = directory.appendingPathComponent(pageName + ".output.doctags")
                    let generationURL = directory.appendingPathComponent(pageName + ".generation.json")
                    try Data().write(to: rawURL, options: [.withoutOverwriting])
                    try writeJSON(
                        [
                            "pageNumber": raster.pageNumber, "stopReason": "inProgress",
                            "textContext": generation.contextLimit,
                        ], generationURL)
                    let outcome = try await generation.convert(
                        raster, context: context, allowPartialBlocks: true
                    ) { _, _, _ in }
                    let initial = outcome.attempts[0]
                    let raw = outcome.page?.rawDocTags ?? initial.output.rawDocTags
                    try Data(raw.utf8).write(to: rawURL, options: .atomic)
                    var evidence: [String: Any] = [
                        "pageNumber": raster.pageNumber, "textContext": generation.contextLimit,
                        "tokensGenerated": outcome.page?.generatedTokens ?? initial.output.generatedTokens,
                        "stopReason": outcome.page?.stopReason ?? initial.stopReason,
                        "maxTokens": initial.maxTokens, "promptTokens": initial.promptTokens,
                        "rawSHA256": sha256(Data(raw.utf8)), "rawBytes": raw.utf8.count,
                        "rasterSHA256": sha256(raster.rgb.bytes), "finiteForwardInstrumentation": false,
                        "attempts": outcome.attempts.map(\.metadata),
                    ]
                    if outcome.page?.partialBlocks == true { evidence["partialBlocks"] = true }
                    if let breaks = outcome.page?.regionBreaks { evidence["regionBreaks"] = breaks }
                    if let failure = outcome.failureCode { evidence["failureCode"] = failure }
                    try writeJSON(evidence, generationURL)
                    guard let page = outcome.page else {
                        throw TractandaError(
                            outcome.failureCode ?? "truncatedDocumentOutput",
                            "Document page generation could not establish complete coverage.")
                    }
                    pages.append(page)
                    continue
                }
                let trace = preparing ? output.appendingPathComponent(pageName, isDirectory: true) : nil
                if let trace {
                    try FileManager.default.createDirectory(at: trace, withIntermediateDirectories: false)
                }
                let comparison =
                    args.count == 6
                    ? URL(fileURLWithPath: args[5]).appendingPathComponent(pageName, isDirectory: true) : nil
                context.processor = NativeDocumentInput(
                    tokenizer: context.tokenizer, traceDirectory: trace, comparisonDirectory: comparison)
                if let comparison {
                    let expectedGeometry = try JSON.decode(
                        DocumentPageGeometry.self,
                        Data(contentsOf: comparison.appendingPathComponent("geometry.json")))
                    try require(
                        expectedGeometry == raster.geometry,
                        "Citation geometry changed after preparation gate.")
                    let source =
                        try JSONSerialization.jsonObject(
                            with: Data(contentsOf: comparison.appendingPathComponent("raster-source.json")))
                        as? [String: Any]
                    try require(
                        source?["renderedCanvasSHA256"] as? String == raster.renderedCanvasSHA256,
                        "Fixed render changed after preparation gate.")
                }
                let rawRGB = MLXArray(Array(raster.rgb.bytes)).reshaped(
                    raster.rgb.height, raster.rgb.width, 3)
                let prepared = try await context.processor.prepare(
                    input: UserInput(prompt: "Convert this page to docling.", images: [.array(rawRGB)]))
                if let trace {
                    try JSON.encode(raster.geometry).write(
                        to: trace.appendingPathComponent("geometry.json"), options: .atomic)
                    try writeJSON(
                        [
                            "renderedCanvasSHA256": raster.renderedCanvasSHA256,
                            "renderedCanvasShape": [2048, 2048, 3],
                            "cropBounds": raster.renderedCropBounds,
                            "croppedRasterSHA256": sha256(raster.rgb.bytes),
                            "croppedRasterShape": [raster.rgb.height, raster.rgb.width, 3],
                        ], trace.appendingPathComponent("raster-source.json"))
                    continue
                }
                try writeJSON(
                    ["pageNumber": raster.pageNumber],
                    output.deletingLastPathComponent().appendingPathComponent("page-progress.json"))
                let observer =
                    comparison == nil
                    ? nil : FiniteModel(base: nativeModel, root: output.deletingLastPathComponent())
                if let observer { context.model = observer } else { context.model = nativeModel }
                let rawURL = output.deletingLastPathComponent().appendingPathComponent(
                    pageName + ".output.doctags")
                try require(
                    !FileManager.default.fileExists(atPath: rawURL.path),
                    "Refusing to overwrite generated evidence.")
                try Data().write(to: rawURL, options: .atomic)
                let rawFile = try FileHandle(forWritingTo: rawURL)
                defer { try? rawFile.close() }
                let generationURL = output.deletingLastPathComponent().appendingPathComponent(
                    pageName + ".generation.json")
                try writeJSON(
                    [
                        "pageNumber": raster.pageNumber, "tokensGenerated": NSNull(),
                        "stopReason": "inProgress", "maxTokens": 1024,
                        "finiteForwardInstrumentation": observer != nil,
                    ], generationURL)
                let stream = try generate(
                    input: prepared,
                    parameters: GenerateParameters(maxTokens: 1024, temperature: 0, randomSeed: 17),
                    context: context)
                var raw = ""
                var tokens = 0
                var stop = "missing_completion"
                for await event in stream {
                    switch event {
                    case .chunk(let chunk):
                        try require(
                            chunk.utf8.count <= DoclingParsedPage.maximumRawBytes - raw.utf8.count,
                            "Generated page exceeds its output limit.")
                        raw += chunk
                        try rawFile.write(contentsOf: Data(chunk.utf8))
                    case .info(let info):
                        tokens = info.generationTokenCount
                        stop = String(describing: info.stopReason)
                    default: break
                    }
                }
                try rawFile.synchronize()
                var evidence: [String: Any] = [
                    "pageNumber": raster.pageNumber, "tokensGenerated": tokens,
                    "stopReason": stop, "rawSHA256": sha256(Data(raw.utf8)), "rawBytes": raw.utf8.count,
                    "rasterSHA256": sha256(raster.rgb.bytes), "maxTokens": 1024,
                    "finiteForwardInstrumentation": observer != nil,
                ]
                if let observer {
                    evidence["observedForwards"] = observer.observedForwards
                    evidence["rawArgmaxTokenIDs"] = observer.rawArgmaxTokens
                    evidence["prefillShape"] = observer.prefillShape
                    evidence["decodeShape"] = observer.lastDecodeShape
                }
                try writeJSON(evidence, generationURL)
                guard stop == "stop", tokens < 1024, raw.contains("</doctag>") else {
                    throw TractandaError(
                        "truncatedDocumentOutput", "Document page generation did not complete.")
                }
                pages.append(
                    DocumentGeneratedPage(
                        pageNumber: raster.pageNumber, geometry: raster.geometry,
                        rasterSHA256: sha256(raster.rgb.bytes), rawDocTags: raw, generatedTokens: tokens,
                        stopReason: stop))
            }
            if preparing {
                try writeJSON(
                    [
                        "generationAttempts": 0, "modelLoaded": true, "modelForwardCalls": 0,
                        "inputSHA256": sha256(input), "pages": rasters.count,
                        "weightShapes": expected.count,
                        "identity": try JSONSerialization.jsonObject(
                            with: JSON.encode(selectedDocumentIdentity())),
                    ],
                    output.appendingPathComponent("summary.json"))
            } else {
                try writeConversion(pages, input: input, output: output)
            }
        } catch {
            let code: String
            if let typed = error as? TractandaError {
                code = typed.code
            } else if error is DoclingRasterError {
                code = "unsupportedDocumentInput"
            } else {
                code = "documentConverterFailed"
            }
            if !preparing {
                try? writeJSON(["code": code, "message": "Native document conversion failed."], output)
            }
            FileHandle.standardError.write(Data("\(code): \(String(describing: error).prefix(1024))\n".utf8))
            exit(1)
        }
    }

    private static func runDocLang(_ args: [String], profile: DocumentModelProfile) async {
        guard args.count == 5, args[0] == "convert" else {
            FileHandle.standardError.write(
                Data(
                    "usage: converter --document-profile v2-500m|v2-2b convert MODEL INPUT MEDIA OUTPUT\n"
                        .utf8))
            exit(1)
        }
        let modelDirectory = URL(fileURLWithPath: args[1], isDirectory: true)
        let inputURL = URL(fileURLWithPath: args[2])
        let output = URL(fileURLWithPath: args[4])
        let directory = output.deletingLastPathComponent()
        do {
            let input = try readOriginal(at: inputURL)
            let rasters = try DoclingRasterizer.rasterize(input, mediaType: args[3], preserveImageSize: true)
            var generation: NativeDocLangGeneration?
            var pages: [Any] = []
            for raster in rasters {
                if args[3] == "application/pdf",
                    case .candidate(let candidate) = DoclingRasterizer.inspectPDFText(
                        input, pageNumber: raster.pageNumber),
                    let embedded = embeddedPDFPage(candidate, raster: raster)
                {
                    try writeEmbeddedEvidence(embedded, output: output)
                    pages.append(try JSONSerialization.jsonObject(with: JSON.encode(embedded)))
                    continue
                }
                if generation == nil {
                    try verifyModel(modelDirectory, profile: profile)
                    generation = try await NativeDocLangGeneration.load(
                        from: modelDirectory, profile: profile)
                }
                let pageName = "page-\(raster.pageNumber)"
                let rawURL = directory.appendingPathComponent(pageName + ".output.doclang")
                let generationURL = directory.appendingPathComponent(pageName + ".generation.json")
                try writeJSON(
                    ["pageNumber": raster.pageNumber], directory.appendingPathComponent("page-progress.json"))
                try Data().write(to: rawURL, options: [.withoutOverwriting])
                try writeJSON(
                    ["pageNumber": raster.pageNumber, "stopReason": "inProgress"],
                    generationURL)
                let outcome = try await generation!.convert(raster) { _, _, _ in }
                try Data(outcome.rawDocLang.utf8).write(to: rawURL, options: .atomic)
                var evidence = outcome.evidence
                if let failure = outcome.failureCode { evidence["failureCode"] = failure }
                try writeJSON(evidence, generationURL)
                guard let page = outcome.page else {
                    throw TractandaError(
                        outcome.failureCode ?? "truncatedDocumentOutput",
                        "Document page generation could not establish complete coverage.")
                }
                pages.append(try JSONSerialization.jsonObject(with: JSON.encode(page)))
            }
            let data = try JSONSerialization.data(
                withJSONObject: [
                    "identity": try JSONSerialization.jsonObject(
                        with: JSON.encode(selectedDocumentIdentity(profile))),
                    "inputSHA256": sha256(input), "pages": pages,
                ], options: [.sortedKeys])
            try require(data.count <= 2 * 1024 * 1024, "Document result exceeds its limit.")
            try data.write(to: output, options: .atomic)
        } catch {
            let code =
                (error as? TractandaError)?.code
                ?? (error is DoclingRasterError ? "unsupportedDocumentInput" : "documentConverterFailed")
            try? writeJSON(["code": code, "message": "Native document conversion failed."], output)
            FileHandle.standardError.write(Data("\(code): \(String(describing: error).prefix(1024))\n".utf8))
            exit(1)
        }
    }

    private static func readOriginal(at inputURL: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: inputURL.path)
        let inputBytes = (attributes[.size] as? NSNumber)?.intValue ?? Int.max
        try require(
            attributes[.type] as? FileAttributeType == .typeRegular
                && inputBytes > 0 && inputBytes <= DoclingRasterizer.maximumInputBytes,
            "Original exceeds its admission limit.")
        return try Data(contentsOf: inputURL)
    }

    private static func writeConversion(
        _ pages: [DocumentGeneratedPage], input: Data, output: URL
    ) throws {
        let result = DocumentConversionResult(
            identity: selectedDocumentIdentity(), inputSHA256: sha256(input), pages: pages)
        let data = try JSON.encode(result)
        try require(data.count <= 2 * 1024 * 1024, "Document result exceeds its limit.")
        try data.write(to: output, options: .atomic)
    }

    private static func writeEmbeddedEvidence(_ page: DocumentGeneratedPage, output: URL) throws {
        let directory = output.deletingLastPathComponent()
        try writeJSON(["pageNumber": page.pageNumber], directory.appendingPathComponent("page-progress.json"))
        try writeJSON(
            [
                "pageNumber": page.pageNumber, "stopReason": page.stopReason,
                "tokensGenerated": page.generatedTokens, "rasterSHA256": page.rasterSHA256,
                "textBlocks": page.pdfTextBlocks?.count ?? 0,
            ], directory.appendingPathComponent("page-\(page.pageNumber).generation.json"))
    }
}
