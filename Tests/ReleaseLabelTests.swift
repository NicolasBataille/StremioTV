import XCTest
@testable import StremioTV

/// Mots employés pour les dates de sortie et les durées.
final class ReleaseLabelTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        calendar.locale = Locale(identifier: "fr_FR")
        return calendar
    }()
    private let now = DateParsing.date(from: "2027-01-01T12:00:00.000Z")!

    private func label(_ iso: String) -> String {
        ReleaseLabel.date(DateParsing.date(from: iso)!, now: now, calendar: calendar)
    }
    private func availability(_ iso: String) -> String {
        ReleaseLabel.availability(DateParsing.date(from: iso)!, now: now, calendar: calendar)
    }
    private func countdown(_ iso: String) -> String? {
        ReleaseLabel.countdown(DateParsing.date(from: iso)!, now: now, calendar: calendar)
    }

    func testDates() {
        XCTAssertEqual(label("2027-01-01T20:00:00.000Z"), "Aujourd’hui à 21:00")
        XCTAssertEqual(label("2027-01-02T08:00:00.000Z"), "Demain")
        XCTAssertEqual(label("2027-01-04T08:00:00.000Z"), "Lundi 4 janvier")
        XCTAssertEqual(label("2027-02-22T08:00:00.000Z"), "22 février")
        XCTAssertEqual(label("2028-02-22T08:00:00.000Z"), "22 février 2028")
    }

    func testDayFollowsTheDeviceTimeZone() {
        // 23 h 30 UTC le 1er janvier : déjà le 2 à Paris.
        XCTAssertEqual(label("2027-01-01T23:30:00.000Z"), "Demain")
    }

    func testAvailabilityIsASentence() {
        XCTAssertEqual(availability("2027-01-02T08:00:00.000Z"), "Disponible demain")
        XCTAssertEqual(availability("2027-01-04T08:00:00.000Z"), "Disponible le lundi 4 janvier")
    }

    func testCountdown() {
        XCTAssertNil(countdown("2027-01-02T08:00:00.000Z"), "« Demain » se suffit")
        XCTAssertEqual(countdown("2027-01-04T08:00:00.000Z"), "dans 3 jours")
        XCTAssertNil(countdown("2027-06-01T08:00:00.000Z"))
    }

    func testDurations() {
        XCTAssertEqual(DurationLabel.runtime("142 min"), "2 h 22")
        XCTAssertEqual(DurationLabel.runtime("45 min"), "45 min")
        XCTAssertEqual(DurationLabel.remaining(offset: 120_000, duration: 600_000), "8 min restantes")
        XCTAssertNil(DurationLabel.remaining(offset: 0, duration: 600_000))
    }
}
