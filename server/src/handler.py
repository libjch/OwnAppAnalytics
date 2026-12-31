"""OwnAppAnalytics server: receives batches of events. The format is described in spec/README.md.

One DynamoDB table (pk, sk), three kinds of items:

    E#<app>#<day>   <install>#<batch>   one batch, as received
    U#<app>         <user>              one user: first day, active days, devices
    C#<app>         <day>               batches received that day, to bound the cost of a flood

IP addresses are neither stored nor logged.
"""

import base64
import datetime
import functools
import json
import logging
import os
import re
import time

logger = logging.getLogger()
logger.setLevel(logging.INFO)

MAX_BODY = 64_000
MAX_AGE_DAYS = 32
MAX_EVENTS = 100
MAX_PARAMS = 5
MAX_USER_PROPERTIES = 3
# An erased user is remembered longer than a device keeps unsent batches, so that a late one cannot bring it back.
ERASED_DAYS = 40

UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
NAME = re.compile(r"[a-z][a-z0-9_]{0,39}")
VALUE = re.compile(r"[^\x00-\x1f\x7f]{1,100}")
SESSION = re.compile(r"[0-9a-f]{8}")
DAY = re.compile(r"\d{4}-\d\d-\d\d")
CONTEXT = {
    "platform": re.compile(r"ios|android"),
    "device": re.compile(r"iphone|ipad|mac|vision|phone|tablet"),
    "model": re.compile(r"[A-Za-z0-9 ,._()+\-]{1,40}"),
    "os": re.compile(r"\d{1,3}(\.\d{1,3}){0,2}"),
    "version": re.compile(r"[0-9A-Za-z.\-]{1,20} \([0-9A-Za-z.\-]{1,20}\)"),
    "channel": re.compile(r"dev|testflight|appstore|play"),
    "language": re.compile(r"[a-z]{2,3}"),
    "country": re.compile(r"[A-Z]{2}|\d{3}"),
    "sdk": re.compile(r"\d{1,3}\.\d{1,3}\.\d{1,3}"),
}
OPTIONAL_CONTEXT = {"country"}


class Refused(Exception):
    def __init__(self, status: int, reason: str):
        super().__init__(reason)
        self.status, self.reason = status, reason


@functools.cache
def table():
    import boto3

    return boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


# MARK: Checks. Everything is checked before the first write; only what is checked is stored.


def _text(source: dict, name: str, pattern: re.Pattern) -> str:
    value = source.get(name)
    if not isinstance(value, str) or not pattern.fullmatch(value):
        raise Refused(400, f"{name} is invalid")
    return value


def _integer(source: dict, name: str, low: int, high: int) -> int:
    value = source.get(name)
    if type(value) is not int or not low <= value <= high:
        raise Refused(400, f"{name} is invalid")
    return value


def _pairs(source: dict, name: str, limit: int) -> dict[str, str]:
    pairs = source.get(name, {})
    if not isinstance(pairs, dict) or len(pairs) > limit:
        raise Refused(400, f"{name} is invalid")
    for key, value in pairs.items():
        if not NAME.fullmatch(key) or not isinstance(value, str) or not VALUE.fullmatch(value):
            raise Refused(400, f"{name} is invalid")
    return pairs


def _app(body: dict) -> str:
    if type(body.get("v")) is not int or body["v"] != 1:
        raise Refused(400, "v is invalid")
    app = body.get("app")
    if not isinstance(app, str) or app not in os.environ["APPS"].split(","):
        raise Refused(400, "app is unknown")
    return app


def _event(event, day: str, offset: int) -> dict:
    if not isinstance(event, dict):
        raise Refused(400, "events is invalid")
    result = {
        "name": _text(event, "name", NAME),
        "time": _integer(event, "time", 0, 2**40),
        "session": _text(event, "session", SESSION),
    }
    local = datetime.datetime.fromtimestamp(result["time"] + offset * 60, datetime.timezone.utc)
    if local.date().isoformat() != day:
        raise Refused(400, "time is not on this day")
    if "seconds" in event:
        result["seconds"] = _integer(event, "seconds", 0, 86_400)
    if params := _pairs(event, "params", MAX_PARAMS):
        result["params"] = params
    return result


