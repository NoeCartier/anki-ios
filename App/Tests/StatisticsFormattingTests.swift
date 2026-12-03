// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

@testable import AnkiIOS
import Foundation
import XCTest

final class StatisticsFormattingTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")

    func testStudyDurationUsesHoursMinutesAndSeconds() {
        let duration = StatisticsFormat.duration(555_180, locale: locale)
        XCTAssertEqual(duration.filter { !$0.isWhitespace && $0 != "," }, "9m15s")
    }

    func testShortAnswerDurationKeepsFractionalSeconds() {
        let duration = StatisticsFormat.answerDuration(1_251, locale: locale)
        XCTAssertEqual(duration.filter { !$0.isWhitespace }, "1.3s")
    }
}
