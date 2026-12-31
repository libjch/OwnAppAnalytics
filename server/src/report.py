"""OwnAppAnalytics, reading side: the private page and the numbers it shows. Read-only.

Everything is computed on request from the batches of the days asked for and from the user records. The answer contains
groups, never a user or an identifier. The gateway lets /v1/report through only with a token of the user pool; the files
of the page are public and contain no number.
"""

import collections
import concurrent.futures
import datetime
import functools
import json
import logging
import os
import re
import statistics
import time
from pathlib import Path

logger = logging.getLogger()
logger.setLevel(logging.INFO)

WEB = Path(__file__).parent / "web"
FILES = {"/": ("index.html", "text/html"), "/page.js": ("page.js", "text/javascript"),
         "/models.js": ("models.js", "text/javascript"), "/sign-in.js": ("sign-in.js", "text/javascript"),
         "/page.css": ("page.css", "text/css")}
PERIODS = (7, 30, 90)
FILTERS = ("channel", "version", "country", "device")
# Below this number of users a group could be a person: it goes to "other", except among testers.
SMALL = 5
TESTERS = {"dev", "testflight"}
AUTOMATIC = {"session_start", "screen_view", "user_engagement"}
FREQUENCIES = ((1, 1), (2, 3), (4, 7), (8, 14), (15, None))


class Refused(Exception):
    pass


class Forbidden(Exception):
    pass


@functools.cache
def table():
    import boto3

    return boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


# MARK: Reading


def _query(pk: str, now: int) -> list[dict]:
    # The client, unlike the table, can be shared between threads.
    client, items, start = table().meta.client, [], {}
    while True:
        page = client.query(TableName=table().name, KeyConditionExpression="pk = :pk",
                            ExpressionAttributeValues={":pk": pk}, **start)
        # DynamoDB deletes expired items days later.
        items += [item for item in page["Items"] if item["ttl"] > now]
        if "LastEvaluatedKey" not in page:
            return items
        start = {"ExclusiveStartKey": page["LastEvaluatedKey"]}


def read_batches(app: str, days: list[datetime.date], now: int) -> list[dict]:
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        pages = pool.map(lambda day: _query(f"E#{app}#{day.isoformat()}", now), days)
        return [_plain(item) for page in pages for item in page]


def _plain(item: dict) -> dict:
    """The database gives numbers a type of their own."""
    events = [event | {name: int(event[name]) for name in ("time", "seconds") if name in event} for event in item["events"]]
    return item | {"day": item["pk"].rsplit("#", 1)[1], "utcOffset": int(item["utcOffset"]), "events": events}


def read_users(app: str, now: int) -> list[dict]:
    return _query(f"U#{app}", now)


# MARK: Users


class Users:
    """User records, with the identifiers of one person brought together."""

    def __init__(self, records: list[dict]):
        records = {record["sk"]: record for record in records if "erased" not in record}
        self._into = {user: record["into"] for user, record in records.items() if "into" in record}
        self.all: dict[str, dict] = {}
        # The surviving record last: what it says of the country and channel is the most recent.
        for user, record in sorted(records.items(), key=lambda pair: "into" not in pair[1]):
            merged = self.all.setdefault(self.person(user), {"days": set(), "installs": []})
            for name, value in record.items():
                if name.startswith("days_"):
                    month = name.removeprefix("days_")
                    merged["days"] |= {datetime.date.fromisoformat(f"{month}-{int(day):02d}") for day in value}
                elif name.startswith("install_"):
                    merged["installs"].append(value)
                elif name in ("country", "channel"):
                    merged[name] = value
            if "first" in record:
                first = datetime.date.fromisoformat(record["first"])
                merged["first"] = min(first, merged.get("first", first))
        self.all = {user: merged for user, merged in self.all.items() if "first" in merged}

    def person(self, user: str) -> str:
        seen = {user}
        while (following := self._into.get(user)) and following not in seen:
            seen.add(following)
            user = following
        return user

    def values(self, user: dict, name: str) -> set[str]:
        if name in ("country", "channel"):
            return {user[name]} if name in user else set()
        return {install[name] for install in user["installs"]}

    def matching(self, filters: dict) -> list[dict]:
        return [user for user in self.all.values()
                if all(value in self.values(user, name) for name, value in filters.items())]

    def choices(self) -> dict[str, list[str]]:
        """What each filter offers: only groups large enough."""
        result = {}
        for name in FILTERS:
            counts, testers = collections.Counter(), set()
            for user in self.all.values():
                for value in self.values(user, name):
                    counts[value] += 1
                    if user.get("channel") in TESTERS:
                        testers.add(value)
            allowed = {v for v, n in counts.items() if n >= SMALL or v in testers or name in ("channel", "device")}
            result[name] = sorted(allowed, key=_version_key, reverse=True) if name == "version" else sorted(allowed)
        return result


def _version_key(version: str) -> list:
    return [int(part) if part.isdigit() else -1 for part in re.split(r"\D+", version) if part]


# MARK: Views


