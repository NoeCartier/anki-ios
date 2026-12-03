#!/usr/bin/env python3
"""Exercise the production supplemental queries with SQLite on Linux."""
from datetime import datetime, timezone
from pathlib import Path
import os
import re
import sqlite3
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "AnkiKit/Sources/AnkiKit/StatisticsQueries.swift").read_text()
DAY = 86400
NEXT = int(datetime(2025, 3, 10, 8, tzinfo=timezone.utc).timestamp())
TODAY = 100


def query(name, ids=None):
    """Expand the small fixed set of Swift interpolations used by the queries."""
    pattern = rf"(?:var |func ){name}\b[^\n]*\n"
    position = re.search(pattern, SOURCE).end()
    tail = SOURCE[position:]
    if name in ("scopeCounts", "homeDecks"):
        sql = re.findall(r'"([^"]+)"', tail.split("}", 1)[0] if name == "homeDecks"
                         else tail.split("\n    }", 1)[0])[-1]
    else:
        sql = tail.split('"""', 2)[1]
    scope = "1" if ids is None else (
        f"(c.did IN ({','.join(map(str, ids))}) OR c.odid IN ({','.join(map(str, ids))}))"
    )
    logs = "revlog r" if ids is None else f"revlog r JOIN cards c ON c.id = r.cid AND {scope}"
    retention = r'\\\(firstRetention\(from: (logs|"[^"]+"), days: (\d+)\)\)'

    def retain(match):
        source, days = match.groups()
        table = logs if source == "logs" else source.strip('"')
        position = re.search(r"func firstRetention\b[^\n]*\n", SOURCE).end()
        return SOURCE[position:].split('"""', 2)[1].replace(r"\(from)", table).replace(
            r"\(start(days))", str((NEXT - DAY * int(days)) * 1000)
        )

    sql = re.sub(retention, retain, sql)
    sql = re.sub(r"\\\(start\((\d+)\)\)", lambda m: str((NEXT - DAY * int(m[1])) * 1000), sql)
    for key, value in {
        "scope": scope, "logs": logs, "end": NEXT * 1000, "today": TODAY, "nextDay": NEXT,
        "studyDay": f"(({NEXT * 1000} - 1 - r.id) / {DAY * 1000})", "now": NEXT - 2
    }.items():
        sql = sql.replace(f"\\({key})", str(value))
    if r"\(" in sql:
        raise AssertionError(f"Unexpanded interpolation in {name}")
    return sql


