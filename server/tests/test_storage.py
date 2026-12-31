"""Against a real DynamoDB engine: DynamoDB Local, never AWS. Skipped unless DYNAMODB_ENDPOINT is set.

    server/local.sh test
"""

import datetime
import json
import os
import unittest
import uuid
from unittest import mock

from test_format import ENV, example, handler
import report

ENDPOINT = os.environ.get("DYNAMODB_ENDPOINT")


@unittest.skipUnless(ENDPOINT, "DYNAMODB_ENDPOINT is not set")
class StorageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import boto3

        assert ENDPOINT.startswith(("http://localhost:", "http://127.0.0.1:")), "local only"
        cls.database = boto3.resource("dynamodb", endpoint_url=ENDPOINT, region_name="eu-west-1",
                                      aws_access_key_id="local", aws_secret_access_key="local")

    def setUp(self):
        self.table = self.database.create_table(
            TableName=f"test-{uuid.uuid4()}", BillingMode="PAY_PER_REQUEST",
            AttributeDefinitions=[{"AttributeName": n, "AttributeType": "S"} for n in ("pk", "sk")],
            KeySchema=[{"AttributeName": "pk", "KeyType": "HASH"}, {"AttributeName": "sk", "KeyType": "RANGE"}])
        self.addCleanup(self.table.delete)
        for patch in (mock.patch.dict(os.environ, ENV), mock.patch.object(handler, "table", lambda: self.table),
                      mock.patch.object(report, "table", lambda: self.table)):
            patch.start()
            self.addCleanup(patch.stop)
        self.today = datetime.datetime.now(datetime.timezone.utc).date()

    def batch(self, days_ago=0, **changes):
        day = self.today - datetime.timedelta(days=days_ago)
        time = int(datetime.datetime(day.year, day.month, day.day, 12, tzinfo=datetime.timezone.utc).timestamp())
        sent = example("valid/ios-session") | {"batch": str(uuid.uuid4()), "day": day.isoformat(), "utcOffset": 0}
        for event in sent["events"]:
            event["time"] = time
        return sent | changes

    def send(self, body, path="/v1/batch"):
        with self.assertNoLogs(level="ERROR"):
            return handler.handler({"rawPath": path, "body": json.dumps(body)}, None)["statusCode"]

    def items(self, prefix):
        return [i for i in self.table.scan(ConsistentRead=True)["Items"] if i["pk"].startswith(prefix)]

    def test_batch_and_user(self):
        sent = self.batch()
        self.assertEqual(self.send(sent), 200)
        [stored] = self.items("E#")
        self.assertEqual(stored["pk"], f"E#demo#{sent['day']}")
        self.assertEqual(stored["sk"], f"{sent['install']}#{sent['batch']}")
        self.assertEqual(stored["events"], sent["events"])
        [user] = self.items("U#")
        self.assertEqual(user["first"], sent["day"])
        self.assertEqual(user[f"days_{sent['day'][:7]}"], {int(sent["day"][8:])})
        self.assertEqual(user[f"install_{sent['install']}"]["model"], "iPhone18,1")
        self.assertEqual(user["country"], "BE")
        year = 427 * 86_400
        noon = sent["events"][0]["time"]
        self.assertEqual(stored["ttl"], noon - 43_200 + year)

    def test_same_batch_twice_is_stored_once(self):
        sent = self.batch()
        self.assertEqual([self.send(sent), self.send(sent)], [200, 200])
        self.assertEqual(len(self.items("E#")), 1)

    def test_next_batch_of_the_day_leaves_the_user_alone(self):
        self.send(self.batch())
        before = self.items("U#")
        later = self.batch()
        del later["firstOfDay"]
        self.assertEqual(self.send(later), 200)
        self.assertEqual(self.items("U#"), before)
        self.assertEqual(len(self.items("E#")), 2)

    def test_two_devices_are_one_user(self):
        self.send(self.batch(days_ago=2))
        tablet = self.batch(install=str(uuid.uuid4()))
        tablet["context"] |= {"device": "ipad", "model": "iPad17,4"}
        self.send(tablet)
        [user] = self.items("U#")
        self.assertEqual({v["device"] for k, v in user.items() if k.startswith("install_")}, {"iphone", "ipad"})
        self.assertEqual(sum(len(v) for k, v in user.items() if k.startswith("days_")), 2)
        self.assertEqual(user["first"], self.batch(days_ago=2)["day"])

    def test_old_months_are_removed(self):
        self.send(self.batch())
        [user] = self.items("U#")
        old = self.today - datetime.timedelta(days=470)
        self.table.put_item(Item=user | {f"days_{old.isoformat()[:7]}": {1}})
        self.send(self.batch())
        [user] = self.items("U#")
        self.assertEqual([k for k in user if k.startswith("days_")], [f"days_{self.today.isoformat()[:7]}"])

    def test_merge(self):
        old, new = self.batch(days_ago=1), str(uuid.uuid4())
        self.send(old)
        self.assertEqual(self.send(self.batch(user=new, previousUser=old["user"])), 200)
        users = {u["sk"]: u for u in self.items("U#")}
        self.assertEqual(users[old["user"]]["into"], new)
        self.assertEqual(users[new]["merged"], {old["user"]})

    def test_daily_limit(self):
        self.assertEqual([self.send(self.batch()) for _ in range(6)], [200] * 5 + [429])
        self.assertEqual(self.send(self.batch(app="other-demo")), 200)

    def test_erase(self):
        old, new, someone_else = self.batch(days_ago=3), str(uuid.uuid4()), self.batch(user=str(uuid.uuid4()), install=str(uuid.uuid4()))
        self.send(old)
        self.send(self.batch(user=new, previousUser=old["user"]))
        # Sent after the merge for a day known only under the old identifier.
        late = self.batch(days_ago=3, user=new)
        del late["firstOfDay"]
        self.send(late)
        self.send(someone_else)
        self.assertEqual(self.send({"v": 1, "app": "demo", "user": new}, "/v1/erase"), 200)
        self.assertEqual([i["user"] for i in self.items("E#")], [someone_else["user"]])
        for user in self.items("U#"):
            if user["sk"] != someone_else["user"]:
                self.assertEqual(set(user), {"pk", "sk", "erased", "ttl"})
        # A device that was offline cannot bring the user back, with either identifier.
        with mock.patch.dict(os.environ, {"MAX_BATCHES_PER_DAY": "100"}):
            self.assertEqual(self.send(self.batch(user=new)), 410)
            self.assertEqual(self.send(late), 410)
            self.assertEqual(self.send(old), 410)
        self.assertEqual(self.send({"v": 1, "app": "demo", "user": new}, "/v1/erase"), 200)

    def test_report_of_what_was_stored(self):
        self.send(self.batch(days_ago=2))
        self.send(self.batch())
        for view, expected in {"today": {"visits": 1, "seconds": 125}, "return": {"new": 1}, "time": {"visits": 1, "activeDays": 2.0},
                               "features": {"users": 1}}.items():
            with self.assertNoLogs(level="ERROR"):
                answer = report.handler({"rawPath": "/v1/report", "queryStringParameters": {"view": view}}, None)
            data = json.loads(answer["body"])["data"]
            data |= data.get("today", {})
            self.assertEqual({name: data[name] for name in expected}, expected)

    def test_erase_of_an_unknown_user_writes_nothing(self):
        self.assertEqual(self.send({"v": 1, "app": "demo", "user": str(uuid.uuid4())}, "/v1/erase"), 200)
        self.assertEqual(self.table.scan()["Items"], [])

    def test_erase_refuses_anything_else(self):
        for body in ({}, {"v": 1, "app": "demo"}, {"v": 1, "app": "x", "user": str(uuid.uuid4())}, {"v": 1, "app": "demo", "user": "all"}):
            self.assertEqual(self.send(body, "/v1/erase"), 400)
        self.assertEqual(self.items("U#"), [])
