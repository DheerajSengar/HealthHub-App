# Health Hub: Telehealth and Clinic Booking (Project Charter)

Working name: **Health Hub**. Status: finalised scope, v0.1.

## 1. Problem
Patients in smaller cities struggle to find a doctor, book a slot, consult remotely and keep their records and prescriptions in one place. Clinics juggle phone calls, paper slips and WhatsApp.

## 2. Users and apps (Flutter)
| App | Users | Platforms |
|---|---|---|
| Patient app | Patients, family members | Android, iOS |
| Doctor app | Doctors, clinic staff | Android, iOS, Web |
| Admin console | Clinic admin, support | Web (Flutter Web) |

## 3. MVP scope
**In:** sign-up/login with roles, doctor profiles and weekly availability, slot search and booking with payment hold, video consultation, consult notes, e-prescription (PDF), medical record timeline with file upload, notifications and reminders, invoices.
**Out (later):** insurance, pharmacy ordering, lab integration, ABDM/FHIR export, multi-clinic chains, AI summaries.

## 4. Services
| Service | Owns | Talks to |
|---|---|---|
| **Gateway/BFF** | nothing (stateless) | all, via REST/gRPC |
| **Identity** | users, roles, consent, devices (authn by Keycloak) | all via JWT |
| **Scheduling** | doctors' availability, slots, appointments | emits appointment events |
| **Video** | consult sessions, room tokens (LiveKit SFU) | consumes appointment events |
| **Records** | encounters, notes, documents, access audit | stores files in object storage |
| **Prescription** | prescriptions, drug catalog, PDF generation | emits PrescriptionIssued |
| **Billing** | fees, payment intents, invoices, refunds | payment gateway webhooks |
| **Notification** | templates, push/SMS/email delivery log | pure event consumer |

Each service has its own database and publishes events through a transactional outbox to RabbitMQ.

## 5. Key events (contracts in `contracts/events`)
`AppointmentHeld`, `AppointmentConfirmed`, `AppointmentCancelled`, `ConsultStarted`, `ConsultEnded`, `PrescriptionIssued`, `InvoiceCreated`, `PaymentReceived`, `PaymentFailed`, `RecordAccessed`.

## 6. Core flows

### 6.1 Booking saga (choreography)
```mermaid
sequenceDiagram
    participant P as Patient app
    participant SCH as Scheduling
    participant BUS as RabbitMQ
    participant BIL as Billing
    participant NOT as Notification
    P->>SCH: POST /appointments (slot, Idempotency-Key)
    SCH->>SCH: tx: slot HELD for 10 min + outbox
    SCH-)BUS: AppointmentHeld
    BUS-)BIL: AppointmentHeld
    BIL->>BIL: create payment intent
    BIL-->>P: payment sheet (via BFF)
    P->>BIL: pays (gateway)
    BIL-)BUS: PaymentReceived
    BUS-)SCH: PaymentReceived
    SCH->>SCH: HELD to CONFIRMED + outbox
    SCH-)BUS: AppointmentConfirmed
    BUS-)NOT: AppointmentConfirmed
    NOT->>P: push and reminder schedule
    Note over SCH: Hold expires or PaymentFailed: release slot, emit AppointmentCancelled
```

### 6.2 Video consult
```mermaid
sequenceDiagram
    participant PA as Patient app
    participant DA as Doctor app
    participant VID as Video service
    participant LK as LiveKit SFU
    participant REC as Records
    PA->>VID: POST /sessions/join (appointmentId)
    VID->>VID: check read-model: CONFIRMED, caller is participant, within window
    VID-->>PA: short-lived LiveKit token
    DA->>VID: join (same checks)
    PA->>LK: WebRTC (SRTP encrypted)
    DA->>LK: WebRTC
    DA->>VID: end consult
    VID-)REC: ConsultEnded (via bus)
    REC->>REC: create encounter draft
    DA->>REC: add notes, then Prescription issued
```