def _groups(members: dict[str, set], filters: dict, limit: int = 8) -> list[dict]:
    """Users per group, largest first; small groups and the tail together, under no name."""
    keep_small = filters.get("channel") in TESTERS
    ranked = sorted(members.items(), key=lambda pair: (-len(pair[1]), pair[0]))
    shown = [name for name, users in ranked if keep_small or len(users) >= SMALL][:limit]
    rest = set().union(*(users for name, users in ranked if name not in shown))
    rows = [{"name": name, "users": len(members[name])} for name in shown]
    return rows + ([{"name": None, "users": len(rest)}] if rest else [])


def _totals(batches: list[dict], until: float = float("inf")) -> dict:
    users, visits, seconds = set(), set(), 0
    for batch in batches:
        for event in batch["events"]:
            if event["time"] <= until:
                users.add(batch["user"])
                visits.add((batch["user"], event["session"]))
                seconds += event.get("seconds", 0)
    return {"users": len(users), "visits": len(visits), "seconds": seconds}


def _local_time(batch: dict, event: dict) -> datetime.datetime:
    return datetime.datetime.fromtimestamp(event["time"] + batch["utcOffset"] * 60, datetime.timezone.utc)


def view_today(batches: list[dict], users: Users, filters: dict, days: list[datetime.date], now: int) -> dict:
    by_day = collections.defaultdict(list)
    for batch in batches:
        by_day[batch["day"]].append(batch)
    today, yesterday = days[-1].isoformat(), days[-2].isoformat()
    hours = [set() for _ in range(24)]
    for batch in by_day[today]:
        for event in batch["events"]:
            hours[_local_time(batch, event).hour].add(batch["user"])

    def new(day: str, until: float) -> int:
        seen = {b["user"] for b in by_day[day] if any(e["time"] <= until for e in b["events"])}
        return sum(1 for user in seen if user in users.all and users.all[user]["first"].isoformat() == day)

    return {
        "today": _totals(by_day[today]) | {"new": new(today, float("inf"))},
        # At the same time of the day, otherwise the morning always looks bad.
        "yesterday": _totals(by_day[yesterday], now - 86_400) | {"new": new(yesterday, now - 86_400)},
        "hours": [len(hour) for hour in hours],
        "days": [{"day": d.isoformat(), "users": len({b["user"] for b in by_day[d.isoformat()]})} for d in days],
    }


