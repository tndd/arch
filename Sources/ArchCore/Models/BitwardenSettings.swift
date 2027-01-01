import Foundation

public struct BitwardenSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    /// Optional explicit path to `bw` CLI binary (empty = auto-detect Homebrew/PATH).
    public var cliPath: String
    /// Vault server URL (default official Bitwarden cloud; also supports Vaultwarden self-hosted URLs).
    public var serverURL: String
    /// Intercept `navigator.credentials.get/create` to sign & save Passkeys with Bitwarden Vault + Touch ID.
    public var enablePasskeyBridge: Bool
    /// Offer to save newly submitted username/password forms into Bitwarden.
    public var promptToSavePasswords: Bool
    /// Require Touch ID (or macOS user authentication) before unlocking saved session or signing a Passkey.
    public var requireTouchIDForPasskeys: Bool
    /// Store `BW_SESSION` token in macOS Keychain for fast Touch ID unlock across restarts.
    public var rememberSessionInKeychain: Bool

    public init(
        isEnabled: Bool = true,
        cliPath: String = "",
        serverURL: String = "https://vault.bitwarden.com",
        enablePasskeyBridge: Bool = true,
        promptToSavePasswords: Bool = true,
        requireTouchIDForPasskeys: Bool = true,
        rememberSessionInKeychain: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.cliPath = cliPath
        self.serverURL = serverURL
        self.enablePasskeyBridge = enablePasskeyBridge
        self.promptToSavePasswords = promptToSavePasswords
        self.requireTouchIDForPasskeys = requireTouchIDForPasskeys
        self.rememberSessionInKeychain = rememberSessionInKeychain
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, cliPath, serverURL, enablePasskeyBridge
        case promptToSavePasswords, requireTouchIDForPasskeys, rememberSessionInKeychain
    }

    /// Custom decoder so missing keys fall back to defaults instead of failing
    /// the whole state decode (see `AdBlockSettings`).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = BitwardenSettings()
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled
        cliPath = try c.decodeIfPresent(String.self, forKey: .cliPath) ?? defaults.cliPath
        serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? defaults.serverURL
        enablePasskeyBridge = try c.decodeIfPresent(Bool.self, forKey: .enablePasskeyBridge) ?? defaults.enablePasskeyBridge
        promptToSavePasswords = try c.decodeIfPresent(Bool.self, forKey: .promptToSavePasswords) ?? defaults.promptToSavePasswords
        requireTouchIDForPasskeys = try c.decodeIfPresent(Bool.self, forKey: .requireTouchIDForPasskeys) ?? defaults.requireTouchIDForPasskeys
        rememberSessionInKeychain = try c.decodeIfPresent(Bool.self, forKey: .rememberSessionInKeychain) ?? defaults.rememberSessionInKeychain
    }
}
