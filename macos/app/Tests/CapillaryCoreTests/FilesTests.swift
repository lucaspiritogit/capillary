import XCTest
@testable import CapillaryCore

final class FilesTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("capillary-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func files() throws -> Files {
        try Files(support: folder.appendingPathComponent("a/Capillary"), logs: folder.appendingPathComponent("logs"))
    }

    func testDiskIsSparseAndKept() throws {
        let files = try files()
        try files.createDiskIfMissing()
        var info = stat()
        XCTAssertEqual(stat(files.disk.path, &info), 0)
        XCTAssertEqual(Int64(info.st_size), Files.diskSize)
        XCTAssertLessThan(Int64(info.st_blocks) * 512, 1 << 20)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        let handle = try FileHandle(forUpdating: files.disk)
        try handle.write(contentsOf: Data("kept".utf8))
        try handle.close()
        try files.createDiskIfMissing(size: 1 << 20)
        XCTAssertEqual(try FileHandle(forReadingFrom: files.disk).read(upToCount: 4), Data("kept".utf8))
        XCTAssertEqual(stat(files.disk.path, &info), 0)
        XCTAssertEqual(Int64(info.st_size), Files.diskSize)
    }

    func testOnlyOneInstance() throws {
        var first: Files? = try files()
        let second = try files()
        XCTAssertTrue(try first!.takeLock())
        XCTAssertTrue(try first!.takeLock(), "taking it twice is fine")
        XCTAssertFalse(try second.takeLock())
        first = nil
        XCTAssertTrue(try second.takeLock())
    }

    func testLogBeforeIsKept() throws {
        let files = try files()
        for text in ["one", "two"] {
            let log = try files.newLog()
            try log.write(contentsOf: Data(text.utf8))
        }
        XCTAssertEqual(try String(contentsOf: files.log, encoding: .utf8), "two")
        let earlier = folder.appendingPathComponent("logs/console.previous.log")
        XCTAssertEqual(try String(contentsOf: earlier, encoding: .utf8), "one")
    }
}
