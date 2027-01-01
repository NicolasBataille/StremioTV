import XCTest

/// Retour (touche Menu) remonte d'un seul niveau et ne quitte jamais l'app
/// depuis une page, un chargement ou le lecteur. En mode invité, sur les
/// catalogues réels de Cinemeta, comme `AppFlowUITests`.
final class BackNavigationUITests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uitestGuest"]
        app.launch()
        let row = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "Cinemeta")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "Les catalogues doivent se charger")
        Thread.sleep(forTimeInterval: 3)
    }

    /// Le bug d'origine : fiche → lecture → Retour renvoyait à l'écran
    /// d'accueil de l'Apple TV.
    func testBackFromPlaybackStaysInTheApp() {
        press(.down)
        press(.select, wait: 4)      // ouvre la fiche
        press(.select, wait: 4)      // lance : sans add-on de sources, un message s'affiche
        press(.menu, wait: 2)
        assertInApp("Retour depuis la lecture")
        press(.menu, wait: 2)
        assertInApp("Retour depuis la fiche")
    }

    /// Même parcours, mais Retour arrive avant la réponse des add-ons.
    func testBackWhileLoadingStaysInTheApp() {
        press(.down)
        press(.select, wait: 4)
        press(.select, wait: 0)
        press(.menu, wait: 2)
        assertInApp("Retour pendant le chargement")
    }

    func testBackGoesUpOneLevelAtATime() {
        XCTAssertNotEqual(focusedLabel, "Accueil", "À l'ouverture, la télécommande est sur un titre, pas sur le menu")
        let title = focusedLabel
        press(.select, wait: 4)
        XCTAssertTrue(app.buttons["playButton"].hasFocus, "La fiche s'ouvre sur son action principale")
        press(.menu, wait: 2)
        XCTAssertEqual(focusedLabel, title, "Retour revient sur le titre que l'on avait choisi")
        press(.menu, wait: 2)
        XCTAssertEqual(focusedLabel, "Accueil", "Puis au menu")
        assertInApp("Retour au menu")
    }

    /// Depuis un autre onglet : page → menu → Accueil, sans quitter l'app.
    func testBackFromAnotherTabLeadsHome() {
        press(.menu, wait: 1.5)
        press(.right, wait: 4)
        XCTAssertEqual(focusedLabel, "Films")
        for _ in 0..<3 { press(.down) }
        let title = focusedLabel
        press(.select, wait: 4)
        XCTAssertTrue(app.buttons["playButton"].hasFocus)
        press(.menu, wait: 2)
        XCTAssertEqual(focusedLabel, title, "La grille a gardé sa place")
        press(.menu, wait: 2)
        XCTAssertEqual(focusedLabel, "Films")
        press(.menu, wait: 2)
        XCTAssertEqual(focusedLabel, "Accueil")
        assertInApp("Retour depuis un autre onglet")
    }

    // MARK: - Aides

    private func press(_ button: XCUIRemote.Button, wait: TimeInterval = 1) {
        remote.press(button)
        Thread.sleep(forTimeInterval: wait)
    }

    private var focusedLabel: String {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch.label
    }

    private func assertInApp(_ step: String) {
        XCTAssertEqual(app.state, .runningForeground, "\(step) ne doit pas quitter l'app")
    }
}
