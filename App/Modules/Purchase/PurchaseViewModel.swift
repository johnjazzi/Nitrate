import Foundation
import Observation

/// The StoreKit boundary. Only verified transactions reach the access policy.
@MainActor
protocol PurchaseStore: AnyObject {
    var cachedDistribution: AccessDistribution? { get }
    var firstLaunchDate: Date? { get }
    var productLoadError: String? { get }
    func startTransactionListener(_ handler: @escaping @MainActor () async -> Void)
    func resolveDistribution() async -> AccessDistribution
    func verifiedEntitlements() async -> [VerifiedEntitlement]
    func loadProducts() async
    func displayPrice(for product: PaidProduct) -> String?
    func purchase(_ product: PaidProduct) async throws -> PurchaseOutcome
    func restore() async throws
    func presentOfferCodeRedeemSheet() async throws
}

/// The outcome of a purchase attempt. `purchased` is the only success.
enum PurchaseOutcome: Equatable {
    case purchased
    case cancelled
    case pending
}

/// AD-1 / L08: `@Observable` owner of entitlement state for the app.
///
/// The app root calls `onAppLaunch()` once; it starts the app-lifetime StoreKit
/// transaction listener and performs the initial refresh. The settings screen's
/// `onAppear`/`onDisappear` remain supported but only refresh — they never stop
/// the global listener, so a background renewal, expiry or refund keeps the
/// shared gate current while the settings screen is closed.
@MainActor
@Observable
final class PurchaseViewModel {
    private let storeManager: any PurchaseStore
    private let retryInterval: Duration
    private let now: @MainActor () -> Date
    private let sleep: @MainActor (Duration) async throws -> Void
    private var didStart = false
    /// The cached channel identifies the build. It never proves ownership.
    private var distribution: AccessDistribution
    private var firstLaunch: Date?
    private var verifiedPurchases: [VerifiedEntitlement] = []
    private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var expiryTask: Task<Void, Never>?

#if os(iOS)
    convenience init() { self.init(storeManager: StoreManager()) }
#endif

    init(storeManager: any PurchaseStore, retryInterval: Duration = .milliseconds(250),
         now: @escaping @MainActor () -> Date = { Date() },
         sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.storeManager = storeManager
        self.retryInterval = retryInterval
        self.now = now
        self.sleep = sleep
        distribution = storeManager.cachedDistribution ?? .unknown
    }

    deinit { expiryTask?.cancel() }

    // MARK: - Observable state (existing settings UI)

    var isTrialActive: Bool { access.trialActive }
    private(set) var checkingOut = false
    var isYearlyActive: Bool { hasGrant(for: .yearlySubscription) }
    var isPurchased: Bool { access.hasVerifiedPurchase }
    /// True only for a verified lifetime purchase. A yearly subscription is a
    /// renewal, so its copy must not claim "forever".
    var isLifetimePurchased: Bool { access.hasLifetimePurchase }
    var daysRemaining: Int { access.trialDaysRemaining }
    var subscriptionPrice: String?
    var lifetimePrice: String?
    var purchaseError: String?
    /// Outcome of a Restore Purchases tap: restored, or nothing found.
    var restoreMessage: String?
    /// Non-nil when StoreKit product loading failed; the UI shows unavailable.
    var productLoadError: String?

    // MARK: - Shared entitlement API

    /// Settings, checkout and rendering must agree even before the expiry task runs.
    var access: AppAccessState {
        AppAccessPolicy.evaluate(distribution: distribution, firstLaunch: firstLaunch,
                                 now: now(), verifiedEntitlements: verifiedPurchases)
    }

    /// The gate for the paid feature. Rendering the film look is what a
    /// subscription buys; recording Apple Log is always free.
    var canRender: Bool { access.canUsePaidFeatures }

    var canUsePaidFeatures: Bool { canRender }

    func onSceneActive() {
        Task { await refreshEntitlements() }
    }

    var trialDaysRemaining: Int { access.trialDaysRemaining }

    /// A build that did not come from the App Store: a normal Debug run
    /// (`.debug`) or a `NITRATE_LOCAL_DEVELOPMENT` install (`.development`).
    /// Both are unrestricted, so Settings labels them "Development Build"
    /// instead of a trial that never existed.
    var isDevelopmentBuild: Bool { distribution == .debug || distribution == .development }

