import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

enum MailProvider: String, Codable, CaseIterable, Identifiable {
    case outlook, gmail, webde, gmx, icloud, yahoo, tonline, other

    var id: String { rawValue }
    var title: String {
        switch self {
        case .outlook: return "Outlook, Hotmail, Live"
        case .gmail: return "Gmail"
        case .webde: return "WEB.DE"
        case .gmx: return "GMX"
        case .icloud: return "iCloud"
        case .yahoo: return "Yahoo"
        case .tonline: return "T-Online"
        case .other: return "Anderer Anbieter"
        }
    }
    var host: String {
        switch self {
        case .outlook: return "outlook.office365.com"
        case .gmail: return "imap.gmail.com"
        case .webde: return "imap.web.de"
        case .gmx: return "imap.gmx.net"
        case .icloud: return "imap.mail.me.com"
        case .yahoo: return "imap.mail.yahoo.com"
        case .tonline: return "secureimap.t-online.de"
        case .other: return ""
        }
    }
    var hint: String {
        switch self {
        case .outlook: return "Du meldest dich direkt bei Microsoft an. Vorher muss in den Einstellungen die Client-ID hinterlegt sein, siehe Anleitung."
        case .gmail: return "Du brauchst ein App-Passwort aus deinem Google-Konto (Sicherheit, Bestätigung in zwei Schritten, App-Passwörter)."
        case .webde: return "Erlaube zuerst auf web.de in den E-Mail-Einstellungen den Zugriff per POP3/IMAP. Mit Zwei-Faktor-Anmeldung brauchst du ein anwendungsspezifisches Passwort."
        case .gmx: return "Erlaube zuerst auf gmx.net in den E-Mail-Einstellungen den Zugriff per POP3/IMAP. Mit Zwei-Faktor-Anmeldung brauchst du ein anwendungsspezifisches Passwort."
        case .icloud: return "Erstelle auf account.apple.com ein app-spezifisches Passwort und trage es hier ein."
        case .yahoo: return "Erstelle in den Kontosicherheits-Einstellungen von Yahoo ein App-Passwort."
        case .tonline: return "Nutze das Passwort für E-Mail-Programme aus dem Telekom-Kundencenter."
        case .other: return "Den IMAP-Server findest du in der Hilfe deines Anbieters."
        }
    }
}

struct MailAccount: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var provider: MailProvider
    var email: String
    var host: String
    var port: UInt16 = 993
}

/// Passwörter und Anmelde-Token liegen nur im Schlüsselbund dieses iPhones.
enum Keychain {
    private static func query(_ id: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "CleanSe.mail",
            kSecAttrAccount as String: id
        ]
    }

    static func set(_ value: String, for id: String) -> Bool {
        SecItemDelete(query(id) as CFDictionary)
        var item = query(id)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ id: String) -> String? {
        var item = query(id)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func remove(_ id: String) { SecItemDelete(query(id) as CFDictionary) }
}

/// Anmeldung bei Microsoft (OAuth 2.0 mit PKCE). CleanSe sieht dein Passwort nie.
@MainActor
final class OutlookAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    private static let base = "https://login.microsoftonline.com/common/oauth2/v2.0"
    private static let scope = "https://outlook.office.com/IMAP.AccessAsUser.All offline_access"
    private static let redirect = "cleanse://auth"
    private var session: ASWebAuthenticationSession?

    private struct TokenResponse: Decodable {
        var access_token: String?
        var refresh_token: String?
        var error_description: String?
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    /// Öffnet die Microsoft-Anmeldung und liefert das dauerhafte Refresh-Token.
    func signIn(clientID: String, email: String) async throws -> String {
        guard !clientID.isEmpty else { throw MailError.outlook("Trage zuerst in den Einstellungen die Client-ID ein.") }
        let verifier = Self.random()
        let state = Self.random()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let query = Self.form([
            "client_id": clientID, "response_type": "code", "redirect_uri": Self.redirect,
            "scope": Self.scope, "state": state, "login_hint": email,
            "code_challenge": challenge, "code_challenge_method": "S256"
        ])
        guard let url = URL(string: "\(Self.base)/authorize?\(query)") else { throw MailError.outlook("Ungültige Client-ID.") }

        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "cleanse") { @Sendable (url: URL?, error: Error?) in
                if let url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: MailError.outlook(error?.localizedDescription ?? "Abgebrochen."))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            // Scheitert der Start, ruft iOS den Abschluss oben mit einem Fehler auf.
            session.start()
        }
        session = nil

        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state, let code = value("code") else {
            throw MailError.outlook(value("error_description") ?? "Keine gültige Antwort.")
        }
        let tokens = try await Self.token([
            "client_id": clientID, "grant_type": "authorization_code", "code": code,
            "redirect_uri": Self.redirect, "code_verifier": verifier, "scope": Self.scope
        ])
        guard let refresh = tokens.refresh_token else { throw MailError.outlook("Es wurde kein dauerhafter Zugriff erteilt.") }
        return refresh
    }

    static func accessToken(accountID: String, clientID: String) async throws -> String {
        guard let refresh = Keychain.get(accountID) else { throw MailError.missingSecret }
        let tokens = try await token([
            "client_id": clientID, "grant_type": "refresh_token", "refresh_token": refresh, "scope": scope
        ])
        if let new = tokens.refresh_token { _ = Keychain.set(new, for: accountID) }
        guard let access = tokens.access_token else { throw MailError.outlook("Bitte erneut anmelden.") }
        return access
    }

    private static func token(_ fields: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "\(base)/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields).utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        let response = try JSONDecoder().decode(TokenResponse.self, from: data)
        if response.access_token == nil {
            throw MailError.outlook(response.error_description ?? "Unbekannter Fehler.")
        }
        return response
    }

    private static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
    }

    private static func random() -> String {
        base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
