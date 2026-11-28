extension DoclingParsedPage {
    /// Whether the structure uses a block or coordinate introduced after the original saved grammar.
    /// Canonical readers also reproduce this structure from the raw DocTags before admission.
    public var requiresExtendedDocTags: Bool {
        blocks.contains { block in
            block.kind == .code
                || block.location.map {
                    [$0.left, $0.top, $0.right, $0.bottom].contains(DoclingBoundingBox.denominator)
                } == true
        }
    }
}