## 7. Appointment state machine
`HELD → CONFIRMED → IN_CONSULT → COMPLETED`; `HELD → EXPIRED`; `CONFIRMED → CANCELLED | NO_SHOW`. Implemented and unit-tested in `services/scheduling/src/domain`.

## 8. Security, privacy and compliance (health data is the highest-risk category)
- No PHI (diagnosis, drug names, free-text notes) in push payloads, logs, analytics or crash reports.
- Records are encrypted at rest; documents in private object storage with short-lived signed URLs.
- **Every read of a patient record writes an immutable audit entry** (`RecordAccessed`), visible to the patient.
- Explicit consent screen; per-doctor access grants; patient can revoke and request deletion.
- Role-based access: patient sees own data only; doctor sees only patients with an appointment or grant; admin sees no clinical content.
- Mobile: biometric lock, secure storage, screenshot block on record and consult screens, certificate pinning.
- Video: WebRTC DTLS-SRTP; tokens expire quickly and are scoped to one room.
- Verify the legal basis for your market before launch with a qualified professional. For India, review the Telemedicine Practice Guidelines (2020), the DPDP Act (2023) and doctor registration verification (NMC). For the US, HIPAA. This charter is not legal advice.

## 9. Flutter concepts this project exercises
Adaptive UI (mobile/web), role-based routing with go_router guards, Riverpod state, Drift offline cache of appointments and records, forms with validation (intake, notes), camera and file upload, WebRTC via `livekit_client`, platform channels (screenshot block, call-style notifications), local and push notifications, PDF viewing and generation, payments SDK, biometrics, deep links (join consult), animations and custom painting (vitals charts), i18n (English/Hindi), accessibility, isolates (PDF/image work), flavors, CI/CD and store release.

## 10. Build phases
| Phase | Deliverable |
|---|---|
| 0 | Repo, compose stack, CI, contracts, ADRs (this scaffold) |
| 1 | Identity (Keycloak realm, roles) and Flutter login with role routing |
| 2 | Scheduling: availability, slots, booking, state machine; patient and doctor lists |
| 3 | Event bus, outbox relay (done: Mongo transport live, RabbitMQ transport written but unrun); Notification service (not started) |
| 4 | Billing and booking saga, payment sandbox (done: sandbox only, no real gateway or webhook yet) |
| 5 | Video service and consult screen |
| 6 | Records and audit trail, file uploads |
| 7 | Prescription and PDF |
| 8 | Observability (traces), security review, load and chaos tests |
| 9 | Admin console, i18n, accessibility, pilot with a real clinic |

## 11. Success criteria
1. A patient books, pays, joins video and receives a prescription PDF end to end.
2. Two patients racing for one slot: exactly one wins (DB-enforced).
3. Killing Notification does not block booking; events deliver after recovery.
4. Every record read appears in the patient's access log.
5. Contract tests fail CI on breaking API or event changes.

## 12. Stack decisions (ADR-001)
NestJS (TypeScript) services, MongoDB per service (database-per-service; a standalone server is enough because no transactions are used, the outbox event lives in the same document as the state change; Compass as the GUI; Atlas free tier is an option), RabbitMQ in production behind a small event-bus interface (a MongoDB-backed transport stands in for it in local dev, since Docker is not installed), a small in-house Identity service issuing JWTs (Keycloak is too heavy for 8 GB dev machines), MinIO (S3-compatible, optional), LiveKit (cloud free tier), OpenTelemetry. MongoDB 6+ is required for the partial-index guarantee that prevents double booking. Flutter with Riverpod, go_router, Drift, Dio, generated OpenAPI client, Melos monorepo.

