import Foundation
import Observation
import StoreKit
import Testing

@MainActor
private final class CheckoutFixture: PurchaseStore {
    var cachedDistribution: AccessDistribution? { .sandbox }
    var firstLaunchDate: Date? { .distantPast }
    var productLoadError: String?
    var snapshots: [[VerifiedEntitlement]] = [[]]
    var reads = 0
    var prices: [PaidProduct: String] = [.yearlySubscription: "Yearly price", .lifetime: "Lifetime price"]
    var purchases: [PaidProduct] = []
    var outcome: PurchaseOutcome?
    var onFinish: @MainActor () -> Void = {}
    var receipt: VerifiedEntitlement?
    var onRead: (@MainActor () async -> Void)?
    var updated: (@MainActor (VerifiedEntitlement) async -> Bool)?
    func startTransactionListener(_ handler: @escaping @MainActor (VerifiedEntitlement) async -> Bool) {
        updated = handler
    }
    func resolveDistribution() async -> AccessDistribution { .sandbox }
    func verifiedEntitlements() async -> [VerifiedEntitlement] {
        await onRead?()
        defer { reads += 1 }
        return snapshots[min(reads, snapshots.count - 1)]
    }
    var lifetimeLookup: VerifiedEntitlement?
    func currentLifetime() async -> VerifiedEntitlement? { lifetimeLookup }
    func loadProducts() async {}
    func displayPrice(for product: PaidProduct) -> String? { prices[product] }
    func purchase(_ product: PaidProduct) async throws -> PurchaseOutcome {
        purchases.append(product)
        if let outcome { return outcome }
        let grant = receipt ?? VerifiedEntitlement(productID: product.rawValue,
            expirationDate: product == .lifetime ? nil : .distantFuture)
        return .purchased(grant, finish: onFinish)
    }
    var syncCount = 0
    var onSync: (@MainActor () async -> Void)?
    func restore() async throws {
        syncCount += 1
        if syncCount == 1 { await onSync?() }
    }
    func presentOfferCodeRedeemSheet() async throws {}
}

@MainActor
@Suite struct PurchaseRefreshTests {
    private let yearly = VerifiedEntitlement(productID: PaidProduct.yearlySubscription.rawValue,
                                             expirationDate: .distantFuture)
    private let lifetime = VerifiedEntitlement(productID: PaidProduct.lifetime.rawValue)

    @Test func verifiedCheckoutDeliversWithoutWaitingForTheOwnershipList() async {
        for plan in [PaidProduct.lifetime, .yearlySubscription] {
            let store = CheckoutFixture()
            // The App Store confirms checkout but the aggregate read never catches up.
            store.snapshots = plan == .lifetime ? [[yearly]] : [[]]
            let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
            await model.loadState()
            var finishes = 0
            store.onFinish = { [weak model] in
                finishes += 1
                #expect(model?.canRender == true)
                #expect(model?.isLifetimePurchased == (plan == .lifetime))
            }
            await model.checkout(plan)
            #expect(finishes == 1)
            #expect(model.purchaseError == nil)
            #expect(model.canRender && model.isYearlyActive)
            #expect(model.isLifetimePurchased == (plan == .lifetime))
        }
    }

    @Test func buyingLifetimeWhileYearlyIsActiveSurvivesRelaunchAfterSync() async {
        let store = CheckoutFixture()
        store.snapshots = [[yearly], [yearly], [yearly, lifetime]]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.loadState()
        #expect(model.isPurchased && !model.isLifetimePurchased)
        await model.checkout(.lifetime)
        #expect(store.purchases == [.lifetime])
        #expect(model.isLifetimePurchased)
        #expect(model.purchaseError == nil)
        await model.loadState()
        #expect(model.isLifetimePurchased && model.isYearlyActive)
        let relaunched = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await relaunched.loadState()
        #expect(relaunched.isLifetimePurchased && relaunched.isYearlyActive)
    }

    @Test func onlyTheCorrectStoreProductKindCanUnlockEachPlan() {
        #expect(PaidProduct.lifetime.accepts(.nonConsumable))
        #expect(PaidProduct.yearlySubscription.accepts(.autoRenewable))
        #expect(!PaidProduct.lifetime.accepts(.consumable))
        #expect(!PaidProduct.lifetime.accepts(.autoRenewable))
        #expect(!PaidProduct.yearlySubscription.accepts(.nonConsumable))
    }

    @Test func restoreExcludesDuplicateSyncAndConcurrentCheckout() async {
        let store = CheckoutFixture()
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        store.snapshots = [[lifetime]]
        store.onSync = {
            await model.checkout(.yearlySubscription)
            await model.restoreAccess()
        }
        await model.restoreAccess()
        store.onSync = nil
        #expect(store.syncCount == 1)
        #expect(store.purchases.isEmpty)
        #expect(!model.checkingOut && model.isLifetimePurchased)
        #expect(model.restoreMessage?.contains("Lifetime") == true)
    }

