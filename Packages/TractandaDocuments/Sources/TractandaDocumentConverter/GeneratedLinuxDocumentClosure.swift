#if os(Linux)
    /// Exact private closure already exercised under the production install prefix.
    /// This compiler input remains in descriptor source hashes. Only exact baseline
    /// and architecture digest slots are normalized to avoid self-reference.
    enum ApprovedLinuxDocumentClosure {
        static let kaliAMD64: String? = "5a20a266fe60a0669b9aa1e4e16041ecec1b814680706d80a99627743fce9cc6"
        static let kaliARM64: String? = "9e63009765ad658dc773e55368795daf31aece9f26df36c1f6950fa6957c894a"
        #if arch(x86_64)
            static let sha256: String? = "4d5b73350265f8c8d00fd14c84bb52865a218113ecf4407d500c021e55cc5f44"
            static let kaliSHA256 = kaliAMD64
        #elseif arch(arm64)
            static let sha256: String? = "fc12ebc137327bb8a9cecabde2a8334cbadc8ab132f2af59eaad53e73a6ed814"
            static let kaliSHA256 = kaliARM64
        #else
            static let sha256: String? = nil
            static let kaliSHA256: String? = nil
        #endif
        static var activeSHA256: String? {
            #if TRACTANDA_KALI_ROLLING
                kaliSHA256
            #else
                sha256
            #endif
        }
        static let installPrefix = "/opt/tractanda/current"
        static let owner: UInt32 = 0
    }
#endif
