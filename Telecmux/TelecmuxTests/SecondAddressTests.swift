import Citadel
import Crypto
import Foundation
import Network
import NIOConcurrencyHelpers
import NIOCore
import NIOSSH
import Testing
@testable import TeleOrca

/// One Mac, two addresses. The stand-ins are real SSH servers on this
/// machine: 127.0.0.1 plays the address at home and ::1 the Tailscale one,
/// on the same port.
@MainActor
@Suite("Second address", .serialized)
struct SecondAddressTests {
    private let home = "127.0.0.1"
    private let away = "::1"
    private let mac = Curve25519.Signing.PrivateKey()
    private let stranger = Curve25519.Signing.PrivateKey()
    private let phone = Curve25519.Signing.PrivateKey()
    private let pins = Pins()

    private func host(port: Int, _ first: String, _ second: String = "") -> Host {
        Host(displayName: "Studio", hostname: first, secondHostname: second, port: port, username: "sam", privateKeyRef: "test")
    }

    private func link(_ host: Host) -> HostLink {
        let pem = phone.makeSSHRepresentation()
        return HostLink(host: host, ssh: SSHConnectionManager(hostKeys: pins.store, loadKey: { _ in Data(pem.utf8) }))
    }

    private func server(_ address: String, _ port: Int, _ key: Curve25519.Signing.PrivateKey,
                        accepts: Curve25519.Signing.PrivateKey? = nil) async throws -> Server {
        try await Server(address, port, key, accepts: (accepts ?? phone).publicKey)
    }

    private func problem(_ link: HostLink) async -> ConnectionProblem? {
        do {
            _ = try await link.run("hi")
            return nil
        } catch { return (error as? RemoteBackendError)?.problem }
    }

    // MARK: - saved Macs

    @Test func savedMacsWithoutASecondAddressStillLoad() throws {
        let old = """
        {"id":"6F1B1C1E-0000-4000-8000-000000000001","displayName":"Studio","hostname":"studio.local","port":22,
         "username":"sam","privateKeyRef":"ssh-key-1","backend":"orca","createdAt":"2026-01-01T00:00:00Z"}
        """
        let host = try JSONDecoder.telecmux.decode(Host.self, from: Data(old.utf8))
        #expect(host.addresses == ["studio.local"])
        #expect(host.privateKeyRef == "ssh-key-1")
        #expect(!String(decoding: try JSONEncoder.telecmux.encode(host), as: UTF8.self).contains("secondHostname"))
    }

    @Test func secondAddressIsSaved() throws {
        let saved = host(port: 22, "studio.local", "studio.example.ts.net")
        let back = try JSONDecoder.telecmux.decode(Host.self, from: JSONEncoder.telecmux.encode(saved))
        #expect(back.addresses == ["studio.local", "studio.example.ts.net"])
        #expect(host(port: 22, "studio.local", "studio.local").addresses == ["studio.local"])
    }

    // MARK: - which address

    @Test func homeAddressWinsWhenBothAnswer() async throws {
        let port = freePort()
        let servers = [try await server(home, port, mac), try await server(away, port, mac)]
        let link = link(host(port: port, home, away))
        #expect(try await link.run("hi") == "hi")
        #expect(link.address == home)
        #expect(servers[1].logins == 0)
        #expect(pins.key(link.host) == hostKey(mac))
    }

    @Test func secondAddressIsUsedWhenTheFirstRefuses() async throws {
        let port = freePort()
        let server = try await server(away, port, mac)
        let link = link(host(port: port, home, away))
        pins.set(hostKey(mac), link.host)
        #expect(try await link.run("hi") == "hi")
        #expect(link.address == away)
        #expect(server.logins == 1)
    }

    /// Away from home the LAN address is usually silent, not refused. A VPN
    /// app may even accept the connection and then say nothing.
    @Test func secondAddressIsUsedWhenTheFirstStaysSilent() async throws {
        let port = freePort()
        let silent = try await Relay(home, port, to: nil)
        let server = try await server(away, port, mac)
        let link = link(host(port: port, home, away))
        pins.set(hostKey(mac), link.host)
        let start = ContinuousClock.now
        #expect(try await link.run("hi") == "hi")
        #expect(link.address == away)
        #expect(ContinuousClock.now - start < .seconds(4))
        _ = (silent, server)
    }

