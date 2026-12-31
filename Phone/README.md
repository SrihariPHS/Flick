# Flick for Android

Ask for something by voice or text and Flick does it in the apps on your phone, with a small pill at the top that shows what it
is doing and stops it. This is an early version. It has been used on an Android 15 emulator, not yet on a real phone.

## Install

Google Play doesn't allow a general assistant to control other apps, so Flick is installed from a file.

```sh
cd Phone/Android
./gradlew assembleDebug        # needs Java 17 or newer and the Android SDK
adb install app/build/outputs/apk/debug/app-debug.apk
```

Then open Flick. It walks you to Android's Accessibility settings, where you turn on **Flick phone control**, and lets you choose
which apps it may use. Android may ask you to allow restricted settings for an app that was installed from a file.

## Use

- “Open Settings then tap Storage” and other plain steps run on the phone with no AI.
- “Turn on the 8:30 alarm in Clock” flips a switch with exactly that name. Opening Clock for it needs no AI either, once a model is set up.
- For anything else, choose a model in Flick's settings: a hosted one with your key, or a server on your home network with no key.
- Flick asks before a tap on something like Save, Send, Delete, Buy or Allow. Ordinary switches are flipped without asking.
- Touch **Stop** on the pill, or go to another app, and it stops.
- Keep the Flick tile in Quick Settings to ask from any app.

The request and the text on the screen of the app in use go to the model you chose. Password and payment pages are never read.

## Limits

A small model does one thing at a time. With two in one request it tends to finish the first, and Flick then says the rest was not
finished. There is no iPhone app: iOS has no public way to control other apps. [RESEARCH.md](RESEARCH.md) has the details.
