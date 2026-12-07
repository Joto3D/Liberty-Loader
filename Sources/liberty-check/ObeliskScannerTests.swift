import Foundation
@testable import LibertyCore

final class ObeliskScannerTests: TempDirTestCase {
    let install = "steam-553850-windows"

    private func installGame() throws {
        try write("Games/Steam/\(install)/bin/helldivers2.exe")
        try write("steam-installations-7656.json",
                  "[{\"appId\":553850,\"name\":\"HELLDIVERS 2\",\"directory\":\"\(tmp.path)/Games/Steam/\(install)\",\"platform\":\"windows\"}]")
    }

    func testLinuxEnginePrefixByDefault() throws {
        try installGame()
        try write("Prefixes/\(install)-linux/prefix/drive_c/users/crossover/AppData/Roaming/Arrowhead/Helldivers2/user_settings.config", "vsync = true")
        let game = try XCTUnwrap(ObeliskScanner(root: tmp).installs().first)
        XCTAssertEqual(game.source, .obelisk)
        XCTAssertEqual(game.dataDir.path, tmp.appendingPathComponent("Games/Steam/\(install)/data").path)
        XCTAssertTrue(game.userSettingsURL.path.hasSuffix("\(install)-linux/prefix/drive_c/users/crossover/AppData/Roaming/Arrowhead/Helldivers2/user_settings.config"))
    }

    func testRosettaEngineFromLaunchSettings() throws {
        try installGame()
        try write("Prefixes/\(install)-linux/prefix/drive_c/windows/system.ini")
        try write("Prefixes/\(install)/drive_c/windows/system.ini")
        try write("LaunchSettings/\(install).json", "{\n  \"engine\" : \"Rosetta\",\n  \"graphics\" : \"D3DMetal\"\n}")
        let scanner = ObeliskScanner(root: tmp)
        XCTAssertEqual(scanner.savedEngine(forInstall: install), .rosetta)
        let game = try XCTUnwrap(scanner.installs().first)
        XCTAssertEqual(game.bottleURL.path, tmp.appendingPathComponent("Prefixes/\(install)").path)
    }

    func testRosettaPrefixUsedWhenItIsTheOnlyOne() throws {
        try installGame()
        try write("Prefixes/\(install)/drive_c/windows/system.ini")
        let game = try XCTUnwrap(ObeliskScanner(root: tmp).installs().first)
        XCTAssertEqual(game.bottleURL.path, tmp.appendingPathComponent("Prefixes/\(install)").path)
    }

    func testNeverLaunchedGameStillFound() throws {
        try installGame()
        let game = try XCTUnwrap(ObeliskScanner(root: tmp).installs().first)
        XCTAssertEqual(game.bottleURL.path, tmp.appendingPathComponent("Prefixes/\(install)-linux/prefix").path)
    }

    func testCustomGamesFolderFromIndex() throws {
        let external = tmp.appendingPathComponent("Volumes/Disk/Obelisk Games/Steam/\(install)")
        try write("Volumes/Disk/Obelisk Games/Steam/\(install)/data/9ba626afa44a3aa3")
        try write("steam-installations-7656.json", "[{\"appId\":553850,\"directory\":\"\(external.path)\"}]")
        let game = try XCTUnwrap(ObeliskScanner(root: tmp).installs().first)
        XCTAssertEqual(game.gameRoot.path, external.path)
    }

    func testUninstalledIndexEntryIgnored() throws {
        try write("steam-installations-7656.json", "[{\"appId\":553850,\"directory\":\"\(tmp.path)/Games/Steam/gone\"}]")
        XCTAssertTrue(ObeliskScanner(root: tmp).installs().isEmpty)
    }
}