    @Test func switchesWhenTheNetworkGoesDeadAndBack() async throws {
        let port = freePort(), behind = freePort()
        let atHome = try await server(home, behind, mac)
        let wifi = try await Relay(home, port, to: behind)
        let tailscale = try await server(away, port, mac)
        let link = link(host(port: port, home, away))
        #expect(try await link.run("hi") == "hi")
        #expect(link.address == home)

        // The Wi-Fi is gone: no goodbye, packets just vanish.
        wifi.freeze()
        let stuck = Task { try await link.run("sent into the void") }
        link.networkChanged()
        let start = ContinuousClock.now
        await #expect { try await stuck.value } throws: {
            // Not "failed": the message may have arrived. And not the VPN's fault.
            let error = $0 as? RemoteBackendError
            return error?.code == RemoteBackendError.connectionLost && error?.problem?.kind == .interrupted
        }
        #expect(ContinuousClock.now - start < .seconds(9))
        #expect(try await link.run("hi") == "hi")
        #expect(link.address == away)

        // A change the connection survives must not cut it.
        link.networkChanged()
        try await Task.sleep(for: .seconds(1))
        #expect(link.isConnected)
        #expect(tailscale.logins == 1)

        // Home again.
        wifi.thaw()
        link.disconnect()
        #expect(try await link.run("hi") == "hi")
        #expect(link.address == home)
        _ = atHome
    }

    /// Nothing was sent yet, so there is no error to show.
    @Test func reconnectsAfterTheMacHungUp() async throws {
        let port = freePort(), behind = freePort()
        let atHome = try await server(home, behind, mac)
        let wifi = try await Relay(home, port, to: behind)
        let tailscale = try await server(away, port, mac)
        let link = link(host(port: port, home, away))
        _ = try await link.run("hi")
        wifi.hangUp()
        try await Task.sleep(for: .milliseconds(500))
        #expect(try await link.run("hi") == "hi")
        #expect(link.address == away)
        _ = (atHome, tailscale)
    }

    @Test func cutInTheMiddleIsNotAnAnswer() async throws {
        let port = freePort()
        let server = try await server(home, port, mac)
        let link = link(host(port: port, home))
        _ = try await link.run("hi")
        let running = Task { try await link.run("hang") }
        try await Task.sleep(for: .milliseconds(500))
        link.disconnect()
        await #expect { try await running.value } throws: {
            ($0 as? RemoteBackendError)?.code == RemoteBackendError.connectionLost
        }
        _ = server
    }

    // MARK: - the Mac's key

    /// Saved Macs have no key yet: the next connection stores it, unasked.
    @Test func firstConnectionStoresTheKey() async throws {
        let port = freePort()
        let server = try await server(home, port, mac)
        let link = link(host(port: port, home))
        _ = try await link.run("hi")
        #expect(pins.key(link.host) == hostKey(mac))
        _ = server
    }

    @Test func aKeyIsNotStoredWhenTheLoginFails() async throws {
        let port = freePort()
        let server = try await server(home, port, stranger, accepts: stranger)
        let link = link(host(port: port, home))
        #expect(await problem(link)?.kind == .wrongKey)
        #expect(pins.key(link.host) == nil)
        _ = server
    }

    @Test func differentKeyOnTheSecondAddressIsAWarning() async throws {
        let port = freePort()
        let server = try await server(away, port, stranger)
        let link = link(host(port: port, home, away))
        pins.set(hostKey(mac), link.host)
        let found = await problem(link)
        #expect(found?.kind == .changedKey)
        #expect(found?.cause.contains(away) == true)
        #expect(found?.technical.contains(hostKey(mac).fingerprint) == true)
        #expect(found?.technical.contains(hostKey(stranger).fingerprint) == true)
        #expect(server.logins == 0)
        #expect(pins.key(link.host) == hostKey(mac))

        // Only the owner can change that, and only to the key that was shown.
        try link.trust(try #require(found?.hostKey).offered)
        #expect(try await link.run("hi") == "hi")
        #expect(pins.key(link.host) == hostKey(stranger))
    }

    @Test func secondAddressCannotIntroduceTheKey() async throws {
        let port = freePort()
        let server = try await server(away, port, mac)
        let link = link(host(port: port, home, away))
        let found = await problem(link)
        #expect(found?.kind == .unknownKey)
        #expect(found?.technical.contains(hostKey(mac).fingerprint) == true)
        #expect(server.logins == 0)
        #expect(pins.key(link.host) == nil)
    }

    /// Another computer has the home address on a foreign Wi-Fi.
    @Test func strangerAtTheHomeAddressIsSkippedAndReported() async throws {
        let port = freePort()
        let other = try await server(home, port, stranger)
        let server = try await server(away, port, mac)
        let link = link(host(port: port, home, away))
        pins.set(hostKey(mac), link.host)
        #expect(try await link.run("hi") == "hi")
        #expect(link.address == away)
        #expect(link.rejected.map(\.address) == [home])
        #expect(other.logins == 0)
        _ = server
    }

    @Test func unreadableKeychainIsNotAnUnknownMac() async throws {
        let port = freePort()
        let server = try await server(home, port, mac)
        var store = pins.store
        store.load = { _ in throw KeychainStore.Failure.read(-25308) }
        let pem = phone.makeSSHRepresentation()
        let link = HostLink(host: host(port: port, home),
                            ssh: SSHConnectionManager(hostKeys: store, loadKey: { _ in Data(pem.utf8) }))
        #expect(await problem(link) != nil)
        #expect(server.logins == 0)
    }

    @Test func keychainKeepsTheKey() throws {
        let id = UUID(), store = HostKeyStore.keychain
        defer { KeychainStore.remove(HostKeyStore.account(id)) }
        #expect(try store.load(id) == nil)
        try store.save(hostKey(mac), id)
        #expect(try store.load(id) == hostKey(mac))
        try store.save(hostKey(stranger), id)
        #expect(try store.load(id) == hostKey(stranger))
    }

    /// `ssh-keygen -lf` prints this for the same key.
    @Test func fingerprintMatchesSshKeygen() {
        let key = HostKey(text: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")
        #expect(key.fingerprint == "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA")
    }

    // MARK: - nobody answers

    @Test func sayWhatToCheckWhenNeitherAnswers() async {
        let link = link(host(port: freePort(), home, away))
        let found = await problem(link)
        #expect(found?.kind == .noneAnswered)
        #expect(found?.cause == "Neither address of this Mac answered")
        #expect(found?.nextStep.contains("Tailscale may be off on the phone or on the Mac") == true)
        #expect(found?.nextStep.contains("Remote Login") == true)
        #expect(found?.technical == "127.0.0.1: refused\n::1: refused")
    }

    @Test func silentAddressesAreNamed() {
        let found = ConnectionProblem(attempts: [
            ("192.0.2.10", ChannelError.connectTimeout(.seconds(10))),
            ("studio.example.ts.net", SocketAddressError.unknown(host: "studio.example.ts.net", port: 22)),
        ], port: 22)
        #expect(found.kind == .noneAnswered)
        #expect(found.technical == "192.0.2.10: no answer\nstudio.example.ts.net: name not found")
        #expect(!found.nextStep.contains("Remote Login"))
    }

    /// Going to the background stops an attempt. The command waiting for it
    /// was not sent, so it just connects again.
    @Test func disconnectWhileConnectingIsNotAnError() async throws {
        let port = freePort()
        let silent = try await Relay(home, port, to: nil)
        let server = try await server(away, port, mac)
        let link = link(host(port: port, home, away))
        pins.set(hostKey(mac), link.host)
        let waiting = Task { try await link.run("hi") }
        try await Task.sleep(for: .milliseconds(300))
        link.disconnect()
        #expect(try await waiting.value == "hi")
        #expect(link.isConnected)
        _ = (silent, server)
    }

    /// While no key is saved the second address always says "unknown key".
    /// The login that failed at the first one is the thing to fix.
    @Test func wrongLoginIsNotHiddenByTheSecondAddress() async throws {
        let port = freePort()
        let servers = [try await server(home, port, mac, accepts: stranger), try await server(away, port, mac, accepts: stranger)]
        #expect(await problem(link(host(port: port, home, away)))?.kind == .wrongKey)
        _ = servers
    }
}

// MARK: - stand-ins

private func hostKey(_ key: Curve25519.Signing.PrivateKey) -> HostKey {
    HostKey(text: String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: key).publicKey))
}

