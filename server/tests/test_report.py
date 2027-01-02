"""The numbers of the page, on small groups counted by hand. No database."""

import datetime
import json
import os
import unittest
from unittest import mock

from test_format import ENV
import report

NOW = int(datetime.datetime(2027, 3, 31, 12, tzinfo=datetime.timezone.utc).timestamp())
TODAY = datetime.date(2027, 3, 31)


def day(ago):
    return TODAY - datetime.timedelta(days=ago)


def user(name, first, *ages, device="iphone", channel="appstore", **more):
    """A record: active on its first day, `first` days ago, and at each age in days."""
    record = {"sk": name, "first": day(first).isoformat(), "channel": channel, "country": "BE",
              "install_1": {"device": device, "version": "1.0 (1)", "model": "iPhone18,1"}}
    for age in (0, *ages):
        active = day(first - age)
        record.setdefault(f"days_{active:%Y-%m}", set()).add(active.day)
    return record | more


def batch(name, ago, *events, device="iphone", channel="appstore", country="BE", offset=0):
    """Events are (hour, session, name, seconds, params)."""
    midnight = int(datetime.datetime.combine(day(ago), datetime.time(), datetime.timezone.utc).timestamp())
    return {"pk": f"E#demo#{day(ago)}", "user": name, "utcOffset": offset,
            "context": {"device": device, "channel": channel, "country": country, "version": "1.0 (1)", "model": "iPhone18,1"},
            "events": [{"time": midnight + hour * 3600 - offset * 60, "session": session, "name": event, "seconds": seconds,
                        "params": params} for hour, session, event, seconds, params in events]}


def view(name="a", hour=9, session="s", seconds=60):
    return hour, session, "screen_view", seconds, {"screen_name": name}


