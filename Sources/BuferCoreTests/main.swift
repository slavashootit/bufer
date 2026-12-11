import BuferCore
import Foundation

// Checks for BuferCore. Every run gets its own temporary folder, removed at the end even if a check fails.
var failures = 0
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if condition { print("  ok  \(what)") } else { failures += 1; print("FAIL  \(what) (line \(line))") }
}

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bufer-tests-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: dir) }


func text(_ s: String, app: String = "com.test.app") -> Capture {
    Capture(kind: .text, category: ClipCategory.of(text: s), text: s, appID: app, appName: "Test", hash: "t:" + s)
}

do {
    let store = try Store(baseURL: dir)
    print("Store")
    let start = Date().addingTimeInterval(-10_000)
    for i in 0..<750 { store.save(text("запис \(i)"), at: start.addingTimeInterval(Double(i))) }
    let first = store.fetch(query: "", scope: .all)
    let second = store.fetch(query: "", scope: .all, offset: first.count)
    let third = store.fetch(query: "", scope: .all, offset: first.count + second.count)
    check(first.count == 300 && second.count == 300 && third.count == 150, "history pages through all 750 items")
    check(first.first?.text == "запис 749" && third.last?.text == "запис 0", "pages are newest first")
    check(Set((first + second + third).map(\.id)).count == 750, "pages do not overlap")

    store.save(text("запис 5"))
    check(store.fetch(query: "", scope: .all, limit: 1).first?.text == "запис 5", "copying again moves an item to the top")
    check(store.totalCount() == 750, "a repeated copy is not a new item")

    store.save(text("Київ, вулиця Хрещатик"))
    store.save(text("Львів, вулиця Городоцька"))
    check(store.fetch(query: "КИЇВ", scope: .all).count == 1, "search ignores Cyrillic case")
    check(store.fetch(query: "вулиця львів", scope: .all).map(\.text) == ["Львів, вулиця Городоцька"], "every word must match")

    // Retention
    store.prune(keep: 702)
    check(store.totalCount() == 702, "count limit keeps the newest")
    let pinned = store.fetch(query: "запис 60", scope: .all).first { $0.text == "запис 60" }!
    store.setPinned(pinned.id, true)
    store.prune(keep: 10)
    check(store.fetch(query: "", scope: .pinned).map(\.text) == ["запис 60"], "pinned items survive the limit")

    // Images and retention by age
    let png = Data([0x89, 0x50, 0x4E, 0x47] + Array(repeating: UInt8(7), count: 100))
    let old = store.save(Capture(kind: .image, category: .image, imageData: png, appID: nil, appName: nil, hash: "old"),
                         at: Date().addingTimeInterval(-40 * 86_400))!
    let fresh = store.save(Capture(kind: .image, category: .image, imageData: png + [1], appID: nil, appName: nil, hash: "new"))!
    store.save(text("старий текст"), at: Date().addingTimeInterval(-40 * 86_400))
    store.pruneImages(olderThan: Date().addingTimeInterval(-30 * 86_400))
    check(!FileManager.default.fileExists(atPath: old.imagePath!), "old picture file removed")
    check(FileManager.default.fileExists(atPath: fresh.imagePath!), "fresh picture kept")
    check(store.fetch(query: "старий", scope: .all).count == 1, "image age limit leaves text alone")
    check(store.storageBytes().images > 0 && store.storageBytes().database > 0, "storage size is counted")

    // Clone of an existing PNG (Kadr's saved screenshot)
    let kadrFile = dir.appendingPathComponent("kadr-shot.png")
    try png.write(to: kadrFile)
    let cloned = store.save(Capture(kind: .image, category: .image, imageClone: kadrFile, appID: nil, appName: nil, hash: "kadr"))!
    try FileManager.default.removeItem(at: kadrFile)
    check((try? Data(contentsOf: URL(fileURLWithPath: cloned.imagePath!))) == png, "cloned screenshot survives deleting the original")

    // Undo
    let victim = store.fetch(query: "", scope: .category(.image)).first { $0.id == fresh.id }!
    let removed = store.takeOut(victim.id)!
    check(!FileManager.default.fileExists(atPath: fresh.imagePath!), "taken out: file moved away")
    check(!store.fetch(query: "", scope: .all).contains { $0.id == victim.id }, "taken out: row gone")
    store.putBack(removed)
    let back = store.fetch(query: "", scope: .all).first { $0.id == victim.id }
    check(back == victim, "put back exactly as it was")
    check(FileManager.default.fileExists(atPath: fresh.imagePath!), "put back: file returned")

    store.clearImages()
    check(store.fetch(query: "", scope: .category(.image)).isEmpty, "clear pictures only")
    check(store.totalCount() > 0, "clear pictures keeps text")

    // Templates
    let sid = store.addSnippet(title: "Підпис", text: "З повагою, {дата}")!
    check(store.fetch(query: "", scope: .snippets).first?.title == "Підпис", "template listed under its section")
    check(!store.fetch(query: "", scope: .all).contains { $0.id == sid }, "template not mixed into history")
    check(store.fetch(query: "підпис", scope: .all).contains { $0.id == sid }, "search finds templates")
    store.clearUnpinned()
    check(store.snippetCount() == 1, "clearing history keeps templates")
    store.updateSnippet(sid, title: "Лист", text: "Привіт")
    check(store.fetch(query: "", scope: .snippets).first?.text == "Привіт", "template edited")
} catch {
    failures += 1
    print("FAIL  store could not open: \(error)")
}

print("Transforms")
check(TextTransform.tidySpaces.apply("  a   b \n\n\n c\t\td  \n") == "a b\n\nc d", "tidy spaces")
check(TextTransform.oneLine.apply("a\n  b\n\nc") == "a b c", "one line")
check(TextTransform.cleanLink.apply("see https://x.com/p?id=3&utm_source=tg&fbclid=1 ok") == "see https://x.com/p?id=3 ok",
      "tracking parameters removed, others kept")
check(TextTransform.cleanLink.apply("https://youtu.be/a?si=zz") == "https://youtu.be/a", "link without any parameter left")
check(TextTransform.cleanLink.apply("no links here") == "no links here", "text without links unchanged")
var parts = DateComponents(); parts.year = 2026; parts.month = 12; parts.day = 11; parts.hour = 9; parts.minute = 5
let when = Calendar(identifier: .gregorian).date(from: parts)!
check(Placeholders.fill("{дата} {час} [{буфер}]", now: when, clipboard: "X") == "11.12.2026 09:05 [X]", "placeholders filled")
check(Words.days(1) == "1 день" && Words.days(4) == "4 дні" && Words.days(11) == "11 днів" && Words.days(22) == "22 дні", "day words")

print(failures == 0 ? "All checks passed." : "\(failures) check(s) failed.")
try? FileManager.default.removeItem(at: dir)
exit(failures == 0 ? 0 : 1)
