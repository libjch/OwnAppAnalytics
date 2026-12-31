# Exchange format, version 1

What an app sends to the server. Every SDK and the server are tested against the same examples:
`valid/` must be accepted, `invalid/` must be refused.

Names follow Google Analytics 4 where it has one: `session_start`, `screen_view`, `user_engagement`, `screen_name`.

## `POST /v1/batch`

One batch comes from one device and one local day.

| Field | Type | Meaning |
|---|---|---|
| `v` | `1` | Version of this format |
| `app` | `[a-z][a-z0-9-]{0,39}` | Name of the app, declared on the server |
| `batch` | UUID | Chosen once. Sending the same batch again replaces it: nothing is counted twice |
| `user` | UUID | Random. Shared by the devices of one iCloud account when the app allows it |
| `install` | UUID | Random. New for each installation |
| `day` | `yyyy-MM-dd` | Local day of the events |
| `utcOffset` | minutes, -720 to 840 | Local time = UTC + offset |
| `firstOfDay` | boolean, optional | First batch of this installation for this day: the server updates the user's record |
| `previousUser` | UUID, optional | This installation used this identifier before; both are the same person |
| `context` | object | See below |
| `userProperties` | object, optional | At most 3, same rules as `params` |
| `events` | array, 1 to 100 | See below |

UUIDs are lowercase. The body is at most 64 KB. Unknown fields are ignored and never stored.

### `context`

| Field | Example | |
|---|---|---|
| `platform` | `ios` | `ios`, `android` |
| `device` | `iphone` | `iphone`, `ipad`, `mac`, `vision`, `phone`, `tablet` |
| `model` | `iPhone18,1` | Hardware model, never the name given by its owner |
| `os` | `27.3` | |
| `version` | `1.5 (39)` | Version and build of the app |
| `channel` | `appstore` | `dev`, `testflight`, `appstore`, `play` |
| `language` | `fr` | Language shown by the app |
| `country` | `BE` | Optional. Region chosen in the settings of the device: not a location, not the IP address |
| `sdk` | `0.1.0` | |

### `events`

| Field | Type | Meaning |
|---|---|---|
| `name` | `[a-z][a-z0-9_]{0,39}` | |
| `time` | seconds since 1970, UTC | Start of the event. Must fall on `day` with `utcOffset` |
| `session` | `[0-9a-f]{8}` | One visit. A new one starts after 30 minutes out of the app |
| `seconds` | 0 to 86400, optional | Time in the foreground |
| `params` | object, optional | At most 5. Names like `name`, values are texts of 1 to 100 characters |

Names used by the SDKs:

| Event | When | `seconds` |
|---|---|---|
| `session_start` | A visit starts | |
| `screen_view` | A screen (`screen_name`) was shown | Time until it was left, or until the app was left |
| `user_engagement` | More time on a screen already counted (back from the background), or with no known screen | That time |

**Time spent = the sum of `seconds`, whatever the event.** Views of a screen = the number of its `screen_view`.

### Answers

| Status | The SDK |
|---|---|
| 200 | Removes the batch |
| 400, 413 | Removes the batch: it would be refused again |
| 410 | This user asked to be erased: removes everything and turns itself off |
| Others, or no answer | Keeps the batch and tries again after 1, 5, 15, then 60 minutes |

The server refuses a day more than 32 days old or more than one day ahead.

## `POST /v1/erase`

`{"v": 1, "app": "demo", "user": "<uuid>"}` removes the batches and the record of this user, and of the identifiers
merged into it. 200 when everything is gone; any other answer must be tried again.