class ReportTests(unittest.TestCase):
    def ask(self, records=(), batches=(), **query):
        def read(app, days, now):
            wanted = {f"E#{app}#{d}" for d in days}
            return [b | {"day": b["pk"][-10:]} for b in batches if b["pk"] in wanted]

        with (mock.patch.dict(os.environ, ENV), mock.patch.object(report, "read_users", lambda app, now: list(records)),
              mock.patch.object(report, "read_batches", read)):
            return report.report({"app": "demo"} | query, NOW, ["demo"])

    def test_today_compares_with_yesterday_at_the_same_time(self):
        data = self.ask([user("a", 1, 1), user("b", 0)], [
            batch("a", 0, view(seconds=100)), batch("b", 0, view(hour=11, seconds=20)),
            batch("a", 1, view(seconds=30), view(hour=20, session="t", seconds=500))])["data"]
        self.assertEqual(data["today"], {"users": 2, "visits": 2, "seconds": 120, "new": 1})
        self.assertEqual(data["yesterday"], {"users": 1, "visits": 1, "seconds": 30, "new": 1})
        self.assertEqual((data["hours"][9], data["hours"][11], sum(data["hours"])), (1, 1, 2))
        self.assertEqual([d["users"] for d in data["days"]][-3:], [0, 1, 2])

    def test_return(self):
        # Seen again after 1 day, 5 days, 20 days, never; and one too recent to tell.
        records = [user("a", 40, 1), user("b", 40, 5), user("c", 40, 20), user("d", 40), user("e", 0)]
        data = self.ask(records, view="return", days="90")["data"]
        self.assertEqual(data["new"], 5)
        self.assertEqual(data["within"], [{"days": 1, "returned": 1, "of": 4}, {"days": 7, "returned": 2, "of": 4},
                                          {"days": 30, "returned": 3, "of": 4}])
        # Age 20 is in the third week, 14 to 20 days after the first visit.
        self.assertEqual(data["weeks"][0]["after"][:3],
                         [{"returned": 0, "of": 4}, {"returned": 1, "of": 4}, {"returned": 0, "of": 4}])
        self.assertEqual(data["weeks"][-1]["after"][0], {"returned": 0, "of": 0})

    def test_merged_identifiers_are_one_person(self):
        records = [user("old", 10, 1, into="new", device="ipad"), user("new", 2, 1, merged={"old"})]
        batches = [batch("old", 1, view(), device="ipad"), batch("new", 1, view())]
        data = self.ask(records, batches, view="time")["data"]
        self.assertEqual((data["users"], data["activeDays"]), (1, 1.0))
        self.assertEqual(data["devices"], [{"kinds": ["ipad", "iphone"], "users": 1}])
        self.assertEqual(self.ask(records, view="return")["data"]["new"], 1)

    def test_time(self):
        data = self.ask([], [
            batch("a", 0, view(seconds=60), view(seconds=60)), batch("a", 1, view(session="t", seconds=600)),
            # 23:00 for the user, already the next day in UTC.
            batch("b", 7, view(hour=23, seconds=30), offset=-120)], view="time")["data"]
        self.assertEqual((data["users"], data["visits"], data["medianVisit"], data["secondsPerActiveDay"]), (2, 3, 120, 250))
        self.assertEqual([f["users"] for f in data["frequency"]], [1, 1, 0, 0, 0])
        self.assertEqual((data["grid"][2][9], data["grid"][1][9], data["grid"][2][23]), (120, 600, 30))

    def test_features(self):
        share = (9, "s", "share", 0, {"format": "gpx"})
        data = self.ask([], [
            batch("a", 0, view("map"), view("list"), share, share),
            batch("b", 0, view("map"), (9, "s", "user_engagement", 15, {"screen_name": "map"}))], view="features")["data"]
        self.assertEqual(data["screens"], [{"name": "map", "users": 2, "views": 2, "seconds": 135},
                                           {"name": "list", "users": 1, "views": 1, "seconds": 60}])
        self.assertEqual(data["events"], [{"name": "share", "users": 1, "count": 2, "params": [
            {"name": "format", "values": [{"name": "gpx", "users": 1, "count": 2}]}]}])

    def test_every_group_has_its_name(self):
        batches = [batch(f"u{n}", 0, view()) for n in range(6)] + [batch("x", 0, view(), country="LU")]
        answer = self.ask([], batches, view="time")
        self.assertEqual(answer["data"]["countries"], [{"name": "BE", "users": 6}, {"name": "LU", "users": 1}])
        self.assertEqual(self.ask([], batches, view="time", country="LU")["data"]["users"], 1)

    def test_groups_after_the_eighth_are_together(self):
        batches = [batch(f"u{n}", 0, view(), country=f"C{n}") for n in range(10)]
        countries = self.ask([], batches, view="time")["data"]["countries"]
        self.assertEqual(len(countries), 9)
        self.assertEqual(countries[-1], {"name": None, "users": 2})

    def test_erased_users_are_not_counted(self):
        self.assertEqual(self.ask([{"sk": "a", "erased": True}], view="return")["data"]["new"], 0)

    def test_answers_nothing_else(self):
        for query in ({"view": "users"}, {"days": "400"}, {"days": "x"}, {"utcOffset": "9999"}):
            with self.assertRaises(report.Refused):
                self.ask(**query)

    def test_an_account_sees_its_apps_only(self):
        def ask(groups, **query):
            claims = {"cognito:groups": groups} if groups else {}
            return report.handler({"rawPath": "/v1/report", "queryStringParameters": query,
                                   "requestContext": {"authorizer": {"jwt": {"claims": claims}}}}, None)
        with mock.patch.dict(os.environ, {"APPS": "one,two,three", "SIGN_IN_URL": "https://sign-in"}), \
                mock.patch.object(report, "read_batches", return_value=[]), mock.patch.object(report, "read_users", return_value=[]):
            for groups, apps in {"[all]": ["one", "two", "three"], "[two]": ["two"], "[three one other]": ["one", "three"]}.items():
                answer = json.loads(ask(groups)["body"])
                self.assertEqual((answer["apps"], answer["app"]), (apps, apps[0]))
            # No group, a group that is not an app, another app than its own.
            for groups, app in ((None, "one"), ("[other]", "one"), ("[two]", "one"), ("[one-more]", "one")):
                self.assertEqual(ask(groups, app=app)["statusCode"], 403)
                self.assertNotIn("apps", ask(groups, app=app)["body"])

    def test_page_files(self):
        for path in (*report.FILES, "/config.json"):
            self.assertEqual(report.handler({"rawPath": path}, None)["statusCode"], 200)
        for path in ("/handler.py", "/../handler.py", "/web/page.js"):
            self.assertEqual(report.handler({"rawPath": path}, None)["statusCode"], 404)
