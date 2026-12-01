# Fix the slow upload: rclone is hitting Google's shared quota

## What is actually happening

The upload is not limited by your Mac, Wi-Fi, or SSD. A verbose test upload of
one 48 MB clip transferred at 1.79 MiB/s and then failed with:

```
googleapi: Error 403: Quota exceeded for quota metric 'Queries' and limit
'Previous quota: Requests per minute' of service 'drive.googleapis.com'
for consumer 'project_number:202264815644' … reason: RATE_LIMIT_EXCEEDED
```

`project_number:202264815644` is **rclone's shared OAuth client** — the default
login every rclone user gets. Google has cut ("Previous quota") that project's
per-minute request quota and it is exhausted almost all the time. Every rclone
list/upload request randomly gets a 403, rclone retries, and the transfer looks
like it is crawling or frozen (3 B/s, absurd ETAs, minutes with no file
appearing).

**Fix: give rclone your own OAuth client ID.** It is free, takes ~10 minutes,
and moves you onto your own quota. This is exactly what rclone warned about at
setup: "shared client_id is being retired … create your own".

## 1. Create a Google Cloud project

1. Open <https://console.cloud.google.com/projectcreate>.
2. Project name: `rclone-upload` → **Create**.
3. If your Drive account is a school/Work account and cannot create projects,
   create the project with a personal Gmail instead — that is fine, the Drive
   account only needs to be added as a test user in step 3.

## 2. Enable the Drive API

Open <https://console.cloud.google.com/apis/library/drive.googleapis.com> with
the new project selected → **Enable**.

## 3. OAuth consent screen

Open <https://console.cloud.google.com/apis/credentials/consent>:

- User type: **External** → Create.
- App name: `rclone uploader`; enter your support email and developer email.
- Scopes: you can leave the default; rclone will request Drive access.
- **Test users**: add the Google account that owns the Drive
  (`cbrilianto@student.ciputra.ac.id`) → Save.
- Leave the app in **Testing** for now (its refresh token lasts 7 days; the
  upload will finish long before that).

## 4. Create the OAuth client

Open <https://console.cloud.google.com/apis/credentials>:

1. **Create credentials** → **OAuth client ID**.
2. Application type: **Desktop app**; name: `rclone desktop` → **Create**.
3. Copy the **Client ID** and **Client secret**.

## 5. Point rclone at it

Pause the uploader first (`space` in the Terminal, or `q` to quit safely).
Then either hand me the two values, or run this yourself:

```sh
cd "/Users/rejuvenation/Data C (General)/Projects/Personal/FootageUploader"

./bin/rclone config update gdrive \
  client_id=YOUR_CLIENT_ID.apps.googleusercontent.com \
  client_secret=YOUR_CLIENT_SECRET \
  --config ./rclone.conf

./bin/rclone config reconnect gdrive: --config ./rclone.conf
```

The reconnect opens a browser:

1. Sign in as the **Drive owner** (`cbrilianto@student.ciputra.ac.id`).
2. Google shows "Google hasn't verified this app" — that is expected for your
   own app: **Advanced → Go to rclone uploader (unsafe)**.
3. Approve the Drive access. The Terminal should print `Got code`.

## 6. Restart the upload

Double-click **Start Upload.command** again (press space to start). The run
re-checks Drive first, skips everything already uploaded, and continues with
Batch 01. Nothing is lost or duplicated.

## If you would rather not touch Google Cloud

- **Wait/retry** — the shared quota sometimes recovers for a few minutes, but
  it will keep happening; 76 GB this way is unreliable.
- **Google Drive web upload** — uses Google's own quota (no 403), but you lose
  the batching, resume and per-file verification; you would have to drag the
  nine `Batch NN` folders by hand and check them yourself.
- **Google Drive for Desktop** — also uses Google's own quota, but it mirrors
  folder names onto Drive unless you copy the clip files manually into the
  synced folder.
