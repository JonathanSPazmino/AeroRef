// Copyright (c) 2025-2026 Gateway Dynamic Software, LLC. All rights reserved.
//
// AeroRef's in-app purchases, on StoreKit 2. ios.mm calls this through AeroRefStore.h, and
// main.lua polls what it reports. See README.md for how it's installed.

import Foundation
import StoreKit

@objc(AeroRefStore)
public final class AeroRefStore: NSObject, @unchecked Sendable {
    @objc public static let shared = AeroRefStore()

    private let outbox = StoreOutbox()
    private let engine: StoreEngine

    private override init() {
        engine = StoreEngine(outbox: outbox)
        super.init()
    }

    @objc public var canMakePayments: Bool { AppStore.canMakePayments }

    /// Loads names and prices. The first call also starts the ownership checks, so it belongs at launch.
    @objc public func requestProducts(_ ids: [String]) {
        Task { [engine] in
            await engine.start()
            await engine.loadProducts(ids)
        }
    }

    @objc public func purchase(_ id: String) {
        Task { [engine] in await engine.purchase(id) }
    }

    /// Only for when the user asks: it can bring up a sign-in prompt.
    @objc public func restorePurchases() {
        Task { [engine] in await engine.restore() }
    }

    /// The next batch of products, each with "id", "title" and "price", or nil.
    @objc public func pollProducts() -> [[String: String]]? { outbox.nextProducts() }

    /// The next event, with "status", "productId" and "errorMessage", or nil. The statuses:
    /// purchased, cancelled, pending (waiting for a parent's approval), failed,
    /// restorefinished, restorecancelled, restorefailed, and entitlements, whose productId is
    /// everything the user owns now, separated by commas ("" for nothing).
    @objc public func pollEvent() -> [String: String]? { outbox.nextEvent() }
}

/// What's waiting for the game loop to poll, filled from other threads.
final class StoreOutbox: @unchecked Sendable {
    private let lock = NSLock()
    private var products: [[[String: String]]] = []
    private var events: [[String: String]] = []

    func add(products batch: [[String: String]]) {
        lock.lock(); defer { lock.unlock() }
        products.append(batch)
    }

    func add(_ status: String, _ productId: String = "", error: String = "") {
        lock.lock(); defer { lock.unlock() }
        events.append(["status": status, "productId": productId, "errorMessage": error])
    }

    func nextProducts() -> [[String: String]]? {
        lock.lock(); defer { lock.unlock() }
        return products.isEmpty ? nil : products.removeFirst()
    }

    func nextEvent() -> [String: String]? {
        lock.lock(); defer { lock.unlock() }
        return events.isEmpty ? nil : events.removeFirst()
    }
}

actor StoreEngine {
    private let outbox: StoreOutbox
    private var products: [String: Product] = [:]
    private var updates: Task<Void, Never>?
    /// Bought since launch, in case StoreKit's own list is a moment behind.
    private var justBought: Set<String> = []
    private var isChecking = false
    private var needsRecheck = false

    init(outbox: StoreOutbox) { self.outbox = outbox }

    func start() async {
        guard updates == nil else { return }
        // Refunds, Family Sharing changes, approved requests, and purchases on other devices.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                guard let self else { return }
                await self.received(result)
            }
        }
        await checkOwnership()
    }

    private func received(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = result else { return }
        if transaction.revocationDate != nil { justBought.remove(transaction.productID) }
        await transaction.finish()
        await checkOwnership()
    }

    /// Reports everything the user owns. A check asked for while one is running makes it start
    /// over, so an old list is never the last one reported.
    private func checkOwnership() async {
        if isChecking { needsRecheck = true; return }
        isChecking = true
        defer { isChecking = false }
        var owned: Set<String> = []
        repeat {
            needsRecheck = false
            owned = []
            for await result in Transaction.currentEntitlements {
                if case .verified(let transaction) = result, transaction.revocationDate == nil {
                    owned.insert(transaction.productID)
                }
            }
        } while needsRecheck
        outbox.add("entitlements", owned.union(justBought).sorted().joined(separator: ","))
    }

    func loadProducts(_ ids: [String]) async {
        // Without a connection there are no prices yet; purchase() tries again.
        guard let loaded = try? await Product.products(for: ids), !loaded.isEmpty else { return }
        for product in loaded { products[product.id] = product }
        outbox.add(products: loaded.map { ["id": $0.id, "title": $0.displayName, "price": $0.displayPrice] })
    }

    func purchase(_ id: String) async {
        if products[id] == nil { await loadProducts([id]) }
        guard let product = products[id] else {
            outbox.add("failed", id, error: "The App Store couldn't be reached. Try again later.")
            return
        }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                justBought.insert(transaction.productID)
                outbox.add("purchased", transaction.productID)
                await transaction.finish()
                await checkOwnership()
            case .success(.unverified(_, let error)):
                outbox.add("failed", id, error: error.localizedDescription)
            case .userCancelled:
                outbox.add("cancelled", id)
            case .pending:
                outbox.add("pending", id)
            @unknown default:
                outbox.add("failed", id, error: "Unknown App Store result.")
            }
        } catch StoreKitError.userCancelled {
            outbox.add("cancelled", id)
        } catch {
            outbox.add("failed", id, error: error.localizedDescription)
        }
    }

    func restore() async {
        do {
            try await AppStore.sync()
            await checkOwnership()
            outbox.add("restorefinished")
        } catch StoreKitError.userCancelled {
            outbox.add("restorecancelled")
        } catch {
            outbox.add("restorefailed", error: error.localizedDescription)
        }
    }
}
