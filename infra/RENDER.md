# Deploying the Health Hub backend to Render (demo)

Use made-up data only. This setup has not had a security or privacy review for real patients.

## 1. Database (MongoDB Atlas)
1. Create a free cluster, in or near Singapore.
2. Add a database user with a long random password.
3. Under Network Access, allow `0.0.0.0/0`. Free Render services have no fixed address, so the password is the only lock.
4. Copy the connection string (`mongodb+srv://...`).

## 2. Secrets
    node infra/make-render-secrets.js
This writes `infra/.env.render`, which git ignores.

## 3. Render
1. Commit and push `render.yaml` to GitHub.
2. In Render choose **New > Blueprint** and pick the repository.
3. When asked, paste the Atlas string as `MONGO_URL` for each service. For identity also paste the three values from `infra/.env.render`.
4. Check that each service address matches the one in `render.yaml`. If Render added a suffix, correct the addresses in `render.yaml`, `infra/seed-render.js` and `infra/build-release-apk.ps1`.

## 4. Demo doctors
    node infra/seed-render.js

Then remove `ADMIN_EMAIL` and `ADMIN_PASSWORD` from the identity service.

## 5. App
    powershell -ExecutionPolicy Bypass -File infra\build-release-apk.ps1
The APK is `apps/patient_app/build/app/outputs/flutter-apk/healthhub.apk`. It is signed with the debug key: fine for
sharing a demo, not for the Play Store.

## Limits of the free plan
- A service sleeps after 15 idle minutes and takes about a minute to wake. The app gives up after 10 to 15 seconds, so
  the first screens after a break can show "can't reach the server". Wait a minute and retry, or use a paid instance.
- The workspace gets 750 instance hours a month, shared by all seven services.
- Password-reset email does not work (no provider set, and free services cannot use the usual mail ports).
- Payments are pretend: no money moves, and anyone with an account can top up test money.
- AI chat answers are off; the built-in health guide replies.
