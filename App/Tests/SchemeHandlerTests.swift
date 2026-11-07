// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

@testable import AnkiIOS
import XCTest

final class SchemeHandlerTests: XCTestCase {
    func testRangeParsing() {
        XCTAssertEqual(AnkiSchemeHandler.parseRange("bytes=0-99", length: 1000).map { [$0.0, $0.1] }, [0, 99])
        XCTAssertEqual(AnkiSchemeHandler.parseRange("bytes=500-", length: 1000).map { [$0.0, $0.1] }, [500, 999])
        XCTAssertEqual(AnkiSchemeHandler.parseRange("bytes=0-5000", length: 1000).map { [$0.0, $0.1] }, [0, 999])
        XCTAssertNil(AnkiSchemeHandler.parseRange("bytes=900-100", length: 1000))
        XCTAssertNil(AnkiSchemeHandler.parseRange("items=0-1", length: 1000))
    }
}
