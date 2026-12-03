# Sparky

An iPhone app that watches your screen while you're in Spark Driver. When you open an offer, it reads the offer, works out the whole round trip with Apple Maps live traffic, and shows a banner with the total time. It only reads the screen. It never taps anything in Spark.

**Math**
- Curbside: 5 min + 3 min × drops + round-trip drive (store → drop 1 → … → last drop → store)
- Shop & Deliver: Spark's estimated shop time + 3 min × drops + round-trip drive
- The banner also shows the pay and an estimated $/hr. You can change all the minute values in the app.

**How it works:** ReplayKit screen broadcast → Apple Vision OCR on the phone (no internet needed, about 0.3–0.5 s) → offer parser → Apple Maps address lookup and ETAs, all legs requested at once → local notification banner. Only new offers trigger a banner. A clearer read of the same offer replaces the banner rather than adding a second one.

## Install with SideStore (no cable)

1. Install **Xcode** from the Mac App Store and open it once.
2. In Terminal: `cd` into this folder, then `chmod +x build_ipa.sh && ./build_ipa.sh`. That makes `Sparky.ipa`.
3. AirDrop `Sparky.ipa` to your iPhone → **Save to Files**.
4. In SideStore: **My Apps → +** → pick `Sparky.ipa`. SideStore refreshes it every 7 days like your other apps.

It uses 2 of your 10 weekly App IDs (the app + the screen-recording extension). It also takes one of your 3 active sideloaded app slots. You don't need to set a Team in Xcode for this route.

## Install with Xcode (needs a cable the first time)

1. Install **Xcode** from the Mac App Store and open it once. In Xcode → Settings → Accounts, sign in with your Apple ID.
2. In Terminal: `cd` into this folder, then run `chmod +x setup.sh && ./setup.sh`. It installs XcodeGen (with Homebrew) if needed, generates the project, and opens it.
3. In Xcode, click the **Sparky** project → for **both** targets (`Sparky` and `SparkTripBroadcast`) → *Signing & Capabilities* → set Team to your **Personal Team**.
   - If it says the bundle ID is taken, change `com.alialfoaady` to something unique in **both** targets, **and** in `Shared/Settings.swift` (`appGroup`, `extensionBundleID`), the two `.entitlements` files, and `project.yml`. Keep all of them matching.
4. Plug in the iPhone, choose it at the top of Xcode, press **Run (⌘R)**.
   - First time only: on the phone, go to Settings → General → VPN & Device Management → trust your Apple ID. Also turn on Settings → Privacy & Security → Developer Mode.
5. In the app, tap **Allow** for Notifications and Location.

With a free Apple ID the app stops opening after 7 days. Plug the phone in and press Run again to reinstall it.

## Use it

1. Open Sparky → **Start watching screen** → **Start Broadcast**. Or from Control Center: long-press Screen Recording → pick Sparky → Start.
2. Switch to Spark. Tap an offer and the banner arrives within a few seconds.
3. To stop, tap the red status pill or Control Center.

Open Sparky at the store before you start. That saves your location, so it picks the right Walmart / Sam's Club / Home Depot. If it can't read the store's address from the offer, it uses the closest store of that brand to you, or to the drop-offs.

## Recording a demo

Turn on **Save every recording to Photos** in Sparky (allow Photos access when asked). From then on, every screen-watching session is saved to your camera roll as a video when you stop it. That's about 45 MB per minute. Turn the switch off to stop recording. iPhone allows only one screen recording at a time, so use this instead of Control Center's Screen Recording.

## Test without driving

Screenshot a Spark offer → Sparky → **Test with a Spark screenshot**. You'll get the same banner, plus the addresses it read. If it gets something wrong, the **Activity → Last offer text read** box shows exactly what it saw. That's what to send to fix the parser (`Shared/OfferParser.swift`).

## Files
- `Broadcast/SampleHandler.swift`: screen recording extension; picks frames and runs OCR
- `Shared/TextRecognizer.swift`: Vision OCR, groups text into screen rows
- `Shared/OfferParser.swift`: finds offer type, store, drop addresses, shop time, pay
- `Shared/TripEstimator.swift`: Apple Maps lookups and round-trip ETA
- `Shared/OfferEngine.swift`: skips repeat offers, posts the banner
- `App/`: the Sparky app screen (start button, settings, test, log)
