"""The shared examples of spec/, without any database."""

import datetime
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "server" / "src"))
import handler

TODAY = datetime.date(2027, 1, 6)
ENV = {"APPS": "demo,other-demo", "KEEP_DAYS": "427", "MAX_BATCHES_PER_DAY": "5"}


def example(name: str) -> dict:
    return json.loads((ROOT / "spec" / f"{name}.json").read_text("utf-8"))


@mock.patch.dict(os.environ, ENV)
class FormatTests(unittest.TestCase):
    def test_valid_examples_are_accepted(self):
        paths = sorted((ROOT / "spec" / "valid").glob("*.json"))
        self.assertGreater(len(paths), 3)
        for path in paths:
            with self.subTest(path.stem):
                sent = json.loads(path.read_text("utf-8"))
                kept = handler.parse(sent, TODAY)
                self.assertEqual({k: kept.get(k) for k in sent if k != "v"}, {k: v for k, v in sent.items() if k != "v"})

    def test_invalid_examples_are_refused(self):
        paths = sorted((ROOT / "spec" / "invalid").glob("*.json"))
        self.assertGreater(len(paths), 20)
        for path in paths:
            with self.subTest(path.stem), self.assertRaises(handler.Refused) as caught:
                handler.parse(json.loads(path.read_text("utf-8")), TODAY)
            self.assertEqual(caught.exception.status, 400)

    def test_unknown_fields_are_never_kept(self):
        sent = example("valid/ios-session")
        sent["note"] = sent["context"]["owner"] = sent["events"][0]["place"] = "Paris"
        self.assertNotIn("Paris", str(handler.parse(sent, TODAY)))

    def test_wrong_clock(self):
        sent = example("valid/ios-session")
        for today, accepted in (("2027-01-04", True), ("2027-01-03", False), ("2027-02-06", True), ("2027-02-07", False)):
            with self.subTest(today):
                if accepted:
                    handler.parse(sent, datetime.date.fromisoformat(today))
                else:
                    with self.assertRaises(handler.Refused):
                        handler.parse(sent, datetime.date.fromisoformat(today))

    def test_bodies_that_are_not_batches(self):
        for raw, status in (("not json", 400), ("[]", 400), ("", 400), ("[" * 60_000, 400), (" " * 70_000, 413)):
            with self.subTest(raw[:10]):
                self.assertEqual(handler.handler({"rawPath": "/v1/batch", "body": raw}, None)["statusCode"], status)

    def test_expired_months(self):
        months = handler._expired_months(datetime.date(2027, 1, 6))
        self.assertEqual(months[-1], "days_2025-10")
        self.assertNotIn("days_2025-11", months)
        self.assertGreaterEqual(len(months), 14)


if __name__ == "__main__":
    unittest.main()
