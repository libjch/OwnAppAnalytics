# OwnAppAnalytics

Self-hosted analytics for iOS and Android apps, on your own AWS account. An open source alternative to Google Analytics.

> **Early version.** The Swift package, the server and the private page exist and are tested. The Android library does not
> exist yet.

- **Users, visits and time**: who comes back, how often, how long, and which screens and features they use.
- **Yours**: Lambda and one DynamoDB table in your account, nothing running when nobody uses your app. One
  deployment serves all your apps.
- **Nothing without agreement**: no identifier is created, and nothing is stored or sent, until the user agrees.
- **No personal text by mistake**: names and values must be written in your source code. A variable does not compile.
- **Familiar**: the vocabulary of Google Analytics (`logEvent`, `setUserProperty`, `screen_view`).

## App

Requires iOS 16. Add the package, then:

```swift
import OwnAppAnalytics

// At launch
OwnAnalytics.configure(app: "my-app", endpoint: URL(string: "https://….amazonaws.com")!)

// Once, and from a switch in your settings
if OwnAnalytics.isAnalyticsCollectionEnabled == nil { /* ask */ }
OwnAnalytics.setAnalyticsCollectionEnabled(true)

// Screens (SwiftUI), sheets included: one line each
MapView().ownAnalyticsScreen(name: "map")

// What matters to you
OwnAnalytics.logEvent("share", parameters: ["format": "gpx"])
OwnAnalytics.setUserProperty("trial", forName: "plan")

// "Erase my data"
OwnAnalytics.deleteData()
```

In UIKit, log `screen_view` with a `screen_name` in `viewDidAppear`, as with Google Analytics.

To count the iPhone and the iPad of a person as one user, and to recognise them after a new installation, add the
iCloud capability with **Key-value storage**. Without it, each installation is a user.

### Coming from Google Analytics

| Firebase | OwnAppAnalytics |
|---|---|
| `Analytics.logEvent("share", parameters: ["format": "gpx"])` | `OwnAnalytics.logEvent(…)`, same arguments |
| `Analytics.setUserProperty("trial", forName: "plan")` | `OwnAnalytics.setUserProperty(…)`, same arguments |
| `Analytics.setAnalyticsCollectionEnabled(true)` | `OwnAnalytics.setAnalyticsCollectionEnabled(true)`. **Off until you call it** |
| Values from a variable | Refused by the compiler: choose between literals, `isMetric ? "metric" : "imperial"` |
| 25 parameters, 25 user properties | 5 parameters, 3 user properties |
| Automatic `screen_view` in UIKit | One line per screen |

Both can run side by side, to compare the numbers.

### When batches leave

As soon as 20 events wait, every hour, when the user leaves the app, and at launch if some remain. Without network, up
to 1,000 events wait on the device for 30 days at most, and a batch sent twice is stored once.

Errors never reach your app or its users. No network, server down, too many requests: the package waits and tries again
after 1, 5, 15, then 60 minutes. Erasing works the same way.

## Server

You need the [AWS CLI](https://aws.amazon.com/cli/) and [AWS SAM](https://docs.aws.amazon.com/serverless-application-model/).

```bash
cd server
sam build
sam deploy --guided
```

The `Endpoint` output is the address to use in the app, and `Page` is your private page. Nobody can sign up: create an
account for each person who may read it. They receive an email, and can then use Face ID or Touch ID.

```bash
./account.sh you@example.com all
./account.sh colleague@example.com my-app other-app
```

An account sees the apps given here and no other, and nothing if none is given. Run it again to change them: the new
access applies 12 hours later at most, or at once after signing out and in again. A browser stays signed in for 30 days.

### Your own addresses

Optional, with a Route 53 zone. The server is deployed once and stays the same: each address is only another way in, for
the collection or for the page, on as many domains as you want. One per project, for example.

```bash
aws cloudformation deploy --template-file domain.yaml --stack-name ownappanalytics-events --parameter-overrides Domain=events.example.com HostedZoneId=<zone> ApiId=<EndpointApiId>
aws cloudformation deploy --template-file domain.yaml --stack-name ownappanalytics-stats --parameter-overrides Domain=stats.example.com HostedZoneId=<zone> ApiId=<PageApiId>
```

Then give the addresses of the page to the sign-in, in `PageUrls`, and deploy the server again. With an address of your
own in your apps, you can move the server later without publishing them again.

`server/deploy-role.sh` creates a role limited to this project, if other things live in your account.

| Parameter | Default | |
|---|---|---|
| `Apps` | | Accepted apps, separated by commas |
| `SignInDomain` | | First part of the address of the sign-in page, unique in the region |
| `PageUrls` | | Your own addresses for the page, separated by commas: `https://stats.example.com/` |
| `Name` | `ownappanalytics` | Name of the function, the table and the API |
| `KeepDays` | 427 | 14 months. Batches are deleted after this time, users this long after their last visit |
| `MaxBatchesPerDay` | 50000 | Per app. Raise it if you have more users |
| `RequestsPerSecond`, `Burst` | 5, 20 | Throttling of the API, for all devices together. Apps try again later |

## Privacy

[spec/README.md](spec/README.md) describes everything that leaves the device. No location, no name, no advertising
identifier, no text typed by the user. IP addresses are neither stored nor logged by this project.

**This is not anonymous.** A random identifier that lasts is personal data (a pseudonym) under the GDPR. You need the
agreement of the user, a line in your privacy policy, and a way to erase. In App Store Connect, declare at least
*User ID* and *Product Interaction*, linked to the user, for analytics, not used for tracking. Check the rules that
apply to you.

## Limits

- The address of the server and the name of the app are public: anyone can send false batches. Their form, rate and
  daily volume are bounded, so the cost is too, but the numbers are not proof. To accept only your own app, put the API
  behind your gateway, close its public address, and use `prepare` in the configuration to add your header (an App
  Attest token, for example).
- iCloud gives no delay. If the old identifier arrives after the first batch, the server receives both and links them.
- Time stops when the app leaves the screen, even if it goes on working in the background.

## Development

```bash
swift test
python3 -m unittest discover -s server/tests   # format only
server/local.sh test                           # with DynamoDB Local
server/local.sh                                # the server on this computer, for Examples/Demo
server/local.sh invent                         # the page, http://127.0.0.1:8080, with invented users
```

[docs/architecture.md](docs/architecture.md) gives the reasons behind the choices.

## License

MIT
