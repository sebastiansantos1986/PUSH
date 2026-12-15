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
    check(CredentialSourcePolicy.effective(configured: "", promptUserForInstall: true) == [.userKeychain, .userPrompt], "blank sources default to user authorization")
    check(CredentialSourcePolicy.effective(configured: "", promptUserForInstall: false) == [.userKeychain, .userPrompt], "blank sources never default to the shared System Keychain password")
    check(CredentialSourcePolicy.effective(configured: "systemKeychain", promptUserForInstall: false) == [.systemKeychain], "systemKeychain only when listed explicitly")
    check(CredentialSourcePolicy.systemKeychainWarning.contains("same on every Mac"), "validate warns about shared System Keychain passwords")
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

func runSelfUpdatePolicyChecks(_ check: (Bool, String) -> Void) {
    // MARK: Settings gate
    check(!SelfUpdatePolicy.settingsProblems(enabled: false, teamID: "ABCDE12345", releaseURL: "https://api.github.com/repos/o/r/releases/latest").isEmpty, "self-update disabled unless explicitly enabled")
    check(!SelfUpdatePolicy.settingsProblems(enabled: true, teamID: "", releaseURL: "https://api.github.com/repos/o/r/releases/latest").isEmpty, "no team ID keeps self-update disabled")
    check(!SelfUpdatePolicy.settingsProblems(enabled: true, teamID: "ABCDE12345", releaseURL: "http://example.com/latest").isEmpty, "plain HTTP release URL refused")
    check(SelfUpdatePolicy.settingsProblems(enabled: true, teamID: "ABCDE12345", releaseURL: "https://api.github.com/repos/o/r/releases/latest").isEmpty, "complete self-update settings accepted")
    for bad in ["abcde12345", "ABCDE1234", "ABCDE123456", "ABCDE-1234", "ABCDE 1234"] { check(!SelfUpdatePolicy.isValidTeamID(bad), "invalid team ID rejected: \(bad)") }

    // MARK: Release and manifest
    let digest = String(repeating: "ab", count: 32)
    let release = """
    {"tag_name":"v1.17.0","assets":[
     {"name":"PUSH-Client-1.17.0.pkg","browser_download_url":"https://github.com/o/r/releases/download/v1.17.0/PUSH-Client-1.17.0.pkg"},
     {"name":"SHA256SUMS.txt","browser_download_url":"https://github.com/o/r/releases/download/v1.17.0/SHA256SUMS.txt"},
     {"name":"push-cli","browser_download_url":"https://github.com/o/r/releases/download/v1.17.0/push-cli"}]}
    """
    let parsed = SelfUpdatePolicy.parseRelease(Data(release.utf8))
    check(parsed?.version == "1.17.0" && parsed?.packageName == "PUSH-Client-1.17.0.pkg" && parsed?.checksumsURL.hasSuffix("SHA256SUMS.txt") == true, "release offers versioned package and manifest")
    check(SelfUpdatePolicy.parseRelease(Data(release.replacingOccurrences(of: "\"SHA256SUMS.txt\"", with: "\"other.txt\"").utf8)) == nil, "release without manifest refused")
    check(SelfUpdatePolicy.parseRelease(Data(release.replacingOccurrences(of: "https://github.com/o/r/releases/download/v1.17.0/PUSH-Client", with: "http://github.com/x/PUSH-Client").utf8)) == nil, "non-HTTPS package URL refused")
    check(SelfUpdatePolicy.parseRelease(Data(release.replacingOccurrences(of: "v1.17.0\",\"assets", with: "1.17.0-beta\",\"assets").utf8)) == nil, "non-numeric tag refused")
    let manifest = "\(digest)  PUSH-Client-1.17.0.pkg\n\(String(repeating: "cd", count: 32)) *PUSH-Admin-1.17.0.pkg\n"
    check(SelfUpdatePolicy.expectedSHA256(in: manifest, fileName: "PUSH-Client-1.17.0.pkg") == digest, "manifest digest found for exact file name")
    check(SelfUpdatePolicy.expectedSHA256(in: manifest, fileName: "PUSH-Admin-1.17.0.pkg") == String(repeating: "cd", count: 32), "binary-mode manifest entry parsed")
    check(SelfUpdatePolicy.expectedSHA256(in: manifest, fileName: "PUSH-Client-1.17.pkg") == nil, "no partial file-name match")
    check(SelfUpdatePolicy.expectedSHA256(in: manifest + manifest, fileName: "PUSH-Client-1.17.0.pkg") == nil, "duplicate manifest entries refused")
    check(SelfUpdatePolicy.expectedSHA256(in: String(repeating: "zz", count: 32) + "  PUSH-Client-1.17.0.pkg", fileName: "PUSH-Client-1.17.0.pkg") == nil, "non-hex digest refused")
    check(SelfUpdatePolicy.digestsMatch(digest, digest.uppercased()) && !SelfUpdatePolicy.digestsMatch(digest, String(repeating: "ab", count: 31) + "ac") && !SelfUpdatePolicy.digestsMatch("", ""), "digest comparison is exact")
    check(SelfUpdatePolicy.isNewer("1.17.0", than: "1.16.7") && SelfUpdatePolicy.isNewer("1.16.10", than: "1.16.9") && !SelfUpdatePolicy.isNewer("1.16.7", than: "1.16.7") && !SelfUpdatePolicy.isNewer("1.15", than: "1.16.7"), "version ordering is numeric and never downgrades")
    check(!SelfUpdatePolicy.isNewer("9.9", than: "test-only") && !SelfUpdatePolicy.isNewer("x", than: "1.0"), "unparseable versions are never newer")

    // MARK: pkgutil --check-signature (recorded sample output)
    let signed = """
    Package "PUSH-Client-1.17.0.pkg":
       Status: signed by a developer certificate issued by Apple for distribution
       Notarization: trusted by the Apple notary service
       Signed with a trusted timestamp on: 2026-12-01 10:00:00 +0000
       Certificate Chain:
        1. Developer ID Installer: Sebastian Santos (ABCDE12345)
           Expires: 2031-02-01 22:12:15 +0000
           SHA256 Fingerprint:
               11 22 33
           ------------------------------------------------------------------------
        2. Developer ID Certification Authority
           Expires: 2031-02-01 22:12:15 +0000
           SHA256 Fingerprint:
               44 55 66
           ------------------------------------------------------------------------
        3. Apple Root CA
           Expires: 2035-02-09 21:40:36 +0000
           SHA256 Fingerprint:
               77 88 99
    """
    check(SelfUpdatePolicy.pkgutilRefusal(output: signed, status: 0, teamID: "ABCDE12345") == nil, "Developer ID Installer package for configured team accepted")
    check(SelfUpdatePolicy.pkgutilRefusal(output: signed, status: 0, teamID: "ZZZZZ99999") != nil, "package from another team refused")
    check(SelfUpdatePolicy.pkgutilRefusal(output: signed, status: 1, teamID: "ABCDE12345") != nil, "pkgutil failure refused")
    check(SelfUpdatePolicy.pkgutilRefusal(output: "Package \"x.pkg\":\n   Status: no signature\n", status: 1, teamID: "ABCDE12345") != nil, "unsigned package refused")
    check(SelfUpdatePolicy.pkgutilRefusal(output: signed.replacingOccurrences(of: "Developer ID Installer:", with: "Developer ID Application:"), status: 0, teamID: "ABCDE12345") != nil, "application certificate is not an installer identity")
    check(SelfUpdatePolicy.pkgutilRefusal(output: signed.replacingOccurrences(of: "signed by a developer certificate issued by Apple for distribution", with: "signed by a developer certificate issued by Apple (Development)"), status: 0, teamID: "ABCDE12345") != nil, "development-signed package refused")
    check(SelfUpdatePolicy.pkgutilRefusal(output: signed.replacingOccurrences(of: "3. Apple Root CA", with: "3. Example Root CA"), status: 0, teamID: "ABCDE12345") != nil, "chain not ending at Apple Root CA refused")
    check(SelfUpdatePolicy.pkgutilRefusal(output: signed.replacingOccurrences(of: "(ABCDE12345)", with: "(ABCDE12345) "), status: 0, teamID: "ABCDE12345") == nil, "trailing whitespace in output tolerated")

    // MARK: spctl --assess --type install (recorded sample output)
    let accepted = "/Library/Management/PUSH/.self-update.a1b2c3/PUSH-Client-1.17.0.pkg: accepted\nsource=Notarized Developer ID\norigin=Developer ID Installer: Sebastian Santos (ABCDE12345)\n"
    check(SelfUpdatePolicy.spctlRefusal(output: accepted, status: 0, teamID: "ABCDE12345") == nil, "notarized package accepted by Gatekeeper")
    check(SelfUpdatePolicy.spctlRefusal(output: accepted.replacingOccurrences(of: "Notarized Developer ID", with: "Developer ID"), status: 0, teamID: "ABCDE12345") != nil, "signed but not notarized package refused")
    check(SelfUpdatePolicy.spctlRefusal(output: accepted.replacingOccurrences(of: "ABCDE12345", with: "ZZZZZ99999"), status: 0, teamID: "ABCDE12345") != nil, "Gatekeeper origin from another team refused")
    check(SelfUpdatePolicy.spctlRefusal(output: "/tmp/x.pkg: rejected\nsource=no usable signature\n", status: 3, teamID: "ABCDE12345") != nil, "Gatekeeper rejection refused")
}

