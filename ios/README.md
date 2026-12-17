# Pillpack for iPhone

A native SwiftUI app (iOS 17+) for medications, reminders, supply tracking, a symptom journal and insights. There is no WebView. It works offline first; cloud sync is optional.

## Layout

| Path | What it is |
|---|---|
| `project.yml` | XcodeGen spec. Run `xcodegen generate` to create `Pillpack.xcodeproj`, which is not committed. |
| `PillpackKit/` | Foundation-only core: scheduling, adherence, inventory, statistics, notification planning, sync protocol and parsers. It is compiled into the app and widget, and is also a SwiftPM package (`swift test` runs on Linux). |
| `Shared/` | Theme (Wishbone design tokens), pill drawing, App Group snapshot and `LogDoseIntent`. Used by both the app and the widget. |
| `Pillpack/` | The app: SwiftData models, repository, services (Supabase, sync, notifications, HealthKit, drug API, PDF) and UI. |
| `PillpackWidgets/` | WidgetKit extension: Home Screen and Lock Screen widgets with an interactive "Taken" button. |
| `PillpackTests/`, `PillpackUITests/` | XCTest unit tests (in-memory SwiftData) and simulator UI tests. |
| `../backend/supabase/` | Migrations, the `pillpack-api` Edge Function and database tests. |
| `../.github/workflows/ios.yml` | CI: Linux core tests, Deno, Postgres RLS, and the Xcode build, simulator tests and unsigned `.ipa`. |

## Build locally

```sh
brew install xcodegen
cd ios && xcodegen generate && open Pillpack.xcodeproj
```

Set your team under Signing & Capabilities for both targets to run on a device.

## Getting the app onto an iPhone (sideloading)

Each green CI run publishes `Pillpack.ipa` to the [pillpack-ios-latest pre-release](https://github.com/capemountco-cell/pillpack/releases/tag/pillpack-ios-latest) and also uploads the `Pillpack-ipa` artifact, which contains an unsigned `Pillpack.ipa` (ad-hoc signed only, so it carries its entitlements). To install it you have to re-sign it with your own Apple ID:

- **Sideloadly or AltStore** with a free Apple ID: the app installs for 7 days. Free accounts can't use **Sign in with Apple**, so use email sign-in instead. App Groups are rewritten by the tool. If the widget can't see data, open the app once and refresh the widget.
- **A paid developer account**: re-sign with your team (for example with `fastlane resign`), or build from Xcode. Register the App Group `group.com.capemount.pillpack` and the capabilities below, or change the bundle IDs and group in `project.yml`.

## Entitlements and capabilities

| Capability | Why |
|---|---|
| HealthKit (read only) | Sleep, steps, resting heart rate, HRV and mindful minutes, charted in Insights. Nothing is written and nothing is uploaded. |
| App Groups `group.com.capemount.pillpack` | Shared database and snapshot for the widget and intents. |
| Sign in with Apple | Optional account for sync. |
| Background fetch | Refreshes reminders periodically. |

Reminders are standard local notifications: no critical alerts and no Focus override. Up to 60 are scheduled, covering the next 7 days.

## Backend (Supabase)

The backend lives in its own `pillpack` schema inside the existing project. It does not touch any other schema.

- Row-level security on every table, with each row scoped to `auth.uid()`.
- A private `pillpack-photos` bucket.
- Sync, export, delete and retention go through RPCs.

The app embeds only the public anon key. Edge Function secrets, set in Supabase → Edge Functions → Secrets:

| Secret | Needed for | If missing |
|---|---|---|
| `PILLPACK_OPENAI_API_KEY` | AI summaries (OpenAI). Create a dedicated key for Pillpack in an OpenAI project. | AI summaries show as unavailable. Statistics and charts still work. |
| `PILLPACK_OPENAI_MODEL` (optional) | Overrides the default model (`gpt-5-mini`). | The default is used. |
| `PILLPACK_DRUGBANK_API_KEY` | Licensed drug-interaction screening. | The app says the verified check is unavailable and shows only FDA label mentions. |

AI summaries need explicit in-app consent. They send only aggregated statistics, never notes, journal text or Apple Health samples. Requests use `store: false`, the reply is validated against a schema, and any reply containing dosage or diagnosis advice is discarded.

To use Sign in with Apple, enable the Apple provider in Supabase Auth and add the bundle ID `com.capemount.pillpack` as a client ID.

## Simulator vs device

These work in the simulator:

- All screens.
- Logging doses.
- Notifications.
- Charts.
- PDF reports.
- Widgets (in the widget gallery).

These need a real device:

- Barcode and label scanning (camera with VisionKit).
- HealthKit data.
- Sign in with Apple (requires a paid team).

## Known limitations

- Taps on the widget's "Taken" button are queued and applied the next time the app opens. A follow-up reminder may still fire before then.
- Pill identification by imprint uses openFDA label text. Results are possible matches only.
- The app is not a medical device, not medical advice, and makes no HIPAA claim.
