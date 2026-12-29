import Foundation

struct DesktopPeer: Sendable, Equatable {
    let id: String
    let deviceId: String?
    let name: String
    let hostName: String?
    let available: Bool
    let latencyMs: Int?
    let networkPath: String?
    let viewing: Bool
    let deviceType: String?
    let url: URL?
    let lan: [LANInterface]
    let lastSeen: Date?

    var primaryLAN: LANInterface? { lan.first }
    var canWake: Bool { !lan.isEmpty }

    init(
        id: String,
        deviceId: String? = nil,
        name: String,
        hostName: String? = nil,
        available: Bool,
        latencyMs: Int? = nil,
        networkPath: String? = nil,
        viewing: Bool = false,
        deviceType: String? = nil,
        url: URL? = nil,
        lan: [LANInterface] = [],
        lastSeen: Date? = nil
    ) {
        self.id = id
        self.deviceId = SettingsStore.isValidDeviceID(deviceId) ? deviceId : nil
        self.name = name
        self.hostName = hostName
        self.available = available
        self.latencyMs = latencyMs
        self.networkPath = networkPath
        self.viewing = viewing
        self.deviceType = deviceType
        self.url = url
        self.lan = lan
        self.lastSeen = lastSeen
    }
}

struct ReverseControlActive: Error {}

