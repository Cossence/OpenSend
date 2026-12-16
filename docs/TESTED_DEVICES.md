# Tested phones

Phones OpenSend has been checked with, and how fast it was. Numbers depend a lot
on the cable and port: many USB-C cables that come with phones are USB 2.0
(480 Mbit/s), which caps copies at roughly 25–40 MB/s whatever the phone.

## Add your phone

1. Connect the phone and open it in OpenSend.
2. Choose **Help ▸ Test Connection Speed…**. It copies a few photos to a
   temporary folder on the Mac and deletes them afterwards; nothing on the
   phone changes.
3. Click **Copy Report** and paste it into a new issue titled
   "Tested: <phone model>", or add a row below in a pull request.

## Results

| Phone | Android | Mac | USB link | Copy to Mac | Folder listing | Notes |
|---|---|---|---|---|---|---|
| Samsung Galaxy S23 Ultra (SM-S918B) | One UI | MacBook Pro 16-inch 2019 (Intel), macOS 26.7 | USB 2.0 (480 Mbit/s) | 25.7–27.0 MB/s (MTP; app speed test: 2 files, 199.8 MB in 7.4 s) | 310 items in 0.25–0.33 s | Tested Dec 2026. Backup found 2,015 new photos and videos (12.09 GB) in about 5 s. Thumbnails, Quick Look, photo backup, Stop between files, whole-phone scan (29,198 items in 34 s). Phone must be unlocked once per connection. |

## What's checked on each phone

Automated checks (`Tests/DeviceKitTests/RealPhoneTests.swift`) run against a real
phone when asked:

```
OPENSEND_PHONE_TEST=1 OPENSEND_KALAM_PATH=$PWD/Engine/build/kalam.dylib swift test --filter RealPhone
```

| Check | Changes the phone? |
|---|---|
| Storages, folders, a small file copied to the Mac | No |
| Fast listing and phone thumbnails match the slow path | No |
| Whole-phone scan (one batch request) | No |
| Backup plan, copying 5 photos, resuming | No |
| Stop finishes the current file, then stops; nothing cut short | No |
| Folder copy by handle | No |
| Speed test and USB link speed | No |
| A file over 4 GB (`OPENSEND_PHONE_BIG=1`, if the phone has one) | No |
| Upload with Android-safe names, Stop during upload, move, rename, delete (`OPENSEND_PHONE_WRITE=1`) | Yes, only inside `/Download/OpenSend Test`, which is deleted afterwards |
