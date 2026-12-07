//
//  iWolfRemoteConfig.swift
//  iWolfAnalyticsKIT
//
//  Created by silenGSR on 06/12/2026.
//

import Foundation

/// Manages remote configuration values and synchronization.
public actor iWolfRemoteConfig {

    public static let shared = iWolfRemoteConfig()

    private var configuration: IWRemoteConfigConfiguration?
    private var apiClient: RemoteConfigAPIClient?
    private var storage: RemoteConfigStorage?
    private var scheduler: RemoteConfigScheduler?
    private var snapshot: RemoteConfigSnapshot?
    
    private let installationManager: InstallationManager
    private let cacheDirectory: URL?
    private let makeClient: @Sendable (URL) -> RemoteConfigAPIClient
    private var needsPersistence = false
    
    private var fetchTask: Task<Void, Error>?

    // Internal diagnostics for deterministic concurrency tests.
    private(set) var joinedFetchCount = 0
    var observerCount: Int { observers.count }
    var isAutomaticSyncRunning: Bool {
        get async { await scheduler?.isRunning ?? false }
    }
    
    private var retryAfterDate: Date?
    private var isSyncEnabled = false
    private var lifecycleGeneration: UInt64 = 0
    
    private var observers: [
        UUID: AsyncStream<IWRemoteConfigChanges>.Continuation
    ] = [:]

    init(
        installationManager: InstallationManager = .shared,
        cacheDirectory: URL? = nil,
        makeClient: @escaping @Sendable (URL) -> RemoteConfigAPIClient = { RemoteConfigAPIClient(baseURL: $0) }
    ) {
        self.installationManager = installationManager
        self.cacheDirectory = cacheDirectory
        self.makeClient = makeClient
    }

    // MARK: - Configuration

    public func configure (
        _ configuration: IWRemoteConfigConfiguration
    ) async throws {

        guard self.configuration == nil else {
            return
        }

        guard !configuration.appKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let host = configuration.baseURL.host, !host.isEmpty,
              ["http", "https"].contains(configuration.baseURL.scheme?.lowercased() ?? "") else {
            throw IWRemoteConfigError.invalidConfiguration
        }

        let storage = try RemoteConfigStorage(
            baseURL: configuration.baseURL,
            appKey: configuration.appKey,
            directoryURL: cacheDirectory
        )

        do {
            self.snapshot = try storage.load()


        } catch {
            // A corrupt or unreadable cache must not prevent a network fetch.
            self.snapshot = nil
        }
        
        self.storage = storage

        self.apiClient = makeClient(configuration.baseURL)

        self.scheduler = RemoteConfigScheduler(
            fetchInterval: configuration.fetchInterval,
            jitterEnabled: configuration.jitterEnabled
        )

        self.configuration = configuration
        
        if let snapshot {
            notifyObservers(snapshot.changes(from: nil))
        }
        
        // Reserve the lifecycle before launching the initial fetch.
        isSyncEnabled = true
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        Task {
            await self.beginSync(generation: generation)
        }
    }

    public var isConfigured: Bool {
        configuration != nil
    }

    // MARK: - Values

    /// Returns an immutable snapshot of the current remote configuration.
    public func currentSnapshot() -> IWRemoteConfigSnapshot {
        IWRemoteConfigSnapshot(
            version: snapshot?.version ?? 0,
            values: snapshot?.values ?? [:]
        )
    }
    
    public func value<T: Sendable>(
        for key: IWRemoteConfigKey<T>
    ) -> T {

        currentSnapshot().value(for: key)
    }

    // MARK: - JSON Values

    public func decodeJSON<T: Decodable & Sendable>(
        for key: IWRemoteConfigKey<T>
    ) -> T {

        currentSnapshot().decodeJSON(for: key)
    }
    
    /// Resolves the configuration update for the consumer's known keys.
    ///
    /// Returns a consistent snapshot and the keys that need to be applied.
    /// Falls back to a full update when version continuity cannot be guaranteed.
    /// Returns nil when no relevant update is required.
    public func resolveUpdate<Key: RawRepresentable & Sendable>(
        keys: [Key],
        changes: IWRemoteConfigChanges?,
        lastAppliedVersion: Int?
    ) -> (snapshot: IWRemoteConfigSnapshot, keys: [Key])?
    where Key.RawValue == String {

        let snapshot = currentSnapshot()

        guard snapshot.version != lastAppliedVersion else {
            return nil
        }

        if let changes,
           changes.previousVersion == lastAppliedVersion,
           changes.version == snapshot.version {

            let affectedKeys = keys.filter {
                changes.contains($0)
            }

            guard !affectedKeys.isEmpty else {
                return nil
            }

            return (snapshot, affectedKeys)
        }

        return (snapshot, keys)
    }
    
    // MARK: - Manual Fetch

    public func fetch() async throws {

        do {
            try await fetchIfNeeded()
        } catch {
            await resetScheduler()
            throw error
        }

        await resetScheduler()
    }
    
    private func fetchIfNeeded() async throws {

        if let fetchTask {
            joinedFetchCount += 1
            defer { joinedFetchCount -= 1 }
            return try await fetchTask.value
        }

        if let remaining = remainingRetryAfter {
            throw IWRemoteConfigError.rateLimited(
                retryAfter: remaining
            )
        }

        let task = Task {
            defer {
                self.fetchTask = nil
            }

            do {
                try await performFetch()
                retryAfterDate = nil

            } catch let error as IWRemoteConfigError {

                if case .rateLimited(let retryAfter) = error {

                    let delay = retryAfter
                        ?? configuration?.fetchInterval
                        ?? IWRemoteConfigLimits.defaultFetchInterval

                    retryAfterDate = Date().addingTimeInterval(delay)
                }

                throw error
            }
        }

        self.fetchTask = task

        try await task.value
    }
    
    // MARK: - Retry Policy

    private var remainingRetryAfter: TimeInterval? {

        guard let retryAfterDate else {
            return nil
        }

        let remaining = retryAfterDate.timeIntervalSinceNow

        return remaining > 0 ? remaining : nil
    }
    
    private func performFetch() async throws {

        guard let configuration,
              let apiClient,
              let storage else {
            throw IWRemoteConfigError.notConfigured
        }

        let installationUUID = await installationManager
            .installationUUID()

        let result = try await apiClient.fetch(
            appKey: configuration.appKey,
            installationUUID: installationUUID.uuidString,
            eTag: snapshot?.eTag
        )

        switch result {

        case .updated(let newSnapshot):

            let changes = newSnapshot.changes(from: snapshot)

            snapshot = newSnapshot

            defer {
                notifyObservers(changes)
            }

            needsPersistence = true
            try storage.save(newSnapshot)
            needsPersistence = false

        case .notModified:
            if needsPersistence, let snapshot {
                try storage.save(snapshot)
                needsPersistence = false
            }
        }
    }
    
    // MARK: - Scheduler

    public func start() async {

        guard scheduler != nil, !isSyncEnabled else {
            return
        }

        isSyncEnabled = true
        lifecycleGeneration &+= 1

        await beginSync(generation: lifecycleGeneration)
    }

    private func beginSync(generation: UInt64) async {
        guard let scheduler, isSyncEnabled, lifecycleGeneration == generation else { return }

        // Perform the initial fetch.
        _ = try? await fetchIfNeeded()

        guard isSyncEnabled,
              lifecycleGeneration == generation else {
            return
        }

        await scheduler.start(
            retryAfter: remainingRetryAfter
        ) { [weak self] in
            await self?.automaticFetch(generation: generation)
        }
    }

    public func stop() async {

        isSyncEnabled = false
        lifecycleGeneration &+= 1

        await scheduler?.stop()
    }

    private func resetScheduler() async {

        guard isSyncEnabled else {
            return
        }

        await scheduler?.reset(
            retryAfter: remainingRetryAfter
        )
    }

    private func automaticFetch(generation: UInt64) async -> TimeInterval? {

        guard isSyncEnabled, lifecycleGeneration == generation else {
            return nil
        }

        _ = try? await fetchIfNeeded()

        return remainingRetryAfter
    }
    
    // MARK: - Observation

    public func observeChanges() -> AsyncStream<IWRemoteConfigChanges> {

        let observerID = UUID()

        return AsyncStream { continuation in

            observers[observerID] = continuation

            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeObserver(observerID)
                }
            }
            
            // Emit the current snapshot to the new observer.
            if let snapshot {

                let changes = snapshot.changes(from: nil)

                if !changes.isEmpty {
                    continuation.yield(changes)
                }
            }
        }
    }

    private func removeObserver(_ observerID: UUID) {
        observers.removeValue(forKey: observerID)
    }

    private func notifyObservers(_ changes: IWRemoteConfigChanges) {

        guard !changes.isEmpty else {
            return
        }

        for continuation in observers.values {
            continuation.yield(changes)
        }
    }
}
