# Health Hub (telehealth, microservices + Flutter)

Scope, flows, security model and phases: [docs/CHARTER.md](docs/CHARTER.md).

## Layout
```
contracts/events/      event schemas (no PHI in events)
infra/                 docker-compose (MongoDB, RabbitMQ; the services as images under --profile full)
libs/eventbus/         event bus: MongoDB transport for dev, RabbitMQ transport for production
libs/platform/         what every service shares: token checks, redacting logs, rate limits, HTTP hardening, health, shutdown
services/identity/     accounts, RS256 tokens, rotating refresh tokens, JWKS
services/scheduling/   doctors, slots, booking, state machine, outbox, payment-event consumer
services/billing/      one payment per appointment, sandbox provider, refunds, outbox
services/assistant/    health chat: guide search, emergency rules, optional AI, stored conversations
services/diagnostics/  lab tests: catalogue, visit times, bookings, a lab desk where a doctor enters results, reports
services/content/      home slides and notices that an admin publishes (the bell and the carousel)
services/prescriptions/  what a doctor prescribes after a visit; the patient reads it and adds the medicines to reminders
dev/                  Docker-free dev stack (runs all seven services) + seed data + e2e script + a demo doctor visit
apps/patient_app/     Flutter patient app (Riverpod, go_router, Dio)
```

## Database: MongoDB (browse it with MongoDB Compass)
**Database per service, the same in dev and production.** Each service owns one database and nothing else reads or writes it; services only talk through HTTP and events. The event bus stands in for a message broker (RabbitMQ in production), so it is shared infrastructure with a database of its own. No transactions are used, so a plain standalone MongoDB is enough (the outbox event is written inside the same document as the state change, and a single-document write is atomic).

