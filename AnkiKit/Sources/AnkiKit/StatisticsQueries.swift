// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html

/// Read-only additions to Graphs. Identifiers come from typed deck RPCs.
/// Time cutoffs use the pinned Graphs convention of 86,400-second offsets
/// from the next scheduler rollover. Hourly analysis uses local wall time.
struct StatisticsQueries {
    let ids: [Int64]?
    let nextDay: Int64
    let today: UInt32

    private var scope: String {
        guard let ids else { return "1" }
        let list = ids.map(String.init).joined(separator: ",")
        return "(c.did IN (\(list)) OR c.odid IN (\(list)))"
    }

    private var logs: String {
        guard ids != nil else { return "revlog r" }
        return "revlog r JOIN cards c ON c.id = r.cid AND \(scope)"
    }

    private var end: Int64 { nextDay * 1000 }
    private var day: Int64 { 86_400_000 }
    private func start(_ days: Int) -> Int64 { end - Int64(days) * day }
    private var studyDay: String { "((\(end) - 1 - r.id) / \(day))" }

    var scopeCounts: String {
        if ids == nil { return "SELECT COUNT(*) FROM notes" }
        return "SELECT COUNT(DISTINCT c.nid) FROM cards c WHERE \(scope)"
    }

    var homeDecks: String {
        "SELECT DISTINCT COALESCE(NULLIF(c.odid, 0), c.did) FROM cards c WHERE \(scope)"
    }

    var uniqueToday: String {
        """
        SELECT COUNT(DISTINCT r.cid) FROM \(logs)
        WHERE r.id >= \(start(1)) AND r.id < \(end) AND r.type BETWEEN 0 AND 3
        """
    }

    var introductions: String {
        // Use the first recorded answer that affects scheduling. A first
        // review log from a previously studied card does not prove introduction.
        """
        WITH first AS (
            SELECT r.cid, MIN(r.id) AS id
            FROM \(logs)
            WHERE r.id < \(end) AND r.ease BETWEEN 1 AND 4 AND r.type BETWEEN 0 AND 3
              AND (r.type != 3 OR r.factor != 0)
            GROUP BY r.cid
        )
        SELECT -\(studyDay), COUNT(*) FROM first JOIN revlog r ON r.id = first.id
        WHERE r.type = 0 GROUP BY 1
        """
    }

    var hourly: String {
        // Localtime uses the offset applicable at each event, including DST.
        // Match upstream Hourly Breakdown's exclusion of filtered reviews.
        """
        SELECT CASE WHEN r.id >= \(start(30)) THEN 0
                    WHEN r.id >= \(start(90)) THEN 1
                    WHEN r.id >= \(start(365)) THEN 2 ELSE 3 END,
               CAST(strftime('%H', r.id / 1000, 'unixepoch', 'localtime') AS INTEGER),
               COUNT(*), SUM(r.ease > 1), SUM(r.time)
        FROM \(logs)
        WHERE r.id < \(end) AND r.id >= 0 AND r.type BETWEEN 0 AND 2
          AND r.ease BETWEEN 1 AND 4
        GROUP BY 1, 2
        """
    }

    private func firstRetention(from: String, days: Int) -> String {
        // Eligibility and 21-day threshold from the pinned retention graph.
        // Group before rating so an Again followed by Good stays a failure.
        """
        SELECT MIN(r.id) AS id, \(studyDay) AS age
        FROM \(from)
        WHERE r.id >= \(start(days)) AND r.id < \(end)
          AND r.ease BETWEEN 1 AND 4 AND r.type BETWEEN 0 AND 3
          AND (r.type != 3 OR r.factor != 0)
          AND (r.type = 1 OR r.lastIvl <= -86400 OR r.lastIvl >= 1)
        GROUP BY r.cid, age
        """
    }

    var retention: String {
        """
        WITH first AS (\(firstRetention(from: logs, days: 365))),
             periods(i, low, high) AS (VALUES (0,0,0),(1,1,1),(2,0,6),(3,0,29),(4,0,364))
        SELECT p.i, r.lastIvl >= 21, COUNT(*), SUM(r.ease > 1)
        FROM first JOIN revlog r ON r.id = first.id
        JOIN periods p ON first.age BETWEEN p.low AND p.high
        GROUP BY 1, 2
        """
    }

    var deckCards: String {
        // Forecast classification from Graphs::future_due, by current deck.
        """
        WITH cards_by_day AS (
            SELECT did, nid, type, queue, ivl,
                   CASE WHEN odid != 0 THEN odue ELSE due END AS scheduled
            FROM cards
        ), offsets AS (
            SELECT *, CASE WHEN scheduled > 1000000000 THEN (scheduled - \(nextDay)) / 86400
                           ELSE scheduled - \(today) END AS offset
            FROM cards_by_day
        )
        SELECT did, COUNT(DISTINCT nid), COUNT(*),
               SUM(type = 0 AND queue >= 0),
               SUM(type = 2 AND ivl >= 21 AND queue >= 0),
               SUM(type != 0 AND queue >= 0 AND offset < 0),
               SUM(type != 0 AND queue != -1 AND offset BETWEEN 1 AND 30)
        FROM offsets GROUP BY did
        """
    }

    var deckAnswers: String {
        """
        SELECT c.did, COUNT(*), SUM(r.ease > 1), SUM(r.time)
        FROM revlog r JOIN cards c ON c.id = r.cid
        WHERE r.id >= \(start(30)) AND r.id < \(end) AND r.type BETWEEN 0 AND 3
        GROUP BY c.did
        """
    }

    var deckRetention: String {
        """
        WITH first AS (\(firstRetention(from: "revlog r JOIN cards c ON c.id = r.cid", days: 30)))
        SELECT c.did, COUNT(*), SUM(r.ease > 1)
        FROM first JOIN revlog r ON r.id = first.id JOIN cards c ON c.id = r.cid
        GROUP BY c.did
        """
    }

    func deckRetrievability(now: Int64) -> String {
        // Registered by the pinned backend for its browser. AVG ignores cards
        // without memory states. Use original due dates for filtered cards.
        """
        SELECT did, CAST(ROUND(AVG(recall) * 1000000) AS INTEGER)
        FROM (
            SELECT did, extract_fsrs_retrievability(data, CASE WHEN odid != 0 THEN odue ELSE due END,
                                                    ivl, \(today), \(nextDay), \(now)) AS recall
            FROM cards
        )
        WHERE recall BETWEEN 0 AND 1 GROUP BY did
        """
    }
}
