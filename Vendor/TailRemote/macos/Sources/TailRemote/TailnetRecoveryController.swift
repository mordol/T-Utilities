import Foundation

/// Manages bounded Tailscale reconnection retries after disconnects, wake, or network changes.
@MainActor
final class TailnetRecoveryController {
    nonisolated static let defaultWakeDelay: Duration = .seconds(2)
    nonisolated static let defaultNetworkDebounceDelay: Duration = .seconds(1)
    nonisolated static let defaultFastRetryInterval: Duration = .seconds(5)
    nonisolated static let defaultFastRetryCount = 6
    nonisolated static let defaultSlowRetryInterval: Duration = .seconds(30)

    private let wakeDelay: Duration
    private let networkDebounceDelay: Duration
    private let fastRetryInterval: Duration
    private let fastRetryCount: Int
    private let slowRetryInterval: Duration
    private let sync: @MainActor () async -> Bool
    private let sleep: @MainActor (Duration) async throws -> Void

    private var recoveryTask: Task<Void, Never>?
    private var activeSyncTask: Task<Bool, Never>?
    private var activeSyncGeneration: UInt64 = 0
    private var generation: UInt64 = 0
    private var stopped = false

    init(
        wakeDelay: Duration = defaultWakeDelay,
        networkDebounceDelay: Duration = defaultNetworkDebounceDelay,
        fastRetryInterval: Duration = defaultFastRetryInterval,
        fastRetryCount: Int = defaultFastRetryCount,
        slowRetryInterval: Duration = defaultSlowRetryInterval,
        sync: @escaping @MainActor () async -> Bool,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.wakeDelay = wakeDelay
        self.networkDebounceDelay = networkDebounceDelay
        self.fastRetryInterval = fastRetryInterval
        self.fastRetryCount = max(0, fastRetryCount)
        self.slowRetryInterval = slowRetryInterval
        self.sync = sync
        self.sleep = sleep
    }

    var isRecovering: Bool { recoveryTask != nil }
    var currentGeneration: UInt64 { generation }

    @discardableResult
    func performSync(requireFreshGeneration: Bool = false) async -> Bool {
        while let existing = activeSyncTask {
            let existingGen = activeSyncGeneration
            let result = await existing.value
            if !requireFreshGeneration || existingGen == generation {
                return result
            }
            if Task.isCancelled || stopped {
                return false
            }
        }
        guard !stopped, !Task.isCancelled else { return false }

        let syncGen = generation
        let task = Task { @MainActor [weak self] () -> Bool in
            guard let self else { return false }
            defer {
                if self.activeSyncTask != nil && self.activeSyncGeneration == syncGen {
                    self.activeSyncTask = nil
                }
            }
            let connected = await self.sync()
            guard !Task.isCancelled, !self.stopped else { return connected }
            self.updateConnectionState(connected: connected, generation: syncGen)
            return connected
        }
        activeSyncGeneration = syncGen
        activeSyncTask = task
        return await task.value
    }

    func updateConnectionState(connected: Bool, generation expectedGeneration: UInt64? = nil) {
        guard !stopped else { return }
        if connected {
            if expectedGeneration == nil || expectedGeneration == generation {
                cancelRecovery()
            }
        } else if recoveryTask == nil {
            startLoop(initialDelay: nil, syncImmediately: false)
        }
    }

    func handleWake() {
        guard !stopped else { return }
        startLoop(initialDelay: wakeDelay, syncImmediately: true)
    }

    func handleNetworkSatisfied(isConnected: Bool) {
        guard !stopped, !isConnected else { return }
        startLoop(initialDelay: networkDebounceDelay, syncImmediately: true)
    }

    func stop() {
        stopped = true
        activeSyncTask?.cancel()
        activeSyncTask = nil
        cancelRecovery()
    }

    private func cancelRecovery() {
        generation &+= 1
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    private func startLoop(initialDelay: Duration?, syncImmediately: Bool) {
        generation &+= 1
        let currentGen = generation
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.generation == currentGen {
                    self.recoveryTask = nil
                }
            }
            guard let self else { return }
            if let initialDelay {
                do { try await self.sleep(initialDelay) }
                catch { return }
            }
            guard !Task.isCancelled, !self.stopped else { return }

            if syncImmediately {
                if await self.performSync(requireFreshGeneration: true) { return }
                guard !Task.isCancelled, !self.stopped else { return }
            }

            var fastAttempts = 0
            while !Task.isCancelled && !self.stopped {
                let delay = fastAttempts < self.fastRetryCount ? self.fastRetryInterval : self.slowRetryInterval
                if fastAttempts < self.fastRetryCount {
                    fastAttempts += 1
                }
                do { try await self.sleep(delay) }
                catch { return }
                guard !Task.isCancelled, !self.stopped else { return }
                if await self.performSync(requireFreshGeneration: true) { return }
            }
        }
    }
}