func runShellSafetyChecks(_ check: (Bool, String) -> Void) {
    // MARK: Shell-free splitting of PUSH's own quoted UI commands
    let ui = "/Library/Management/PUSH/push-ui.app/Contents/MacOS/push-ui"
    func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    check(ShellWords.split("\"\(ui)\" --state installing --config \"/Library/Management/PUSH/config.yaml\" --quick-restart")
          == [ui, "--state", "installing", "--config", "/Library/Management/PUSH/config.yaml", "--quick-restart"], "double-quoted command splits into arguments")
    let message = "Your Mac's update failed; run $(id) `whoami` | tee /tmp/x & \"quoted\""
    check(ShellWords.split(quote(ui) + " --state error --error " + quote(message)) == [ui, "--state", "error", "--error", message],
          "single-quoted values stay literal, including shell metacharacters")
    check(ShellWords.split("\"\(ui)\" --download-subtitle \"Preparing download…\"") == [ui, "--download-subtitle", "Preparing download…"], "unicode inside double quotes kept")
    check(ShellWords.split("a '' b") == ["a", "", "b"], "empty quoted argument preserved")
    check(ShellWords.split("\"a\\\"b\\\\c\"") == ["a\"b\\c"], "double-quote escapes decoded")
    for unsafe in ["\"\(ui)\" --error \"$(id)\"", "\"\(ui)\" --error \"`id`\"", "\(ui) --x; id", "\(ui) | tee", "\(ui) && id", "\(ui) > /tmp/x",
                   "\(ui) $(id)", "\(ui) *", "\(ui) ~root", "\(ui) 'unterminated", "\(ui) \"unterminated", "\(ui)\nid", "\(ui) {a,b}"] {
        check(ShellWords.split(unsafe) == nil, "shell syntax refused: \(unsafe.dropFirst(ui.count).prefix(24))")
    }
    let open = PopupLaunchProtocol.openArguments(command: quote(ui) + " --state toast --config " + quote("/Library/Management/PUSH/config.yaml"),
                                                 binary: ui, ready: "/private/tmp/s/ready", result: "/private/tmp/s/result", output: "/private/tmp/s/output")
    check(open == ["-n", "--stdout", "/private/tmp/s/output", "--stderr", "/private/tmp/s/output", "/Library/Management/PUSH/push-ui.app", "--args",
                   "--state", "toast", "--config", "/Library/Management/PUSH/config.yaml", "--ready-file", "/private/tmp/s/ready", "--result-file", "/private/tmp/s/result"],
          "popup launch is an argument vector for /usr/bin/open")
    check(PopupLaunchProtocol.openArguments(command: "launchctl asuser 501 sudo -u \"name\" \"\(ui)\" --state rebootNudge", binary: ui, ready: "r", result: "s") == nil,
          "commands that do not start with the UI binary are refused")
    check(PopupLaunchProtocol.openArguments(command: "/tmp/push-ui.app/Contents/MacOS/push-ui --state toast", binary: ui, ready: "r", result: "s") == nil,
          "a different UI binary is refused")
}

