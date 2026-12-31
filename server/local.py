"""The server on this computer, for development: DynamoDB Local instead of AWS. Started by server/local.sh.

The page has no sign-in here: it answers this computer only.
"""

import datetime
import http.server
import json
import os
import sys
import urllib.parse
from pathlib import Path

import boto3

sys.path.insert(0, str(Path(__file__).resolve().parent / "src"))
import handler
import report

os.environ |= {"APPS": os.environ.get("APPS", "demo"), "KEEP_DAYS": "427", "MAX_BATCHES_PER_DAY": "50000"}
table = boto3.resource("dynamodb", endpoint_url=os.environ["DYNAMODB_ENDPOINT"], region_name="eu-west-1",
                       aws_access_key_id="local", aws_secret_access_key="local").create_table(
    TableName="ownappanalytics", BillingMode="PAY_PER_REQUEST",
    AttributeDefinitions=[{"AttributeName": n, "AttributeType": "S"} for n in ("pk", "sk")],
    KeySchema=[{"AttributeName": "pk", "KeyType": "HASH"}, {"AttributeName": "sk", "KeyType": "RANGE"}])
handler.table = report.table = lambda: table
invented = "invent" in sys.argv
if invented:
    import invent

    print("Inventing users...", flush=True)
    today = datetime.datetime.now(datetime.timezone.utc).date()
    os.environ["MAX_BATCHES_PER_DAY"] = "1000000"
    print(invent.fill(os.environ["APPS"].split(",")[0], today), "batches", flush=True)


class Local(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode("utf-8", "replace")
        answer = handler.handler({"rawPath": self.path, "body": body}, None)
        print(self.path, answer["statusCode"], body, flush=True)
        self.answer(answer)

    def do_GET(self):
        url = urllib.parse.urlsplit(self.path)
        if self.client_address[0] != "127.0.0.1":
            return self.answer({"statusCode": 403, "body": "", "headers": {}})
        answer = report.handler({"rawPath": url.path, "queryStringParameters": dict(urllib.parse.parse_qsl(url.query))}, None)
        if invented and url.path == "/v1/report":
            answer["body"] = json.dumps(json.loads(answer["body"]) | {"invented": True})
        self.answer(answer)

    def answer(self, answer):
        payload = answer["body"].encode()
        self.send_response(answer["statusCode"])
        for name, value in answer["headers"].items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *arguments):
        pass


address = (os.environ.get("HOST", "127.0.0.1"), int(os.environ.get("PORT", "8080")))
print("http://%s:%d" % address, flush=True)
http.server.ThreadingHTTPServer(address, Local).serve_forever()
