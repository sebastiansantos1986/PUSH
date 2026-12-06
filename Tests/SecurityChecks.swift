// PUSH - Proactive Update Scheduling Helper
// Developer: Sebastian Santos
// Copyright (c) 2026 Sebastian Santos. All rights reserved.
// Attribution ID: PUSH-DEV-SEBASTIAN-SANTOS
//
// Pure-logic security regressions: credential policy, credential sources and
// broker messages. Foundation only, so these also run without macOS frameworks.
// Recorded command output below is sample text; nothing here runs a command.

import Foundation

func runCredentialPolicyChecks(_ check: (Bool, String) -> Void) {
    // MARK: Plain-text credentials in YAML
    let legacy = """
    # clientSecret: "comment-is-not-a-key"
    update:
      requirePasswordOnAppleSilicon: true
    ui:
      passwordPromptMessage: "Enter your Mac password"
    auth:
      localAccount: "admin"
      localPassword: ""
    jamf:
      url: "https://jamf.example.com"
      clientId: "public-id"
      accountPassword: "fixture-value-1"
      laps:
        clientSecret: |
          token: block-scalar-content-is-not-a-key
    laps:
      enabled: true
      clientId: "laps-id"
      clientSecret: "fixture-value-2"
    custom:
      "api_key": "x"
      refresh-token: "y"
    """
    let forbidden = CLIConfig.forbiddenCredentialKeys(in: legacy)
    check(forbidden == ["auth.localPassword", "jamf.accountPassword", "jamf.laps.clientSecret", "laps.clientSecret", "custom.\"api_key\"", "custom.refresh-token"],
          "every credential key is reported with its path, in file order")
    check(!forbidden.contains { $0.contains("requirePassword") || $0.contains("passwordPrompt") || $0.contains("token: block") },
          "policy flags, UI wording and block-scalar content are not credential keys")
    check(CLIConfig.forbiddenCredentialKeys(in: "auth:\n  localPassword: \"\"\n") == ["auth.localPassword"], "an empty credential value is still refused")
    check(CLIConfig.forbiddenCredentialKeys(in: "password: x\n") == ["password"], "top-level credential key is refused")
    for key in ["password", "Password", "LOCAL_PASSWORD", "adminPasswd", "clientSecret", "apiKey", "bearerToken", "privateKey", "passphrase", "pwd", "token"] {
        check(CLIConfig.isCredentialKey(key), "credential key detected: \(key)")
    }
    for key in ["requirePasswordOnAppleSilicon", "passwordPromptMessage", "credentialSources", "tokenizer", "identityLabel", "teamID", "localAccount"] {
        check(!CLIConfig.isCredentialKey(key), "ordinary key allowed: \(key)")
    }
    let ignored = CLIConfig.ignoredJamfAPIKeys(in: legacy)
    check(ignored.contains("jamf.clientId") && ignored.contains("laps.enabled") && ignored.contains("laps.clientId") && !ignored.contains("jamf.url"),
          "legacy Jamf API and LAPS client keys are reported as ignored")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("push-credential-policy-" + UUID().uuidString)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("config.yaml")
    try? legacy.write(to: file, atomically: true, encoding: .utf8)
    do {
        _ = try CLIConfig.load(from: file.path)
        check(false, "config with credential keys must not load")
    } catch let refusal as CLIConfigCredentialError {
        check(refusal.keys == forbidden, "load refusal carries the key list")
        check(refusal.description.contains("auth.localPassword") && refusal.description.contains("laps.clientSecret"), "load refusal names the keys")
        check(!refusal.description.contains("fixture-value"), "load refusal never contains credential values")
    } catch { check(false, "unexpected load error \(error)") }
    let clean = "auth:\n  promptUserForInstall: true\n  credentialSources: \"userKeychain, userPrompt\"\nselfUpdate:\n  enabled: true\nupdate:\n  team_id: \"ABCDE12345\"\n"
    try? clean.write(to: file, atomically: true, encoding: .utf8)
    let loaded = try? CLIConfig.load(from: file.path)
    check(loaded?.auth.credentialSources == "userKeychain, userPrompt" && loaded?.auth.promptUserForInstall == true, "clean config loads authorization sources")
    check(loaded?.selfUpdate.enabled == true && loaded?.update.teamID == "ABCDE12345", "self_update/team_id spellings load")
    check(CLIConfig.parse(yaml: "update:\n  targetVersion: \"26.1\"\n").selfUpdate.enabled == false, "self-update is disabled by default")
    check(CLIConfig.parse(yaml: "self_update:\n  enabled: true\n").selfUpdate.enabled, "snake_case self_update section is accepted")

    // MARK: Credential sources
    check(CredentialSourcePolicy.effective(configured: "", promptUserForInstall: true) == [.userKeychain, .userPrompt], "blank sources keep user authorization default")
    check(CredentialSourcePolicy.effective(configured: "", promptUserForInstall: false) == [.systemKeychain], "blank sources keep managed System Keychain default")
    check(CredentialSourcePolicy.effective(configured: " brokerURL , userPrompt ", promptUserForInstall: false) == [.brokerURL, .userPrompt], "explicit order is preserved")
    check(CredentialSourcePolicy.effective(configured: "userPrompt,jamfLAPS", promptUserForInstall: true).isEmpty, "unknown source makes the list fail closed")
    check(CredentialSourcePolicy.effective(configured: "userPrompt,userPrompt", promptUserForInstall: true).isEmpty, "repeated source makes the list fail closed")
    check(CredentialSourcePolicy.parse("laps, config").invalid == ["laps", "config"], "removed LAPS/config sources are rejected")

    struct FixedSource: InstallCredentialSource {
        let kind: CredentialSourceKind
        let outcome: () -> CredentialSourceOutcome
        func obtain() -> CredentialSourceOutcome { outcome() }
    }
    var log: [String] = []
    var laterCalled = false
    let chain = CredentialChain(sources: [
        FixedSource(kind: .userKeychain) { .unavailable("no saved password") },
        FixedSource(kind: .userPrompt) { .credential(.init(account: "fixture-user", secret: SecretBytes("fixture-secret-value"), source: .userPrompt, fromUserPassword: true, expiresAt: nil)) },
        FixedSource(kind: .systemKeychain) { laterCalled = true; return .unavailable("unused") }
    ])
    let resolved = chain.resolve { log.append($0) }
    check(resolved?.account == "fixture-user" && resolved?.source == .userPrompt && !laterCalled, "first available source wins and later sources are not asked")
    check(log.count == 2 && !log.joined().contains("fixture-secret-value"), "chain logs reasons and account only, never the secret")
    check(CredentialChain(sources: []).resolve { _ in } == nil, "empty source list yields no credential")

    let secret = SecretBytes("wipe-me")
    check(secret.stringValue() == "wipe-me" && secret.byteCount == 7, "secret bytes round-trip")
    secret.wipe()
    check(secret.isEmpty && secret.stringValue().isEmpty, "secret bytes are cleared after use")

    for name in ["admin", "ladmin_2", "first.last", "a-b"] { check(CredentialValidation.isSafeAccountName(name), "account name accepted: \(name)") }
    for name in ["", "-rf", ".hidden", "a b", "a;b", "a$(x)", "a\"b", "a'b", "a`b", "ä", String(repeating: "a", count: 65)] {
        check(!CredentialValidation.isSafeAccountName(name), "unsafe account name rejected: \(name.prefix(12))")
    }

    // MARK: Broker settings
    let good = CredentialBrokerSettings(url: "https://broker.example.com/v1/credentials", caCertificatePath: "/Library/Management/PUSH/broker-ca.pem",
                                        identityLabel: "Ordinode Agent Identity", campaignID: "macos-26.2_pilot", timeoutSeconds: 20)
    check(good.problems().isEmpty, "valid broker settings accepted")
    var bad = good; bad.url = "http://broker.example.com"
    check(!bad.problems().isEmpty, "plain HTTP broker rejected")
    bad = good; bad.url = "https://user:pw@broker.example.com/x"
    check(bad.problems().contains { $0.contains("user information") }, "broker URL with user info rejected")
    bad = good; bad.url = "https://broker.example.com/x?token=1"
    check(bad.problems().contains { $0.contains("query") }, "broker URL with query rejected")
    bad = good; bad.caCertificatePath = "broker-ca.pem"
    check(!bad.problems().isEmpty, "relative CA path rejected")
    bad = good; bad.identityLabel = ""
    check(!bad.problems().isEmpty, "missing mTLS identity rejected")
    bad = good; bad.campaignID = "a b"
    check(!bad.problems().isEmpty, "campaign ID with spaces rejected")
    bad = good; bad.timeoutSeconds = 0
    check(!bad.problems().isEmpty, "out-of-range timeout rejected")

    // MARK: Broker messages
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let requestID = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00CF4FC964FF")!
    check(CredentialBrokerRequest.make(serialNumber: "bad serial", campaignID: "c", clientVersion: "1", now: now) == nil, "invalid serial is never sent")
    check(CredentialBrokerRequest.make(serialNumber: "C02ABC123XYZ", campaignID: "bad id!", clientVersion: "1", now: now) == nil, "invalid campaign is never sent")
    let request = CredentialBrokerRequest.make(serialNumber: "C02ABC123XYZ", campaignID: "pilot", clientVersion: "1.17.0", now: now, requestID: requestID)!
    let body = String(decoding: request.encoded() ?? Data(), as: UTF8.self)
    check(body.contains("\"serialNumber\":\"C02ABC123XYZ\"") && body.contains("\"campaignID\":\"pilot\"") && body.contains("\"version\":1") && !body.lowercased().contains("password"),
          "request carries serial and campaign and no secret")
    func response(_ overrides: [String: Any] = [:], drop: String? = nil) -> Data {
        var object: [String: Any] = ["version": 1, "requestID": requestID.uuidString, "serialNumber": "C02ABC123XYZ", "account": "ordinode-update",
                                     "password": "fixture-broker-secret", "expiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(600)), "credentialID": "cred_1"]
        for (k, v) in overrides { object[k] = v }
        if let drop { object.removeValue(forKey: drop) }
        return try! JSONSerialization.data(withJSONObject: object)
    }
    if case .success(let credential) = CredentialBrokerResponse.decode(response(), request: request, now: now) {
        check(credential.account == "ordinode-update" && credential.secret.stringValue() == "fixture-broker-secret" && credential.credentialID == "cred_1", "valid broker response accepted")
    } else { check(false, "valid broker response accepted") }
    let rejections: [(String, Data)] = [
        ("expired", response(["expiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(-1))])),
        ("too long-lived", response(["expiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(16 * 60))])),
        ("request mismatch", response(["requestID": UUID().uuidString])),
        ("serial mismatch", response(["serialNumber": "C02ZZZZZZZZZ"])),
        ("bad account", response(["account": "-root"])),
        ("newline password", response(["password": "a\nb"])),
        ("empty password", response(["password": ""])),
        ("missing credential ID", response(drop: "credentialID")),
        ("wrong version", response(["version": 2])),
        ("not JSON", Data("password=x".utf8)),
        ("oversized", Data(repeating: 32, count: 16385))
    ]
    for (name, data) in rejections {
        if case .failure(let error) = CredentialBrokerResponse.decode(data, request: request, now: now) {
            check(!error.description.contains("fixture-broker-secret"), "broker rejection message has no secret: \(name)")
        } else { check(false, "broker response rejected: \(name)") }
    }

    struct FakeTransport: CredentialBrokerTransport {
        let reply: (Data) -> Result<Data, CredentialBrokerError>
        func post(_ body: Data, settings: CredentialBrokerSettings) -> Result<Data, CredentialBrokerError> { reply(body) }
    }
    var sentBody = Data()
    let source = BrokerCredentialSource(settings: good, serialNumber: { "C02ABC123XYZ" }, clientVersion: "1.17.0",
                                        transport: FakeTransport { body in
                                            sentBody = body
                                            let sent = try! JSONDecoder().decode(CredentialBrokerRequest.self, from: body)
                                            let reply: [String: Any] = ["version": 1, "requestID": sent.requestID, "serialNumber": sent.serialNumber, "account": "ordinode-update",
                                                                        "password": "fixture-broker-secret", "expiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(300)), "credentialID": "cred_2"]
                                            return .success(try! JSONSerialization.data(withJSONObject: reply))
                                        }, caFileIsProtected: { _ in true }, now: { now })
    if case .credential(let credential) = source.obtain() {
        check(credential.source == .brokerURL && !credential.fromUserPassword && credential.expiresAt != nil, "broker source yields a short-lived managed credential")
    } else { check(false, "broker source yields a short-lived managed credential") }
    check(!sentBody.isEmpty, "broker source sends the request body")
    var transportCalled = false
    let unprotected = BrokerCredentialSource(settings: good, serialNumber: { "C02ABC123XYZ" }, clientVersion: "1",
                                             transport: FakeTransport { _ in transportCalled = true; return .failure(.unavailable("x")) },
                                             caFileIsProtected: { _ in false })
    if case .unavailable = unprotected.obtain() { check(!transportCalled, "unprotected pinned CA stops the broker before any network call") }
    else { check(false, "unprotected pinned CA stops the broker") }
    let stub = BrokerCredentialSource(settings: good, serialNumber: { "C02ABC123XYZ" }, clientVersion: "1",
                                      transport: UnavailableCredentialBrokerTransport(), caFileIsProtected: { _ in true })
    if case .unavailable(let reason) = stub.obtain() { check(reason.contains("not available"), "shipped broker transport reports unavailable") }
    else { check(false, "shipped broker transport reports unavailable") }
    var invalid = good; invalid.url = "http://x"
    if case .unavailable(let reason) = BrokerCredentialSource(settings: invalid, serialNumber: { "C02ABC123XYZ" }, clientVersion: "1",
                                                              transport: UnavailableCredentialBrokerTransport(), caFileIsProtected: { _ in true }).obtain() {
        check(reason.contains("invalid broker settings"), "invalid broker settings are reported before use")
    } else { check(false, "invalid broker settings are reported before use") }

    // MARK: Serial number from ioreg (recorded sample)
    let ioreg = """
    +-o J314sAP  <class IOPlatformExpertDevice, id 0x100000202, registered, matched, active, busy 0 (125366 ms), retain 39>
        {
          "IOPlatformUUID" = "00000000-0000-0000-0000-000000000000"
          "IOPlatformSerialNumber" = "C02ABC123XYZ"
          "model" = <"MacBookPro18,3">
        }
    """
    check(PlatformParsing.serialNumber(fromIORegistry: ioreg) == "C02ABC123XYZ", "serial parsed from ioreg output")
    check(PlatformParsing.serialNumber(fromIORegistry: "\"IOPlatformSerialNumber\" = \"$(id)\"") == nil, "implausible serial rejected")
}
