# Zone Beeper

Zone Beeper is a SwiftUI app that displays heart rate during an outdoor walk and speaks pace prompts to help you stay within a target range. The default is **120–140 BPM**; set your own lower and upper limits before starting a walk.

The app uses HealthKit for workouts and heart-rate data, and AVFoundation for speech. It has no third-party dependencies or backend services.

## How it works

Tap the target range to edit it, then tap **Start Walk** and grant Health access. The range is saved on the device and can be changed between walks. Both limits must be whole numbers from 30 to 250 BPM, with the lower limit below the upper limit. The app does not calculate a personalized Zone 2 range.

The screen shows the latest heart rate, rounded to a whole number, and the workout or alert status. For the default range:

| Condition | Spoken prompt |
| --- | --- |
| Below 120 BPM for at least 15 seconds | “speed up, … BPM” |
| Above 140 BPM for at least 15 seconds | “slow down, … BPM” |
| Back within 120–140 BPM after an out-of-range alert | “in range, … BPM” |
| In range, with at least 2 minutes since the last spoken prompt | “current heart rate, … BPM” |

Both target limits count as in range. Repeated alerts in the same direction have a 60-second cooldown; an alert in the opposite direction can occur sooner after the 15-second sustained period. Checks happen when fresh heart-rate updates arrive, so timing depends on incoming samples.

The app shows a waiting message at the start of a walk. If no reading arrives within 30 seconds, it asks you to check the sensor and Health access. If readings stop, the displayed BPM is cleared after 30 seconds and the sustained alert timer resets. A fresh reading restores the display.

Speech lowers other audio and temporarily interrupts spoken audio. The audio session is released when speech finishes or is canceled. Tap **End Walk** to stop collection and save the workout to HealthKit; the status reports success or an error.

## AirPods Pro 3

AirPods Pro 3 can supply heart-rate data during workouts to supported third-party apps through Apple Health. Wear at least one AirPod, connect it to your iPhone, and check that **Heart Rate** is enabled in the AirPods settings (under Privacy on some versions). Grant Zone Beeper permission to read heart rate and read and save workouts when prompted. A good fit helps the sensor get a reading. See [Apple’s AirPods Pro 3 heart-rate guide](https://support.apple.com/en-us/123184).

This app reads samples from `HKLiveWorkoutBuilder`; it does not connect to the AirPods directly. Validate live readings and alerts with your own device and AirPods.

## Run locally

You need a Mac with Xcode and an iOS SDK compatible with the project's **iOS 26.5** deployment target. The project was created with Xcode 26.6 and targets iPhone and iPad.

1. Open the project:

   ```sh
   open zone2beeper.xcodeproj
   ```

2. Select the **zone2beeper** scheme.
3. In the app target's **Signing & Capabilities** settings, select your development team and use a bundle identifier available to that team. The project includes the HealthKit entitlement and health-data usage descriptions.
4. Choose a run destination and build and run with **⌘R**. Use a physical device with a live heart-rate source to validate a workout.
5. Set your target, tap **Start Walk**, and grant access to read heart rate and workouts and to save workouts.

No package installation, API keys, or environment variables are required.

## Development and validation

The interface and workout lifecycle are in [ContentView.swift](zone2beeper/ContentView.swift), range settings are in [HeartRateRangeSettings.swift](zone2beeper/HeartRateRangeSettings.swift), and alert rules are in [HeartRateAlertEvaluator.swift](zone2beeper/HeartRateAlertEvaluator.swift). Ending a walk stops the session, ends builder collection, and finishes the workout before ending the session.

The alert evaluator uses a 15-second sustained period, a 60-second same-direction cooldown, a 120-second periodic announcement interval, and a 30-second freshness limit. [zone2beeperTests](zone2beeperTests) covers boundaries, timing, cooldown, direction changes, stale readings, and periodic announcements. Run the test targets in Xcode with **⌘U**.

Physical-device validation is still needed for Health permissions, AirPods readings, speech and audio interaction, and saving a complete walk. The app declares the audio background mode for spoken prompts, but collection and prompt timing with the screen locked still need device testing. The workout is configured as outdoor walking, but the app does not collect GPS routes.