enum PeerDiscovery {
    private static let directSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config)
    }()

    static func probeViewing(url: URL, completion: @escaping @Sendable (Bool?) -> Void) {
        let request = URLRequest(url: url.appendingPathComponent("api/device"),
                                 cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 1.5)
        directSession.dataTask(with: request) { data, response, _ in
            guard let data,
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let dict = try? JSONObject.decode(data),
                  dict["service"] as? String == "tailremote" else {
                completion(nil)
                return
            }
            completion(JSONObject.bool(dict, "viewing") ?? false)
        }.resume()
    }

    private static func isDesktopOS(_ os: String) -> Bool {
        os == "macOS" || os == "windows" || os == "linux"
    }

    static func checkControlDirection(
        _ viewer: TSAccess.Node,
        switchDirection: Bool,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard isDesktopOS(viewer.OS), let url = viewer.url else {
            completion(nil)
            return
        }
        var request = URLRequest(url: url.appendingPathComponent("api/control-state"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        if switchDirection {
            request.httpMethod = "POST"
            request.setValue(url.absoluteString, forHTTPHeaderField: "Origin")
        }
        directSession.dataTask(with: request) { data, response, _ in
            guard let data,
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let dict = try? JSONObject.decode(data),
                  let viewing = JSONObject.bool(dict, "viewing") else {
                completion(nil)
                return
            }
            completion((viewing && !switchDirection) ? ReverseControlActive() : nil)
        }.resume()
    }

    // Matches Tailscale util/dnsname/dnsname.go (SanitizeHostname / SanitizeLabel):
    // https://github.com/tailscale/tailscale/blob/main/util/dnsname/dnsname.go
    static func sanitizeTailscaleHostname(_ hostname: String) -> String {
        var trimmed = hostname
        for suffix in [".local", ".localdomain", ".lan"] where trimmed.hasSuffix(suffix) {
            trimmed.removeLast(suffix.count)
        }
        let bytes = Array(trimmed.utf8)
        var start = 0
        var end = min(bytes.count, 63)

        @inline(__always)
        func isAlnum(_ b: UInt8) -> Bool {
            (b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57)
        }
        @inline(__always)
        func isSeparator(_ b: UInt8) -> Bool {
            b == 32 || b == 46 || b == 64 || b == 95
        }
        @inline(__always)
        func toLower(_ b: UInt8) -> UInt8 {
            (b >= 65 && b <= 90) ? (b + 32) : b
        }

        while start < end && !isAlnum(bytes[start]) { start += 1 }
        while start < end && !isAlnum(bytes[end - 1]) { end -= 1 }
        guard start < end else { return "" }

        var out: [UInt8] = []
        out.reserveCapacity(end - start)
        for i in start..<end {
            let b = bytes[i]
            let boundary = (i == start) || (i == end - 1)
            if !boundary && isSeparator(b) {
                out.append(45)
            } else if isAlnum(b) || b == 45 {
                out.append(toLower(b))
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func firstDNSLabel(_ dnsName: String) -> String {
        let trimmed = dnsName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !trimmed.isEmpty else { return "" }
        let label = trimmed.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        var out: [UInt8] = []
        out.reserveCapacity(label.utf8.count)
        for b in label.utf8 {
            out.append((b >= 65 && b <= 90) ? (b + 32) : b)
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func isUsableDisplayName(_ name: String) -> Bool {
        var hasNonSpace = false
        for b in name.utf8 {
            if b < 0x20 || b == 0x7F { return false }
            if b != 0x20 { hasNonSpace = true }
        }
        return hasNonSpace
    }

    private static func matchesSanitizedHostname(_ dnsLabel: String, sanitized: String) -> Bool {
        guard !dnsLabel.isEmpty, !sanitized.isEmpty else { return false }
        if dnsLabel == sanitized { return true }
        let dnsBytes = Array(dnsLabel.utf8)
        let sanBytes = Array(sanitized.utf8)
        guard dnsBytes.count > sanBytes.count + 1,
              dnsBytes[sanBytes.count] == 45 else { return false }
        for i in 0..<sanBytes.count where dnsBytes[i] != sanBytes[i] {
            return false
        }
        for i in (sanBytes.count + 1)..<dnsBytes.count {
            if dnsBytes[i] < 48 || dnsBytes[i] > 57 { return false }
        }
        return true
    }

    static func resolvePeerDisplayName(
        hostName: String,
        dnsName: String,
        tailscaleHostName: String? = nil
    ) -> String {
        let dnsLabel = firstDNSLabel(dnsName)
        let primary = isUsableDisplayName(hostName) ? hostName : ""
        let fallbackHost = tailscaleHostName.flatMap { isUsableDisplayName($0) ? $0 : nil } ?? ""
        let candidate = !primary.isEmpty ? primary : fallbackHost

        if dnsLabel.isEmpty {
            return !candidate.isEmpty ? candidate : dnsName
        }
        if !candidate.isEmpty {
            if matchesSanitizedHostname(dnsLabel, sanitized: sanitizeTailscaleHostname(candidate)) {
                return candidate
            }
            if !fallbackHost.isEmpty, fallbackHost != candidate,
               matchesSanitizedHostname(dnsLabel, sanitized: sanitizeTailscaleHostname(fallbackHost)) {
                return candidate
            }
        }
        return dnsLabel
    }

    private static func sortedPeers(_ peers: [DesktopPeer]) -> [DesktopPeer] {
        peers.insertionSorted {
            if $0.available != $1.available { return $0.available }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    @inline(never)
    private static func parseOnlinePeer(
        data: Data, response: URLResponse, node: TSAccess.Node, url: URL,
        cached: CachedPeerWOL?, latencyMs: Int
    ) -> DesktopPeer? {
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let dict = try? JSONObject.decode(data),
              dict["service"] as? String == "tailremote" else { return nil }
        let rawName = dict["name"] as? String ?? ""
        let name = resolvePeerDisplayName(hostName: rawName, dnsName: node.DNSName, tailscaleHostName: node.HostName)
        guard !name.isEmpty else { return nil }
        let viewing = JSONObject.bool(dict, "viewing") ?? false
        let deviceType = dict["deviceType"] as? String
        let rawDeviceId = (dict["deviceId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceId = SettingsStore.isValidDeviceID(rawDeviceId) ? rawDeviceId : cached?.deviceId
        let lan = ((dict["lan"] as? [[String: Any]]) ?? []).compactMap(LANInterface.init(dictionary:))
        return DesktopPeer(id: node.ID, deviceId: deviceId, name: name, hostName: rawName.isEmpty ? nil : rawName, available: true,
                           latencyMs: latencyMs, networkPath: node.activeNetworkPath,
                           viewing: viewing, deviceType: deviceType, url: url,
                           lan: lan.isEmpty ? (cached?.lan ?? []) : lan)
    }

    static func parseRFC3339(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let b = Array(raw.utf8)
        guard b.count >= 20, b[4] == 45, b[7] == 45, (b[10] == 84 || b[10] == 116 || b[10] == 32),
              b[13] == 58, b[16] == 58 else { return nil }
        func num(_ i: Int, _ len: Int) -> Int? {
            guard i + len <= b.count else { return nil }
            var v = 0
            for k in i..<(i + len) {
                let d = Int(b[k]) - 48
                guard d >= 0 && d <= 9 else { return nil }
                v = v * 10 + d
            }
            return v
        }
        guard let year = num(0, 4), year >= 2000,
              let mon = num(5, 2), (1...12).contains(mon),
              let day = num(8, 2), (1...31).contains(day),
              let hour = num(11, 2), (0...23).contains(hour),
              let min = num(14, 2), (0...59).contains(min),
              let sec = num(17, 2), (0...60).contains(sec) else { return nil }
        var idx = 19
        if idx < b.count && b[idx] == 46 {
            idx += 1
            while idx < b.count && b[idx] >= 48 && b[idx] <= 57 { idx += 1 }
        }
        var tzOffset = 0
        guard idx < b.count else { return nil }
        if b[idx] == 90 || b[idx] == 122 {
            idx += 1
        } else if b[idx] == 43 || b[idx] == 45 {
            let sign = b[idx] == 43 ? 1 : -1
            guard idx + 6 <= b.count, b[idx + 3] == 58,
                  let tzh = num(idx + 1, 2), let tzm = num(idx + 4, 2) else { return nil }
            tzOffset = sign * (tzh * 3600 + tzm * 60)
            idx += 6
        } else {
            return nil
        }
        guard idx == b.count else { return nil }
        var t = tm()
        t.tm_year = Int32(year - 1900)
        t.tm_mon = Int32(mon - 1)
        t.tm_mday = Int32(day)
        t.tm_hour = Int32(hour)
        t.tm_min = Int32(min)
        t.tm_sec = Int32(sec)
        let epoch = timegm(&t)
        guard epoch > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(epoch - tzOffset))
    }

    @inline(never)
    static func offlinePeer(node: TSAccess.Node, cached: CachedPeerWOL?, recent: [String: String]) -> DesktopPeer? {
        let lastSeen = parseRFC3339(node.LastSeen)
        let recentHost = recent[node.ID].flatMap { $0.isEmpty ? nil : $0 }
        if let cached {
            let rawHost = recentHost ?? cached.hostName
                ?? ((node.DNSName.isEmpty && (node.HostName ?? "").isEmpty) ? cached.name : "")
            let name = resolvePeerDisplayName(
                hostName: rawHost,
                dnsName: node.DNSName,
                tailscaleHostName: node.HostName
            )
            return DesktopPeer(id: node.ID, deviceId: cached.deviceId, name: name, hostName: cached.hostName, available: false,
                               deviceType: cached.deviceType, url: node.url, lan: cached.lan, lastSeen: lastSeen)
        }
        return recent[node.ID].map {
            let name = resolvePeerDisplayName(hostName: $0, dnsName: node.DNSName, tailscaleHostName: node.HostName)
            return DesktopPeer(id: node.ID, name: name, hostName: $0.isEmpty ? nil : $0, available: false, url: node.url, lastSeen: lastSeen)
        }
    }

    @inline(never)
    private static func finalizeDiscoveredPeers(
        probed: [DesktopPeer], wolCacheURL: URL
    ) -> [DesktopPeer] {
        let finalPeers = sortedPeers(probed)
        WakeOnLAN.cacheOnlinePeers(finalPeers, to: wolCacheURL)
        return finalPeers
    }

    static func discoverSync(
        recent: [String: String],
        nodes prefetchedNodes: [TSAccess.Node]? = nil,
        wolCacheURL: URL = SettingsStore.defaultURL
    ) throws -> [DesktopPeer] {
        final class Box: @unchecked Sendable {
            var result: Result<[DesktopPeer], Error>?
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        discover(recent: recent, nodes: prefetchedNodes, wolCacheURL: wolCacheURL) { res in
            box.result = res
            sem.signal()
        }
        sem.wait()
        return try box.result!.get()
    }

    private struct Snapshot {
        var peers: [DesktopPeer]?
        var refreshed = Date.distantPast
        var observers: [Observer] = []
    }

    private struct Observer {
        let recent: [String: String]
        let nodes: [TSAccess.Node]?
        let partial: (@Sendable ([DesktopPeer]) -> Void)?
        let completion: @Sendable (Result<[DesktopPeer], Error>) -> Void
    }

    private static func mergePeers(
        probed: [DesktopPeer],
        nodes: [TSAccess.Node],
        cachedWOL: [String: CachedPeerWOL],
        recent: [String: String],
        complete: Bool
    ) -> [DesktopPeer] {
        var live: [DesktopPeer] = []
        var liveIDs: Set<String> = []
        var resolvedIDs: Set<String> = []
        for peer in probed {
            resolvedIDs.insert(peer.id)
            if peer.available {
                live.append(peer)
                liveIDs.insert(peer.id)
            }
        }
        let offline = nodes.compactMap { node -> DesktopPeer? in
            guard !liveIDs.contains(node.ID), isDesktopOS(node.OS) else { return nil }
            guard complete || !node.Online || resolvedIDs.contains(node.ID) else { return nil }
            return offlinePeer(node: node, cached: cachedWOL[node.ID], recent: recent)
        }
        return sortedPeers(live + offline)
    }

    private static let snapshotQueue = DispatchQueue(label: "TailRemote.peer-snapshot")
    private static var snapshots: [URL: Snapshot] = [:]

    static func discover(
        recent: [String: String],
        nodes: [TSAccess.Node]? = nil,
        wolCacheURL: URL = SettingsStore.defaultURL,
        onPartial: (@Sendable ([DesktopPeer]) -> Void)? = nil,
        completion: @escaping @Sendable (Result<[DesktopPeer], Error>) -> Void
    ) {
        snapshotQueue.async {
            var state = snapshots[wolCacheURL] ?? Snapshot()
            let running = !state.observers.isEmpty
            state.observers.append(Observer(recent: recent, nodes: nodes, partial: onPartial, completion: completion))
            snapshots[wolCacheURL] = state
            guard !running else { return }
            sweep(nodes: nodes, wolCacheURL: wolCacheURL, onPartial: { partial, desktopNodes, cachedWOL in
                snapshotQueue.async {
                    guard var state = snapshots[wolCacheURL] else { return }
                    var mergedSnapshot = partial
                    if let existing = state.peers, !existing.isEmpty {
                        for peer in existing where !partial.contains(where: { $0.id == peer.id }) {
                            mergedSnapshot.append(peer)
                        }
                    }
                    state.peers = sortedPeers(mergedSnapshot)
                    snapshots[wolCacheURL] = state
                    for observer in state.observers {
                        guard let notify = observer.partial else { continue }
                        notify(mergePeers(
                            probed: partial,
                            nodes: observer.nodes ?? desktopNodes,
                            cachedWOL: cachedWOL,
                            recent: observer.recent,
                            complete: false
                        ))
                    }
                }
            }) { result in
                snapshotQueue.async {
                    guard var state = snapshots[wolCacheURL] else { return }
                    let observers = state.observers
                    state.observers = []
                    if case .success(let (peers, _, _)) = result {
                        state.peers = peers
                        state.refreshed = Date()
                    }
                    snapshots[wolCacheURL] = state
                    for observer in observers {
                        observer.completion(result.map { peers, desktopNodes, cachedWOL in
                            mergePeers(
                                probed: peers,
                                nodes: observer.nodes ?? desktopNodes,
                                cachedWOL: cachedWOL,
                                recent: observer.recent,
                                complete: true
                            )
                        })
                    }
                }
            }
        }
    }

    private static func sweep(
        nodes prefetchedNodes: [TSAccess.Node]? = nil,
        wolCacheURL: URL = SettingsStore.defaultURL,
        onPartial: (@Sendable ([DesktopPeer], [TSAccess.Node], [String: CachedPeerWOL]) -> Void)? = nil,
        completion: @escaping @Sendable (Result<([DesktopPeer], [TSAccess.Node], [String: CachedPeerWOL]), Error>) -> Void
    ) {
        DispatchQueue.global(qos: .utility).async {
            let nodes: [TSAccess.Node]
            if let prefetchedNodes {
                nodes = prefetchedNodes
            } else {
                do {
                    nodes = try TSAccess.peersSync()
                } catch {
                    completion(.failure(error))
                    return
                }
            }
            let desktopNodes = nodes.filter { isDesktopOS($0.OS) }
            let cachedWOL = WakeOnLAN.loadCachedPeers(from: wolCacheURL)
            final class Collector: @unchecked Sendable {
                let lock = NSLock()
                var peers: [DesktopPeer] = []
            }
            let collector = Collector()
            let group = DispatchGroup()

            let record: @Sendable (DesktopPeer?) -> Void = { peer in
                guard let peer else { return }
                collector.lock.withLock {
                    collector.peers.append(peer)
                    onPartial?(collector.peers, desktopNodes, cachedWOL)
                }
            }

            for node in desktopNodes {
                let cached = cachedWOL[node.ID]
                if node.Online, let url = node.url {
                    group.enter()
                    let request = URLRequest(url: url.appendingPathComponent("api/device"),
                                             cachePolicy: .reloadIgnoringLocalCacheData,
                                             timeoutInterval: 2)
                    let started = CFAbsoluteTimeGetCurrent()
                    directSession.dataTask(with: request) { data, response, _ in
                        if let data, let response {
                            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - started) * 1000).rounded()))
                            if let peer = parseOnlinePeer(data: data, response: response, node: node, url: url, cached: cached, latencyMs: ms) {
                                record(peer)
                                group.leave()
                                return
                            }
                        }
                        record(offlinePeer(node: node, cached: cached, recent: [:]))
                        group.leave()
                    }.resume()
                } else {
                    record(offlinePeer(node: node, cached: cached, recent: [:]))
                }
            }

            group.notify(queue: DispatchQueue.global(qos: .utility)) {
                let probed = collector.lock.withLock { collector.peers }
                let peers = finalizeDiscoveredPeers(probed: probed, wolCacheURL: wolCacheURL)
                completion(.success((peers, desktopNodes, cachedWOL)))
            }
        }
    }

    static func peersJSONPayload(peers: [DesktopPeer], nodes: [TSAccess.Node]) -> [[String: Any]] {
        let nodesByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.ID, $0) })
        return peers.map { peer in
            let node = nodesByID[peer.id]
            let dns = (node?.DNSName ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let urlStr = peer.url?.absoluteString ?? (dns.isEmpty ? "" : "https://\(dns):\(TSAccess.remotePort)")
            var row: [String: Any] = [
                "id": peer.id,
                "name": peer.name,
                "dns": dns,
                "os": node?.OS ?? "",
                "url": urlStr,
                "deviceType": peer.deviceType ?? "laptop",
                "available": peer.available,
                "canWake": peer.canWake,
                "viewing": peer.viewing,
            ]
            if let deviceId = peer.deviceId, !deviceId.isEmpty {
                row["deviceId"] = deviceId
            }
            if let primary = peer.primaryLAN {
                row["mac"] = primary.mac
                row["broadcast"] = primary.broadcast
                row["subnet"] = primary.subnet
            }
            if let latencyMs = peer.latencyMs {
                row["latencyMs"] = latencyMs
            }
            if let networkPath = peer.networkPath, !networkPath.isEmpty {
                row["networkPath"] = networkPath
            }
            if let lastSeen = node?.LastSeen, !lastSeen.isEmpty {
                row["lastSeen"] = lastSeen
            }
            return row
        }
    }

    static func discoverJSONPayload(
        nodes: [TSAccess.Node],
        wolCacheURL: URL = SettingsStore.defaultURL,
        forceRefresh: Bool = false
    ) async throws -> [[String: Any]] {
        guard !nodes.isEmpty else { return [] }
        let peers: [DesktopPeer] = try await withCheckedThrowingContinuation { cont in
            snapshotQueue.async {
                let state = snapshots[wolCacheURL]
                if !forceRefresh, let state, let peers = state.peers {
                    cont.resume(returning: peers)
                    if Date().timeIntervalSince(state.refreshed) < 5 || !state.observers.isEmpty { return }
                    discover(recent: [:], nodes: nodes, wolCacheURL: wolCacheURL) { _ in }
                } else {
                    discover(recent: [:], nodes: nodes, wolCacheURL: wolCacheURL) { cont.resume(with: $0) }
                }
            }
        }
        return peersJSONPayload(peers: peers, nodes: nodes)
    }
}