## 13. ADR-002: family members, addresses, booking for someone else
- **Who owns the data:** Identity owns the person's profile, family members and addresses (`profile_members`, `profile_addresses`). They are account data, not clinical data, and every query is scoped by the user id in the token, so one person's id is never readable by another (404, not 403, so ids cannot be probed).
- **Client-chosen ids:** the app generates the UUID of a new member or address. A retry after a lost connection then returns the same record instead of creating a duplicate, with no idempotency-key table. An id that belongs to someone else is a 409.
- **Booking for a family member copies a snapshot** `{id, name, relation}` onto the appointment instead of Scheduling looking the member up in Identity. This keeps services decoupled (Scheduling works with Identity down) and keeps history stable if the member is renamed or removed. The client supplies it; the worst a caller can do is mislabel their own visit. **Names stay out of events** (tested), so Billing and future consumers never receive a relative's name; a consumer that needs one must be given a reason and a consent decision first.
- **Birth year, not age:** members store a birth year so ages never go stale; the app asks for an age and converts.
- **Default address = current location:** at most one default per person (partial unique index); the first address becomes the default and deleting the default promotes another. Real GPS and map pins are deferred until the app has location permission handling and a maps key.
- **Theme:** light by default; dark mode is an explicit user choice (icon and Profile switch), saved on the device and applied before the first frame. The phone's system dark setting is intentionally not followed.
- **Reference-app features:** anything that needs a real lab, courier, SMS or payment partner (sample collection, live tracking, OTP login, wallet top-up) will first be built against a clearly labelled simulation behind an interface, like the sandbox payment gateway, and the README keeps the list of what is real and what is simulated.

## 14. ADR-003: wallet
- **Owner:** Billing. Money is Billing's job, so the wallet lives next to payments and uses the same provider interface for top-ups and the same lock for claiming a payment.
- **One document per user, one atomic write per change.** The balance, the newest 200 entries and the outbox are in one `wallets` document. Each change is a single `findOneAndUpdate` with an aggregation-pipeline update that computes the new balance from the stored one, with the guards in the filter (key not already present; enough balance for a debit; room under the cap for a top-up). That gives idempotency and no overdraft without transactions. Trade-off: idempotency only covers the last 200 entries; older keys are not remembered, which is fine because keys are tied to a payment or top-up that has a short life, and a full ledger collection is the upgrade path if audit needs more.
- **Client-chosen top-up id** (same idea as ADR-002 ids): a retry re-sends the id, the money is added once.
- **Refund goes where the money came from** (`paidVia`), so a wallet-paid visit never turns into a card refund. A payment is `method: online | wallet | free` ("online", not "card", keeps card vocabulary out of events by design, which a test enforces).
- **Money is not withdrawable** and balance and top-up sizes are capped, which keeps the wallet a prepaid balance rather than a stored-value account that would need extra regulation. Real top-ups need a real gateway; until then they are labelled test money in the app.
- **Events carry ids and amounts only** (`WalletCredited`, `WalletDebited`); no names, no card data.
- **Typography:** Inter, bundled (no runtime font download, works offline, no third-party request that would reveal the device), compact scale set once in the theme.