/// A port free on both loopback addresses.
private func freePort() -> Int {
    let fd = socket(AF_INET6, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in6()
    address.sin6_family = sa_family_t(AF_INET6)
    var size = socklen_t(MemoryLayout<sockaddr_in6>.size)
    withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
            _ = bind(fd, p, size)
            _ = getsockname(fd, p, &size)
        }
    }
    return Int(UInt16(bigEndian: address.sin6_port))
}

private final class Pins: Sendable {
    private let keys = NIOLockedValueBox<[UUID: HostKey]>([:])
    var store: HostKeyStore {
        HostKeyStore(load: { id in self.keys.withLockedValue { $0[id] } },
                     save: { key, id in self.keys.withLockedValue { $0[id] = key } })
    }
    func key(_ host: Host) -> HostKey? { keys.withLockedValue { $0[host.id] } }
    func set(_ key: HostKey, _ host: Host) { keys.withLockedValue { $0[host.id] = key } }
}

/// Echoes commands; "hang" never answers.
private final class Server: ExecDelegate, NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
    struct Context: ExecCommandContext { func terminate() async throws {} }

    let supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods = .publicKey
    private let accepts: NIOSSHPublicKey
    private let count = NIOLockedValueBox(0)
    private var server: SSHServer?
    var logins: Int { count.withLockedValue { $0 } }

    init(_ address: String, _ port: Int, _ key: Curve25519.Signing.PrivateKey,
         accepts: Curve25519.Signing.PublicKey) async throws {
        self.accepts = try NIOSSHPublicKey(
            openSSHPublicKey: "ssh-ed25519 " + (Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8)
                + Data([0, 0, 0, 32]) + accepts.rawRepresentation).base64EncodedString())
        server = try await SSHServer.host(host: address, port: port, hostKeys: [.init(ed25519Key: key)],
                                          authenticationDelegate: self)
        server?.enableExec(withDelegate: self)
    }

    func requestReceived(request: NIOSSHUserAuthenticationRequest,
                         responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        guard case .publicKey(let offer) = request.request, offer.publicKey == accepts else {
            return responsePromise.succeed(.failure)
        }
        count.withLockedValue { $0 += 1 }
        responsePromise.succeed(.success)
    }

    func setEnvironmentValue(_ value: String, forKey key: String) async throws {}

    func start(command: String, outputHandler: ExecOutputHandler) async throws -> ExecCommandContext {
        guard command != "hang" else { return Context() }
        DispatchQueue.global().async {
            let output = outputHandler.stdoutPipe.fileHandleForWriting
            output.write(Data(command.utf8))
            try? output.close()
            Thread.sleep(forTimeInterval: 0.2)   // let the pipe drain first
            outputHandler.succeed(exitCode: 0)
        }
        return Context()
    }
}

/// A network path that can go dead without closing anything.
private final class Relay: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "relay")
    private var frozen = false
    private var open: [NWConnection] = []

    /// Without a target it accepts connections and never says a word.
    init(_ address: String, _ port: Int, to target: Int?) async throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .init(address), port: .init(rawValue: UInt16(port))!)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] inbound in
            guard let self else { return }
            open.append(inbound)
            inbound.start(queue: queue)
            guard let target else { return }
            let outbound = NWConnection(host: .init(address), port: .init(rawValue: UInt16(target))!, using: .tcp)
            open.append(outbound)
            outbound.start(queue: queue)
            pump(inbound, outbound)
            pump(outbound, inbound)
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: queue)
        }
    }

    deinit {
        listener.cancel()
        open.forEach { $0.cancel() }
    }

    func freeze() { queue.sync { frozen = true } }
    /// New connections work again; the old ones stay dead.
    func thaw() { queue.sync { frozen = false } }

    func hangUp() {
        listener.cancel()
        queue.sync { open.forEach { $0.cancel() } }
    }

    private func pump(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, !frozen else { return }
            if let data { to.send(content: data, completion: .idempotent) }
            if done || error != nil { to.cancel() } else { pump(from, to) }
        }
    }
}
