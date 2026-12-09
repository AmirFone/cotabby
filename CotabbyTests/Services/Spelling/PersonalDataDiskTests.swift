import XCTest
@testable import Cotabby

final class PersonalDataDiskTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("personal-data-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        PersonalDataDisk.waitUntilWritten()
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    func test_write_leavesTheValuesOnDisk_inAFolderThatDidNotExist() throws {
        // #given a file in a folder nobody has made yet
        let file = folder.appendingPathComponent("words.json")

        // #when values are handed over
        PersonalDataDisk.write(["kubernetes": 3], to: file, what: "test words")
        PersonalDataDisk.waitUntilWritten()

        // #then they can be read back
        let read = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))
        XCTAssertEqual(read, ["kubernetes": 3])
    }

    func test_laterWrite_replacesTheEarlierOne() throws {
        let file = folder.appendingPathComponent("words.json")

        PersonalDataDisk.write(["first": 1], to: file, what: "test words")
        PersonalDataDisk.write(["second": 2], to: file, what: "test words")
        PersonalDataDisk.waitUntilWritten()

        let read = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: file))
        XCTAssertEqual(read, ["second": 2])
    }

    func test_removeAfterAWrite_leavesNoFile() {
        // #given a write still on its way when the store is reset
        let file = folder.appendingPathComponent("words.json")
        PersonalDataDisk.write(["first": 1], to: file, what: "test words")

        // #when the file is removed
        PersonalDataDisk.remove(file)
        PersonalDataDisk.waitUntilWritten()

        // #then the write does not bring it back
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func test_removingAFileThatIsNotThere_doesNothing() {
        PersonalDataDisk.remove(folder.appendingPathComponent("never-written.json"))
        PersonalDataDisk.waitUntilWritten()

        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}