## 15. ADR-004: database per service and one settings file per service
- **Decision:** Identity, Scheduling and Billing each own one MongoDB database (`careconnect_identity`, `careconnect_scheduling`, `careconnect_billing`) and each has its own `services/<name>/.env`. The dev stack used to give all three one database; that hid the boundary (a service could read another's collections without anyone noticing) and differed from production.
- **The bus is infrastructure, not a service.** `MongoBus` stands in for RabbitMQ, so its subscriptions and deliveries live in their own database (`careconnect_bus`), the way a broker keeps its own state. Scheduling and Billing must point at the same bus database; `dev/layout.ts` checks that.
- **Settings:** a service loads only its own `.env` at startup (Node's `process.loadEnvFile`, imported before any config module). A real environment variable always wins over the file, so production sets variables and ships no file. `.env.example` is committed, `.env` is git-ignored, and secrets stay out of the examples.
- **Guard rails:** the dev launcher refuses a layout where two owners share a database, or one still points at the old shared `Careconnect`, and refuses a non-local MongoDB (the dev accounts have a public password). `npm run db:report` (read-only) fails if a database holds another service's collection.
- **Migration:** `npm run db:split` copies the old shared database into the new ones without changing it (services stopped, existing target data never overwritten, counts verified). The old database is then an unused backup.
- **Cost:** no cross-service queries, joins or shared transactions. That is the point: data a service needs from another arrives by event (for example Billing creates the payment record from `AppointmentHeld`) or over HTTP.

## 16. ADR-005: one shared platform library and stricter launch rules
- **Decision:** token checks, logging, rate limits, HTTP hardening, health checks and shutdown live in `libs/platform`, used by every service. Before, Scheduling and Billing each had their own copy of the token check, with the same weakness: the audience was never checked, and the issuer only when `JWT_ISSUER` happened to be set. It holds no business rules and no data access, so services stay independent.
- **Fail closed:** a production service without its signing key, `JWT_ISSUER` or `JWKS_URL` does not start.
- **An idempotency key belongs to one request.** Re-using it with a different slot or person is refused (422) instead of silently returning the earlier booking, which would have told the user the wrong visit was booked.
- **Nobody starts the visit: full refund.** The platform cannot tell whether the doctor or the patient was missing, so it does not keep the money. A no-show fee would need attendance evidence (the video service) first.
- **Overlap is per person, not per account,** so a parent can book two children at the same time with two doctors.
- **Limits are in memory.** Correct for one instance of each service; several instances need Redis, and that is a launch task, not a hidden assumption.

## 17. ADR-006: health assistant
- **Own service and database.** Chats are health data, so they live apart from accounts and payments, are never logged and can be deleted by the person.
- **The guide is the only source of medical content.** AI may reword retrieved passages, never add facts. Outside the guide the answer is "I do not know" plus Book a doctor.
- **Safety does not depend on a model.** Emergency rules run first with fixed replies, and rate limits never block them.
- **No doses, no diagnosis.** A test keeps doses out of the guide, and an AI reply that contains one is thrown away.
- **AI is off by default and opt-in per person,** because it sends questions to an outside company and costs money.
- **In-memory search, no vector database.** Under a hundred articles do not need one; a dense-embedding ranking can join the fusion later if the evaluation shows it helps.

## 18. ADR-007: deleting an account
- **One request, then events.** Identity checks the password and asks Scheduling (open visits) and Billing (wallet) with the person's own token, then deletes. Scheduling, Billing and the Assistant each remove what they hold when they receive `UserDeleted`, so no service reaches into another's database.
- **Refuse rather than lose.** A visit still held or booked blocks deletion (409 `UPCOMING_VISITS`): cancelling is the person's decision and has refunds attached. Wallet money blocks it too (409 `WALLET_NOT_EMPTY`) unless the app sends `giveUpWalletMinor` equal to the exact balance, so giving money up is an explicit act on the exact amount, never a side effect. Wallet money cannot be withdrawn anyway; a refund-to-source path is a later option if the operator wants one.
- **A marker, not a hole.** The user row becomes an anonymous marker (email `deleted:<id>`, no name, no password hash, no roles) kept for a retention window so the event can be relayed and ids in old records still resolve, then purged. The email address can be registered again as a new person.
- **Staff accounts are not self-deletable** (403): an operator removes them.
- **Events carry ids only** (`userId`, and the amount given up).

## 19. ADR-008: real payments with a hosted gateway
- **Hosted checkout.** Card and UPI details are typed on Razorpay's screen and never reach the app or the servers, which keeps the card-data burden off us.
- **The server decides the amount,** always from the stored payment or top-up, never from the request. The order is created once (a charge lock claims it), so double taps and retries share one order.
- **A result is a claim until verified.** The app sends the checkout signature; the server checks it, then fetches the payment from the gateway and checks status, order, amount and currency. The webhook (raw-body HMAC with its own secret) does the same settling, so a phone that died after paying still ends correctly. Both paths settle through one idempotent function.
- **Money that should not be kept is given back automatically:** a payment after the hold ended, a second payment for one visit, a top-up that would overfill the wallet. Refunds carry an idempotency key.
- **Configuration fails closed:** a partial Razorpay setting stops the service; a live key is refused outside production; the gateway address can only be overridden outside production (for the test stand-in); the sandbox stays refused in production.
- **Not yet proven against the real service** (see README): it needs a test-mode run with real `rzp_test_` keys.
## ADR-009: Lab tests are a separate Diagnostics service, run as a visit to the centre

**Decision.** Lab tests live in their own service (`services/diagnostics`, port 3005, database `careconnect_diagnostics`). The person books tests and a 30-minute visit time, goes to the lab centre, gives the sample and pays there. A doctor or admin signed in to the app opens the lab desk, marks the sample taken and types in the results; the report then shows in the person's app with the doctor's name. Nothing is simulated or made up: the results are exactly what the doctor entered. There is no home collection.

**Why.** Booking, visit times, status and reports are a different business capability from visits and money, and a real partner lab will plug in behind this service without touching the others. A lab that checks people in and a doctor who types results needs no courier, no tracking and no invented data. Values are validated and low/high is worked out on the server, and a report can be sent once only, so a slip cannot silently change what a patient was told. Paying at the centre avoids tying Billing (whose payments are keyed on an appointment) to a second kind of order.

**Consequences.** Replacing the simulator with a partner means a new adapter and webhook; the catalogue and prices must come from them. Online prepay needs Billing to support more than appointments.

## ADR-010: Home content is a separate Content service, and slides can only open app screens

**Decision.** The Home slides and the notices under the bell live in their own service (`services/content`, port 3006, database `careconnect_content`). Admins write them; every signed-in person reads the active ones. A slide's action is one of a fixed list of app screens, never a web address, and pictures must be `https://`.

**Why.** Marketing copy changes weekly and must not need an app release or a change to Identity or Scheduling, and it holds no personal data, so it needs none of the event plumbing. An admin account is the most valuable thing to steal: if a slide could open any URL, a stolen login would let an attacker send every patient to a look-alike sign-in page. A fixed list of screens removes that. Text limits are enforced by refusing, not truncating, so a sentence is never cut into something that misleads.

**Consequences.** Adding a new screen a slide may open means adding it to the list in the service and in the app. Images are only linked, not uploaded; an upload path needs storage and scanning first. Reminders and appointment alarms stay on the phone (they are personal and need no server).

## ADR-011: Prescriptions are a separate service that learns about visits from events

**Decision.** A doctor's prescription lives in its own service (`services/prescriptions`, port 3007, database `careconnect_prescriptions`). It never calls Scheduling: it keeps a small projection of visits (appointment id, patient, doctor, how far it got) built from Scheduling's events, so Scheduling now publishes `AppointmentStarted` and `AppointmentCompleted` too. A doctor may write only for their own visit once the consultation has started; a patient reads only their own; a prescription is one per visit and is changed or withdrawn, never deleted. The app joins a prescription to the visit it already has to show the doctor's name, so no name is stored or sent.

**Why.** A prescription is clinical data with its own access rules, retention and, one day, a doctor-facing app and pharmacy links; it does not belong in the booking or money services. Events keep the services independent (Prescriptions keeps working while Scheduling is down) and carry ids only, as everywhere else. A rank on the projected status makes late, repeated and out-of-order events harmless. Refusing instead of cutting over-long text, never echoing it back and keeping it out of logs follow from it being medical information. Withdrawing instead of deleting means a patient who already added the medicines to reminders is told to stop, and the app switches those reminders off.

**Consequences.** If Scheduling is restored from a backup, visits that already started are not re-announced, so a doctor could not write for them until the events are replayed. Deleting an account detaches its prescriptions (they stay as the doctor's record) instead of erasing them. Reminders made from a prescription are copied onto the phone, so a change by the doctor reaches them only when the patient taps Update; a withdrawal is applied automatically the next time the app loads the list. Until there is a doctor app, prescriptions are written through the API (`npm run demo:prescription` plays one visit).