def parse(body: dict, today: datetime.date) -> dict:
    """The batch, reduced to known and valid fields."""
    batch = {"app": _app(body)}
    for name in ("batch", "user", "install"):
        batch[name] = _text(body, name, UUID)
    day = _text(body, "day", DAY)
    try:
        age = (today - datetime.date.fromisoformat(day)).days
    except ValueError:
        raise Refused(400, "day is invalid") from None
    # Local days may be one day ahead of UTC. Beyond that, the clock of the device is wrong.
    if not -1 <= age <= MAX_AGE_DAYS:
        raise Refused(400, "day is out of range")
    offset = _integer(body, "utcOffset", -720, 840)
    context = body.get("context")
    if not isinstance(context, dict):
        raise Refused(400, "context is invalid")
    events = body.get("events")
    if not isinstance(events, list) or not 1 <= len(events) <= MAX_EVENTS:
        raise Refused(400, "events is invalid")
    batch |= {
        "day": day,
        "utcOffset": offset,
        "context": {
            name: _text(context, name, pattern)
            for name, pattern in CONTEXT.items()
            if name in context or name not in OPTIONAL_CONTEXT
        },
        "userProperties": _pairs(body, "userProperties", MAX_USER_PROPERTIES),
        "events": [_event(event, day, offset) for event in events],
        "firstOfDay": body.get("firstOfDay") is True,
    }
    if "previousUser" in body:
        batch["previousUser"] = _text(body, "previousUser", UUID)
        if batch["previousUser"] == batch["user"]:
            raise Refused(400, "previousUser is invalid")
    return batch


# MARK: Writes


def _expires(days: int) -> int:
    return int(time.time()) + days * 86_400


def _keep_days() -> int:
    return int(os.environ["KEEP_DAYS"])


def _conditional(write, status: int, reason: str) -> None:
    """Runs a write whose condition may refuse it."""
    try:
        write()
    except Exception as error:
        if getattr(error, "response", {}).get("Error", {}).get("Code") == "ConditionalCheckFailedException":
            raise Refused(status, reason) from None
        raise


def _update(key: dict, sets: dict, adds: dict = {}, removes: list = [], condition: str | None = None, values: dict = {}):
    """`update_item` with every name escaped. A name starting with "?" is set only when missing."""
    names, expression_values, parts = {}, dict(values), {"SET": [], "ADD": [], "REMOVE": []}

    def alias(name: str) -> str:
        return names.setdefault(name, f"#n{len(names)}")

    for index, (name, value) in enumerate(sets.items()):
        n = alias(name.lstrip("?"))
        expression_values[f":s{index}"] = value
        parts["SET"].append(f"{n} = if_not_exists({n}, :s{index})" if name.startswith("?") else f"{n} = :s{index}")
    for index, (name, value) in enumerate(adds.items()):
        expression_values[f":a{index}"] = value
        parts["ADD"].append(f"{alias(name)} :a{index}")
    parts["REMOVE"] = [alias(name) for name in removes]
    arguments = {
        "Key": key,
        "UpdateExpression": " ".join(f"{verb} {', '.join(items)}" for verb, items in parts.items() if items),
        "ExpressionAttributeNames": {short: name for name, short in names.items()},
        "ExpressionAttributeValues": expression_values,
    }
    if condition:
        arguments["ConditionExpression"] = condition
    table().update_item(**arguments)


def _count_batch(app: str, today: datetime.date) -> None:
    """Bounds the cost if someone floods the public address."""
    _conditional(
        lambda: _update(
            {"pk": f"C#{app}", "sk": today.isoformat()},
            {"ttl": _expires(40)},
            {"batches": 1},
            condition="attribute_not_exists(batches) OR batches < :max",
            values={":max": int(os.environ["MAX_BATCHES_PER_DAY"])},
        ),
        429,
        "daily limit reached",
    )


def month_attribute(day: str) -> str:
    return f"days_{day[:7]}"


