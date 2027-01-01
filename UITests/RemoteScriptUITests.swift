import XCTest

/// Télécommande scriptée : rejoue une suite de touches et prend des captures.
/// Outil de mise au point, ignoré tant que `REMOTE_SCRIPT` n'est pas fourni.
///
///     TEST_RUNNER_REMOTE_SCRIPT="wait4 down select shot:fiche menu state" \
///     TEST_RUNNER_REMOTE_SHOTS=/tmp/captures \
///     xcodebuild test-without-building … -only-testing:StremioTVUITests/RemoteScriptUITests
final class RemoteScriptUITests: XCTestCase {
    func testRemoteScript() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let script = environment["REMOTE_SCRIPT"], !script.isEmpty else {
            throw XCTSkip("REMOTE_SCRIPT non fourni")
        }
        let shots = environment["REMOTE_SHOTS"]
        let app = XCUIApplication()
        app.launchArguments = (environment["REMOTE_ARGS"] ?? "").split(separator: " ").map(String.init)
        if let api = environment["REMOTE_API"] { app.launchEnvironment["STREMIO_API_BASE"] = api }
        app.launch()

        let remote = XCUIRemote.shared
        let buttons: [String: XCUIRemote.Button] = [
            "up": .up, "down": .down, "left": .left, "right": .right,
            "select": .select, "menu": .menu, "play": .playPause, "home": .home,
        ]
        for step in script.split(separator: " ").map(String.init) {
            if let button = buttons[step] {
                remote.press(button)
                Thread.sleep(forTimeInterval: 0.6)
            } else if step.hasPrefix("hold"), let colon = step.firstIndex(of: ":"),
                      let button = buttons[String(step[step.index(after: colon)...])] {
                // « hold:right » (1,2 s) ou « hold4:right » (4 s).
                remote.press(button, forDuration: Double(step[step.index(step.startIndex, offsetBy: 4)..<colon]) ?? 1.2)
                Thread.sleep(forTimeInterval: 0.6)
            } else if step.hasPrefix("wait"), let seconds = Double(step.dropFirst(4)) {
                Thread.sleep(forTimeInterval: seconds)
            } else if step == "front" {
                app.activate()
            } else if step.hasPrefix("type:") {
                app.typeText(String(step.dropFirst(5)))
            } else if step.hasPrefix("shot:"), let shots {
                let url = URL(fileURLWithPath: shots).appendingPathComponent("\(step.dropFirst(5)).png")
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
            } else if step == "state" {
                let focused = app.state == .runningForeground
                    ? app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).allElementsBoundByIndex
                        .map { "\($0.elementType.rawValue):\($0.identifier)|\($0.label)" }.joined(separator: " ; ")
                    : "-"
                print("REMOTE state=\(app.state == .runningForeground ? "DANS L'APP" : "SORTI") focus=[\(focused)]")
            }
        }
    }
}
