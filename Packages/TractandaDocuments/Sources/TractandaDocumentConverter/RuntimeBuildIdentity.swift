import TractandaClient

// Unstamped source is deliberately unusable for model execution.
// scripts/build-vmlx-helper.py replaces this only in a disposable consumer snapshot.
enum RuntimeBuildIdentity {
    static let vmlxRevision = "unqualified"
    static let mlxRevision = "unqualified"
    static let receiptSHA256 = "unqualified"
    static let runtimeCodeSHA256 = "unqualified"
    static let qualified = false
}

func selectedDocumentIdentity() -> DocumentConverterIdentity {
    DocumentConverterIdentity(
        runtimeRevision: RuntimeBuildIdentity.runtimeCodeSHA256,
        converter: DocumentConverterIdentity.currentConverterName)
}
