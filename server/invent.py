"""Invented users, to look at the page before having any. Goes through the same checks as real batches."""

import collections
import datetime
import random
import time
import uuid

import handler

SCREENS = {"home": (1.0, 25), "trips": (0.75, 70), "trip_detail": (0.6, 160), "map": (0.55, 240), "weather": (0.35, 55),
           "documents": (0.15, 90), "settings": (0.1, 30), "converter": (0.05, 40)}
EVENTS = {"share": (0.12, "format", ["gpx", "pdf", "pdf", "link"]), "export_pdf": (0.08, None, None),
          "map_layer": (0.2, "layer", ["satellite", "terrain", "terrain", "relief"]), "trip_created": (0.18, "source", ["search", "map", "import"])}
MODELS = {"iphone": ["iPhone18,1", "iPhone18,2", "iPhone17,3", "iPhone16,1", "iPhone14,6"], "ipad": ["iPad16,5", "iPad13,16"]}


def _uuid(rng: random.Random) -> str:
    return str(uuid.UUID(int=rng.getrandbits(128), version=4))


def fill(app: str, today: datetime.date, days: int = 100, people: int = 320) -> int:
    rng, sent, now = random.Random(7), 0, time.time()
    for _ in range(people):
        # More and more new users, with a peak three weeks ago.
        joined = min(days - 1, int(days * (1 - rng.random() ** 0.7))) if rng.random() < 0.85 else rng.randint(18, 22)
        user, habit = _uuid(rng), rng.choice([0.04, 0.1, 0.1, 0.25, 0.25, 0.5, 0.8])
        stays = rng.choices([rng.randint(0, 3), rng.randint(4, 40), days], [0.3, 0.25, 0.45])[0]
        kinds = rng.choices([["iphone"], ["ipad"], ["iphone", "ipad"]], [0.68, 0.1, 0.22])[0]
        installs = [(kind, _uuid(rng), rng.choice(MODELS[kind])) for kind in kinds]
        channel = "testflight" if rng.random() < 0.08 else "appstore"
        country, language = rng.choices([("BE", "fr"), ("BE", "nl"), ("FR", "fr"), ("DE", "de"), ("NL", "nl"), ("LU", "fr")],
                                        [35, 20, 28, 9, 6, 2])[0]
        for ago in range(joined, -1, -1):
            age, day = joined - ago, today - datetime.timedelta(days=ago)
            if age and (age > stays or rng.random() > habit * (1.5 if day.weekday() >= 5 else 0.85)):
                continue
            opened = collections.defaultdict(list)
            for _ in range(rng.choice([1, 1, 1, 2, 2, 3])):
                hour = min(23, max(5, int(rng.gauss(rng.choice([9, 14, 19]), 2))))
                start = datetime.datetime(day.year, day.month, day.day, hour, rng.randint(0, 59), tzinfo=datetime.timezone.utc).timestamp() - 3600
                device = installs[-1] if len(installs) > 1 and rng.random() < 0.4 else installs[0]
                opened[device] += _visit(rng, int(start), f"{rng.getrandbits(32):08x}")
            version = "1.6 (52)" if ago < 9 and rng.random() < 0.8 else "1.5 (47)" if ago < 40 else "1.5 (41)"
            for (kind, install, model), events in opened.items():
                events = [e for e in events if e["time"] <= now]
                if not events:
                    continue
                body = {"v": 1, "app": app, "batch": _uuid(rng), "user": user, "install": install, "day": day.isoformat(),
                        "utcOffset": 60, "firstOfDay": True, "events": events[:100],
                        "context": {"platform": "ios", "device": kind, "model": model, "os": "27.3", "version": version,
                                    "channel": channel, "language": language, "country": country, "sdk": "0.1.0"}}
                handler.store(handler.parse(body, day), day)
                sent += 1
    return sent


def _visit(rng: random.Random, time: int, session: str) -> list[dict]:
    events = [{"name": "session_start", "time": time, "session": session}]
    for screen, (chance, typical) in SCREENS.items():
        if rng.random() < chance:
            seconds = max(2, int(rng.lognormvariate(0, 0.7) * typical))
            events.append({"name": "screen_view", "time": time, "session": session, "seconds": seconds, "params": {"screen_name": screen}})
            time = min(time + seconds, events[0]["time"] + 3000)
    for name, (chance, key, values) in EVENTS.items():
        if rng.random() < chance:
            events.append({"name": name, "time": time, "session": session} | ({"params": {key: rng.choice(values)}} if key else {}))
    # Within the hour, so within the day.
    return [e | {"time": min(e["time"], events[0]["time"] - events[0]["time"] % 3600 + 3599)} for e in events]
