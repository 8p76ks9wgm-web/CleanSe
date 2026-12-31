import Foundation

struct ContactKey {
    let id: String
    let name: String
    let phones: [String]
    let emails: [String]
}

enum ContactLogic {
    static func normalizedName(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "de_DE"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .sorted()
            .joined(separator: " ")
    }

    /// Die letzten neun Ziffern, damit 0171..., +49171... und 0049171... als gleich gelten.
    static func normalizedPhone(_ phone: String) -> String? {
        let digits = phone.filter { ("0"..."9").contains($0) }
        return digits.count >= 7 ? String(digits.suffix(9)) : nil
    }

    /// Gleiche Nummer allein genügt nicht: Familien teilen sich oft einen Anschluss.
    static func namesFit(_ a: String, _ b: String) -> Bool {
        let first = Set(normalizedName(a).split(separator: " "))
        let second = Set(normalizedName(b).split(separator: " "))
        return first.isEmpty || second.isEmpty || first.isSubset(of: second) || second.isSubset(of: first)
    }

    /// Liefert Gruppen aus Positionen, die vermutlich dieselbe Person meinen.
    static func groups(_ contacts: [ContactKey]) -> [[Int]] {
        var parent = Array(contacts.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { i = parent[i] }
            return i
        }
        func join(_ a: Int, _ b: Int) {
            let (x, y) = (root(a), root(b))
            if x != y { parent[max(x, y)] = min(x, y) }
        }

        var byName: [String: Int] = [:]
        var byDetail: [String: [Int]] = [:]
        for (i, contact) in contacts.enumerated() {
            let name = normalizedName(contact.name)
            if !name.isEmpty {
                if let first = byName[name] { join(first, i) } else { byName[name] = i }
            }
            let details = Set(contact.phones.compactMap(normalizedPhone) + contact.emails.map { $0.lowercased() })
            for detail in details { byDetail[detail, default: []].append(i) }
        }
        for members in byDetail.values where members.count > 1 {
            for a in members {
                for b in members where b > a && namesFit(contacts[a].name, contacts[b].name) { join(a, b) }
            }
        }
        return Dictionary(grouping: contacts.indices, by: root).values
            .filter { $0.count > 1 }
            .map { $0.sorted() }
            .sorted { $0[0] < $1[0] }
    }
}