def view_return(users: Users, filters: dict, days: list[datetime.date]) -> dict:
    today = days[-1]
    group = [user for user in users.matching(filters) if days[0] <= user["first"] <= today]

    def returned(among: list[dict], low: int, high: int) -> dict:
        """Users seen again between two ages in days, among those old enough to tell."""
        old = [u for u in among if (today - u["first"]).days >= high]
        back = [u for u in old if any(low <= (day - u["first"]).days <= high for day in u["days"])]
        return {"returned": len(back), "of": len(old)}

    weeks = collections.defaultdict(list)
    for user in group:
        weeks[user["first"] - datetime.timedelta(days=user["first"].weekday())].append(user)
    return {
        "new": len(group),
        "within": [{"days": n} | returned(group, 1, n) for n in (1, 7, 30)],
        "weeks": [{"week": week.isoformat(), "new": len(members),
                   "after": [returned(members, 7 * k, 7 * k + 6) for k in range(1, min(8, len(days) // 7) + 1)]}
                  for week, members in sorted(weeks.items())],
    }


def view_time(batches: list[dict], filters: dict) -> dict:
    active, visits = collections.defaultdict(set), collections.Counter()
    grid = [[0] * 24 for _ in range(7)]
    devices, device_seconds = collections.defaultdict(set), collections.Counter()
    who = {name: collections.defaultdict(set) for name in ("version", "country", "model")}
    for batch in batches:
        user, context = batch["user"], batch["context"]
        active[user].add(batch["day"])
        devices[user].add(context["device"])
        for name, members in who.items():
            members[context.get(name, "")].add(user)
        for event in batch["events"]:
            seconds = event.get("seconds", 0)
            visits[user, event["session"]] += seconds
            device_seconds[context["device"]] += seconds
            when = _local_time(batch, event)
            grid[when.weekday()][when.hour] += seconds
    user_days = sum(len(days) for days in active.values())
    sets = collections.Counter("+".join(sorted(kinds)) for kinds in devices.values())
    for members in who.values():
        members.pop("", None)
    return {
        "users": len(active),
        "visits": len(visits),
        "secondsPerActiveDay": round(sum(visits.values()) / user_days) if user_days else 0,
        "medianVisit": round(statistics.median(visits.values())) if visits else 0,
        "activeDays": round(user_days / len(active), 1) if active else 0,
        "frequency": [{"from": low, "to": high,
                       "users": sum(1 for d in active.values() if low <= len(d) <= (high or 10**6))}
                      for low, high in FREQUENCIES],
        "grid": grid,
        "devices": [{"kinds": kinds.split("+"), "users": n} for kinds, n in sets.most_common()],
        "deviceSeconds": [{"kind": kind, "seconds": n} for kind, n in device_seconds.most_common()],
        "versions": _groups(who["version"], filters),
        "countries": _groups(who["country"], filters),
        "models": _groups(who["model"], filters),
    }


def view_features(batches: list[dict]) -> dict:
    everyone = set()
    screens = collections.defaultdict(lambda: {"users": set(), "views": 0, "seconds": 0})
    events = collections.defaultdict(lambda: {"users": set(), "count": 0, "params": collections.defaultdict(
        lambda: collections.defaultdict(lambda: {"users": set(), "count": 0}))})
    for batch in batches:
        user = batch["user"]
        everyone.add(user)
        for event in batch["events"]:
            name, params = event["name"], event.get("params", {})
            if screen := params.get("screen_name"):
                if name in AUTOMATIC:
                    row = screens[screen]
                    row["users"].add(user)
                    row["views"] += name == "screen_view"
                    row["seconds"] += event.get("seconds", 0)
            if name not in AUTOMATIC:
                row = events[name]
                row["users"].add(user)
                row["count"] += 1
                for key, value in params.items():
                    row["params"][key][value]["users"].add(user)
                    row["params"][key][value]["count"] += 1

    def ranked(rows: dict) -> list[dict]:
        result = [{"name": name, **row, "users": len(row["users"])} for name, row in rows.items()]
        return sorted(result, key=lambda row: (-row["users"], row["name"]))

    return {
        "users": len(everyone),
        "screens": ranked(screens),
        "events": [row | {"params": [{"name": key, "values": ranked(values)} for key, values in sorted(row["params"].items())]}
                   for row in ranked(events)],
    }


# MARK: Report


def visible_apps(event: dict) -> list[str]:
    """The apps this account may see: those whose name is one of its groups, or all with the group "all"."""
    apps = os.environ["APPS"].split(",")
    # On this computer only (server/local.sh), there is no sign-in.
    if not os.environ.get("SIGN_IN_URL"):
        return apps
    claims = event.get("requestContext", {}).get("authorizer", {}).get("jwt", {}).get("claims", {})
    # API Gateway writes the list as "[a b]".
    groups = claims.get("cognito:groups", "").strip("[]").split()
    return apps if "all" in groups else [app for app in apps if app in groups]


def report(query: dict, now: int, apps: list[str]) -> dict:
    if not apps:
        raise Forbidden("no app for this account")
    app, view = query.get("app") or apps[0], query.get("view", "today")
    if app not in apps:
        raise Forbidden("not an app of this account")
    if view not in ("today", "return", "time", "features"):
        raise Refused("unknown view")
    try:
        period, offset = int(query.get("days", 30)), int(query.get("utcOffset", 0))
    except ValueError:
        raise Refused("days or utcOffset is invalid") from None
    if period not in PERIODS or not -720 <= offset <= 840:
        raise Refused("days or utcOffset is invalid")
    filters = {name: query[name] for name in FILTERS if query.get(name)}
    today = datetime.datetime.fromtimestamp(now + offset * 60, datetime.timezone.utc).date()
    days = [today - datetime.timedelta(days=n) for n in reversed(range(30 if view == "today" else period))]

    users = Users(read_users(app, now))
    answer = {"apps": apps, "app": app, "view": view, "choices": users.choices(),
              "from": days[0].isoformat(), "to": today.isoformat()}
    if view == "return":
        count = len(users.matching(filters))
        result = view_return(users, filters, days)
    else:
        batches = [batch | {"user": users.person(batch["user"])} for batch in read_batches(app, days, now)
                   if all(batch["context"].get(name) == value for name, value in filters.items())]
        count = len({batch["user"] for batch in batches})
        result = (view_today(batches, users, filters, days, now) if view == "today"
                  else view_time(batches, filters) if view == "time" else view_features(batches))
    if filters.keys() - {"channel"} and filters.get("channel") not in TESTERS and 0 < count < SMALL:
        return answer | {"few": True}
    return answer | {"data": result}


def _answer(status: int, content: str, kind: str = "application/json") -> dict:
    return {"statusCode": status, "body": content, "headers": {
        "Content-Type": f"{kind}; charset=utf-8", "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff",
        "Referrer-Policy": "no-referrer", "Strict-Transport-Security": "max-age=31536000",
        "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
                                   f"connect-src 'self' {os.environ.get('SIGN_IN_URL', '')}; img-src data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"}}


def handler(event, context):
    path = event.get("rawPath", "/")
    try:
        if path in FILES:
            name, kind = FILES[path]
            return _answer(200, (WEB / name).read_text("utf-8"), kind)
        if path == "/config.json":
            return _answer(200, json.dumps({"signIn": os.environ.get("SIGN_IN_URL"), "client": os.environ.get("SIGN_IN_CLIENT")}))
        if path != "/v1/report":
            return _answer(404, json.dumps({"error": "not found"}))
        result = report(event.get("queryStringParameters") or {}, int(time.time()), visible_apps(event))
        return _answer(200, json.dumps(result))
    except Forbidden as forbidden:
        return _answer(403, json.dumps({"error": str(forbidden)}))
    except Refused as refused:
        return _answer(400, json.dumps({"error": str(refused)}))
    except Exception as error:
        logger.error("unexpected_error %s", type(error).__name__)
        return _answer(500, json.dumps({"error": "internal error"}))
