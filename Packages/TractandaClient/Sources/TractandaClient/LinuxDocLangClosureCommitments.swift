/// Exact descriptor commitments for newly qualified Linux DocLang tuples.
/// A pending private build may populate one slot in its disposable source.
public enum LinuxDocLangClosureCommitments {
    static let kaliAMD64: String? = "025c437b32f5119c66fa0f65201483438e5f0b90fee122228e4585f06b406bc9"
    static let kaliARM64: String? = "a6080bc5eb44b3b65a452021ace0bfba623701c8b2f5c8d6070315c9c4514f7b"
    public static let installPrefix = "/opt/tractanda/current"
    public static let schema = "tractanda.document-native-closure.doclang.v1"

    public static func digest(architecture: String, baseline: LinuxBuildBaseline) -> String? {
        switch (baseline, architecture) {
        case (.kaliRolling, "amd64"): kaliAMD64
        case (.kaliRolling, "arm64"): kaliARM64
        default: nil
        }
    }
}
