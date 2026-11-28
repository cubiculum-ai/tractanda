import CSQLite
import Foundation
import TractandaVectors
import XCTest

@testable import TractandaCore

final class SemanticIndexRecoveryTests: XCTestCase {
    private actor EmbeddingPause {
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false

        func wait(entered: XCTestExpectation) async {
            guard !released else { return }
            await withCheckedContinuation {
                continuation = $0
                entered.fulfill()
            }
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    private struct Fixture {
        let store: ItemStore
        let path: URL
        let configurationID: String
        let profileID: String
        let revision: Revision
        let storeState: String

        func service() -> SemanticService {
            SemanticService(store: store) { _, _, _ in
                XCTFail("This recovery fixture must reuse the current vectors without an embedding call.")
                throw CancellationError()
            }
        }

        func quarantines() throws -> [URL] {
            try FileManager.default.contentsOfDirectory(
                at: path.deletingLastPathComponent(), includingPropertiesForKeys: nil
            ).filter { $0.lastPathComponent.hasPrefix("semantic.quarantine.") }
        }

        func assertCurrent(_ service: SemanticService) throws {
            let status = try store.withAccess(forUID: store.ownerUID) { try service.status() }
            XCTAssertEqual(status["configurationID"] as? String, configurationID)
            XCTAssertEqual(status["profileID"] as? String, profileID)
            XCTAssertEqual(status["indexedItems"] as? Int, 1)
            XCTAssertEqual(status["coverage"] as? String, "complete")
            let head = try store.withAccess(forUID: store.ownerUID) { try store.get(revision.itemID) }
            XCTAssertEqual(head.revisionID, revision.revisionID)
            XCTAssertEqual(try store.requireProtocolState(), storeState)
        }
    }

    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let parent =
            ProcessInfo.processInfo.environment["TRACTANDA_TEST_FIXTURE_ROOT"].map {
                URL(fileURLWithPath: $0, isDirectory: true)
            } ?? FileManager.default.temporaryDirectory
        let root = parent.resolvingSymlinksInPath().appendingPathComponent(
            "semantic-recovery-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ItemStore(root: root)
        let revision = try store.commit(
            CommitRequest(
                classID: "Item", changes: ["body": .text("Indexed before the transaction")],
                operationID: "semantic-index-recovery-item")
        ).revision
        let configuration = SemanticConfiguration(
            operationID: "semantic-index-recovery-configuration",
            endpoint: "http://127.0.0.1:11434/v1/embeddings", model: "fixture", modelRevision: "fixture",
            dimensions: 2, documentPrefix: "", queryPrefix: "")
        let configured = try SemanticService(store: store).configure(
            configuration, expectedConfigurationID: nil)
        let configurationID = try XCTUnwrap(configured["configurationID"] as? String)
        let profileID = try XCTUnwrap(configured["profileID"] as? String)
        let path = store.indexDirectory.appendingPathComponent("semantic.sqlite")
        let corpus = try XCTUnwrap(
            store.captureIndexedCorpus(itemID: revision.itemID, expectedRevisionID: revision.revisionID))
        defer { try? store.releaseIndexedCorpus(corpus) }
        let fixture = Fixture(
            store: store, path: path, configurationID: configurationID,
            profileID: profileID, revision: revision, storeState: try store.requireProtocolState())
        try seed(fixture, corpus: corpus)
        try body(fixture)
    }

    private func openIndex(_ fixture: Fixture) throws -> Vec1Index {
        try Vec1Index(
            path: fixture.path.path, dimensions: 2, profileID: fixture.profileID,
            makeGenerationID: { try UUID.makeVersion1().uuidString.lowercased() })
    }

    private func seed(_ fixture: Fixture, corpus: IndexedCorpusSnapshot) throws {
        let index = try openIndex(fixture)
        try index.replace(
            itemID: fixture.revision.itemID,
            records: [
                .init(
                    id: fixture.revision.itemID + ":0", itemID: fixture.revision.itemID,
                    revisionID: fixture.revision.revisionID, contentHash: corpus.identity.contentHash,
                    chunkIndex: 0, text: "Indexed before the transaction", vector: [1, 0])
            ])
    }

    private func withConnection(
        _ path: URL, flags: Int32 = SQLITE_OPEN_READWRITE, _ body: (OpaquePointer) throws -> Void
    ) throws {
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(path.path, &connection, flags, nil)
        defer { if let connection { sqlite3_close_v2(connection) } }
        let opened = try XCTUnwrap(result == SQLITE_OK ? connection : nil, "SQLite open result \(result)")
        try body(opened)
    }

    private func execute(_ connection: OpaquePointer, _ sql: String) throws {
        let result = sqlite3_exec(connection, sql, nil, nil, nil)
        guard result == SQLITE_OK else {
            let detail = String(cString: sqlite3_errmsg(connection))
            let extended = sqlite3_extended_errcode(connection)
            let systemError = sqlite3_system_errno(connection)
            throw TractandaError("fixture", "SQLite \(result)/\(extended), errno \(systemError): \(detail)")
        }
    }

    private func setNonemptyRetirementCursor(_ path: URL) throws {
        try withConnection(path) {
            try execute($0, "UPDATE vector_gc_cursor SET generation_id='zzz' WHERE singleton=1")
        }
    }

    private func fileNumber(_ path: URL) throws -> NSNumber {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path.path)[.systemFileNumber] as? NSNumber)
    }