    @Test func restoreIdentifiesThePlanInsteadOfCallingYearlyALifetimeRestore() async {
        let store = CheckoutFixture()
        store.snapshots = [[yearly], [yearly, lifetime]]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.restoreAccess()
        #expect(model.restoreMessage?.contains("Yearly") == true)
        await model.restoreAccess()
        #expect(model.restoreMessage?.contains("Lifetime") == true)
    }

    @Test func restoreAndReopenRecoverLifetimeWhenOnlyYearlyIsVisibleAtFirst() async {
        for restore in [true, false] {
            let store = CheckoutFixture()
            store.snapshots = [[yearly]]
            store.lifetimeLookup = lifetime
            let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
            if restore {
                await model.restoreAccess()
                #expect(model.restoreMessage?.contains("Lifetime") == true)
            } else {
                await model.loadState()
            }
            #expect(model.isLifetimePurchased && model.isYearlyActive)
        }
    }

    @Test func lookupCannotTurnARefundOrDifferentPlanIntoLifetime() async {
        for invalid in [yearly, VerifiedEntitlement(productID: lifetime.productID, revocationDate: .distantPast)] {
            let store = CheckoutFixture()
            store.lifetimeLookup = invalid
            let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
            await model.loadState()
            #expect(!model.isPurchased && !model.canRender)
        }
    }

    @Test func missingLifetimePriceOffersRetryWithoutBlockingYearly() async {
        let store = CheckoutFixture()
        store.prices[.lifetime] = nil
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.loadState()
        #expect(model.pricesUnavailable)
        #expect(model.subscriptionPrice != nil)
        store.prices[.lifetime] = "Localized price"
        await model.loadState()
        #expect(!model.pricesUnavailable)
    }

    @Test func reopeningRecoversDelayedVerifiedPurchasesWithoutCheckout() async {
        for purchase in [yearly, lifetime] {
            let store = CheckoutFixture()
            store.snapshots = [[], [], [purchase]]
            let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
            await model.loadState()
            #expect(model.isPurchased && model.canRender)
            #expect(store.purchases.isEmpty)
        }
    }

    @Test func wrongOrRevokedReceiptNeverCompletesLifetimeEvenWithYearly() async {
        for invalid in [yearly, VerifiedEntitlement(productID: lifetime.productID, revocationDate: .distantPast)] {
            let store = CheckoutFixture()
            store.snapshots = [[yearly]]
            store.receipt = invalid
            store.onFinish = { Issue.record("Finished an undelivered purchase") }
            let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
            await model.loadState()
            await model.checkout(.lifetime)
            #expect(model.purchaseError?.contains("Restore Purchases") == true)
            #expect(model.canRender && !model.isLifetimePurchased)
        }
    }

    @Test func verifiedUpdateDeliversBeforeAcknowledgementAndRefundRemovesOnlyThatPlan() async throws {
        let store = CheckoutFixture()
        store.snapshots = [[yearly]]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        model.onAppLaunch()
        await model.loadState()
        let handle = try #require(store.updated)
        let delivered = await handle(lifetime)
        #expect(delivered && model.isLifetimePurchased && model.isYearlyActive)
        store.reads = 0
        store.snapshots = [[], [yearly]]
        let refunded = await handle(.init(productID: lifetime.productID, revocationDate: .distantPast))
        #expect(refunded && !model.isLifetimePurchased && model.isYearlyActive)
    }

    @Test func expiredAndUndatedYearlyTransactionsDoNotGrantAccess() async {
        for expiry in [Date.distantPast, nil] {
            let store = CheckoutFixture()
            store.receipt = VerifiedEntitlement(productID: yearly.productID, expirationDate: expiry)
            store.onFinish = { Issue.record("Acknowledged an inactive subscription") }
            let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
            await model.checkout(.yearlySubscription)
            #expect(!model.canRender && model.purchaseError != nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func earlierForegroundReadCannotEraseANewPurchase() async {
        let store = CheckoutFixture()
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        let (starts, started) = AsyncStream<Void>.makeStream()
        let (releases, release) = AsyncStream<Void>.makeStream()
        store.onRead = { [weak store] in
            store?.onRead = nil
            started.yield(())
            var iterator = releases.makeAsyncIterator()
            _ = await iterator.next()
        }
        store.snapshots = [[yearly]]
        let foreground = Task { await model.loadState() }
        var iterator = starts.makeAsyncIterator()
        _ = await iterator.next()
        await model.checkout(.lifetime)
        release.finish()
        await foreground.value
        #expect(model.isLifetimePurchased && model.purchaseError == nil)
        #expect(model.isYearlyActive)
        store.snapshots = [[]]
        // A fresh read still removes access, even after a direct grant.
        await model.loadState()
        #expect(!model.canRender)
    }

    @Test func lifetimeOwnershipPreventsDuplicatePurchaseAndRedundantSubscription() async {
        let store = CheckoutFixture()
        store.snapshots = [[lifetime]]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.loadState()
        await model.checkout(.yearlySubscription)
        await model.checkout(.lifetime)
        #expect(store.purchases.isEmpty)
    }

    @Test func yearAndLifetimeCanBothBeActive() async {
        let store = CheckoutFixture()
        store.snapshots = [[yearly, lifetime]]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.loadState()
        #expect(model.isYearlyActive && model.isLifetimePurchased)
        store.snapshots = [[lifetime]]
        await model.loadState()
        #expect(!model.isYearlyActive && model.canRender)
    }

    @Test func emptySnapshotDoesNotPersistAnOldGrant() async {
        let store = CheckoutFixture()
        store.snapshots = [[lifetime], []]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.loadState()
        await model.loadState()
        #expect(!model.isPurchased && !model.canRender)
        #expect(store.reads <= 5)
    }

    @Test func emptySnapshotClearsLifetimeBeforeWaitingForRecovery() async {
        let store = CheckoutFixture()
        store.snapshots = [[lifetime], [], [], [lifetime]]
        weak var observed: PurchaseViewModel?
        var waits = 0
        let model = PurchaseViewModel(storeManager: store, sleep: { _ in
            let current = try #require(observed)
            waits += 1
            #expect(current.access == .locked)
            #expect(!current.isPurchased && !current.isLifetimePurchased)
            #expect(!current.canRender)
        })
        observed = model
        await model.loadState()
        #expect(model.isLifetimePurchased && model.canRender)
        await model.loadState()
        #expect(waits == 2)
        #expect(model.isLifetimePurchased && model.canRender)
        #expect(store.purchases.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func yearlyExpiryUpdatesOpenSettingsAndAllowsCheckoutWithoutRefresh() async {
        enum Event: Equatable { case scheduled(Duration), invalidated }
        let store = CheckoutFixture()
        var now = Date(timeIntervalSinceReferenceDate: 0)
        let deadline = now.addingTimeInterval(60)
        store.snapshots = [[.init(productID: yearly.productID, expirationDate: deadline)]]
        store.outcome = .cancelled
        let (events, signal) = AsyncStream<Event>.makeStream()
        let (alarm, wake) = AsyncStream<Void>.makeStream()
        let model = PurchaseViewModel(storeManager: store, now: { now }, sleep: { delay in
            signal.yield(.scheduled(delay))
            var iterator = alarm.makeAsyncIterator()
            _ = await iterator.next()
        })
        await model.loadState()
        var iterator = events.makeAsyncIterator()
        let scheduled = await iterator.next()
        #expect(scheduled == .scheduled(.seconds(60)))
        #expect(model.isPurchased && model.isYearlyActive)
        await model.checkout(.yearlySubscription)
        #expect(store.purchases.isEmpty)

        withObservationTracking {
            _ = model.isPurchased
        } onChange: {
            signal.yield(.invalidated)
        }

        // Reads and taps must be correct even before the scheduled wake-up runs.
        now = deadline
        #expect(!model.isPurchased)
        #expect(!model.isYearlyActive && !model.canRender)
        #expect(model.settingsChannel == .trialExpired)
        await model.checkout(.yearlySubscription)
        #expect(store.purchases == [.yearlySubscription])

        // No refresh or transaction is needed to invalidate open Settings.
        wake.finish()
        let change = await iterator.next()
        #expect(change == .invalidated)
        #expect(model.access == .locked)
        #expect(store.reads == 1)
    }

    @Test func pendingAndCancelledCheckoutCannotGrantRendering() async {
        for outcome in [PurchaseOutcome.pending, .cancelled] {
            let store = CheckoutFixture()
            store.outcome = outcome
            let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
            await model.checkout(.lifetime)
            #expect(!model.canRender && !model.checkingOut)
            if case .pending = outcome {
                #expect(model.purchaseError != nil)
            } else {
                #expect(model.purchaseError == nil)
            }
        }
    }

    @Test func revokedOrExpiredAccessIsNotRetainedOnRefresh() async {
        let store = CheckoutFixture()
        store.snapshots = [[lifetime], [.init(productID: lifetime.productID, revocationDate: .distantPast),
                                        .init(productID: yearly.productID, expirationDate: .distantPast)]]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.loadState()
        #expect(model.canRender)
        await model.loadState()
        #expect(!model.canRender && !model.isPurchased)
    }
}
