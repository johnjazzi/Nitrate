import Foundation
import Observation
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
    var outcome = PurchaseOutcome.purchased
    func startTransactionListener(_ handler: @escaping @MainActor () async -> Void) {}
    func resolveDistribution() async -> AccessDistribution { .sandbox }
    func verifiedEntitlements() async -> [VerifiedEntitlement] {
        defer { reads += 1 }
        return snapshots[min(reads, snapshots.count - 1)]
    }
    func loadProducts() async {}
    func displayPrice(for product: PaidProduct) -> String? { prices[product] }
    func purchase(_ product: PaidProduct) async throws -> PurchaseOutcome {
        purchases.append(product)
        return outcome
    }
    func restore() async throws {}
    func presentOfferCodeRedeemSheet() async throws {}
}

@MainActor
@Suite struct PurchaseRefreshTests {
    private let yearly = VerifiedEntitlement(productID: PaidProduct.yearlySubscription.rawValue,
                                             expirationDate: .distantFuture)
    private let lifetime = VerifiedEntitlement(productID: PaidProduct.lifetime.rawValue)

    @Test func buyingLifetimeWhileYearlyIsActiveWaitsForLifetime() async {
        let store = CheckoutFixture()
        store.snapshots = [[yearly], [yearly], [yearly, lifetime]]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.loadState()
        #expect(model.isPurchased && !model.isLifetimePurchased)
        await model.checkout(.lifetime)
        #expect(store.purchases == [.lifetime])
        #expect(model.isLifetimePurchased)
        #expect(model.purchaseError == nil)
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

    @Test func missingGrantDoesNotSilentlyReportSuccessOrReplaceYearly() async {
        let store = CheckoutFixture()
        store.snapshots = [[yearly]]
        let model = PurchaseViewModel(storeManager: store, retryInterval: .zero)
        await model.loadState()
        await model.checkout(.lifetime)
        #expect(model.purchaseError?.contains("Restore Purchases") == true)
        #expect(model.canRender && !model.isLifetimePurchased)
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
            #expect((model.purchaseError != nil) == (outcome == .pending))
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