    /// The Settings access state the legal/support section renders in. The
    /// section shows the same published links on every channel, so this only
    /// labels which state the screen is in; it never gates the links.
    var settingsChannel: LegalLinks.Channel {
        if isDevelopmentBuild { return .development }
        if isPurchased { return .purchased }
        if isTrialActive { return .trialActive }
        return .trialExpired
    }

    /// The non-purchasable US launch-pricing block for a local development build,
    /// or `nil` on a checkout channel (production, sandbox or the local
    /// StoreKit-testing harness) where the live StoreKit `displayPrice` belongs.
    var launchPricingPreview: LaunchPricingPreview? {
        LaunchPricingPresentation.preview(for: distribution)
    }

    /// A partial response can leave just one unowned plan unavailable.
    var pricesUnavailable: Bool {
        !isLifetimePurchased && (lifetimePrice == nil || (!isPurchased && subscriptionPrice == nil))
    }

    // MARK: - Lifecycle

    /// Idempotent app-lifetime entry point. Safe to call more than once.
    func onAppLaunch() {
        guard !didStart else { return }
        didStart = true
        storeManager.startTransactionListener { [weak self] in
            await self?.refreshEntitlements()
        }
        Task { await loadState() }
    }

    /// Settings appearance: refresh only. Does not touch the global listener.
    func onAppear() {
        Task { await loadState() }
    }

    /// Settings dismissal: intentionally a no-op. Entitlement observation is
    /// app-lifetime and must not stop when the settings screen closes.
    func onDisappear() {}

    // MARK: - Actions

    func purchaseSubscription() {
        Task { await checkout(.yearlySubscription) }
    }

    func purchaseLifetime() {
        Task { await checkout(.lifetime) }
    }

    func restorePurchases() {
        Task {
            do {
                try await storeManager.restore()
                await refreshEntitlementsAfterGrant()
                // A restore with no feedback reads as a dead button. Say what
                // Apple found, either way.
                restoreMessage = isPurchased
                    ? "Purchases restored. Film rendering is unlocked."
                    : "No purchases were found for this Apple Account."
            } catch {
                purchaseError = error.localizedDescription
            }
        }
    }

    /// Clears the restore confirmation once the alert is dismissed.
    func dismissRestoreMessage() {
        restoreMessage = nil
    }

    /// Show Apple's offer-code sheet, then pick up the entitlement it grants.
    func redeemOfferCode() {
        Task {
            do {
                try await storeManager.presentOfferCodeRedeemSheet()
                await refreshEntitlementsAfterGrant()
            } catch {
                purchaseError = error.localizedDescription
            }
        }
    }

#if os(iOS) && (DEBUG || NITRATE_LOCAL_DEVELOPMENT || NITRATE_EVALUATION_TOOLS)
    /// Development-only: clear the install anchor so the twenty-day evaluation
    /// can be seen again on this device. Compiled out of every shipped build:
    /// DevRelease defines NITRATE_LOCAL_DEVELOPMENT, a distribution Release
    /// defines neither flag.
    func restartEvaluation() {
        UserDefaults.standard.removeObject(forKey: StoreManager.installDateKey)
        Task { await loadState() }
    }

    /// Development-only: move the install anchor past the deadline so the
    /// no-access path can be exercised on a build that does not bypass access.
    /// `NITRATE_EVALUATION_TOOLS` exists for exactly that: it enables these
    /// controls without enabling the local unlock.
    func expireEvaluation() {
        UserDefaults.standard.set(AppAccessPolicy.expiredAnchor(now: Date()),
                                  forKey: StoreManager.installDateKey)
        Task { await loadState() }
    }
#endif

    /// Retry a failed product load and refresh the displayed prices.
    func retryLoadProducts() {
        Task { await loadState() }
    }

    func dismissError() {
        purchaseError = nil
    }

    // MARK: - Checkout and refresh

    func checkout(_ product: PaidProduct) async {
        guard !checkingOut, !isLifetimePurchased, product == .lifetime || !isPurchased else { return }
        checkingOut = true
        defer { checkingOut = false }
        do {
            switch try await storeManager.purchase(product) {
            case .purchased:
                await refreshEntitlementsAfterGrant(for: product)
                if !hasGrant(for: product), !Task.isCancelled {
                    purchaseError = "The App Store confirmed the purchase. Use Restore Purchases instead of buying again."
                }
            case .pending:
                purchaseError = "Your purchase is pending approval."
            case .cancelled:
                break
            }
        } catch {
            purchaseError = error.localizedDescription
        }
    }

