# App Store metadata packet — owner review required

Nothing in this packet has been entered in App Store Connect or submitted. The
existing record name and bundle ID were supplied by the owner; account settings
have not been read back. Locale `en-US` is a proposal, not a verified account setting.

Pasteable field values are in `app-store-metadata.en-US.json`. This is a handoff
file, not a supported App Store Connect import format. The description is a factual
draft; the author intro remains empty. No mission, founder story, testimonial or
claim of film calibration has been supplied on the author's behalf.

## Listing fields

| Field | Proposed value | Validated length / limit |
|---|---|---|
| Name | nitrate.camera | 14 / 30 characters |
| Subtitle | Film looks for photos & video | 29 / 30 characters |
| Primary category | Photo & Video | Proposal |
| Secondary category | None | Proposal |
| Promotional text | See JSON | 130 / 170 characters |
| Keywords | See JSON | 84 / 100 UTF-8 bytes |
| Factual description | See JSON | 1616 / 4000 characters |

Apple documents the name/subtitle constraints in App Information and the other
text constraints in Platform Version Information. Keywords are limited in bytes,
not simply characters. Recheck the final description after adding author copy.[1][2]

The draft separates supported RAW and Apple Log 2 imports from hardware-dependent capture. It links the same privacy, support and terms pages as Settings, and the description includes Apple’s Standard EULA. Verify the published pages, applicable EULA and all enabled locales before filing.

### Owner fields

- Marketing URL: optional; omit until there is a real destination.
- Copyright: legal rights-holder text, not inferred from the developer team name.
- App Review contact, TestFlight feedback email and primary language confirmation.
- Prices, subscription availability, storefronts, content-rights declaration and
  final age-rating answers. No fabricated prices or automatic legal declarations.

Support information and policy links must be real. Apple requires the privacy
policy both in listing metadata and somewhere readily accessible inside the app.[1][5]

## Purchase localization

| Product | Type | Display name | Description |
|---|---|---|---|
| com.nitrate.subscription.yearly | Auto-renewable, 1 year | Nitrate Yearly | Film-look rendering for one year. |
| com.nitrate.lifetime.unlock | Non-consumable | Nitrate Lifetime | One-time unlock for film-look rendering. |

Display names fit within 30 characters and both descriptions fit within the
conservative 45-character IAP description limit. The final subscription-specific
fields must also be checked in its own App Store Connect form.[3]

The local StoreKit fixture is test data. Confirm actual prices in App Store Connect and compare with localized checkout.

## Review and TestFlight text

The JSON includes separate drafts for:

- App Review notes: capability requirements, capture → render → Photos steps,
  no app sign-in, production access and TestFlight sandbox checkout.
- TestFlight description: compatible hardware, sandbox purchases, disposable footage.
- What to test: audio, permissions, orientation, controls, queue recovery and retry.

Before submitting, attach real evidence from the submitted build on supported
hardware. Do not present a simulator, a sample render or a purchase-policy unit test
as proof of the complete capture/purchase path. No demonstration video, product
review screenshot or purchase/restore sandbox result has been created in this pass.

## Privacy questionnaire worksheet — proposed, not filed

StoreKit handles purchases. LegalLinks supplies external policy, terms and support links. The privacy manifest does not replace the questionnaire.

Apple defines on-device-only processing differently from collection and says
developers need not disclose data Apple collects independently.[4]

| Area | Source behavior | Proposed answer / action |
|---|---|---|
| Photos/video/audio | Captured and processed locally; add access for saves, optional read/write access for the selected RAW companion and possible iCloud download | Not developer-collected through this implementation |
| Tracking/advertising | No integration found; manifest tracking is false | No tracking proposed |
| Purchases | StoreKit verification and local access state; no developer server found | Do not invent a developer subscriber database |
| Analytics/diagnostics | No third-party collector or upload found | No developer collection found in source scan |
| Support feedback | Support by email at the public contact address | Review before final answers; submitted footage or email can change obligations |
| Photos/iCloud | App saves to the system photo library | Avoid promising that footage can never leave the phone; user-controlled Photos syncing/sharing is separate |

If support uploads, analytics, crash services or a backend are added, reassess the
answers. Approve the policy, then answer from the final binary and actual services.

## Screenshots and review assets still needed

Capture real, non-sensitive footage in the actual Release app. Suggested order:

1. Camera with stock selection and a genuine viewfinder image.
2. Stock/gauge controls.
3. Manual controls in a supported layout.
4. Storage & Queue showing a real rendering/completed state.
5. A real rendered result, with no fake before/after or invented performance number.

Use Apple's current accepted dimensions for the device family. The current large
Dynamic Island iPhone table accepts portrait 1260×2736, 1290×2796 or 1320×2868
(and their landscape reversals); confirm the slot before upload. Do not stretch a
smaller capture or fabricate camera output to fill it.[6]

The target is iPhone-only. Verify compatibility mode on a physical iPad anyway. Exercise both buttons on the camera unavailable panel, including at larger text sizes. Confirm the public pages are live, paid products are included, and the seller has rights to all media and stock names. Reconcile the app-owned 20-day period against the actual subscription and lifetime terms. It is not an Apple introductory offer.[5]

## Evidence anchors in the repository

- `project.yml`: bundle ID, minimum OS, purpose strings and linked frameworks.
- `App/Modules/CameraCapture/CameraPolicies.swift`: format and frame-rate filters; see CameraSession for Apple Log 2 and HLG eligibility.
- `App/Modules/Purchase/AppAccessPolicy.swift`: product IDs, local 20-day
  duration, subscription expiry and lifetime entitlement behavior.
- `App/Modules/Purchase/StoreManager.swift`: distribution resolution and StoreKit.
- `App/Modules/Purchase/PurchaseView.swift`: user-facing purchase labels.
- `App/Modules/RenderQueue/RenderQueueViewModel.swift`: paid render job-start gate,
  original-only delivery and Photos authorization.
- `App/PrivacyInfo.xcprivacy`: tracking and required-reason declarations.
- Inspected archive: `build/verification/Nitrate.xcarchive/Products/Applications/Nitrate.app/Info.plist`.

## Handoff

Approve or replace the short listing fields and the factual description. Supply
real policy/support destinations, legal-owner/contact details and final prices.
Resolve the device-family, purchase-text and purchase-test findings before upload.
Keep author copy and authentic screenshot creation separate from this packet.

## Sources

[1] https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information
[2] https://developer.apple.com/help/app-store-connect/reference/app-information/app-information
[3] https://developer.apple.com/help/app-store-connect/reference/in-app-purchases-and-subscriptions/in-app-purchase-information
[4] https://developer.apple.com/app-store/app-privacy-details
[5] https://developer.apple.com/app-store/review/guidelines
[6] https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications
