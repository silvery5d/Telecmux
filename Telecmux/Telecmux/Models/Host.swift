import Foundation

/// A remote Mac that runs Orca (or cmux). The SSH credentials live in this record;
/// per-session state lives in `Session`.
struct Host: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var displayName: String
    var hostname: String
    /// Another address of the same Mac, such as its Tailscale name. Empty
    /// when there is none.
    var secondHostname: String = ""
    var port: Int = 22
    var username: String
    /// Keychain account key that resolves to the OpenSSH private key bytes.
    var privateKeyRef: String = ""
    /// Which Mac-side app this host is driven through. TeleOrca defaults to
    /// Orca; records written before the field existed decode as Orca too.
    var backend: BackendKind = .orca
    var createdAt: Date = Date()

    enum CodingKeys: String, CodingKey {
        case id, displayName, hostname, secondHostname, port, username, privateKeyRef
        case createdAt, backend
    }

    /// Where to look for this Mac, in the order to try.
    var addresses: [String] {
        secondHostname.isEmpty || secondHostname == hostname ? [hostname] : [hostname, secondHostname]
    }

    init(displayName: String,
         hostname: String,
         secondHostname: String = "",
         port: Int = 22,
         username: String,
         privateKeyRef: String = "",
         backend: BackendKind = .orca) {
        self.displayName = displayName
        self.hostname = hostname
        self.secondHostname = secondHostname
        self.port = port
        self.username = username
        self.privateKeyRef = privateKeyRef
        self.backend = backend
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        hostname = try c.decode(String.self, forKey: .hostname)
        secondHostname = try c.decodeIfPresent(String.self, forKey: .secondHostname) ?? ""
        port = try c.decode(Int.self, forKey: .port)
        username = try c.decode(String.self, forKey: .username)
        privateKeyRef = try c.decode(String.self, forKey: .privateKeyRef)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        backend = (try? c.decodeIfPresent(BackendKind.self, forKey: .backend)) ?? .orca
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(displayName, forKey: .displayName)
        try c.encode(hostname, forKey: .hostname)
        if !secondHostname.isEmpty { try c.encode(secondHostname, forKey: .secondHostname) }
        try c.encode(port, forKey: .port)
        try c.encode(username, forKey: .username)
        try c.encode(privateKeyRef, forKey: .privateKeyRef)
        try c.encode(backend, forKey: .backend)
        try c.encode(createdAt, forKey: .createdAt)
    }
}