class StatisticsSQL(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript((ROOT / "anki/rslib/src/storage/schema11.sql").read_text())

    def card(self, cid, nid, did, kind=0, queue=0, due=0, interval=0, odid=0, odue=0):
        self.db.execute(
            "INSERT INTO cards VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (cid, nid, did, 0, 0, 0, kind, queue, due, interval, 2500, 0, 0, 0, odue, odid, 0, ""),
        )

    def log(self, cid, stamp, ease=3, kind=1, interval=28, factor=2500, duration=1400):
        self.db.execute(
            "INSERT INTO revlog VALUES (?,?,0,?,1,?,?,?,?)",
            (stamp, cid, ease, interval, factor, duration, kind),
        )

    def rows(self, name, ids=None):
        self.db.execute("PRAGMA query_only=ON")
        try:
            return self.db.execute(f"SELECT * FROM ({query(name, ids)})").fetchall()
        finally:
            self.db.execute("PRAGMA query_only=OFF")

    def test_empty(self):
        for name in ("hourly", "introductions", "retention", "deckAnswers", "deckCards", "deckRetention"):
            self.assertEqual(self.rows(name), [])
        self.assertEqual(self.rows("uniqueToday"), [(0,)])

    def test_note_and_deck_counts_and_forecast(self):
        self.card(1, 1, 11)
        self.card(2, 1, 12, 2, 2, 99, 30)
        self.card(3, 2, 12, 2, -1, 104, 20)
        self.card(4, 3, 12, 2, -2, 100, 25)
        self.card(5, 4, 13, 2, 2, 150, 25, odid=12, odue=101)
        self.card(6, 5, 12, 3, 3, 107, 22)
        self.assertEqual(self.rows("scopeCounts", [11]), [(1,)])
        self.assertEqual(self.rows("scopeCounts", [11, 12]), [(5,)])
        self.assertEqual(self.rows("homeDecks", [11, 12]), [(11,), (12,)])
        self.assertEqual(self.rows("deckCards"), [
            (11, 1, 1, 1, 0, 0, 0),
            (12, 4, 4, 0, 1, 1, 1),
            (13, 1, 1, 0, 1, 0, 1),
        ])

    def test_retention_and_rollover_and_first_introduction(self):
        start = (NEXT - DAY) * 1000
        self.card(1, 1, 11)
        self.card(2, 1, 12)
        self.card(3, 2, 11)
        self.log(1, start - 1)
        self.log(1, start, ease=1)
        self.log(1, start + 1)
        self.log(2, start + 2, kind=0, interval=-60)
        self.log(2, start + 3, kind=0, interval=-60)
        self.log(3, start + 4, kind=3, factor=0)
        self.log(3, start + 5, kind=2, interval=-86400)
        self.log(3, NEXT * 1000)
        self.log(123, start + 6, interval=5)  # deleted card
        self.assertEqual(self.rows("uniqueToday"), [(4,)])
        self.assertEqual(self.rows("uniqueToday", [11]), [(2,)])
        self.assertEqual(self.rows("introductions"), [(0, 1)])
        self.assertEqual(self.rows("retention", [11, 12]), [
            (0, 0, 1, 1), (0, 1, 1, 0), (1, 1, 1, 1),
            (2, 0, 1, 1), (2, 1, 2, 1), (3, 0, 1, 1), (3, 1, 2, 1),
            (4, 0, 1, 1), (4, 1, 2, 1),
        ])
        self.assertEqual(self.rows("deckAnswers"), [(11, 5, 4, 7000), (12, 2, 2, 2800)])
        self.assertEqual(self.rows("deckRetention"), [(11, 3, 2)])

    def test_hourly_dst_and_history_ranges(self):
        original = os.environ.get("TZ")
        try:
            for index, (month, day, hour) in enumerate([(1, 12, 16), (3, 9, 6), (3, 9, 7), (3, 9, 16)]):
                stamp = int(datetime(2025, month, day, hour, tzinfo=timezone.utc).timestamp()) * 1000
                self.log(1, stamp, ease=1 if index == 0 else 3)
            os.environ["TZ"] = "America/New_York"
            time.tzset()
            self.assertEqual(self.rows("hourly"), [
                (0, 1, 1, 1, 1400), (0, 3, 1, 1, 1400), (0, 12, 1, 1, 1400), (1, 11, 1, 0, 1400),
            ])
            os.environ["TZ"] = "Asia/Kathmandu"
            time.tzset()
            self.assertEqual(self.rows("hourly"), [
                (0, 11, 1, 1, 1400), (0, 12, 1, 1, 1400), (0, 21, 1, 1, 1400), (1, 21, 1, 0, 1400),
            ])
        finally:
            if original is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = original
            time.tzset()

    def test_deck_retrievability_ignores_absent_states(self):
        # The Rust backend owns the scalar function. Here exercise the SQL
        # grouping and NULL handling using known scalar results.
        self.db.create_function("extract_fsrs_retrievability", 6,
                                lambda data, *args: float(data) if data else None)
        self.card(1, 1, 11)
        self.card(2, 1, 11)
        self.card(3, 1, 11)
        self.card(4, 2, 12)
        self.db.execute("UPDATE cards SET data = '0.6' WHERE id = 1")
        self.db.execute("UPDATE cards SET data = '0.9' WHERE id = 2")
        self.assertEqual(self.rows("deckRetrievability"), [(11, 750000)])

    def test_large_history_returns_bounded_groups(self):
        start = (NEXT - DAY) * 1000
        self.card(1, 1, 11)
        self.db.executemany(
            "INSERT INTO revlog VALUES (?,1,0,3,1,29,2500,10,1)",
            ((start + i,) for i in range(100_000)),
        )
        self.assertEqual(self.rows("uniqueToday"), [(1,)])
        self.assertEqual(self.rows("deckAnswers"), [(11, 100_000, 100_000, 1_000_000)])
        self.assertEqual(self.rows("deckRetention"), [(11, 1, 1)])
        self.assertEqual(sum(row[2] for row in self.rows("hourly")), 100_000)


if __name__ == "__main__":
    unittest.main(verbosity=2)
