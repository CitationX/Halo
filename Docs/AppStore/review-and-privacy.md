# App Review notes and privacy label

## Notes for App Review (paste into App Store Connect › App Review Information › Notes)

Halo is a viewer for the video a Rivian vehicle records to a USB drive. Reviewers won't have a Rivian drive, so the app includes a sample:

1. Launch Halo.
2. On the first screen, tap **Try Sample Videos**. A 26-second clip from the vehicle's four cameras opens.
3. Tap the clip to play it. Try **Cameras / 360° / Top** at the top right, the ⚡ trigger marker on the timeline, and the share button (Export).
4. **Close Sample** in the sidebar returns to the first screen.

To use a real drive: plug a USB drive into the device and tap **Open Drive**, then pick a folder. Halo reads files only from the folder the user picks.

No account or login is needed. The app makes no network requests of its own (Apple Maps draws the maps).

Halo is an independent app and is not affiliated with Rivian. The name and description refer to Rivian only to say which vehicles the app works with.

## App Privacy ("nutrition label") answers

- **Do you or your third-party partners collect data from this app?** No.
- Result shown on the App Store: **Data Not Collected**.

Reasoning: all video, location (from the video files) and calibration data are processed on the device and never sent to the developer or third parties. Maps are rendered by Apple's MapKit, which Apple does not count as developer data collection.

## Permissions the app asks for

| Permission | When | Text shown |
|---|---|---|
| Photos (add only) | First "Save to Photos" | "Halo saves the videos you export to your photo library." |
| Files (folder picker) | Open Drive | System picker, no prompt text |

## Export compliance

The app uses no encryption beyond what the OS provides; `ITSAppUsesNonExemptEncryption = NO` is set in the iOS Info.plist.