    private func stagingGeneration(_ path: URL) throws -> String? {
        var generation: String?
        try withConnection(path, flags: SQLITE_OPEN_READONLY) { connection in
            var prepared: OpaquePointer?
            let result = sqlite3_prepare_v2(
                connection, "SELECT generation_id FROM vector_generations WHERE state='staging'", -1,
                &prepared, nil)
            let statement = try XCTUnwrap(result == SQLITE_OK ? prepared : nil)
            defer { sqlite3_finalize(statement) }
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return }
            XCTAssertEqual(status, SQLITE_ROW)
            generation = try XCTUnwrap(sqlite3_column_text(statement, 0)).withMemoryRebound(
                to: CChar.self, capacity: 1
            ) { String(cString: $0) }
            XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
        }
        return generation
    }

    func testReadTransactionDuringSemanticMaintenanceAndReopenPreservesIndex() throws {
        for holdThroughReopen in [false, true] {
            try withFixture { fixture in
                let service = fixture.service()
                service.maintain()
                try fixture.assertCurrent(service)
                let index = try openIndex(fixture)
                _ = try index.beginGeneration(
                    itemID: fixture.revision.itemID, revisionID: fixture.revision.revisionID,
                    contentHash: "unpublished")
                try setNonemptyRetirementCursor(fixture.path)
                let before = try fileNumber(fixture.path)
                let bytes = try Data(contentsOf: fixture.path)
                try withConnection(fixture.path) { reader in
                    // A query-only connection also works with macOS SQLite's in-process file locking.
                    try execute(reader, "PRAGMA query_only=ON")
                    try execute(reader, "BEGIN")
                    try execute(reader, "SELECT generation_id FROM vector_gc_cursor")
                    try withConnection(fixture.path) { writer in
                        try execute(writer, "BEGIN IMMEDIATE")
                        try execute(writer, "UPDATE vector_gc_cursor SET generation_id='uncommitted'")
                        XCTAssertEqual(sqlite3_exec(writer, "COMMIT", nil, nil, nil), SQLITE_BUSY)
                        XCTAssertEqual(sqlite3_extended_errcode(writer), SQLITE_BUSY)
                        try execute(writer, "ROLLBACK")
                    }
                    service.maintain()
                    let status = try fixture.store.withAccess(forUID: fixture.store.ownerUID) {
                        try service.status()
                    }
                    XCTAssertEqual(status["coverage"] as? String, "partial")
                    if holdThroughReopen {
                        service.maintain()
                        XCTAssertTrue(try fixture.quarantines().isEmpty)
                        XCTAssertEqual(try fileNumber(fixture.path), before)
                        XCTAssertEqual(try Data(contentsOf: fixture.path), bytes)
                    }
                    try execute(reader, "ROLLBACK")
                }
                service.maintain()
                XCTAssertTrue(try fixture.quarantines().isEmpty)
                XCTAssertEqual(try fileNumber(fixture.path), before)
                try fixture.assertCurrent(service)
            }
        }
    }

    func testWriterTransactionDuringSemanticOpenPreservesIndexAndSidecars() throws {
        for mode in ["DELETE", "WAL"] {
            try withFixture { fixture in
                let before = try fileNumber(fixture.path)
                let service = fixture.service()
                try withConnection(fixture.path) { writer in
                    try execute(writer, "PRAGMA journal_mode=" + mode)
                    try execute(writer, mode == "WAL" ? "BEGIN IMMEDIATE" : "BEGIN EXCLUSIVE")
                    try execute(writer, "UPDATE vector_gc_cursor SET generation_id='uncommitted'")
                    let files = ["-wal", "-shm"].map { URL(fileURLWithPath: fixture.path.path + $0) }
                    let sidecars = try files.filter { FileManager.default.fileExists(atPath: $0.path) }
                        .map { ($0, try fileNumber($0)) }
                    XCTAssertEqual(sidecars.count, mode == "WAL" ? 2 : 0)
                    service.maintain()
                    XCTAssertTrue(try fixture.quarantines().isEmpty)
                    XCTAssertEqual(try fileNumber(fixture.path), before)
                    for (path, inode) in sidecars { XCTAssertEqual(try fileNumber(path), inode) }
                    try execute(writer, "ROLLBACK")
                }
                service.maintain()
                try fixture.assertCurrent(service)
            }
        }
    }

    func testConfirmedSemanticIndexDamageStillQuarantinesAndRebuilds() throws {
        let cases: [(code: String, sql: String?)] = [
            ("vectorIndexCorrupt", "DELETE FROM vector_index_metadata WHERE key='profileID'"),
            (
                "vectorIndexCorrupt",
                "DELETE FROM vector_index_metadata WHERE key IN ('dimensions','profileID')"
            ),
            ("vectorIndexCorrupt", "DELETE FROM vector_index_metadata"),
            ("vectorIndexMismatch", "UPDATE vector_index_metadata SET value='other' WHERE key='profileID'"),
            (
                "vectorIndexMismatch",
                """
                DELETE FROM vector_index_metadata WHERE key='formatVersion';
                DROP TABLE vector_ledger;
                CREATE TABLE vector_ledger(item_id TEXT NOT NULL, chunk_index INTEGER NOT NULL);
                """
            ),
            ("vectorIndexCorrupt", nil),
        ]
        for (code, sql) in cases {
            try withFixture { fixture in
                if let sql {
                    try withConnection(fixture.path) { try execute($0, sql) }
                } else {
                    try Data(repeating: 0xFF, count: 4096).write(to: fixture.path, options: .atomic)
                }
                XCTAssertThrowsError(try openIndex(fixture)) {
                    XCTAssertEqual(($0 as? TractandaError)?.code, code, sql ?? "Non-database bytes")
                }
                let oldInode = try fileNumber(fixture.path)
                let service = fixture.service()
                _ = service.cancelDocumentWork()
                service.maintain()
                let quarantine = try XCTUnwrap(fixture.quarantines().first)
                XCTAssertEqual(try fixture.quarantines().count, 1)
                XCTAssertEqual(try fileNumber(quarantine), oldInode)
                XCTAssertNotEqual(try fileNumber(fixture.path), oldInode)
                let index = try Vec1Index(
                    path: fixture.path.path, dimensions: 2, profileID: fixture.profileID,
                    makeGenerationID: { throw CancellationError() })
                XCTAssertTrue(try index.itemMetadata().isEmpty)
            }
        }
    }

    func testContendedFreshSemanticBootstrapRetriesOnTheSameUninitializedFile() throws {
        try withFixture { fixture in
            try FileManager.default.removeItem(at: fixture.path)
            let service = fixture.service()
            _ = service.cancelDocumentWork()
            let corpus = ItemTextContent.corpus(for: fixture.revision)
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
            try withConnection(fixture.path, flags: flags) {
                try execute($0, "CREATE TABLE fixture_unrelated (id INTEGER PRIMARY KEY)")
            }
            let inode = try fileNumber(fixture.path)
            let bytes = try Data(contentsOf: fixture.path)
            try withConnection(fixture.path) { reader in
                try execute(reader, "PRAGMA query_only=ON")
                try execute(reader, "BEGIN")
                try execute(reader, "SELECT id FROM fixture_unrelated")
                service.maintain()
                let diagnostics = service.textDiagnostics(for: fixture.revision, corpus: corpus)
                XCTAssertEqual(diagnostics["status"] as? String, "unavailable")
                XCTAssertEqual(try Data(contentsOf: fixture.path), bytes)
                try execute(reader, "ROLLBACK")
            }

            service.maintain()
            let diagnostics = service.textDiagnostics(for: fixture.revision, corpus: corpus)
            XCTAssertEqual(diagnostics["status"] as? String, "missing")
            XCTAssertEqual(try fileNumber(fixture.path), inode)
            XCTAssertTrue(try fixture.quarantines().isEmpty)
            XCTAssertTrue(try openIndex(fixture).itemMetadata().isEmpty)
        }
    }

    func testUnconfirmedSQLiteOpenFailurePreservesThePathUntilItCanBeOpened() throws {
        try withFixture { fixture in
            let service = fixture.service()
            let held = fixture.path.appendingPathExtension("held")
            let files = FileManager.default
            let original = try fileNumber(fixture.path)
            try files.moveItem(at: fixture.path, to: held)
            try files.createDirectory(at: fixture.path, withIntermediateDirectories: false)
            let directory = try fileNumber(fixture.path)
            XCTAssertThrowsError(
                try openIndex(fixture)
            ) {
                let failure = $0 as? TractandaError
                XCTAssertEqual(failure?.code, "vectorIndexOpen")
                XCTAssertTrue(failure?.message.contains("SQLite result \(SQLITE_CANTOPEN)/") ?? false)
            }
            service.maintain()
            XCTAssertTrue(try fixture.quarantines().isEmpty)
            XCTAssertEqual(try fileNumber(fixture.path), directory)
            try files.removeItem(at: fixture.path)
            try files.moveItem(at: held, to: fixture.path)
            service.maintain()
            XCTAssertEqual(try fileNumber(fixture.path), original)
            try fixture.assertCurrent(service)
        }
    }

    func testReopenAfterContentionWaitsForActiveSemanticGeneration() throws {
        try withFixture { fixture in
            let started = expectation(description: "embedding provider started")
            let pause = EmbeddingPause()
            let service = SemanticService(store: fixture.store) { _, inputs, _ in
                await pause.wait(entered: started)
                try Task.checkCancellation()
                return inputs.map { _ in [1, 0] }
            }
            defer {
                let task = service.cancelDocumentWork()
                let stopped = expectation(description: "embedding provider exited")
                Task {
                    await pause.release()
                    await task?.value
                    stopped.fulfill()
                }
                wait(for: [stopped], timeout: 5)
                service.maintain()
            }
            let added = try fixture.store.commit(
                CommitRequest(
                    classID: "Item", changes: ["body": .text("A live generation")],
                    operationID: "semantic-index-recovery-active-item")
            )
            .revision
            let state = try fixture.store.requireProtocolState()
            service.maintain()
            wait(for: [started], timeout: 5)
            let generation = try XCTUnwrap(stagingGeneration(fixture.path))
            let inode = try fileNumber(fixture.path)
            try setNonemptyRetirementCursor(fixture.path)
            try withConnection(fixture.path) { reader in
                try execute(reader, "PRAGMA query_only=ON")
                try execute(reader, "BEGIN")
                try execute(reader, "SELECT generation_id FROM vector_gc_cursor")
                service.maintain()
                try execute(reader, "ROLLBACK")
            }
            service.maintain()
            XCTAssertEqual(try stagingGeneration(fixture.path), generation)
            XCTAssertTrue(try fixture.quarantines().isEmpty)

            Task { await pause.release() }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            while service.hasPendingDocumentWork && clock.now < deadline {
                service.maintain()
                Thread.sleep(forTimeInterval: 0.01)
            }
            XCTAssertFalse(service.hasPendingDocumentWork)
            let status = try fixture.store.withAccess(forUID: fixture.store.ownerUID) { try service.status() }
            XCTAssertEqual(status["indexedItems"] as? Int, 2)
            XCTAssertEqual(status["coverage"] as? String, "complete")
            XCTAssertEqual(try fixture.store.requireProtocolState(), state)
            XCTAssertEqual(try fileNumber(fixture.path), inode)
            XCTAssertTrue(try fixture.quarantines().isEmpty)
            let index = try openIndex(fixture)
            XCTAssertEqual(
                try index.itemMetadata(itemID: fixture.revision.itemID)?.revisionID,
                fixture.revision.revisionID)
            XCTAssertEqual(try index.itemMetadata(itemID: added.itemID)?.revisionID, added.revisionID)
        }
    }
}