def _expired_months(today: datetime.date) -> list[str]:
    """Months out of the retention period. Older ones cannot remain: the whole record expires after the same period."""
    limit = today - datetime.timedelta(days=_keep_days())
    month = limit.year * 12 + limit.month - 1
    return [f"days_{m // 12:04d}-{m % 12 + 1:02d}" for m in range(month - _keep_days() // 28 - 1, month)]


def _touch_user(batch: dict, today: datetime.date) -> None:
    """Once per day and per installation: the active day, and what is known of the user and of the device."""
    app, context = batch["app"], batch["context"]
    sets = {"?first": batch["day"], "ttl": _expires(_keep_days())}
    sets |= {name: context[name] for name in ("language", "country", "channel") if name in context}
    sets["userProperties"] = batch["userProperties"]
    sets[f"install_{batch['install']}"] = {
        "last": batch["day"], **{n: context[n] for n in ("platform", "device", "model", "os", "version")}}
    adds = {month_attribute(batch["day"]): {int(batch["day"][8:])}}
    if previous := batch.get("previousUser"):
        adds["merged"] = {previous}
    _conditional(
        lambda: _update({"pk": f"U#{app}", "sk": batch["user"]}, sets, adds, _expired_months(today),
                        condition="attribute_not_exists(erased)"),
        410, "user was erased")
    if previous:
        # The old record keeps its days: whoever reads follows `into`.
        _conditional(
            lambda: _update({"pk": f"U#{app}", "sk": previous}, {"into": batch["user"], "ttl": _expires(_keep_days())},
                            condition="attribute_not_exists(erased)"),
            410, "user was erased")


def store(batch: dict, today: datetime.date) -> None:
    app = batch["app"]
    _count_batch(app, today)
    if batch["firstOfDay"] or "previousUser" in batch:
        _touch_user(batch, today)
    else:
        user = table().get_item(Key={"pk": f"U#{app}", "sk": batch["user"]}, ProjectionExpression="erased").get("Item")
        if user and "erased" in user:
            raise Refused(410, "user was erased")
    item = {name: batch[name] for name in ("user", "utcOffset", "context", "events", "userProperties") if batch[name] != {}}
    day = datetime.datetime.fromisoformat(batch["day"]).replace(tzinfo=datetime.timezone.utc)
    table().put_item(Item={
        "pk": f"E#{app}#{batch['day']}",
        "sk": f"{batch['install']}#{batch['batch']}",
        "ttl": int(day.timestamp()) + _keep_days() * 86_400,
        **item,
    })


# MARK: Erasure


def erase(app: str, user: str) -> None:
    """Removes a user and the identifiers merged with it. Safe to call again after a failure: the records, which say
    where the batches are, are replaced last, and the one asked for after all others."""
    pending, records = [user], {}
    while pending:
        current = pending.pop()
        if current not in records:
            key = {"pk": f"U#{app}", "sk": current}
            record = records[current] = table().get_item(Key=key, ConsistentRead=True).get("Item", {})
            pending += [*record.get("merged", ()), *([record["into"]] if "into" in record else [])]
    # A batch sent around a merge may carry one identifier while its day is known under the other: all days are
    # crossed with all installations.
    installs = {n.removeprefix("install_") for r in records.values() for n in r if n.startswith("install_")}
    days = {f"{name.removeprefix('days_')}-{int(number):02d}"
            for r in records.values() for name, numbers in r.items() if name.startswith("days_") for number in numbers}
    for day in sorted(days):
        for install in installs:
            _erase_batches(f"E#{app}#{day}", f"{install}#", records.keys())
    if not records[user]:
        # Never seen: nothing to erase, and nothing to write for whoever sends random identifiers.
        return
    for current in reversed(records):
        table().put_item(Item={"pk": f"U#{app}", "sk": current, "erased": True, "ttl": _expires(ERASED_DAYS)})


def _erase_batches(pk: str, prefix: str, users) -> None:
    query = {
        "KeyConditionExpression": "pk = :pk AND begins_with(sk, :prefix)",
        "ProjectionExpression": "pk, sk, #user",
        "ExpressionAttributeNames": {"#user": "user"},
        "ExpressionAttributeValues": {":pk": pk, ":prefix": prefix},
        "ConsistentRead": True,
    }
    while True:
        page = table().query(**query)
        with table().batch_writer() as writer:
            for item in page["Items"]:
                if item["user"] in users:
                    writer.delete_item(Key={"pk": item["pk"], "sk": item["sk"]})
        if "LastEvaluatedKey" not in page:
            return
        query["ExclusiveStartKey"] = page["LastEvaluatedKey"]


# MARK: HTTP


def _body(event: dict) -> dict:
    raw = event.get("body") or ""
    if len(raw) > MAX_BODY:
        raise Refused(413, "body is too large")
    try:
        body = json.loads(base64.b64decode(raw) if event.get("isBase64Encoded") else raw)
    except (ValueError, RecursionError):
        raise Refused(400, "body must be JSON") from None
    if not isinstance(body, dict):
        raise Refused(400, "body must be a JSON object")
    return body


def _answer(status: int, payload: dict) -> dict:
    return {"statusCode": status, "headers": {"Content-Type": "application/json", "Cache-Control": "no-store"},
            "body": json.dumps(payload)}


def handler(event, context):
    try:
        body = _body(event)
        today = datetime.datetime.now(datetime.timezone.utc).date()
        if event.get("rawPath", "").endswith("/v1/erase"):
            erase(_app(body), _text(body, "user", UUID))
        else:
            store(parse(body, today), today)
        return _answer(200, {"ok": True})
    except Refused as refused:
        return _answer(refused.status, {"error": refused.reason})
    except Exception as error:
        # Name of the error only: a message could quote the batch.
        logger.error("unexpected_error %s", type(error).__name__)
        return _answer(500, {"error": "internal error"})