func runPlatformParsingChecks(_ check: (Bool, String) -> Void) {
    // MARK: APFS volume ownership (representative diskutil output)
    let owner = "3C7DB8EE-5EA4-4C18-A7E4-25C6C0F94667", standard = "8F0E2C55-1A2B-4C3D-9E8F-0123456789AB"
    let appleSiliconPlist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    	<key>Users</key>
    	<array>
    		<dict>
    			<key>APFSCryptoUserType</key>
    			<string>LocalOpenDirectory</string>
    			<key>APFSCryptoUserUUID</key>
    			<string>\(owner)</string>
    			<key>VolumeOwner</key>
    			<true/>
    		</dict>
    		<dict>
    			<key>APFSCryptoUserType</key>
    			<string>LocalOpenDirectory</string>
    			<key>APFSCryptoUserUUID</key>
    			<string>\(standard)</string>
    			<key>VolumeOwner</key>
    			<false/>
    		</dict>
    		<dict>
    			<key>APFSCryptoUserType</key>
    			<string>PersonalRecovery</string>
    			<key>APFSCryptoUserUUID</key>
    			<string>EBC6C064-0000-11AA-AA11-00306543ECAC</string>
    			<key>VolumeOwner</key>
    			<true/>
    		</dict>
    	</array>
    </dict>
    </plist>
    """
    let siliconUsers = PlatformParsing.cryptoUsers(fromPlist: Data(appleSiliconPlist.utf8))
    check(siliconUsers?.count == 3 && siliconUsers?.first?.type == "LocalOpenDirectory", "Apple silicon crypto-user plist parsed")
    check(PlatformParsing.volumeOwnership(generatedUID: owner.lowercased(), users: siliconUsers) == .owner, "VolumeOwner true is reported as owner (case-insensitive UUID)")
    check(PlatformParsing.volumeOwnership(generatedUID: standard, users: siliconUsers) == .notOwner,
          "a listed crypto user with VolumeOwner false is NOT an owner (the old presence check said yes)")
    check(PlatformParsing.volumeOwnership(generatedUID: "11111111-2222-3333-4444-555555555555", users: siliconUsers) == .notCryptoUser, "absent account is not a crypto user")
    let intelPlist = appleSiliconPlist.replacingOccurrences(of: "\t\t\t<key>VolumeOwner</key>\n\t\t\t<true/>\n", with: "").replacingOccurrences(of: "\t\t\t<key>VolumeOwner</key>\n\t\t\t<false/>\n", with: "")
    let intelUsers = PlatformParsing.cryptoUsers(fromPlist: Data(intelPlist.utf8))
    check(intelUsers?.count == 3 && intelUsers?.allSatisfy({ $0.volumeOwner == nil }) == true, "Intel-style plist without VolumeOwner parsed")
    check(PlatformParsing.volumeOwnership(generatedUID: owner, users: intelUsers) == .notReported, "no ownership flags means not reported, never owner")
    let spaced = appleSiliconPlist.replacingOccurrences(of: "<key>VolumeOwner</key>", with: "<key>Volume Owner</key>")
    check(PlatformParsing.volumeOwnership(generatedUID: owner, users: PlatformParsing.cryptoUsers(fromPlist: Data(spaced.utf8))) == .owner, "\"Volume Owner\" key spelling accepted")
    let stringFlags = appleSiliconPlist.replacingOccurrences(of: "<true/>", with: "<string>Yes</string>").replacingOccurrences(of: "<false/>", with: "<string>No</string>")
    check(PlatformParsing.volumeOwnership(generatedUID: standard, users: PlatformParsing.cryptoUsers(fromPlist: Data(stringFlags.utf8))) == .notOwner, "Yes/No string flags accepted")
    check(PlatformParsing.cryptoUsers(fromPlist: Data("not a plist".utf8)) == nil, "malformed plist is unreadable")
    check(PlatformParsing.volumeOwnership(generatedUID: owner, users: nil) == .unreadable, "unreadable output is never owner")

    let appleSiliconText = """
    Cryptographic users for disk3s5 (3 found)
    |
    +-- \(owner)
    |   Type: Local Open Directory User
    |   Volume Owner: Yes
    |
    +-- \(standard)
    |   Type: Local Open Directory User
    |   Volume Owner: No
    |
    +-- EBC6C064-0000-11AA-AA11-00306543ECAC
        Type: Personal Recovery User
        Volume Owner: Yes
    """
    let textUsers = PlatformParsing.cryptoUsers(fromText: appleSiliconText)
    check(textUsers?.count == 3 && textUsers?[0].type == "Local Open Directory User", "Apple silicon text output parsed")
    check(PlatformParsing.volumeOwnership(generatedUID: owner, users: textUsers) == .owner && PlatformParsing.volumeOwnership(generatedUID: standard, users: textUsers) == .notOwner,
          "text Volume Owner flags read per user")
    let intelText = """
    Cryptographic users for disk1s5 (2 found)
    |
    +-- \(owner)
    |   Type: Local Open Directory User
    |
    +-- EBC6C064-0000-11AA-AA11-00306543ECAC
        Type: Personal Recovery User
    """
    check(PlatformParsing.volumeOwnership(generatedUID: owner, users: PlatformParsing.cryptoUsers(fromText: intelText)) == .notReported, "Intel text output reports no ownership")
    check(PlatformParsing.cryptoUsers(fromText: "Error: -69808: Some information was unavailable") == nil, "diskutil error text is unreadable")
    check(PlatformParsing.cryptoUsers(fromText: "Cryptographic users for disk3s5 (1 found)\n+-- not-a-uuid\n") == nil, "malformed UUID rejected")

    check(PlatformParsing.generatedUID(fromDSCL: "GeneratedUID: \(owner.lowercased())\n") == owner, "GeneratedUID parsed from dscl")
    check(PlatformParsing.generatedUID(fromDSCL: "No such key: GeneratedUID\n") == nil, "missing GeneratedUID rejected")
}

func runReviewFollowUpChecks(_ check: (Bool, String) -> Void) {
    // MARK: L1 — YAML forms that could hide credentials
    for (yaml, name) in [("{\"auth\": {\"localPassword\": \"x\"}}\n", "single-line JSON"),
                         ("auth: {localPassword: x}\n", "flow mapping value"),
                         ("defaults: &d\n  promptUserForInstall: true\nauth:\n  <<: *d\n", "merge key and anchor"),
                         ("? localPassword\n: x\n", "complex key"),
                         ("items:\n  - [{secret: x}]\n", "flow mapping in a list")] {
        check(!CLIConfig.forbiddenCredentialKeys(in: yaml).isEmpty, "unsupported YAML form refused: \(name)")
    }
    check(CLIConfig.forbiddenCredentialKeys(in: "accounts:\n  - name: a\n    password: x\n  - adminPW: y\n") == ["accounts.password", "accounts.adminPW"], "keys inside list items are checked")
    for key in ["adminPW", "lapsPw", "credential", "serviceCredentials", "passcode", "awsAccessKey", "secretKey"] { check(CLIConfig.isCredentialKey(key), "credential synonym detected: \(key)") }
    check(CLIConfig.forbiddenCredentialKeys(in: "ui:\n  downloadTitle: \"Downloading {macOS}\"\n  skipVersions: \"26.0\"\n").isEmpty, "quoted braces in wording are not flow mappings")

    // MARK: L1/L2 — config show redaction
    let shown = CLIConfig.redactedForDisplay("""
    auto:
      adminWebhookURL: "https://hooks.slack.com/services/T000/B000/XXXXXXXXXXXXXXXXXXXXXXXX"
    custom:
      note: "Bearer abc.def"
      jwt: eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl
      opaque: "Zm9vYmFyYmF6cXV4MTIzNDU2Nzg5MGFiY2RlZg=="
      link: "https://example.com/x?access_token=abc"
      creds: "https://user:pw@example.com/"
      - "s3cr3tVALUEs3cr3tVALUE12345"
      localPassword: |
        multi-line-secret
    # apiKey: commented-secret-value
    ui:
      appName: "Software Update"
      helpURL: "https://help.example.com/macos"
      logoPath: "/Library/Management/PUSH/assets/logo.png"
      accentColorHex: "#0A84FF"
      orgID: "8F0E2C55-1A2B-4C3D-9E8F-0123456789AB"
    """)
    for secret in ["hooks.slack.com", "Bearer abc", "eyJhbGci", "Zm9vYmFy", "access_token=abc", "user:pw", "s3cr3tVALUE", "multi-line-secret", "commented-secret-value"] {
        check(!shown.contains(secret), "config show redacts \(secret.prefix(12))")
    }
    for kept in ["Software Update", "https://help.example.com/macos", "/Library/Management/PUSH/assets/logo.png", "#0A84FF", "8F0E2C55-1A2B-4C3D-9E8F-0123456789AB"] {
        check(shown.contains(kept), "config show keeps ordinary value \(kept.prefix(20))")
    }
    check(CLIConfig.isSecretValueKey("auto.adminWebhookURL") && !CLIConfig.isSecretValueKey("ui.helpURL"), "webhook URL treated as a secret value")

    // MARK: L4 — deferral reasons are one safe line
    check(TextSafety.singleLine("In a meeting\n</result><result>Compliant\u{202E}\u{0007}\r\n\tlater") == "In a meeting </result><result>Compliant later", "control, bidi and line-break characters become single spaces")
    check(TextSafety.singleLine(String(repeating: "a", count: 900)).count == 500, "reasons are capped")
    check(TextSafety.htmlEscaped("<b>\"x\" & 'y'</b>") == "&lt;b&gt;&quot;x&quot; &amp; &#39;y&#39;&lt;/b&gt;", "dashboard text is HTML-escaped")

    // MARK: M1 — reading user-owned files as root
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("push-owned-read-" + UUID().uuidString)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let me = UInt32(getuid())
    let regular = folder.appendingPathComponent("result").path
    FileManager.default.createFile(atPath: regular, contents: Data("{\"code\":0}".utf8))
    check(OwnedFileRead.read(regular, ownerUID: me, maxBytes: 4096) == Data("{\"code\":0}".utf8), "regular owned receipt is read")
    check(OwnedFileRead.read(regular, ownerUID: me &+ 1, maxBytes: 4096) == nil, "receipt owned by another account is refused")
    let big = folder.appendingPathComponent("big").path
    FileManager.default.createFile(atPath: big, contents: Data(repeating: 65, count: 4097))
    check(OwnedFileRead.read(big, ownerUID: me, maxBytes: 4096) == nil, "oversized receipt is refused")
    let symlinkPath = folder.appendingPathComponent("link").path
    try? FileManager.default.createSymbolicLink(atPath: symlinkPath, withDestinationPath: regular)
    check(OwnedFileRead.read(symlinkPath, ownerUID: me, maxBytes: 4096) == nil, "symlinked receipt is refused (O_NOFOLLOW)")
    let fifo = folder.appendingPathComponent("fifo").path
    if mkfifo(fifo, 0o600) == 0 {
        let start = Date()
        check(OwnedFileRead.read(fifo, ownerUID: me, maxBytes: 4096) == nil && Date().timeIntervalSince(start) < 2, "FIFO receipt is refused without blocking")
    }
    let zero = folder.appendingPathComponent("zero").path
    try? FileManager.default.createSymbolicLink(atPath: zero, withDestinationPath: "/dev/zero")
    check(OwnedFileRead.read(zero, ownerUID: me, maxBytes: 4096) == nil, "device behind a link is refused")
    check(OwnedFileRead.read("/dev/zero", ownerUID: 0, maxBytes: 4096) == nil, "character device is refused")
    let hard = folder.appendingPathComponent("hard").path
    if link(regular, hard) == 0 { check(OwnedFileRead.read(regular, ownerUID: me, maxBytes: 4096) == nil, "hard-linked receipt is refused") }

    // MARK: M4 — self-update package identity
    let info = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<pkg-info overwrite-permissions=\"true\" relocatable=\"false\" identifier=\"com.push.pkg\" postinstall-action=\"none\" version=\"1.17.0\" format-version=\"2\" generator-version=\"InstallCmds-848\" install-location=\"/\" auth=\"root\">\n<payload numberOfFiles=\"120\" installKBytes=\"9000\"/>\n<scripts><preinstall file=\"./preinstall\"/><postinstall file=\"./postinstall\"/></scripts>\n</pkg-info>\n"
    let distribution = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<installer-gui-script minSpecVersion=\"2\">\n<choices-outline><line choice=\"engine\"/></choices-outline>\n<choice id=\"engine\" visible=\"false\"><pkg-ref id=\"com.push.pkg\"/></choice>\n<pkg-ref id=\"com.push.pkg\" version=\"1.17.0\" onConclusion=\"none\">push-engine.pkg</pkg-ref>\n</installer-gui-script>\n"
    check(SelfUpdatePolicy.packageIdentityRefusal(componentPackageInfos: [info], distribution: distribution, releaseVersion: "1.17.0", installedVersion: "1.16.7", allowReinstall: false) == nil, "PUSH product package with matching version accepted")
    check(SelfUpdatePolicy.packageIdentityRefusal(componentPackageInfos: [info], distribution: nil, releaseVersion: "1.17.0", installedVersion: "1.16.7", allowReinstall: false) == nil, "flat PUSH component package accepted")
    let refusals: [(String, [String], String?, String, String, Bool)] = [
        ("other identifier", [info.replacingOccurrences(of: "com.push.pkg", with: "com.evil.pkg")], nil, "1.17.0", "1.16.7", false),
        ("version differs from tag", [info], distribution, "1.17.1", "1.16.7", false),
        ("not newer than installed", [info], distribution, "1.17.0", "1.17.0", false),
        ("older than installed", [info], distribution, "1.17.0", "1.18.0", true),
        ("extra component", [info, info], distribution, "1.17.0", "1.16.7", false),
        ("no components", [], distribution, "1.17.0", "1.16.7", false),
        ("distribution references another package", [info], distribution.replacingOccurrences(of: "<pkg-ref id=\"com.push.pkg\" version", with: "<pkg-ref id=\"com.other\" version"), "1.17.0", "1.16.7", false),
        ("distribution version mismatch", [info], distribution.replacingOccurrences(of: "version=\"1.17.0\" onConclusion", with: "version=\"9.9\" onConclusion"), "1.17.0", "1.16.7", false),
        ("empty distribution", [info], "", "1.17.0", "1.16.7", false),
        ("unreadable PackageInfo", ["<not-pkg-info/>"], nil, "1.17.0", "1.16.7", false)
    ]
    for (name, infos, dist, release, installed, force) in refusals {
        check(SelfUpdatePolicy.packageIdentityRefusal(componentPackageInfos: infos, distribution: dist, releaseVersion: release, installedVersion: installed, allowReinstall: force) != nil, "package identity refused: \(name)")
    }
    check(SelfUpdatePolicy.packageIdentityRefusal(componentPackageInfos: [info], distribution: distribution, releaseVersion: "1.17.0", installedVersion: "1.17.0", allowReinstall: true) == nil, "--force reinstalls the same verified version only")
}

// MARK: - OS-update audit follow-ups (fix/os-update-audit)
func runOSUpdateAuditChecks(_ check: (Bool, String) -> Void) {
    // Mist runs as root: only a root-protected candidate is used, never a user-writable copy.
    check(trustedMistBinary(candidates: ["/first/mist", "/second/mist"], protected: { $0 == "/second/mist" }) == "/second/mist",
          "Mist discovery uses the first root-protected candidate")
    check(trustedMistBinary(candidates: ["/first/mist", "/second/mist"], protected: { _ in false }) == nil,
          "no root-protected Mist candidate means Mist is not executed")
    let userOwned = FileManager.default.temporaryDirectory.appendingPathComponent("push-audit-mist-" + UUID().uuidString)
    FileManager.default.createFile(atPath: userOwned.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    defer { try? FileManager.default.removeItem(at: userOwned) }
    if getuid() != 0 {
        check(trustedMistBinary(candidates: [userOwned.path]) == nil, "a user-owned Mist binary is refused for root execution")
    }

    // Restart reminders: the popup command must be accepted by the launch protocol.
    let auditUI = "/Library/Management/PUSH/push-ui.app/Contents/MacOS/push-ui"
    let nudgeArgs = PopupLaunchProtocol.openArguments(command: UptimePopupCommand.nudge(uiPath: auditUI, configPath: "/Library/Management/PUSH/config.yaml", days: 15, remaining: 2), binary: auditUI, ready: "r", result: "s")
    check(nudgeArgs != nil && nudgeArgs!.contains("rebootNudge") && nudgeArgs!.contains("--deferrals-remaining") && nudgeArgs!.contains("2"),
          "restart warning popup command is accepted by the popup launch protocol")
    let forceArgs = PopupLaunchProtocol.openArguments(command: UptimePopupCommand.force(uiPath: auditUI, configPath: "/Library/Management/PUSH/config.yaml", days: 21, timerSeconds: 600), binary: auditUI, ready: "r", result: "s")
    check(forceArgs != nil && forceArgs!.contains("rebootForce") && forceArgs!.contains("600"),
          "forced restart countdown popup command is accepted by the popup launch protocol")
    check(UptimePopupCommand.restartAllowed(forceResult: 0), "a completed countdown or Restart Now (0) restarts")
    let visibleThenEnded: Int32
    if case .finish(let code) = PopupSessionPolicy.decision(visible: true, receipt: nil, launcherFailure: false, startupExpired: true, responseExpired: true) { visibleThenEnded = code } else { visibleThenEnded = -1 }
    check(visibleThenEnded == 100 && UptimePopupCommand.restartAllowed(forceResult: visibleThenEnded),
          "a countdown confirmed visible that then ends without a receipt (user killed push-ui) still restarts")
    let neverShown: Int32
    if case .finish(let code) = PopupSessionPolicy.decision(visible: false, receipt: nil, launcherFailure: false, startupExpired: false, responseExpired: true) { neverShown = code } else { neverShown = -1 }
    check(neverShown == 103 && !UptimePopupCommand.restartAllowed(forceResult: neverShown),
          "a controller timeout without visibility is 103, never 100, and never restarts")
    check(![1, 2, 99, 101, 103, -1].contains(where: { UptimePopupCommand.restartAllowed(forceResult: Int32($0)) }),
          "a forced restart is refused for unconfirmed windows (103), no session (101), launch failure (99) and other receipts")
    check(UptimePopupCommand.forceTimeoutMinutes(timerSeconds: 600) == 15 && UptimePopupCommand.forceTimeoutMinutes(timerSeconds: 3600) == 65,
          "the popup controller outlives the configured restart countdown")

    // DDM coexistence: read the macOS 14+ persistence layout and ignore stale declarations.
    func plistData(_ object: Any) -> Data { (try? PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)) ?? Data() }
    let modernDDM = plistData(["SUCorePersistedStatePolicyFields": ["Declarations": [
        "com.example.su.a": ["TargetOSVersion": "26.1", "TargetLocalDateTime": "2026-12-20T17:00:00"],
        "com.example.su.b": ["TargetOSVersion": "26.2", "TargetBuildVersion": "25C56"]]]])
    check(ddmTargetVersion(plist: modernDDM) == "26.2", "DDM target is read from the nested macOS 14+ declaration state")
    check(ddmTargetVersion(plist: plistData(["TargetOSVersion": "15.7.3"])) == "15.7.3", "legacy flat DDM target remains readable")
    check(ddmTargetVersion(plist: plistData(["Declarations": [["TargetOSVersion": "not-a-version"]]])) == nil && ddmTargetVersion(plist: Data("junk".utf8)) == nil,
          "invalid DDM state never yields a target")
    check(ddmTargetVersion(plist: plistData(["Wrapped": plistData(["TargetOSVersion": "26.3"])])) == "26.3", "DDM target inside embedded plist data is found")
    let ddmFiles = ["/modern": modernDDM, "/legacy": plistData(["TargetOSVersion": "26.0"])]
    check(ddmPendingTarget(running: "26.1", paths: ["/modern", "/legacy"], read: { ddmFiles[$0] }) == "26.2", "PUSH steps aside for a newer DDM target")
    check(ddmPendingTarget(running: "26.2", paths: ["/modern", "/legacy"], read: { ddmFiles[$0] }) == nil, "a stale DDM declaration for an installed version does not silence PUSH")
    check(ddmPendingTarget(running: "26.1", paths: ["/missing"], read: { ddmFiles[$0] }) == nil, "no DDM state means no step-aside")

    // DDM cutoff: step aside only until TargetLocalDateTime + ddm.graceDays.
    let ddmNow = ddmParseDeadline("2026-12-14T12:00:00")!
    let ddmCurrent = plistData(["SUCorePersistedStatePolicyFields": ["Declarations": [
        "com.example.su.current": ["TargetOSVersion": "26.2", "TargetLocalDateTime": "2026-12-12T17:00:00"]]]])
    let currentDecision = ddmStepAside(running: "26.1", now: ddmNow, graceDays: 3, paths: ["/p"], read: { _ in ddmCurrent })
    check(currentDecision.target == "26.2" && currentDecision.expired.isEmpty, "PUSH steps aside for a DDM declaration still inside deadline + grace")
    let pastGrace = ddmStepAside(running: "26.1", now: ddmNow, graceDays: 1, paths: ["/p"], read: { _ in ddmCurrent })
    check(pastGrace.target == nil && pastGrace.expired.map(\.version) == ["26.2"], "PUSH resumes once a DDM deadline + grace has passed")
    check(ddmPendingTarget(running: "26.1", now: ddmNow, graceDays: 0, paths: ["/p"], read: { _ in ddmCurrent }) == nil, "zero grace resumes right after the DDM deadline")
    let ddmUndated = plistData(["Declarations": [["TargetOSVersion": "26.2"], ["TargetOSVersion": "26.3", "TargetLocalDateTime": "not a date"]]])
    let undatedDecision = ddmStepAside(running: "26.1", now: ddmNow, graceDays: 3, paths: ["/p"], read: { _ in ddmUndated })
    check(undatedDecision.target == "26.3" && undatedDecision.undated.count == 2, "a declaration without a parseable deadline keeps the step-aside and is reported for logging")
    let ddmMixed = plistData(["SUCorePersistedStatePolicyFields": ["Declarations": [
        "com.example.su.old": ["TargetOSVersion": "26.3", "TargetLocalDateTime": "2026-11-01T09:00:00"],
        "com.example.su.new": ["TargetOSVersion": "26.2", "TargetLocalDateTime": "2026-12-20T09:00:00"],
        "com.example.su.done": ["TargetOSVersion": "26.0", "TargetLocalDateTime": "2026-12-30T09:00:00"]]]])
    let mixedDecision = ddmStepAside(running: "26.1", now: ddmNow, graceDays: 3, paths: ["/p"], read: { _ in ddmMixed })
    check(mixedDecision.target == "26.2" && mixedDecision.expired.map(\.version) == ["26.3"],
          "with several declarations only unexpired pending ones count; installed targets are ignored")
    let allExpired = plistData(["Declarations": [["TargetOSVersion": "26.2", "TargetLocalDateTime": "2026-10-01T09:00:00"], ["TargetOSVersion": "26.3", "TargetLocalDateTime": "2026-11-01T09:00:00"]]])
    check(ddmStepAside(running: "26.1", now: ddmNow, graceDays: 3, paths: ["/p"], read: { _ in allExpired }).target == nil, "a stale or failing DDM declaration cannot silence PUSH forever")
    check(ddmParseDeadline("2026-12-20T17:00:00Z") != nil && ddmParseDeadline("") == nil && ddmParseDeadline("tomorrow") == nil, "DDM deadlines parse local and zoned ISO forms and reject junk")
    if let archived = try? NSKeyedArchiver.archivedData(withRootObject: ["Declarations": [["TargetOSVersion": "26.2", "TargetLocalDateTime": "2026-12-20T09:00:00"]]] as NSDictionary, requiringSecureCoding: true) {
        let wrapped = plistData(["SUCorePersistedStatePolicyFields": archived])
        let archivedDecision = ddmStepAside(running: "26.1", now: ddmNow, graceDays: 3, paths: ["/p"], read: { _ in wrapped })
        check(archivedDecision.target == "26.2", "DDM declarations stored as NSKeyedArchiver data are read")
    } else {
        check(false, "fixture keyed archive could be created")
    }
    // Layout captured from a real macOS 27 Mac (identifiers replaced with fake ones):
    // the policy fields hold an empty Declarations dictionary plus global settings.
    let realGlobal: [String: Any] = ["enableRapidSecurityResponse": true, "enableGlobalNotifications": true,
                                     "enableRapidSecurityResponseRollback": true, "majorOSDeferralPeriod": 90, "adminInstallRequired": 0,
                                     "serializedKeys": ["com.apple.RemoteManagement.SoftwareUpdateExtension.GlobalSettings/00000000-0000-4000-8000-00000000ACME:QWNtZQ"]]
    let realEmpty = plistData(["SUCorePersistedStatePolicyVersion": "1.0", "SUCorePersistedStateCoreVersion": "2.1.0",
                               "SUCorePersistedStateContentsType": "SoftwareUpdateCorePersistedStateFile",
                               "SUCorePersistedStatePolicyFields": ["Declarations": [String: Any](), "SUCoreDDMDeclarationGlobalSettings": realGlobal],
                               "SUCorePersistedStateCoreFields": [String: Any](), "SUCorePersistedStatePolicySecureCodedObjectsFields": [String: Any](),
                               "SUCorePersistedStateCoreSecureCodedObjectsFields": [String: Any]()])
    check(ddmStepAside(running: "27.2", now: ddmNow, graceDays: 3, paths: ["/p"], read: { _ in realEmpty }).target == nil,
          "a real DDM state file with no enforcement declaration (only global settings) does not make PUSH step aside")
    let realWithDeclaration = plistData(["SUCorePersistedStatePolicyVersion": "1.0",
                                         "SUCorePersistedStatePolicyFields": ["Declarations": ["acme-enforcement": ["TargetOSVersion": "27.3", "TargetLocalDateTime": "2026-12-20T09:00:00"]],
                                                                              "SUCoreDDMDeclarationGlobalSettings": realGlobal]])
    check(ddmStepAside(running: "27.2", now: ddmNow, graceDays: 3, paths: ["/p"], read: { _ in realWithDeclaration }).target == "27.3",
          "an enforcement declaration inside the real layout's Declarations dictionary is found")
    check(CLIConfig.parse(yaml: "ddm:\n  graceDays: 9\n").ddm.graceDays == 9 && CLIConfig.parse(yaml: "ddm:\n  enabled: true\n").ddm.graceDays == 3
          && CLIConfig.parse(yaml: "ddm:\n  graceDays: 9999\n").ddm.graceDays == 365, "ddm.graceDays parses with a default of 3 and a ceiling")

    // Background "non-system" installs must never pick restart/shutdown/macOS items.
    let quietListing = """
    Software Update Tool

    Finding available software
    Software Update found the following new or updated software:
    * Label: Safari18.2-18.2
    \tTitle: Safari, Version: 18.2, Size: 140000KiB, Recommended: YES,
    * Label: macOS Tahoe 26.2-25C56
    \tTitle: macOS Tahoe 26.2, Version: 26.2, Size: 3000000KiB, Recommended: YES, Action: restart,
    * Label: Firmware Update-1.0
    \tTitle: Firmware Update, Version: 1.0, Size: 1000KiB, Recommended: YES, Action: shut down,
    * Label: Command Line Tools for Xcode-26.2
    \tTitle: Command Line Tools for Xcode, Version: 26.2, Size: 900000KiB, Recommended: YES,
    """
    check(quietInstallableLabels(quietListing) == ["Safari18.2-18.2", "Command Line Tools for Xcode-26.2"],
          "silent background installs exclude restart, shutdown and macOS items")

    // A staged install that never restarted must not block the campaign forever.
    var stalePending = CLIDeferralState()
    stalePending.beginInstallation(target: "26.2", running: "26.1", boot: 100)
    stalePending.installOwnerPID = nil
    let staleStart = stalePending.installStartedAt ?? Date()
    check(stalePending.recoverInstallation(running: "26.1", boot: 100, target: "26.2", active: false, now: staleStart.addingTimeInterval(2 * 3600)) == nil && stalePending.installStarted,
          "a recently staged installation keeps waiting for its restart")
    check(stalePending.recoverInstallation(running: "26.1", boot: 100, target: "26.2", active: true, now: staleStart.addingTimeInterval(25 * 3600)) == nil && stalePending.installStarted,
          "an active installer keeps an old staged installation pending")
    check(stalePending.recoverInstallation(running: "26.1", boot: 100, target: "26.2", active: false, now: staleStart.addingTimeInterval(25 * 3600)) != nil && !stalePending.installStarted && !stalePending.installCompleted,
          "a staged installation that never restarted within 24 hours is released for retry")
}
