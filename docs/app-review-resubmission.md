# App Review resubmission: camera availability and purchases

For the December 2 report on 0.9.8 (194), verify navigation on an iPad without the required capture format. The previous A16 check covered an older Dev build, not this candidate or the reviewer’s M3. Check the latest correspondence in App Store Connect before responding.

Also covers the November 10 rejection of 1.0 (74), submission `b20af7c0-0344-4a1e-ae04-0e5011dbde92`.

## Physical compatibility check

- Start cold on a physical iPad in iPhone compatibility mode. If capture is unavailable, check **Pricing** opens expanded at the top of Settings. Dismiss, open **Open Develop**, select a supported RAW photo, develop, and verify the saved result. Return to Video and open the Settings gear. Check scroll and buttons at larger text sizes.
- Repeat with camera permission denied. After backgrounding and returning, verify navigation, Restore Purchases and legal links. On supported hardware restore camera permission and verify capture recovers. No microphone permission should mean silent video, not a blocked app.
- Verify local originals and queued work survive Photos denial and retry. Use disposable media. Do not reset purchase history or delete the installed app.

## Source corrections

- Remove the shared BETA suffix from splash and Settings version text.
- Treat StoreKit sandbox as a customer checkout environment, not proof of TestFlight or an unrestricted grant. App Review also uses sandbox.
- Do not infer development access from an absent receipt. Resolve the verified AppTransaction environment; unresolved installations receive only their existing evaluation or verified purchase.
- Keep unrestricted development access behind DEBUG or the explicit local DevRelease compiler condition, never production Release.
- Load real products and verified entitlements in sandbox. Use the exact product IDs `com.nitrate.subscription.yearly` and `com.nitrate.lifetime.unlock`.
- Keep Restore Purchases reachable after a purchase as well as before one.

The twenty-day local evaluation, pricing, and render-only gate are unchanged. TestFlight no longer bypasses checkout; testers can use a free sandbox purchase after the evaluation. This does not grant an App Store entitlement after launch.

## Gates before upload

1. Run `python3 scripts/verify.py verify`, then `python3 scripts/verify.py device`. No build or device claim is established by pure policy tests or a typecheck.
2. Match the replacement marketing version to the active App Store Connect record. Xcode Cloud assigns the distributed build number. Check the processed build; never reuse or edit an existing archive.
3. Archive the **Nitrate / Release** scheme, not NitrateDev, DevRelease, or NitrateStoreKitTest. Inspect the built bundle ID `com.nitrate.app`, version/build, and actual UI. Neither DEBUG nor NITRATE_LOCAL_DEVELOPMENT may be active in the production archive.
4. Upload the authorized replacement and select that exact processed build in the rejected App Store version. Existing build 74 does not acquire these source changes.

## Account checks (not yet verified)

In App Store Connect, select Nitrate:

1. Under **Business**, confirm the Paid Apps Agreement is in effect and banking/tax information is complete.
2. Under **Monetization → Subscriptions**, open Nitrate Yearly. Check its product ID exactly matches `com.nitrate.subscription.yearly`, price, availability, localization and review information. Address its rejection and include it in the resubmission.
3. Under **Monetization → In-App Purchases**, do the same for Nitrate Lifetime Unlock (`com.nitrate.lifetime.unlock`, non-consumable).
4. Include both intended products with the replacement app submission. Exclude the old TestFlight Lifetime consumable. Its purchases cannot restore the replacement unlock.
5. Keep the EULA and privacy policy links in the public app description and the Privacy Policy URL field populated. Source changes do not modify listing metadata.

## Physical-device evidence

Use the replacement **production-identity TestFlight build** for real App Store Connect sandbox products, not Nitrate Dev with a local `.storekit` fixture. Record the actual phone screen; never fabricate or splice a purchase success screen.

Before recording, verify the installed version/build in Settings. Use disposable clips. Protect any real queued footage; do not uninstall the app merely to reset purchases or the evaluation.

Capture the following; separate takes/accounts can demonstrate the two alternative paid products:

1. Begin at the Home Screen and launch Nitrate.
2. Grant permissions as applicable; record a short clip with audio, render it and show the saved result in Photos.
3. Open Settings → Pricing during the evaluation. Show real localized prices, active Yearly and Lifetime buttons, Terms/Privacy links and Restore Purchases. No BETA, Unrestricted Beta, Development Build or display-only launch-price preview should appear.
4. Complete a sandbox purchase of Nitrate Yearly. Show Apple's sheet and the app's subscription-active state afterward. Cancel an attempt separately and verify the UI remains usable.
5. With a separate sandbox account or a deliberately reset sandbox purchase history, demonstrate Nitrate Lifetime and the lifetime-unlocked state. A yearly purchase is not evidence of a lifetime purchase. Do not sign out of the device's main iCloud account; use Apple's sandbox-account controls where needed.
6. Demonstrate Restore Purchases and restored access. Distinguish restoring an existing entitlement from a purchase that never existed. Test expiry/refund with the evaluation already elapsed so evaluation access cannot mask the outcome.
7. Attach the physical-device recording(s) through App Review Information as requested in the rejection, and provide exact navigation steps. If no in-app account is required, state that rather than inventing demo credentials.

If products are missing or a purchase fails, save the exact product error, app build, phone model, iOS version and account/product state; do not claim this rejection resolved from source tests.

## Review notes

Use `launch/app-store-metadata.en-US.json` → `review_notes_draft` after checking the actual version, product membership, instructions and attached evidence. Never state that a device passed, a product is attached or an issue is resolved without evidence for this submission.

## Apple references

- Configure In-App Purchases for review in the sandbox: https://developer.apple.com/help/app-review/before-submitting-for-review/configure-in-app-purchases/
- Troubleshooting sandbox product availability (TN3186): https://developer.apple.com/documentation/technotes/tn3186-troubleshooting-in-app-purchases-availability-in-the-sandbox
- Testing environments, including free TestFlight sandbox purchases: https://developer.apple.com/documentation/storekit/testing-at-all-stages-of-development-with-xcode-and-the-sandbox
- Review guideline 2.2: https://developer.apple.com/app-store/review/guidelines/#beta-testing
