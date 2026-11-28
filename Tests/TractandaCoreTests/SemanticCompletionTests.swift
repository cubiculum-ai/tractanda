import CSQLite
import Foundation
import XCTest

@testable import TractandaCore

final class SemanticCompletionTests: XCTestCase {
    private actor EmbeddingGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false

        func wait(entered: XCTestExpectation? = nil) async {
            guard !released else { return }
            await withCheckedContinuation {
                continuation = $0
                entered?.fulfill()
            }
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    private final class QueryClock: @unchecked Sendable {
        private let lock = NSLock()
        private var instant = Date(timeIntervalSince1970: 1_800_000_000)

        func now() -> Date { lock.withLock { instant } }
        func advance(seconds: TimeInterval) {
            lock.withLock { instant.addTimeInterval(seconds) }
        }
    }

    private func withStore(_ run: (ItemStore) throws -> Void) throws {
        let parent =
            ProcessInfo.processInfo.environment["TRACTANDA_TEST_FIXTURE_ROOT"].map {
                URL(fileURLWithPath: $0, isDirectory: true)
            } ?? FileManager.default.temporaryDirectory
        let root = parent.resolvingSymlinksInPath().appendingPathComponent(
            "semantic-completions-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try run(ItemStore(root: root))
    }

    private func configure(_ service: SemanticService) throws {
        _ = try service.configure(
            .init(
                operationID: "completion-fixture", endpoint: "http://127.0.0.1:11434/v1/embeddings",
                model: "fixture", modelRevision: "fixture", dimensions: 2, documentPrefix: "", queryPrefix: ""
            ),
            expectedConfigurationID: nil)
    }

    private func beginQuery(_ text: String, in service: SemanticService, store: ItemStore) throws -> String {
        try store.withAccess(forUID: store.ownerUID) {
            let response = try service.search(
                text: text, expression: nil, categoryPath: [], excludedCategoryIDs: [], viewID: nil, limit: 1)
            return try XCTUnwrap(response["queryID"] as? String)
        }
    }

    private func queryState(_ id: String, in service: SemanticService, store: ItemStore) throws -> String {
        try store.withAccess(forUID: store.ownerUID) {
            let response = try service.results(queryID: id)
            return try XCTUnwrap(response["state"] as? String)
        }
    }

    private func waitForWorkers(
        _ tasks: [Task<Void, Never>], releasing gate: EmbeddingGate? = nil
    ) {
        let terminated = expectation(description: "workers reached their terminal mailbox operations")
        Task {
            await gate?.release()
            for task in tasks { await task.value }
            terminated.fulfill()
        }
        wait(for: [terminated], timeout: 5)
    }

    private func withReadTransaction(_ path: URL, _ run: () throws -> Void) throws {
        var connection: OpaquePointer?
        let opened = sqlite3_open_v2(path.path, &connection, SQLITE_OPEN_READWRITE, nil)
        defer { if let connection { sqlite3_close_v2(connection) } }
        let reader = try XCTUnwrap(opened == SQLITE_OK ? connection : nil)
        let status = sqlite3_exec(
            reader, "PRAGMA query_only=ON;BEGIN;SELECT generation_id FROM vector_generations",
            nil, nil, nil)
        guard status == SQLITE_OK else {
            throw TractandaError("fixture", "Cannot hold the SQLite reader transaction. Result \(status).")
        }
        defer { sqlite3_exec(reader, "ROLLBACK", nil, nil, nil) }
        try run()
    }

    func testDocumentPublishContentionDoesNotLoseAnAlreadyCompletedQuery() throws {
        try withStore { store in
            let gate = EmbeddingGate()
            let service = SemanticService(store: store) { _, inputs, isQuery in
                if isQuery { await gate.wait() }
                return inputs.map { _ in [1, 0] }
            }
            try configure(service)
            _ = try store.commit(
                CommitRequest(
                    classID: "Item", changes: ["body": .text("Ready to publish a vector")],
                    operationID: "completion-item"))
            let queryID = try beginQuery("query paired with document work", in: service, store: store)
            service.maintain()
            let workers = service.workersForTesting
            defer {
                let document = service.cancelDocumentWork()
                waitForWorkers([document, workers.query].compactMap { $0 }, releasing: gate)
                service.maintain()
            }
            let document = try XCTUnwrap(workers.document)
            let query = try XCTUnwrap(workers.query)

            // Accept the document batch while the query is still awaiting the fixture gate.
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            while service.workersForTesting.acceptedRecords == 0 && clock.now < deadline {
                service.maintain()
                Thread.sleep(forTimeInterval: 0.001)
            }
            guard service.workersForTesting.acceptedRecords > 0 else {
                return XCTFail("The document batch was not accepted.")
            }
            waitForWorkers([document, query], releasing: gate)

            let index = store.indexDirectory.appendingPathComponent("semantic.sqlite")
            try withReadTransaction(index) {
                // The document's publish transaction cannot commit while this DELETE-mode reader is held.
                service.maintain()
                XCTAssertFalse(service.hasPendingDocumentWork)
            }
            _ = service.cancelDocumentWork()
            service.maintain()
            let status = try store.withAccess(forUID: store.ownerUID) { try service.status() }
            XCTAssertEqual(
                status["indexedItems"] as? Int, 0, "The publish must have failed before committing.")
            XCTAssertEqual(try queryState(queryID, in: service, store: store), "ready")
        }
    }

    func testExpiredQueryFreesAdmissionWhileItsCancelledProviderFinishesLate() throws {
        try withStore { store in
            let clock = QueryClock()
            let gate = EmbeddingGate()
            let entered = expectation(description: "first query provider ignored cancellation until released")
            let service = SemanticService(
                store: store, queryLifetimeClock: { clock.now() }, pendingQueryLifetimeForTesting: 60
            ) { _, inputs, _ in
                if inputs == ["expired"] { await gate.wait(entered: entered) }
                return [[1, 0]]
            }
            try configure(service)
            let firstID = try beginQuery("expired", in: service, store: store)
            service.maintain()
            let expired = try XCTUnwrap(service.workersForTesting.query)
            defer { waitForWorkers([expired], releasing: gate) }
            wait(for: [entered], timeout: 5)

            clock.advance(seconds: 60)
            service.maintain()
            XCTAssertTrue(expired.isCancelled)
            XCTAssertThrowsError(try queryState(firstID, in: service, store: store)) {
                XCTAssertEqual(($0 as? TractandaError)?.code, "notFound")
            }
            let secondID = try beginQuery("current", in: service, store: store)
            service.maintain()
            let current = try XCTUnwrap(service.workersForTesting.query)
            guard !current.isCancelled else {
                return XCTFail("The expired task still occupies the query slot.")
            }
            waitForWorkers([current])
            // The expired worker posts after the current worker but before its result is consumed.
            waitForWorkers([expired], releasing: gate)
            service.maintain()
            XCTAssertEqual(try queryState(secondID, in: service, store: store), "ready")
        }
    }
}
