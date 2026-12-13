import Foundation

public struct SnapshotCacheEnvelope: Codable, Equatable, Sendable {
    public var version: Int
    public var snapshots: [ProviderSnapshot]

    public init(version: Int = 1, snapshots: [ProviderSnapshot] = []) {
        self.version = version
        self.snapshots = snapshots
    }
}

public final class RefreshCoordinator: @unchecked Sendable {
    private let providers: [ServiceId: QuotaProvider]
    private let cachePath: URL
    private let clock: @Sendable () -> Date
    private let logonSessionProvider: @Sendable () -> String
    private let timeZoneProvider: @Sendable () -> TimeZone
    private let lock = NSLock()
    private var snapshots: [ServiceId: ProviderSnapshot] = [:]
    private var inFlight: [ServiceId: Task<ProviderSnapshot, Never>] = [:]
    private var inFlightGenerations: [ServiceId: Int64] = [:]
    private var nextGeneration: Int64 = 0

    public var onSnapshotUpdated: (@Sendable (ProviderSnapshot) -> Void)?

    public init(
        providers: [QuotaProvider],
        cachePath: URL,
        clock: @escaping @Sendable () -> Date = { Date() },
        logonSessionProvider: @escaping @Sendable () -> String = AccountFingerprint.currentLogonSessionId,
        timeZoneProvider: @escaping @Sendable () -> TimeZone = { .current },
        loadCache: Bool = true
    ) {
        var map: [ServiceId: QuotaProvider] = [:]
        let now = clock()
        for p in providers {
            map[p.service] = p
            snapshots[p.service] = ProviderSnapshot(
                service: p.service,
                displayName: p.displayName,
                sourceLabel: p.sourceLabel,
                state: .loading,
                isPassiveEventSource: p.isPassiveEventSource,
                statusBadge: "刷新中",
                lastAttemptAtUtc: now
            )
        }
        self.providers = map
        self.cachePath = cachePath
        self.clock = clock
        self.logonSessionProvider = logonSessionProvider
        self.timeZoneProvider = timeZoneProvider

        if loadCache {
            loadPersistedCache()
        }
    }

    public func getSnapshots() -> [ServiceId: ProviderSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return snapshots
    }