    func loadState() async {
        await refreshEntitlements()
        // Every channel loads the real products. App Review runs in the sandbox
        // environment, so skipping the checkout there left the reviewer with a
        // non-purchasable preview and no way to test the purchase (2.1(b)).
        await storeManager.loadProducts()
        productLoadError = storeManager.productLoadError
        subscriptionPrice = PurchasePriceText.resolved(storeManager.displayPrice(for: .yearlySubscription))
        lifetimePrice = PurchasePriceText.resolved(storeManager.displayPrice(for: .lifetime))
    }

    /// A previous plan is not proof that the plan just purchased was delivered.
    private func hasGrant(for product: PaidProduct?) -> Bool {
        guard let product else { return isPurchased }
        return AppAccessPolicy.evaluate(distribution: distribution, firstLaunch: firstLaunch, now: now(),
            verifiedEntitlements: verifiedPurchases.filter { $0.productID == product.rawValue }).hasVerifiedPurchase
    }

    private func refreshEntitlementsAfterGrant(for product: PaidProduct? = nil) async {
        for attempt in 0...24 {
            if attempt > 0 {
                do { try await sleep(retryInterval) } catch { return }
            }
            await refreshEntitlements(retryEmpty: false)
            if hasGrant(for: product) { return }
        }
    }

    private func refreshEntitlements(retryEmpty: Bool = true) async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let resolved = await storeManager.resolveDistribution()
        let anchor = storeManager.firstLaunchDate
        let entitlements = await storeManager.verifiedEntitlements()
        guard generation == refreshGeneration else { return }

        // A prior grant warrants a retry, never access during the wait.
        let wasPurchased = isPurchased
        apply(entitlements, distribution: resolved, firstLaunch: anchor)
        guard retryEmpty, entitlements.isEmpty, wasPurchased || !canRender else { return }
        for _ in 0..<3 {
            do { try await sleep(retryInterval) } catch { return }
            guard generation == refreshGeneration else { return }
            let recovered = await storeManager.verifiedEntitlements()
            guard generation == refreshGeneration else { return }
            if !recovered.isEmpty {
                apply(recovered, distribution: resolved, firstLaunch: anchor)
                return
            }
        }
    }

    private func apply(_ entitlements: [VerifiedEntitlement], distribution resolved: AccessDistribution,
                       firstLaunch anchor: Date?) {
        let couldRender = canRender
        distribution = resolved
        firstLaunch = anchor
        verifiedPurchases = entitlements
        scheduleExpiry()
        let access = self.access

        // Release any render work withheld while access was missing, without
        // waiting for the next app activation.
        if access.canUsePaidFeatures && !couldRender {
            NotificationCenter.default.post(name: .nitrateRenderAccessChanged, object: nil)
        }

        // One line per resolution: the app has no log file, so this is how the
        // access decision is diagnosed on a device.
        print("[access] channel=\(resolved.rawValue) unrestricted=\(access.isUnrestricted) "
              + "trialActive=\(access.trialActive) trialDaysRemaining=\(access.trialDaysRemaining) "
              + "verifiedPurchases=\(entitlements.count) lifetime=\(access.hasLifetimePurchase) "
              + "canUsePaidFeatures=\(access.canUsePaidFeatures)")

        subscriptionPrice = PurchasePriceText.resolved(storeManager.displayPrice(for: .yearlySubscription))
        lifetimePrice = PurchasePriceText.resolved(storeManager.displayPrice(for: .lifetime))
    }

    /// Invalidate observers at each deadline without waiting for another StoreKit event.
    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard verifiedPurchases.contains(where: { $0.expirationDate != nil }) else { return }
        expiryTask = Task { [weak self, now, sleep] in
            while !Task.isCancelled, let deadline = self?.verifiedPurchases.compactMap(\.expirationDate).min() {
                let remaining = deadline.timeIntervalSince(now())
                if remaining > 0 {
                    do { try await sleep(.seconds(remaining)) } catch { return }
                } else {
                    self?.verifiedPurchases.removeAll { $0.expirationDate == deadline }
                }
            }
        }
    }
}
