// Tests der Kernlogik ohne iPhone: swiftc Sources/Core/*.swift Tests/main.swift -o coretests && ./coretests
import Foundation

var failures = 0
func check(_ condition: Bool, _ name: String) {
    print("\(condition ? "ok    " : "FEHLER") \(name)")
    if !condition { failures += 1 }
}

// MARK: Kopfzeilen
let header = "From: =?UTF-8?Q?J=C3=BCrgen_M=C3=BCller?= <Juergen@Example.de>\r\nSubject: =?UTF-8?B?R3LDvMOf?=\r\n =?UTF-8?B?ZQ==?=\r\nList-Unsubscribe: <mailto:x@example.de>,\r\n <https://example.de/u?id=1>\r\nList-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n\r\n"
let fields = MIMEHeader.parse(Data(header.utf8))
let sender = MIMEHeader.sender(fields["from"] ?? "")
check(sender.name == "Jürgen Müller" && sender.address == "juergen@example.de", "Absender dekodiert")
check(MIMEHeader.decodeWords(fields["subject"] ?? "") == "Grüße", "Mehrzeiliger Betreff dekodiert")
check(MIMEHeader.decodeWords("=?ISO-8859-1?Q?=E4rger?= heute") == "ärger heute", "Latin-1 dekodiert")
check(MIMEHeader.sender("info@shop.de").address == "info@shop.de", "Absender ohne Namen")
let unsubscribe = UnsubscribeInfo.parse(list: fields["list-unsubscribe"], post: fields["list-unsubscribe-post"])
check(unsubscribe.oneClick && unsubscribe.web?.host == "example.de" && unsubscribe.mail != nil, "Abmelde-Link erkannt")
check(!UnsubscribeInfo.parse(list: "<http://unsicher.de>", post: nil).isAvailable, "Unverschlüsselter Link abgelehnt")

// MARK: Einordnung
let bulk = ["list-unsubscribe": "<https://a.de>"]
check(MailClassifier.classify(address: "a@shop.de", subject: "20% Rabatt", headers: bulk, isJunk: false) == .promotion, "Werbung")
check(MailClassifier.classify(address: "a@blog.de", subject: "Ausgabe 12", headers: bulk, isJunk: false) == .newsletter, "Newsletter")
check(MailClassifier.classify(address: "a@shop.de", subject: "Deine Bestellung", headers: bulk, isJunk: false) == .notification, "Bestellung")
check(MailClassifier.classify(address: "mama@web.de", subject: "Casino am Samstag?", headers: [:], isJunk: false) == .personal, "Persönliches bleibt persönlich")
check(MailClassifier.classify(address: "a@b.de", subject: "Hallo", headers: [:], isJunk: true) == .spam, "Spam-Ordner")
check(MailClassifier.classify(address: "a@mail.linkedin.com", subject: "Neu", headers: bulk, isJunk: false) == .social, "Soziales Netzwerk")

// MARK: IMAP
check(IMAPParser.decodeUTF7("Gel&APY-scht") == "Gelöscht", "Ordnername dekodiert")
check(IMAPParser.decodeUTF7("A &- B") == "A & B", "Und-Zeichen im Ordnernamen")
check(IMAPParser.literalLength(Array("BODY[] {342}".utf8)) == 342, "Literal-Länge")
check(IMAPParser.literalLength(Array("OK fertig".utf8)) == nil, "Kein Literal")
let folder = IMAPParser.folder(IMAPResponse(text: #"* LIST (\HasNoChildren \Trash) "/" "[Gmail]/Papierkorb""#))
check(folder?.name == "[Gmail]/Papierkorb" && folder?.isTrash == true, "Papierkorb per Attribut")
let plain = IMAPParser.folder(IMAPResponse(text: #"* LIST () "/" Spam"#))
check(plain?.isJunk == true && plain?.isTrash == false, "Spam-Ordner per Name")
let item = IMAPParser.fetchItem(IMAPResponse(
    text: #"* 12 FETCH (UID 99 RFC822.SIZE 4567 INTERNALDATE " 7-Jul-2026 02:44:25 +0200" BODY[HEADER.FIELDS (FROM SUBJECT)] {10})"#,
    literals: [Data(header.utf8)]
))
check(item?.uid == 99 && item?.size == 4567 && item?.headers["from"] != nil, "FETCH gelesen")
check(item.map { abs($0.date.timeIntervalSince1970 - 1_783_385_065) < 1 } == true, "Datum gelesen")
check(IMAPParser.searchResult([IMAPResponse(text: "* SEARCH 1 2 30")]) == [1, 2, 30], "SEARCH gelesen")
check(IMAPParser.quote(#"a"b\c"#) == #""a\"b\\c""#, "Anführungszeichen maskiert")

// MARK: Duplikate
func makePrint(_ h: UInt64, created: Double = 0, size: Int64? = nil, red: UInt8 = 100) -> Fingerprint {
    Fingerprint(horizontal: h, vertical: h, red: red, green: 100, blue: 100, width: 4000, height: 3000, duration: 0, created: created, fileSize: size)
}
let pattern: UInt64 = 0xF0F0_AAAA_1234_FF00
check(DuplicateLogic.compare(makePrint(pattern), makePrint(pattern, created: 9e9), .exact) == .same, "Gleiches Bild, anderer Tag")
check(DuplicateLogic.compare(makePrint(pattern), makePrint(~pattern), .loose) == .none, "Verschiedene Bilder")
check(DuplicateLogic.compare(makePrint(pattern), makePrint(pattern ^ 0b111, created: 60), .similar) == .similar, "Ähnlich, kurz danach")
check(DuplicateLogic.compare(makePrint(pattern), makePrint(pattern ^ 0b111, created: 90_000), .similar) == .none, "Ähnlich, anderer Tag")
check(DuplicateLogic.compare(makePrint(0, size: 10), makePrint(0, size: 20), .loose) == .none, "Einfarbige Bilder getrennt")
let groups = DuplicateLogic.groups([makePrint(pattern), makePrint(~pattern), makePrint(pattern)], strictness: .similar)
check(groups.count == 1 && groups[0].indices == [0, 2] && groups[0].isSame, "Gruppierung")
check(DuplicateLogic.groups([], strictness: .similar).isEmpty, "Leere Mediathek")
var gradient = [UInt8](repeating: 255, count: 324)
for i in 0..<81 { for c in 0..<3 { gradient[i * 4 + c] = UInt8(200 - (i % 9) * 20) } }
let hashes = DuplicateLogic.hashes(rgba: gradient)
check(hashes.h == .max && hashes.v == 0, "Verlauf ergibt erwarteten Hash")

// MARK: Kontakte
let contacts = [
    ContactKey(id: "1", name: "Max Müller", phones: ["0171 2345678"], emails: []),
    ContactKey(id: "2", name: "müller, max", phones: [], emails: []),
    ContactKey(id: "3", name: "Max", phones: ["+49 171 2345678"], emails: []),
    ContactKey(id: "4", name: "Anna Müller", phones: ["01712345678"], emails: []),
    ContactKey(id: "5", name: "", phones: ["110"], emails: [])
]
check(ContactLogic.groups(contacts) == [[0, 1, 2]], "Kontakte gruppiert, Familie getrennt")

print(failures == 0 ? "Alle Tests bestanden" : "\(failures) Tests fehlgeschlagen")
exit(failures == 0 ? 0 : 1)