    public func getSnapshot(_ service: ServiceId) -> ProviderSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return snapshots[service]
    }

    public func refreshAll() async -> [ProviderSnapshot] {
        await refreshServices(Array(providers.keys))
    }

    public func refreshServices(_ services: [ServiceId]) async -> [ProviderSnapshot] {
        var unique: [ServiceId] = []
        for s in services where providers[s] != nil && !unique.contains(s) {
            unique.append(s)
        }
        return await withTaskGroup(of: ProviderSnapshot.self) { group in
            for service in unique {
                group.addTask {
                    await self.refresh(service)
                }
            }
            var results: [ProviderSnapshot] = []
            for await snap in group {
                results.append(snap)
            }
            return results
        }
    }

    public func refresh(_ service: ServiceId) async -> ProviderSnapshot {
        guard let provider = providers[service] else {
            return ProviderSnapshot(service: service, displayName: QuotaMath.defaultDisplayName(service), state: .error)
        }

        let task: Task<ProviderSnapshot, Never>
        lock.lock()
        if let existing = inFlight[service] {
            task = existing
            lock.unlock()
            return await task.value
        }

        nextGeneration += 1
        let generation = nextGeneration
        let created = Task<ProviderSnapshot, Never> {
            await self.executeRefreshCore(provider: provider, generation: generation)
        }
        inFlight[service] = created
        inFlightGenerations[service] = generation
        task = created
        lock.unlock()

        return await task.value
    }

    private func executeRefreshCore(provider: QuotaProvider, generation: Int64) async -> ProviderSnapshot {
        defer {
            lock.lock()
            if inFlightGenerations[provider.service] == generation {
                inFlight.removeValue(forKey: provider.service)
            }
            lock.unlock()
        }

        let now = clock()
        lock.lock()
        let previous = snapshots[provider.service]
        lock.unlock()

        if !provider.isPassiveEventSource, let prev = previous, let retryUntil = prev.retryAfterUtc, retryUntil > now {
            let tz = timeZoneProvider()
            let waitText = "已触发限流，将于 \(QuotaMath.formatLocalTimestamp(retryUntil, nowUtc: now, timeZone: tz)) 后重试。"
            let detail: String
            if let existingDetail = prev.detailMessage, !existingDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                detail = existingDetail.contains("后重试") ? existingDetail : "\(existingDetail)（\(waitText)）"
            } else {
                detail = waitText
            }
            var throttled = prev
            throttled.state = .rateLimited
            throttled.isStale = prev.hasQuotaData
            throttled.statusBadge = (prev.hasQuotaData && prev.capturedAtUtc != nil)
                ? QuotaMath.formatCapturedBadge(prev.capturedAtUtc!, nowUtc: now, timeZone: tz)
                : "已限流"
            throttled.detailMessage = detail
            throttled.lastAttemptAtUtc = now
            commitSnapshot(throttled)
            return throttled
        }

        let incoming = await provider.fetch(nowUtc: now)

        let merged: ProviderSnapshot
        lock.lock()
        let latestPrev = snapshots[provider.service]
        merged = Self.mergeSnapshot(previous: latestPrev, incoming: incoming, nowUtc: clock(), timeZone: timeZoneProvider())
        snapshots[provider.service] = merged
        persistCacheUnsafe()
        lock.unlock()

        onSnapshotUpdated?(merged)
        return merged
    }

    public static func mergeSnapshot(
        previous: ProviderSnapshot?,
        incoming: ProviderSnapshot,
        nowUtc: Date,
        timeZone: TimeZone = .current
    ) -> ProviderSnapshot {
        if incoming.isPassiveEventSource {
            return incoming
        }

        if incoming.state == .notSignedIn {
            var cleared = incoming
            cleared.groups = []
            cleared.capturedAtUtc = nil
            cleared.isStale = false
            return cleared
        }

        let accountChanged = previous != nil && previous!.hasQuotaData && hasConfirmedAccountChanged(previous: previous!, incoming: incoming)

        if incoming.state == .ok {
            var ok = incoming
            ok.isStale = false
            ok.retryAfterUtc = nil
            return ok
        }

        let unverifiedSessionChanged = previous != nil
            && previous!.hasQuotaData
            && !(incoming.isAccountConfirmed && incoming.accountKey != nil && !incoming.accountKey!.isEmpty)
            && previous!.logonSessionId != nil && !previous!.logonSessionId!.isEmpty
            && incoming.logonSessionId != nil && !incoming.logonSessionId!.isEmpty
            && previous!.logonSessionId != incoming.logonSessionId

        let isTransientFailure = incoming.state == .error || incoming.state == .rateLimited || incoming.state == .unavailable
        if isTransientFailure,
           let prev = previous,
           prev.hasQuotaData,
           !accountChanged,
           !unverifiedSessionChanged,
           let captured = prev.capturedAtUtc
        {
            var stale = prev
            stale.state = incoming.state == .rateLimited ? .rateLimited : .stale
            stale.isStale = true
            stale.statusBadge = QuotaMath.formatCapturedBadge(captured, nowUtc: nowUtc, timeZone: timeZone)
            stale.detailMessage = incoming.detailMessage
            stale.lastAttemptAtUtc = nowUtc
            stale.retryAfterUtc = incoming.retryAfterUtc ?? prev.retryAfterUtc
            return stale
        }

        var cleared = incoming
        cleared.groups = []
        cleared.capturedAtUtc = nil
        cleared.isStale = false
        return cleared
    }

    public static func hasConfirmedAccountChanged(previous: ProviderSnapshot, incoming: ProviderSnapshot) -> Bool {
        let prevConfirmed = previous.isAccountConfirmed && previous.accountKey != nil && !previous.accountKey!.isEmpty
        let incConfirmed = incoming.isAccountConfirmed && incoming.accountKey != nil && !incoming.accountKey!.isEmpty
        if prevConfirmed && incConfirmed {
            return previous.accountKey != incoming.accountKey
        }
        if !prevConfirmed && incConfirmed {
            return true
        }
        return false
    }

    private func commitSnapshot(_ snapshot: ProviderSnapshot) {
        lock.lock()
        snapshots[snapshot.service] = snapshot
        persistCacheUnsafe()
        lock.unlock()
        onSnapshotUpdated?(snapshot)
    }

    private func loadPersistedCache() {
        guard let envelope = AtomicJsonStore.load(SnapshotCacheEnvelope.self, from: cachePath) else {
            return
        }
        let now = clock()
        let tz = timeZoneProvider()
        for cached in envelope.snapshots {
            guard providers[cached.service] != nil,
                  cached.hasQuotaData,
                  let captured = cached.capturedAtUtc,
                  cached.isAccountConfirmed,
                  let key = cached.accountKey, !key.isEmpty
            else {
                continue
            }
            var stale = cached
            stale.state = .stale
            stale.isStale = true
            stale.statusBadge = QuotaMath.formatCapturedBadge(captured, nowUtc: now, timeZone: tz)
            snapshots[cached.service] = stale
        }
    }

    private func persistCacheUnsafe() {
        let persistable = snapshots.values.filter {
            $0.hasQuotaData && $0.capturedAtUtc != nil && $0.isAccountConfirmed && ($0.accountKey != nil && !$0.accountKey!.isEmpty)
        }
        try? AtomicJsonStore.save(SnapshotCacheEnvelope(version: 1, snapshots: persistable), to: cachePath)
    }
}
