// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

@testable import AnkiIOS
import Foundation
import XCTest

final class StatisticsCalendarLayoutTests: XCTestCase {
    func testEntireYearFitsAtPhoneAndTabletWidths() {
        let widths: [CGFloat] = [240, 280, 320, 390, 568, 744, 920]
        let gutters: [CGFloat] = [13, 19, 32]
        for weekCount in 52...54 {
            for width in widths {
                for gutter in gutters {
                    let layout = StatisticsCalendarLayout(width: width, weekCount: weekCount, gutter: gutter)
                    let used = layout.gutter + CGFloat(layout.columns) * layout.cell
                        + CGFloat(layout.columns - 1) * layout.gap
                    XCTAssertEqual(layout.columns, weekCount)
                    XCTAssertGreaterThan(layout.cell, 0)
                    XCTAssertLessThanOrEqual(used, width + 0.001)
                    XCTAssertEqual(layout.gap / layout.cell, 0.18, accuracy: 0.001)
                }
            }
        }
    }

    func testCellsScaleOnPhoneAndStopGrowingOnWideDisplays() {
        let narrow = StatisticsCalendarLayout(width: 290, weekCount: 53, gutter: 19)
        let phone = StatisticsCalendarLayout(width: 390, weekCount: 53, gutter: 19)
        let tablet = StatisticsCalendarLayout(width: 744, weekCount: 53, gutter: 19)
        let desktop = StatisticsCalendarLayout(width: 1200, weekCount: 53, gutter: 19)
        XCTAssertLessThan(narrow.cell, phone.cell)
        XCTAssertLessThan(phone.cell, tablet.cell)
        XCTAssertEqual(tablet.cell, desktop.cell)
    }

    func testEmptyAndUnmeasuredCalendarsHaveNoColumns() {
        XCTAssertEqual(StatisticsCalendarLayout(width: 320, weekCount: 0, gutter: 19).columns, 0)
        XCTAssertEqual(StatisticsCalendarLayout(width: 0, weekCount: 53, gutter: 19).columns, 0)
    }
}