| Owner | Database | Collections |
|---|---|---|
| Identity | `careconnect_identity` | `users`, `refresh_tokens`, `profile_members`, `profile_addresses` |
| Scheduling | `careconnect_scheduling` | `appointments` (events wait in its `pendingEvents` array until the relay publishes them), `doctor_settings`, `processed_events` |
| Billing | `careconnect_billing` | `payments`, `wallets`, `topups` |
| Assistant | `careconnect_assistant` | `conversations`, `messages`, `assistant_settings` |
| Diagnostics | `careconnect_diagnostics` | `lab_orders`, `lab_slots` |
| Content | `careconnect_content` | `banners`, `notices` |
| Prescriptions | `careconnect_prescriptions` | `visits` (who each visit is between and how far it got, built from Scheduling's events), `prescriptions` |
| Event bus | `careconnect_bus` | `bus_subscriptions`, `bus_deliveries` |

- Start: `docker compose -f infra/docker-compose.yml up -d mongo rabbitmq`
- Compass connection string: `mongodb://localhost:27017/?directConnection=true`. Open the `careconnect_*` databases and press refresh. Indexes are created on startup.
- No Docker? Use a MongoDB you already run locally (the dev stack below does exactly that) or a free Atlas cluster, and set `MONGO_URL` / `MONGO_DB` in that service's `.env`.
- Needs MongoDB 6.0+ (partial unique index with `$in` is what prevents double booking).

**One settings file per service.** `services/<name>/.env` (copied from the committed `.env.example` the first time the dev stack starts; the real `.env` is git-ignored) holds that service's port, database, token settings and, for Scheduling and Billing, the event bus. A service reads only its own file, and a real environment variable always wins over the file, which is how production is configured (no file there). Secrets never go in the `.example`.

Two helper scripts in `dev/` (both refuse a non-local MongoDB):
- `npm run db:report`: read-only. Lists every collection and its document count per database and fails if a service database holds another service's collection.
- `npm run db:split`: one-off, for data created before the split. Copies the old shared `Careconnect` database into the four new ones (services must be stopped; the old database is only read, a collection that already has data is never overwritten). Afterwards `Careconnect` is an unused backup that you can drop in Compass.

## Identity service (port 3002)
Issues RS256 access tokens (15 min) and rotating refresh tokens (30 days); publishes its public keys at `/.well-known/jwks.json`, which other services verify against (no shared secret).

| Method | Path | Notes |
|---|---|---|
| POST | /v1/auth/register | always creates a **patient**; any `role` in the body is ignored |
| POST | /v1/auth/login | uniform 401; 5 failures / 15 min per IP+email then 429; 30 failures / 15 min per IP across all emails |
| POST | /v1/auth/refresh | single-use rotation; reuse revokes the whole session (a 20 s grace covers a phone that lost the reply and retries) |
| POST | /v1/auth/logout | revokes the session |
| POST | /v1/auth/password/forgot | body `{email}`; always 202 with the same body, whether or not the address has an account; a 6-digit code (15 min, 5 tries) is emailed. Limited per IP and per address. 503 `RESET_UNAVAILABLE` when no mail is configured |
| POST | /v1/auth/password/reset | body `{email, code, newPassword}`; 204; a wrong, used or expired code is one uniform 400 `RESET_CODE_INVALID`; ends every session |
| POST | /v1/me/password | body `{currentPassword, newPassword}`; returns this device's new session, every other device is signed out; a wrong current password is 403 `WRONG_PASSWORD` (not 401, which would sign the person out) |
| POST | /v1/me/sign-out-everywhere | 204; revokes every session |
| POST | /v1/me/delete | body `{password, giveUpWalletMinor?}`; 204; deletes the account for good. 409 `UPCOMING_VISITS` while a visit is held or booked; 409 `WALLET_NOT_EMPTY` (with `walletMinor`) unless `giveUpWalletMinor` equals the exact balance; staff accounts are refused. Publishes `UserDeleted`: Scheduling cancels held visits and drops the family link, Billing deletes the wallet, the Assistant deletes the chats |
| GET | /v1/me | Bearer token |
| GET, PUT | /v1/me/profile | name, optional mobile (Indian 10-digit; +91/91/0 forms are normalised), gender, birth year; in a PUT, omitted fields stay as they are and `null` clears an optional one (the app always sends all four) |
| GET, POST | /v1/me/members | family members you book for (max 10): name, relation, gender, birth year |
| PUT, DELETE | /v1/me/members/:id | |
| GET, POST | /v1/me/addresses | saved addresses (max 10): label, contact, house/street/landmark, PIN, city, state; optional lat/lng |
| PUT, DELETE | /v1/me/addresses/:id | |
| POST | /v1/me/addresses/:id/default | the default address is the person's current location |
| POST | /v1/admin/users | admin creates doctors/admins (doctor verification is a human step) |
| PUT | /v1/admin/users/:id/status | disable/enable; disabling kills sessions |

Profile rules (all tested): everything is scoped by the user id in the token, so another person's member or address id is a 404, never readable or editable; the **client chooses the id** of a new member/address (a UUID), so a retry after a lost connection returns the same record (201 first time, 200 after) instead of creating a duplicate, and an id that belongs to someone else is a 409; a partial unique index allows at most one default address per person, the first address becomes the default, and deleting the default promotes another; members store a **birth year, not an age**, so "34 years old" never goes stale; text has length limits and rejects control characters; PIN codes are `[1-9]\d{5}`.

```
cd services/identity
npm install
npm test            # unit tests (hashing, limiter, validation)
npm run test:int    # HTTP tests incl. forged/expired/alg=none tokens, refresh reuse, role checks
npm run dev         # needs MongoDB. First admin: set ADMIN_EMAIL and ADMIN_PASSWORD once.
```
Dev signing key is generated into `.dev-keys/` (git-ignored). In production set `IDENTITY_PRIVATE_KEY_PEM` from a secret manager. Passwords: scrypt. Known limits: the login throttle is in-memory (use Redis with several instances), there is no email verification yet. Reset codes are emailed through `SMTP_URL` + `MAIL_FROM` (required in production, over TLS); in development the "email" is written to `services/identity/.dev-mail/` instead (git-ignored). Deleting an account asks Scheduling and Billing first (`SCHEDULING_URL`, `BILLING_URL`, required in production), keeps a minimal marker row for a retention window, then purges it.

## Scheduling service
```
cd services/scheduling
npm install
npm test            # domain unit tests (no DB)
npm run test:int    # integration tests on an in-memory MongoDB (no Docker; first run downloads mongod)
npm run typecheck
npm run dev         # needs MongoDB; build the event bus first (see "Event bus")
```

API (JWT bearer; roles `patient` / `doctor` / `admin`):
| Method | Path | Role |
|---|---|---|
| GET | /v1/doctors | any |
| GET | /v1/doctors/:doctorId/slots?from=YYYY-MM-DD&days=7 | any |
| PUT | /v1/doctors/me/availability | doctor |
| POST | /v1/appointments (header `Idempotency-Key`) | patient |
| GET | /v1/appointments/mine | any |
| POST | /v1/appointments/:id/cancel, /start, /complete | see source |

`POST /v1/appointments` takes an optional `forMember: {id, name, relation}` (booking for a family member). It is stored as a **snapshot on the appointment**: Scheduling never reads Identity's data, and a later rename or delete of the family member does not rewrite history. The client supplies it, which can only mislabel the caller's own visit (the visit is still theirs and still billed to them). Names are kept **out of bus events** (tested), so Billing and other consumers never receive them. A retry with the same idempotency key **and the same request** returns the original booking; the same key with a different request is a 422 `IDEMPOTENCY_KEY_REUSED`.

Booking rules (all tested): at most 3 unpaid holds per account (`TOO_MANY_HOLDS`); one person cannot have two overlapping visits (`OVERLAPPING_APPOINTMENT`), though a parent can book two family members at the same time; bookings reach at most 60 days ahead; a doctor can start a visit from 10 minutes before until 15 minutes after its slot (`TOO_EARLY` / `TOO_LATE`). A sweep every 30 s expires unpaid holds, marks a confirmed visit nobody started as NO_SHOW (`AppointmentNoShow`, which Billing **refunds in full**, because the platform cannot tell who failed to turn up), and completes a visit left open for 6 hours. Starting and completing a visit announce **`AppointmentStarted`** and **`AppointmentCompleted`** (ids and times only, like the others), which the Prescriptions service uses to know when a doctor may write a prescription.

There is no confirm endpoint: an appointment becomes CONFIRMED only when Scheduling receives `PaymentReceived` from Billing, and EXPIRED when it receives `PaymentFailed`.

## Event bus (`libs/eventbus`)
One interface (`publish`, `subscribe(consumer, types, handler)`), two transports, chosen by `EVENT_BUS`:
- `mongo` (default without `AMQP_URL`): deliveries are documents in `bus_deliveries`, one per consumer and event. A consumer claims one with a 30 s lease, retries with exponential backoff (5 attempts), then marks it `dead`. Subscriptions persist, so events published while a consumer is down wait for it. Duplicate publishes are no-ops. All services must use the same `BUS_MONGO_DB`. Limits: polling latency (about a second), and a consumer subscribed after an event was published does not receive it.
- `amqp`: topic exchange `careconnect.events`, one queue per consumer, dead-letter exchange. **Written but never run against a real broker** (no Docker or RabbitMQ on the dev laptop). Known gap to close before real traffic: unlike `mongo`, a failing handler is dead-lettered on its FIRST failure (no delayed retries), and a lost broker connection is not re-established.
- `NonRetryableError` sends an event straight to the dead letters. Ops helpers: `deadLetters()`, `replayDead()`, `pendingCount()`.

Delivery is at-least-once, so every consumer dedupes on `eventId`. The library is consumed from `dist/`, so rebuild after editing it: `cd libs/eventbus && npm install && npm run build` (10 tests: `npm test`).

## Billing service (port 3003)
```
cd services/billing
npm install
npm test            # domain unit tests
npm run test:int    # repository and HTTP tests on an in-memory MongoDB
npm run dev         # needs MongoDB and the built event bus
```
Billing creates the payment itself when it receives `AppointmentHeld` (the app may call pay a moment before that: `PAYMENT_NOT_READY`, which the app retries quietly).

| Method | Path | Notes |
|---|---|---|
| GET | /v1/payments/mine | patient |
| GET | /v1/payments/by-appointment/:appointmentId | owner |
| POST | /v1/payments/by-appointment/:appointmentId/pay | patient; body `{simulate?: "success" \| "decline"}` (sandbox only) |
| POST | /v1/payments/by-appointment/:appointmentId/pay-with-wallet | patient; no body; takes the fee from the wallet |
| GET | /v1/wallet?limit= | patient; balance, limits, history newest first (reading never creates a wallet) |
| POST | /v1/wallet/topups | patient; body `{topupId (uuid), amountMinor, simulate?}` (sandbox gateway; 409 `USE_CHECKOUT` when Razorpay is on) |
| GET | /v1/payments/config | patient; `{gateway: "razorpay" \| null}` |
| POST | /v1/payments/by-appointment/:appointmentId/checkout | patient; creates (once) the Razorpay order and returns `{keyId, orderId, amountMinor, currency}` (the public key id only) |
| POST | /v1/payments/by-appointment/:appointmentId/confirm | patient; body `{razorpayOrderId, razorpayPaymentId, razorpaySignature}`; checks the signature, asks Razorpay for the payment itself, captures if only authorised, checks order and amount, then settles once |
| POST | /v1/wallet/topups/checkout, /v1/wallet/topups/confirm | the same two steps for adding money |
| POST | /v1/webhooks/razorpay | Razorpay only: HMAC-SHA256 of the raw body with `RAZORPAY_WEBHOOK_SECRET`; settles a payment even if the app died after paying |
| GET | /v1/account/closing | patient; `{walletMinor, currency}`, used by Identity before deleting an account |

Rules: one payment per appointment (unique index); 3 attempts, a decline keeps the hold open (402 `PAYMENT_DECLINED` with `attemptsLeft`), the third gives `PAYMENT_FAILED`, emits `PaymentFailed` and the hold expires. A charge lock stops double charges. A payment that completes after the hold ended is refunded at once (`HOLD_EXPIRED`). `AppointmentCancelled`/`AppointmentExpired` void an unpaid payment and fully refund a paid one. Other codes: `NOT_PAYABLE`, `PAYMENT_IN_PROGRESS`, `PROVIDER_ERROR` (502).

There are two providers. The **sandbox** is enabled by `PAYMENTS_SANDBOX=1` and refused when `NODE_ENV=production`; without it, and without Razorpay, pay returns 501 `PAYMENTS_NOT_CONFIGURED`. **Razorpay** (real payments) switches on when `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET` and `RAZORPAY_WEBHOOK_SECRET` are all set (a partial set stops the service at start-up); a `rzp_live_` key is refused unless `NODE_ENV=production`. It uses Razorpay's hosted checkout: the server creates the order (the amount always comes from the stored payment, never from the app), the app opens Razorpay's screen (card and UPI details never reach us), and the result is trusted only after the server verifies the signature **and** fetches the payment from Razorpay. The webhook and the app's confirm can arrive in either order; the payment settles once. A late payment (hold expired, cancelled), a second payment for the same visit, or a top-up that would overfill the wallet is refunded automatically, with an idempotency key. Set the webhook URL in the Razorpay dashboard to `https://<billing address>/v1/webhooks/razorpay`. The three values live only on the server.

**Not verified against the real Razorpay:** the code was written from Razorpay's documentation and tested against a stand-in API (`services/billing/test/fake-razorpay.ts`). Run a test-mode payment with `rzp_test_` keys before relying on it.

**Wallet** (collection `wallets`, one document per user holding the balance, the newest 200 entries and its own outbox):
- Every balance change is ONE atomic update that works out the new balance from what is stored, so two simultaneous requests can never overdraw or double-credit (tested with 20 simultaneous debits and 3 simultaneous top-ups). Each change carries a key (`topup:<id>`, `pay:<paymentId>`, `refund:<paymentId>`); the same key twice is applied once.
- Limits: top-up from ₹100 to ₹5,000, balance at most ₹10,000. Wallet money cannot be withdrawn. Errors: `BELOW_MINIMUM`, `ABOVE_MAXIMUM`, `INVALID_AMOUNT`, `WALLET_LIMIT`, and for payments `INSUFFICIENT_BALANCE` (402, with `balanceMinor` and `shortfallMinor`).
- With the sandbox gateway the app labels top-ups **test money**; with Razorpay they go through checkout (one `topupId` is one order, and the money is added once however the result arrives). The app picks one `topupId` per sheet and re-sends it on every retry, so a lost connection can never add the money twice.
- Paying a visit from the wallet takes the fee with the same lock that stops double card charges and does not use up a card attempt. If the hold ended while paying, the money is given back at once. If the server dies between taking the money and marking the payment paid, voiding the payment (hold expiry or cancel) gives the money back.
- A payment is refunded to where the money came from: wallet-paid goes back to the wallet, online-paid goes back through the gateway (`PaymentRefunded.refundedTo`). Events (`WalletCredited`, `WalletDebited`) carry ids and amounts only.

## Content service (port 3006): home slides and notices

What an **admin** publishes for everyone: the promo **slides** in the Home carousel and the **notices** under the bell. It holds no personal data, so it has no events and no link to the other services except verifying Identity's tokens.

| Method | Path | Notes |
|---|---|---|
| GET | /v1/content/banners | the slides to show now: active, inside their dates, in the admin's order, at most 10. Any signed-in person. Public fields only |
| GET | /v1/content/notices | active, unexpired notices, newest first, at most 30 |
| GET | /v1/content/options | the fixed lists an admin tool offers (themes, icons, screens, notice kinds). Admin |
| GET / POST | /v1/content/admin/banners | all slides including hidden ones; create with a client-made UUID `id` (a repeat returns the first, 200) |
| PUT / DELETE | /v1/content/admin/banners/:id | change (whole slide) / delete |
| PUT | /v1/content/admin/banners-order | `{ids: [...]}`, the new order |
| GET / POST / PUT / DELETE | /v1/content/admin/notices[/:id] | the same for notices |

Checks on what an admin types: title 60 characters, subtitle 140, button text 24, notice title 80 and body 500 (too long is refused, never silently cut); theme, icon and notice kind come from fixed lists; **a slide opens an app screen from a fixed list, never a web address** (so a stolen admin login cannot point people at a look-alike site); a button needs a screen to open; a picture must be `https://`; at most 50 slides and 200 notices. Patients and doctors get 403 on every admin route.

`CONTENT_SEED=1` (the dev stack sets it) adds four sample slides and one notice **only to an empty database**; the service refuses it in production, so real patients never see invented announcements. In the app, sign in as `manager@careconnect.test` (dev password) and open Profile, Manage home content. The patient app only lets in accounts that have the **patient** role, so this dev account has both **admin** and **patient**; a pure admin account such as `admin@careconnect.test` is turned away with 'This app is for patients' (a separate admin console is the proper long-term home for this screen).
## Prescriptions service (port 3007): what the doctor prescribed

After a consultation has started, the doctor writes a **prescription** for that visit: a diagnosis, up to 12 medicines (name, dose, parts of the day, number of days, instructions), advice and a follow-up. The patient reads it in the app (**Profile > My prescriptions**, the bell, or the visit card) and adds its medicines to **Medicine reminders** in one tap.

The service never calls Scheduling. It keeps a small `visits` projection (appointment id, patient, doctor, how far it got) built from Scheduling's events, which now include **`AppointmentStarted`** and **`AppointmentCompleted`** next to the existing ones. A late, repeated or out-of-order event can never move a visit backwards. `UserDeleted` detaches the person's prescriptions (they stay as the doctor's medical record but point at nobody).

| Method | Path | Notes |
|---|---|---|
| GET | /v1/prescriptions | the signed-in patient's own, newest first (patient role) |
| GET | /v1/prescriptions/:id | one of their own. Someone else's id answers exactly like an unknown one (404) |
| POST | /v1/doctor/prescriptions | doctor only, for their own visit once it is **in consultation or completed** (not before, never after a cancel or no-show). Client-made UUID `id`: a repeat returns the first (200). One prescription per visit (a second id is 409 `ALREADY_WRITTEN`: change the first instead). At most 200 a day per doctor |
| GET / PUT | /v1/doctor/prescriptions/:id | a doctor's own; a change counts up `revision`, so the patient sees "updated" |
| POST | /v1/doctor/prescriptions/:id/withdraw | "do not follow this": the patient keeps seeing that it existed and was withdrawn, but none of its contents |
| GET | /v1/doctor/prescriptions | a doctor's own, newest first |

- Everything a doctor types is checked and **refused, never cut** (a shortened instruction could be a dangerous one), and a rejected value is never echoed back. Logs hold ids and counts only, never a diagnosis or a medicine. The patient's view carries no doctor or patient id: the app finds the doctor from the visit it already has.
- **In the app:** "Add to my reminders" makes one reminder per medicine that has parts of the day (morning 8:00 AM, afternoon 2:00 PM, evening 6:00 PM, night 9:00 PM; the person can change them), for as many days as the doctor wrote. A medicine taken only when needed gets none. A short course gets its exact alarms and **stops on its last day** even if the app is never opened again; longer or open-ended ones repeat daily and are marked finished when opened after their last day. Adding twice changes nothing and keeps the times the person set. If the doctor changes the prescription, the button becomes "Update my reminders"; if the doctor **withdraws** it, its reminders are switched off automatically, the bell says so, and the detail screen offers to remove them.
- **The doctor side is inside the app, for lab results only:** a doctor or admin account that also holds the patient role signs in and sees Profile > Lab desk. A doctor-only account still cannot use the app, so visits and prescriptions are written through the API. To see the patient side of a prescription, run ``npm run demo:prescription`` in ``dev`` (see below).
## Diagnostics service (port 3005): lab tests

**How a lab test works:** the person books tests and a 30-minute visit time, goes to the lab centre, gives the sample and pays there. A doctor (or admin) opens Profile > Lab desk, marks the sample taken, and types in the results; the report then appears in the person's app. There are no home visits, no collection fee, and no made-up reports. Booking is switched on by `LAB_ENABLED=1` (the dev stack sets it); `LAB_DEMO=1` is the same switch for dev only and the service refuses it in production. In production `LAB_CENTRE_NAME` and `LAB_CENTRE_ADDRESS` are required. Without a switch, booking answers `501 LAB_NOT_CONFIGURED`. Prices, test names and ranges are placeholders until a lab partner supplies real ones. Payment is **at the centre**, so nothing is charged online and Billing is not involved.

| Method | Path | Notes |
|---|---|---|
| GET | /v1/labs | availability, payment method, the centre (name, address, hours), categories, notice |
| GET | /v1/labs/catalog?q=&category= , /catalog/:id | tests and packages (a package lists its tests) |
| GET | /v1/labs/slots | 30-minute visit times, 08:00 to 17:30 India time, for the next 7 days (at least 1 hour ahead), with places left (`LAB_SLOT_CAPACITY`, default 3) |
| POST | /v1/labs/orders | `{orderId (UUID), items[], patient{name,memberId?,relation?,gender?,birthYear?}, slotStart}`; 201, or 200 for a repeat of the same booking; 422 `IDEMPOTENCY_CONFLICT` if the id was used for a different one; 409 `SLOT_FULL`, `SLOT_INVALID`, `TOO_MANY_OPEN`; 400 `DUPLICATE_TEST`, `UNKNOWN_ITEM`. The price is the sum of the tests, worked out here, never taken from the app |
| GET | /v1/labs/orders, /:id | the person's own orders, with a booking reference and a status timeline |
| POST | /v1/labs/orders/:id/cancel | only before the sample is collected; gives the place back |
| GET | /v1/labs/orders/:id/report | 409 `REPORT_NOT_READY` until `REPORT_READY`; names the doctor who entered it |
| GET | /v1/labs/desk/orders?status=open\|ready&q= , /desk/orders/:id | **doctor or admin only.** The queue, and one booking with the form of values to fill in |
| POST | /v1/labs/desk/orders/:id/collect | doctor or admin; marks the sample taken and the payment received (repeating it is harmless) |
| POST | /v1/labs/desk/orders/:id/report | doctor or admin; `{doctorName, note?, results[{testId,code,value}]}`; every value is required, numbers only, low/high is worked out here; once only: 409 `REPORT_EXISTS`, `SAMPLE_NOT_COLLECTED` |

Steps: `BOOKED -> SAMPLE_COLLECTED -> REPORT_READY`, or `CANCELLED` (only before the sample is taken). Older orders from the home-collection days show as the nearest of these. A time holds a fixed number of visits, decided by one atomic update, so simultaneous bookings cannot overbook it. Orders are keyed by `userId:orderId`, so another person's order is simply "not found". The service consumes `UserDeleted` and removes that person's orders. Logs hold ids and codes only, never names or results.

Not done: a real lab, online payment, report PDF download, rescheduling.
## Assistant service (port 3004)
The health chat behind the floating bubble. It answers from a built-in guide of short articles (`src/knowledge/articles.ts`) and says it does not know when the guide does not cover a question.

> **The guide was written by the developer's AI tool and has not been reviewed by a doctor.** A qualified doctor must check every article before real patients use it; then set `KNOWLEDGE.reviewed` and `reviewedBy`. Until then the app shows a notice.

How one message is handled:
1. **Safety rules first** (`src/safety.ts`): possible emergencies and thoughts of self-harm, in English, Hinglish and some Hindi, get fixed text with 112, 108 or Tele-MANAS 14416. No search, no AI. Rules cannot catch every emergency, so the notice is always visible.
2. **Retrieval** (`src/rag/retriever.ts`): BM25 over word stems and TF-IDF cosine over character trigrams (typos), joined by Reciprocal Rank Fusion. A follow-up ("how long does it last?") is searched together with the question before it. A confidence gate refuses what the guide does not cover.
3. **Answer:** the guide's own text, or, if AI is on **and** this person agreed, a short answer written by Claude from the retrieved articles only. A refusal, an error, a cut-off reply or any medicine dose in the reply falls back to the guide text.
4. **Memory:** every conversation is stored; the AI sees the last 10 messages plus the list of earlier topics. People can delete one chat or all of them, and it is a real delete.

| Method | Path (patient only) | Notes |
|---|---|---|
| GET | /v1/assistant | whether AI is available, consent, whether the guide is reviewed |
| PUT | /v1/assistant/consent | `{ai: true \| false}` and/or `{scan: true \| false}` (AI-written answers and photo scanning are agreed separately) |
| POST | /v1/assistant/scan | one photo of food or a medicine, see Photo scan below |
| POST | /v1/assistant/messages | `{conversationId, messageId, text}`; the app picks both UUIDs, so a retry is answered once |
| GET | /v1/assistant/conversations, /:id | history |
| DELETE | /v1/assistant/conversations, /:id | all, or one |
| PUT | /v1/assistant/messages/:id/feedback | `{helpful: true \| false}` |

**Retrieval quality** (`npm run eval`): on 26 health questions not used for tuning, the right article is first 92% of the time and in the top three 96% (MRR 0.95); 5 of 6 off-topic questions are refused. The questions were written by the developer, so this guards against regressions; it does not prove quality for real users.

**Turning AI on:** set `ASSISTANT_AI=anthropic` in `services/assistant/.env`, then run `ant auth login` or set `ANTHROPIC_API_KEY` there. It is paid per use. Phone numbers and emails are removed from questions and no account details are added, but the questions themselves are health data going to an outside company: the privacy policy must say so. **The live AI path has not been run yet** (no key); it is tested with a stand-in.

Limits: 30 messages per 10 minutes (emergencies are always answered), 40 AI answers a day, 1000 characters, 100 conversations per person. Message text is never logged.

**Photo scan** (`POST /v1/assistant/scan`, `src/vision.ts`, `src/scan.ts`): a person photographs a meal or a medicine pack and gets a plain-language description: for food the items, a calorie range, rough protein/carbs/fat and tips; for a medicine what it is used for, how it works, common side effects, cautions and when to see a doctor. Body: `{kind: food|medicine|auto, mediaType: image/jpeg|png|webp, image: <base64>, note?: <=200 chars}`.
- **Off by default.** It uses the same switch as the AI writer (`ASSISTANT_AI=anthropic`; `ASSISTANT_SCAN=off` turns only scanning off, `ASSISTANT_SCAN_MODEL` picks another model). While it is off the app shows "Photo scan is not switched on yet" and the endpoint answers 503. **The live model path has not been run** (no key); it is tested with a stand-in, and `api:check` never reaches a model.
- **Nothing is stored:** the photo is held in memory for one request, the answer is not saved, and the logs hold only the kind, byte count, time and outcome. A person must agree first (`scan` consent, saved separately from chat consent and deleted with the account); the app asks before the first photo and Settings → Privacy has a switch.
- **Safety:** emergency words in the note get the fixed emergency text before anything is sent (even over the daily limit); a medicine is identified only when its name is readable on the pack, never from a loose tablet's shape or colour, and a medicine the AI is "not very sure" of is not shown; any sentence that gives a dose is removed from the answer; every answer carries "estimate / not medical advice / check the pack and ask a pharmacist". The model's JSON is checked and clipped on the server (impossible numbers, over-long text, unknown values) before it reaches the app.
- **Limits:** photos are shrunk on the phone to 1280 px; 3 MB after decoding, JPEG/PNG/WebP checked by their first bytes, 20 scans a person a day (`SCANS_PER_DAY`), one at a time. Only this route reads a body larger than 100 kB, and only with a token.
## Shared platform library (`libs/platform`)
Every service gets the same behaviour from one tested place instead of three copies (15 tests):
- **Tokens:** RS256 only, with issuer **and** audience mandatory. In production a service refuses to start without `JWT_ISSUER` and `JWKS_URL`.
- **Errors:** one JSON shape; unexpected errors say "Something went wrong" and nothing else. Malformed JSON, oversized bodies (413) and bad ids are 4xx, never 500, and the reply never quotes the request back.
- **Logs:** one line per event, JSON in production (`LOG_FORMAT`), with passwords, tokens and emails redacted.
- **Limits:** a per-IP flood guard in every service (`IP_RATE_LIMIT_PER_MIN`, default 1200), on top of Identity's login and registration limits. They are in memory, so several instances of a service need a shared store (Redis) first. Behind a proxy set `TRUST_PROXY` to the number of proxies, otherwise every user shares one address.
- **Health:** `/healthz` (the process is up) and `/readyz` (its database answers). **Shutdown:** stop taking requests, finish the running ones, then close the bus and the database, with a timeout.

The library is consumed from `dist/`, so rebuild after editing it: `cd libs/platform && npm install && npm run build`.

## Design guarantees (all covered by tests)
- One active booking per doctor slot via a partial unique index: 8 concurrent bookers, exactly 1 wins.
- A state change and its event are one atomic single-document write (outbox); a relay publishes them in order, at-least-once, under a lease.
- Consumers dedupe on `eventId`; failures are retried, then dead-lettered.
- Payment sagas: a failed payment frees the slot; a cancellation refunds; a late payment on an expired hold is refunded; five simultaneous pay calls charge once.
- Killing Billing mid-flow loses nothing: the event waits and the payment appears when it restarts.
- Booking retries are idempotent; unpaid holds expire after 10 minutes.

## Run everything locally (no Docker)
Needs Node 20.19+ (NestJS 12 and the MongoDB 7 driver require it), a local MongoDB on 127.0.0.1:27017 (the dev stack only ever touches the `careconnect_*` databases listed above), and Flutter.
```
cd libs/eventbus && npm install && npm run build           # once, and after editing the library
cd ../platform && npm install && npm run build            # same
cd ../../dev && npm install && npm start                   # Identity :3002 + Scheduling :3001 + Billing :3003 + Assistant :3004 + Diagnostics :3005 + Content :3006 + Prescriptions :3007 + seed data, bound to 127.0.0.1
npm run e2e                                                # (second terminal) book, pay, decline, cancel, expire against the live stack
npm run demo:prescription                                  # (second terminal) plays a doctor's visit: a completed visit and a prescription for patient@careconnect.test
npm run api:check                                          # (second terminal) 350 checks: every endpoint, bad input, other people's data, forged tokens, limits
npm run db:report                                          # (second terminal) what each service stored, and that nothing is in the wrong database
cd ../apps/patient_app
flutter test                                               # 478 tests
adb reverse tcp:3001 tcp:3001                              # so the phone's localhost reaches this laptop
adb reverse tcp:3002 tcp:3002
adb reverse tcp:3003 tcp:3003
adb reverse tcp:3004 tcp:3004
adb reverse tcp:3005 tcp:3005
adb reverse tcp:3006 tcp:3006
adb reverse tcp:3007 tcp:3007
flutter run
```
Seeded dev accounts (password `DevOnly!Passw0rd`, public: keep the stack on localhost): `patient@careconnect.test`, `admin@careconnect.test`, and doctors `dr.rao` / `dr.shah` / `dr.iyer` at `@careconnect.test`.
A held appointment shows "Pay" and opens a payment sheet (sandbox gateway unless Razorpay is configured). Debug builds add a switch to use a declined test card (sandbox only).

## Docker (optional)
The everyday way to run this project is the Docker-free dev stack above. The Docker files exist so the services can be shipped and so the RabbitMQ transport can be exercised.
```
docker compose -f infra/docker-compose.yml up -d mongo rabbitmq                 # just the infrastructure (light)
node infra/make-dev-key.js                                                      # once: throwaway Identity signing key into infra/.env (git-ignored)
docker compose -f infra/docker-compose.yml --profile full up -d --build         # + Identity, Scheduling, Billing images (and the unused redis/minio/livekit extras)
```
- **Build context is the repository root** (`context: ..`), because the services depend on `libs/platform` and `libs/eventbus` (`file:` dependencies). Building from a service folder alone fails at `npm run build` with "Cannot find module '@careconnect/eventbus'". The Dockerfiles keep the repo's folder layout (`/app/libs/eventbus`, `/app/services/<name>`) so the lockfile link resolves unchanged. `.dockerignore` keeps `.env` files and `.dev-keys` (a private key) out of every image.
- Images run as the unprivileged `node` user on `node:24-alpine`, in production mode, with a `/readyz` health check. Identity refuses to start in production without `IDENTITY_PRIVATE_KEY_PEM` (hence the helper). Billing runs in development mode in the compose file only, because the sandbox gateway is refused in production.
- Services talk to RabbitMQ when `AMQP_URL` is set (compose does), to the Mongo bus otherwise. Each service has its own database on the one MongoDB, same names as the dev stack.
- Everything is published on 127.0.0.1 only. This stack and the dev stack use the same ports: run one or the other. If a MongoDB already runs on this machine, set `MONGO_HOST_PORT` (for example 27018) in `infra/.env`.
- **Status: the images have never been built by Docker** (not installed on the dev laptop; Windows needs WSL2, which is also not installed). What was checked instead: each Dockerfile's steps were replayed in the same folder layout with the same build-context exclusions (builds pass, production dependencies only, the event bus resolves); the resulting `dist` folders ran the seed and the whole 31-step `npm run e2e` against a throwaway MongoDB, Identity in production mode with a key, Billing in sandbox mode; the old layout was reproduced failing at the TypeScript build; the compose file parses and its Dockerfile paths resolve. Not proven: the Docker daemon itself (base image pull, layer caching, the health check, the compose networking) and anything over AMQP.
- Dependency audit of what these images ship (`npm audit --omit=dev`): 0 known vulnerabilities in all four services and both libraries (18 December 2026, after moving to NestJS 12 and the MongoDB 7 driver). Run it again before every release.

## Patient app (`apps/patient_app`)
Footer: a floating capsule, inset from the screen edges with the page showing around it, with **Home** (greeting, search, the slide carousel, next visit, medicine card, health at a glance, doctors, how a lab test works, and the bell), **My health**, **Scan** (camera: photograph a meal for its calories or a medicine pack to learn about it, see Photo scan under the Assistant service), **Emergency**, **Profile**. **Scan** opens the camera screen above the tabs. **Emergency** (a red phone icon) is not a page: it opens a sheet with *Call ambulance (108)* and *Call emergency services (112)*, each opening the phone's dialler (the person presses call; the app cannot send help, and says so), and below them **My emergency contacts**: up to ten people (name, phone number, optional who they are) the person adds, edits or removes, each with a call icon that opens the dialler with that number. Numbers are tidied to digits with an optional leading +, and anything that could dial as something else (`*#06#`, pauses, letters) is refused. The list is saved only on the phone, encrypted, per signed-in person, and removed with the account. **Doctors** and **Visits** are no longer tabs: they open above the tabs from Home (search, "Find a doctor", "Visits", the next-visit card), from Profile (My visits) and from the chat's "book a doctor", and Back returns to where they were opened. Booking and the Profile sub-screens also open full screen above the tabs.

- **Home search** opens Doctors already filtered (`/doctors?q=...`); a health tile opens My health on that tab (`/health?kind=sugar|bp|weight|heart`). Each Home section loads and fails on its own, so a server problem never blanks the health tiles.
- **My health** records blood sugar (with fasting / after meal / any other time), blood pressure, weight and heart rate by hand, shows the latest value, a trend chart (custom painter, described for screen readers) and a deletable history. Entries are validated (plausible ranges, whole numbers, lower BP number below the upper) and flagged "below / within / above usual range" using general adult reference values. This is guidance, not a diagnosis, and the screen says so.
- **Storage:** readings live **on the phone only**, encrypted (Android Keystore via `flutter_secure_storage`), one bucket per signed-in user. They are not sent to a server or shown to doctors yet, and are lost if the app is uninstalled. A Records service with sync is a later phase; the `HealthRepository` interface is where it plugs in.
- **Look and feel:** light by default, with a moon/sun icon on Home to switch (there is no dark-mode control on Profile or in Settings). The choice is saved on the phone and applied before the first frame, so there is no flash; the phone's own dark setting is deliberately **not** followed. Teal theme, cards with a thin outline, gradient header on Home and Profile (`lib/app/theme.dart`).
- **Wallet** (Profile → Wallet): balance card, history with signed amounts (+₹500 / −₹500), **Add money** (quick amounts or typed, checked against the limits before sending, "test mode" note because the gateway is a sandbox). The payment sheet offers **Pay online / Wallet** when the wallet is loaded; the wallet option is only enabled when the balance covers the whole fee, otherwise it explains the shortfall and offers Add money. Debug builds can pick a declined test card for top-ups too.
- **Type:** Inter (bundled in `assets/fonts`, SIL Open Font License, so nothing is downloaded at start-up) at a compact scale (body 13, titles 14 to 17); the phone's own font-size setting still applies (`lib/app/theme.dart`).
- **Profile hub** (Profile tab): your details with **Edit** (name, optional mobile, age, gender; renaming updates the greeting straight away), **Wallet**, **Family members**, **Saved addresses**, My visits, My health, **Settings**, Sign out.
- **Settings** (Profile → Settings): *Account and security* (Change password; Sign out of all devices), *Privacy* (AI-written answers on/off when the server offers them; Delete chat history; Privacy and your data, a plain summary of what is stored where), *Safety* (Emergency numbers), *About* (version, notes), and **Delete my account** last, in red: the person re-enters their password, ticks that they understand, and, if the wallet holds money, ticks that they give up that exact amount (the server refuses otherwise); a visit still booked blocks it. Deleting also removes the readings stored on the phone. **Forgot password?** on the sign-in screen: email, then the 6-digit code and a new password. The Privacy page is a summary, not the legal policy; Terms and a help/support contact are not included because the operator has not written or chosen them yet.
- **Real payments in the app:** when the server reports `gateway: razorpay`, "Pay" and "Add money" open Razorpay's checkout (`razorpay_flutter`, behind `CheckoutLauncher` so tests use a fake). If the connection drops after paying, the button becomes **Confirm payment** and only re-confirms: the gateway screen is never opened (or charged) a second time. Release builds carry the Razorpay keep rules in `android/app/proguard-rules.pro`.
- **Family members:** add / edit / remove people you book for (max 10). The form asks for an age and stores a birth year. A failed save keeps the sheet open and the retry reuses the same id, so a flaky connection can never create a duplicate.
- **Saved addresses:** add / edit / delete / make default (max 10). The default address is your **current location**: Home shows it as "Home · Noida" and tapping the chip opens a picker to switch or add one. There is no GPS button yet (needs location permission and a plugin), so the location is chosen from saved addresses.
- **Booking for someone else:** the booking screen asks "Who is this visit for?" (you, a family member, or add a person on the spot), the confirm dialog repeats it, and Visits and Home show "For Meera Rao (Parent)". Changing the person starts a new booking key; retrying the same one cannot double-book.
- Built in phases from the reference app: **1 Wallet (done)**, then 2 lab-test ordering with home sample collection and a simulated tracking pipeline, 3 refer and earn, 4 notifications inbox and on-device medicine reminders, 5 splash and onboarding. Not planned until real accounts exist: phone-number OTP and Google sign-in (need an SMS provider and Google configuration), a real payment gateway, real lab partners, community, supplements, heart rate by camera, step counting, GPS. Anything that needs a real lab, courier or payment partner is a clearly labelled simulation.

- **Medicine reminders** (Profile → Medicine reminders): name, optional dose, up to six daily times, switch on/off, edit, delete. They live **on the phone only** (encrypted, one list per signed-in user) and are scheduled as local notifications in India time (`flutter_local_notifications`, `timezone`); no server is involved. Alarms are *inexact* on purpose (Android may deliver a few minutes late; exact alarms need a special permission and drain the battery), they are set again after a restart, and they are cleared on sign-out and on account deletion. The lock screen shows "Time for a medicine" with no name unless the person turns the name on. The app asks for the notification permission when the first reminder is saved; if it is refused the reminder is kept and the screen says it cannot ring. This is a reminder aid, not medical advice. **Push notifications** from the server (visit changes, lab reports) are not built: they need a Firebase project and its keys.
- **My prescriptions** (Profile, the visit card, the bell): the list, then one prescription with its medicines, advice and follow-up, read-only (only a doctor writes). **Add to my reminders** makes the reminders in one tap (see the Prescriptions service for the rules); the doctor is looked up from the person's own visits, so the service never tells the app who the doctor is. A withdrawn prescription shows no medicines, only what to do, and its reminders are switched off. Reminders made from a prescription say so and show their last day, and a finished course no longer rings.
- **Refer & earn** (Profile): every account gets a code (`GET /v1/me/referral`, created on first use); sign-up takes an optional code and refuses unknown ones. Rewards are **off** (`REFERRAL_REWARD_MINOR=0`) until someone decides who funds them; the screen says so.
- **Welcome screens:** four pages shown once on a fresh install (flag `ui.onboarded.v1`), with Skip.
- **Health assistant:** a round chat button bottom-right on every tab opens a full page with suggestions, sources, related topics, call buttons for emergencies, Book a doctor, helpful / not helpful, and a history you can reopen or delete.
- **Home slides** (carousel under the Home header): promo cards an admin publishes through the Content service, each with a title, a line of text, an optional button, a colour theme and an icon, all drawn by the app (no copied artwork). The button opens an app screen from a fixed list, never a web address. They auto-advance every 6 seconds (paused while touched, and when the phone's "remove animations" setting is on), show page dots, and the whole row is hidden when there is nothing to show or the server cannot be reached.
- **Bell** (top right of Home, with an unread count): one list of what needs attention, put together on the phone: notices an admin published (important ones first), a visit waiting for payment, confirmed visits in the next 7 days, a lab report that is ready (opens it), a sample collection within 48 hours. Tapping a note marks it read and opens the screen it is about; which notes were read is kept on the phone only (per signed-in person), with **Mark all read**. The same page has **Your alarms**: a summary of the medicine reminders and the **Appointment alarms** switch (also in Settings).
- **Appointment alarms:** a notification a day before and an hour before every *confirmed* visit, scheduled by the phone itself (nothing is sent anywhere), on by default and switchable. The text says only the time, never the doctor or who the visit is for, because a lock screen can be read by anyone nearby. They are re-worked whenever the visits change, cleared on sign-out and when the account is deleted, and use ids that cannot clash with medicine reminders.
- **Diagrams:** My health shows each latest reading on a three-band bar (below, usual, above) with a marker, using the same limits as the "below / within / above usual range" chip, with the numbers written under the bar so colour is never the only cue; blood pressure gets one bar for each number, and weight (or an old sugar reading with no recorded situation) gets none. Home and the lab list explain **how a home lab test works** as a four-step zig-zag diagram that grows with the phone's font size instead of clipping. All of it is drawn in code, original artwork. "General guidance for adults. Not a diagnosis."
- **Manage home content** (Profile, admins only): a list of slides and notices with switches to show or hide, edit with a live preview, move up or down (or drag), delete with a confirmation. Only a person with the admin role sees the row, and the page refuses everyone else; the Content service enforces the same on every admin route. **The patient app only lets in accounts that have the patient role**, so a pure admin account is turned away ("This app is for patients"). For development, `manager@careconnect.test` (dev password) has both roles. In real use the clinic would give a staff member both roles until a separate admin console exists.

## Status
- Verified by automated tests: shared platform library 15; Assistant 28 unit + 22 HTTP; Scheduling 20 unit + 39 integration (incl. the 8-way booking race, the booking rules, the payment events and booking for a family member); Billing 11 unit + 69 integration (incl. concurrent pay, refunds, late payments, and the wallet: 20 simultaneous debits, idempotent top-ups, refund to wallet vs card, crash recovery); event bus 10; Identity 18 unit + 51 HTTP (incl. cross-user isolation, idempotent creates, the one-default-address rule); Prescriptions 10 integration (who may write and read, event order, validation, change and withdraw, account deletion); Flutter 478 (the animated logo, emergency contacts, prescriptions and the one-tap reminders, Home slides and notices, the admin screen for them, the bell and appointment alarms, the health and lab-journey diagrams, the floating footer, photo scan, labs, welcome pages, refer and earn, medicine reminders, the chat, API client, router guard, appointment rules, login, booking and payment flows, whole-app shell with Home/search/deep links, Health Tracker, theme toggle and persistence, profile, family, addresses, location chip, booking for a member, wallet: top-up limits and retries, pay from wallet, stale-balance refresh).
- Verified live with `npm run api:check`: 350 checks over HTTP against all seven running services (including lab orders, referral codes, the Content service and prescriptions). Content has 9 and Prescriptions 10 HTTP integration tests of their own. The compiled services were also run in production mode (production dependencies only) through the seed and the e2e.
- Verified live against the running stack (`npm run e2e`, 31 steps): book, payment created from the event, decline, retry, confirm via event, cancel and refund, three declines and expiry, slot freed; the wallet (top-up, same id twice adds once, declined top-up, pay from wallet, cancel refunds to the wallet, empty wallet refused with the shortfall, wallets private to their owner, using throwaway users so your own wallet is untouched); plus killing and restarting Billing mid-flow. The wallet screens, Add money, paying from the wallet and a cancel were also driven on a real phone.
- Not yet run: the RabbitMQ transport (needs a broker; none on the dev laptop), the Docker images (fixed and replayed step by step without Docker, never built by Docker: see the Docker section), a real payment gateway and webhook, Notification/Video/Records services, a doctor app (prescriptions are written through the API for now), CI.
