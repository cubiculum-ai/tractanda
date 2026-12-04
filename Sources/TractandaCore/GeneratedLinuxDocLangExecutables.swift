#if os(Linux)
    import TractandaClient

    /// Generated downstream from the bound helper to avoid an executable/descriptor hash cycle.
    enum GeneratedLinuxDocLangExecutables {
        static let kaliAMD64: String? = "a506e135fe6246604273b4ce72c521ce1bdff23caa4558d8c68ba3141a3a029f"
        static let kaliARM64: String? = "1e700248ab56768973a6ca359ff6fb89446bd6e1f2a33f723fd53ca0b06fc9b4"

        static func digest(architecture: String, baseline: LinuxBuildBaseline) -> String? {
            switch (baseline, architecture) {
            case (.kaliRolling, "amd64"): kaliAMD64
            case (.kaliRolling, "arm64"): kaliARM64
            default: nil
            }
        }
    }
#endif
