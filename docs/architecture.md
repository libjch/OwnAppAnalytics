# Architecture

Why things are the way they are. The exchange format is in [spec/README.md](../spec/README.md).

```
app ── batches ──> API Gateway ──> Lambda (handler.py) ──> DynamoDB
                                                              │
browser ── sign-in (Cognito) ──> API Gateway ──> Lambda (report.py)
```

Two APIs: a flood of the public address does not close the page.

## Identifiers

| | Where | Changes when |
|---|---|---|
| User | `UserDefaults` and iCloud key-value storage | The user erases their data |
| Installation | With the queue, out of backups | The app is installed again |
| Session | Memory and the queue | 30 minutes out of the app |

- All are random. None comes from the device, the account or an advertising identifier.
- iCloud gives no delay. A device that finds an older identifier takes it and says which one it had: the server links both.
- Checked on an iPhone: the user survives a new installation (`Examples/Demo/check-icloud.sh`). Apple does not promise it.

## Batches

20 events, one hour, leaving the app, or launch, whichever comes first. A batch is sealed with its own number before it is
sent, and sent again unchanged until the server answers, so that it is stored once. What fails is never shown to the user.

## Table

| Item | pk | sk |
|---|---|---|
| Batch, as received | `E#<app>#<day>` | `<installation>#<batch>` |
| User: first day, active days, devices, links | `U#<app>` | `<user>` |
| Batches of the day, to bound the cost of a flood | `C#<app>` | `<day>` |

- Retention needs the user records only. Time and features read the batches of the days shown.
- Everything expires through the TTL. DynamoDB deletes days later, so reading ignores what has expired.
- An erased user leaves its number for 40 days, longer than a device keeps a batch, so that a late one is refused.

## Page

- Computed on request, in the time zone of each user. The answer contains counts, never an identifier.
- There is no data threshold: a version, a country or a model with a single user is shown by name. Give access to the page accordingly.
- The files of the page are public and contain no number. The report needs a Cognito token, checked by API Gateway.
- Past a few thousand users per day, prepare totals each night, or export the table to S3 and query it with DuckDB or
  Athena. Nothing is lost by waiting: a full read of the table is enough to start.

## Protection

The address and the name of the app are public, so anyone can send false batches.

- API Gateway: 5 requests per second for all devices together, bursts of 20, and 1 per second for erasing. AWS calls these
  targets, not guaranteed ceilings. There is no limit per device or per IP address: HTTP APIs have none.
- Lambda: 50,000 batches per app and per day, 64 KB per batch, every field checked before the first write.
- Set an AWS budget alert.

## Cost

A batch of 7 events is about 0.9 KB, one of 20 events 1.9 KB. Estimate for 1,000 users per day: around $0.50 per month.
