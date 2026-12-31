import Foundation

/// Reads short spoken Arabic commands, mostly Egyptian.
///
/// A command recognized here is restated in the English wording that the instant actions, ordinal
/// picks, corrections and loop guards already understand, so both languages behave the same.
/// Anything else keeps its own words and goes on to the search patterns and the model.
enum ArabicCommand {
    static func isArabic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0621...0x064A).contains($0.value) }
    }

    /// One spelling per letter, no vowel marks and no punctuation.
    static func normalize(_ text: String) -> String {
        var result = String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter {
            !(0x064B...0x065F).contains($0.value) && $0.value != 0x0640 && $0.value != 0x0670
        }))
        for (from, to) in [("أ", "ا"), ("إ", "ا"), ("آ", "ا"), ("ى", "ي"), ("ة", "ه")] { result = result.replacingOccurrences(of: from, with: to) }
        return result.replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static let fillerPhrases: [[String]] = [
        "اقولك ايه", "اقول لك ايه", "بقولك ايه", "بقول لك ايه", "يا انيس", "لو سمحت", "من فضلك", "بعد اذنك", "يا ريت", "اريد منك", "عايز منك", "عاوز منك",
        "تمام", "تماما", "تماميش", "طيب", "طب", "اوكي", "اوكيه", "اوك", "حسنا", "كويس", "جميل", "حلو", "ماشي", "يلا", "بص", "خلاص", "شكرا", "انيس",
        "ممكن", "عاوزك", "عايزك", "عاوز", "عايز", "محتاجك", "اريدك", "اريد", "كده", "كدا", "دلوقتي", "الان", "بقي", "انك", "ان"
    ].map { $0.split(separator: " ").map(String.init) }
    private static let trailing: Set<String> = ["كده", "كدا", "دلوقتي", "الان", "بقي", "شكرا"]
    private static let verbStems = "فتح|قفل|غلق|رجع|دوس|ضغط|شغل|نزل|طلع|روح|ختار|كتب|بحث|دور|شرح|وضح|حدث|حرك"

    /// Drops “تمام. طيب. اقولك ايه” before a command and “لو سمحت” after it. The words in between
    /// keep their spelling, because they may be a search. Empty when nothing else was said.
    static func clean(_ raw: String) -> String {
        guard isArabic(raw) else { return raw }
        var words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        var keys = words.map(normalize)
        func drop(_ range: Range<Int>) { words.removeSubrange(range); keys.removeSubrange(range) }
        var changed = true
        while changed, !words.isEmpty {
            changed = false
            if keys[0].isEmpty { drop(0..<1); changed = true; continue }
            if let phrase = fillerPhrases.first(where: { keys.starts(with: $0) }) { drop(0..<phrase.count); changed = true; continue }
            // “عاوزك تقفل” is often heard as another word that ends the same way: “اجدك تقفل”.
            if keys.count > 1, keys[0].count >= 4, keys[0].hasSuffix("ك"),
               keys[1].range(of: "^ت(?:\(verbStems)|حت$)", options: .regularExpression) != nil { drop(0..<1); changed = true }
        }
        while let last = keys.last, last.isEmpty || trailing.contains(last) || keys.suffix(2) == ["لو", "سمحت"] || keys.suffix(2) == ["من", "فضلك"] {
            drop((last.isEmpty || trailing.contains(last) ? keys.count - 1 : keys.count - 2)..<keys.count)
        }
        // “افتح كده يوتيوب”
        if keys.count > 2, ["كده", "كدا", "بقي"].contains(keys[1]) { drop(1..<2) }
        return words.joined(separator: " ")
    }

    // MARK: Restating

    private static let ordinals: [(arabic: String, english: String)] = [
        ("اول|اولاني|اولي", "first"), ("(?:ت?ح)?تاني|ثاني|تانيه|ثانيه", "second"), ("تالت|ثالث|تالته|ثالثه", "third"), ("رابع|رابعه", "fourth"), ("خامس|خامسه", "fifth")
    ]
    private static let nouns: [(arabic: String, english: String)] = [
        ("في?ديو", "video"), ("نتيجه", "result"), ("لينك|رابط", "link"), ("مقاله?", "article"), ("بوست|منشور", "post"), ("واحده?", "item")
    ]
    private static let sites: [(arabic: String, english: String)] = [
        ("يوتيوب|يوتوب|يو تيوب", "youtube"), ("جوجل|غوغل|قوقل", "google"), ("جيت هاب|جيتهاب", "github"), ("جيميل", "gmail"), ("لينكد ان", "linkedin"), ("ريديت", "reddit")
    ]
    private static func any(_ list: [(arabic: String, english: String)]) -> String { "(" + list.map(\.arabic).joined(separator: "|") + ")" }
    private static func english(_ word: String, in list: [(arabic: String, english: String)]) -> String? {
        list.first { word.range(of: "^(?:\($0.arabic))$", options: .regularExpression) != nil }?.english
    }
    private static let open = "(?:افتح|افتحلي|شغل|شغلي|شغللي|دوس|اضغط|اختار|هات|هاتلي)(?: لي)?(?: علي)?"
    private static let tab = "(?:ال)?(?:تاب|تابت|تابه|تعب|تبويب|تبويبه|علامه التبويب)"
    private static let close = "(?:اقفل|اقفلي|اقفللي|اغلق|قفل|سكر|اف|افل)(?: لي)?"

    private static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    /// “You open” becomes “open”: تفتح, وتقفل.
    private static func commandWords(_ raw: String) -> String {
        let imperative = ["فتح": "افتح", "قفل": "اقفل", "غلق": "اغلق", "رجع": "ارجع", "ضغط": "اضغط", "نزل": "انزل", "طلع": "اطلع", "ختار": "اختار",
                          "دوس": "دوس", "شغل": "شغل", "روح": "روح", "حدث": "حدث", "حرك": "حرك"]
        // “تفتح تاني” runs together when spoken.
        let text = normalize(clean(raw)).replacingOccurrences(of: #"^(?:[تا]فتحت?|تحت) ?تاني(?= )"#, with: "افتح تاني", options: .regularExpression)
        return text.split(separator: " ").map { word in
            let joined = word.hasPrefix("وت") || word.hasPrefix("فت") ? String(word.dropFirst()) : String(word)
            guard joined.hasPrefix("ت") else { return String(word) }
            let rest = String(joined.dropFirst())
            if let verb = imperative[rest] { return verb }
            for ending in ["لي", "ني", "نا"] where rest.hasSuffix(ending) {
                if let verb = imperative[String(rest.dropLast(2))] { return verb }
            }
            return String(word)
        }.joined(separator: " ")
    }

    /// The English wording of a recognized command, or nil. `afterPick` means the last command opened
    /// an item by its position, so a complaint about it can lead to the right one.
    static func restate(_ raw: String, afterPick: Bool = false) -> String? {
        guard isArabic(raw), raw.count <= 300 else { return nil }
        let text = commandWords(raw)
        guard !text.isEmpty else { return nil }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

        // “افتح ItsPaint” is heard as “افتح اتبنت” or “افتح اتس بين”.
        if has("^(?:\\S{1,5} )?(?:افتح|افتحلي|افلاح) ا[يت]?ت?[سز]? ?ب[يا]{0,2}نت?$"), has("(?:^| )ا[يت]?ت") { return "open ItsPaint" }
        if let fixed = correction(text, afterPick: afterPick) { return fixed }
        if let item = item(text) { return item }

        let aboutTab = "(?: (?:دي|ده|دا|الحالي|الحاليه|المفتوح|المفتوحه|كروم|جوجل|في|من|اللي|انت|فتحتها|فتحته|قدامك|قدامي))*"
        if has("^\(close) (?:(?:ال)?(?:جوجل )?كروم )?\(tab)\(aboutTab)$") { return "close this tab" + (has("كروم") ? " in chrome" : "") }
        if has("^(?:افتح|اعمل)(?: لي)? (?:تاب|تابه|تبويب|تبويبه) جديده?$") { return "open new tab" }

        // “ارجع تاني” is often heard as “ارغاتيني”.
        if has("^(?:ارجع|ارجعلي|رجعني|رجعنا|رجوع)(?: (?:تاني|لي|لورا|للخلف|خطوه|مره|تانيه|للصفحه|الصفحه|السابقه|اللي|فاتت|قبلها|قبل|كده|علي|الي))*$")
            || has("^ار[جغق][عا]{0,2} ?تا?(?:ني|نيه|ين|يني)$") { return "go back" }

        let site = "(?:ال|لل|ل)?(?:ال)?" + any(sites)
        if let found = groups("(?:^| )" + site + "(?: |$)", text), let name = english(found[1], in: sites) {
            let goes = has("^(?:ارجع|ارجعلي|رجعني|رجعنا|روح|افتح|ادخل|وديني|هات)(?: |$)")
            if goes, has("رئيسيه|(?:^| )(?:ال)?هوم(?: |$)"), !has("(?:^| )و?(?:ابحث|دور|اكتب|اشرح)(?: |$)") { return "go to the \(name) home page" }
            if has("^(?:ارجع|ارجعلي|رجعني|رجعنا)(?: (?:تاني|لي))*(?: (?:علي|الي|ل|صفحه|لصفحه))* \(site)$") { return "go to the \(name) home page" }
            if has("^(?:افتح|افتحلي|روح|ادخل)(?: (?:لي|علي))?(?: (?:موقع|صفحه))? \(site)(?: (?:تاني|مره|تانيه))*$") { return "open \(name)" }
        }

        let page = "(?: (?:تحت|لتحت|فوق|لفوق|شويه|كمان|بالصفحه|الصفحه|في|اكتر|تاني|خالص|لاخر|للاخر|اخر|لاول|للاول|اول))*"
        if has("^(?:انزل|نزل|نزلي|اسكرول|سكرول)\(page)$"), !has("فوق") { return has("اخر") ? "scroll to the bottom" : "scroll down" }
        if has("^(?:اطلع|طلع|طلعي|اسكرول|سكرول)\(page)$"), has("فوق|اول") { return has("اول|خالص") ? "scroll to the top" : "scroll up" }
        if has("^ا[طت]لا?ع? ?فو[قك]$") { return "scroll up" }
        if has("^(?:اعمل )?(?:ريفريش|رفرش|حدث|تحديث)(?: (?:الصفحه|للصفحه))?$") { return "refresh the page" }

        if let move = groups("^(?:حرك|ودي) (?:ال)?(?:ماوس|موس|موشر|مؤشر)((?: (?:شويه|حبه|كمان|ناحيه|علي|لل?|الي|ال))*) (?:ل|لل|ال)*(يمين|شمال|يسار|فوق|تحت)((?: (?:شويه|حبه|كمان))*)$", text) {
            let amount = (move[1] + move[3]).range(of: "شويه|حبه", options: .regularExpression) != nil ? "a little " : ""
            switch move[2] {
            case "يمين": return "move the mouse \(amount)to the right"
            case "فوق": return "move the mouse \(amount)up"
            case "تحت": return "move the mouse \(amount)down"
            default: return "move the mouse \(amount)to the left"
            }
        }
        return nil
    }

    /// “افتح تاني فيديو”, “شغل الفيديو التالت من اليمين”, “افتح الفيديو اللي في النص”.
    private static func item(_ text: String) -> String? {
        let words = "(?: (?:واللي|اللي|هو|وهو|ح?تاني|ثاني|واحد|من|علي|في|ناحيه|الناحيه|جهه|الجهه|اليمين|الشمال|اليسار|يمين|شمال|يسار|او|و|الصفحه|الشاشه|اليوتيوب|يوتيوب|قدامك|قدامي|عندك|هنا|فيديو|ده))*"
        var ordinal: String?, noun = "", rest = ""
        if let m = groups("^\(open) \(any(ordinals)) \(any(nouns))(\(words))$", text) {
            (ordinal, noun, rest) = (english(m[1], in: ordinals), m[2], m[3])
        } else if let m = groups("^\(open) ال\(any(nouns)) ال\(any(ordinals))(\(words))$", text) {
            (ordinal, noun, rest) = (english(m[2], in: ordinals), m[1], m[3])
        } else if let m = groups("^\(open) (?:ال)?\(any(nouns)) (?:اللي )?(?:في|ف) (?:ال)?(?:نص|منتصف|وسط)(\(words))$", text) {
            (ordinal, noun, rest) = ("middle", m[1], m[2])
        }
        guard let ordinal, var name = english(noun, in: nouns) else { return nil }
        if name == "item", rest.contains("فيديو") { name = "video" }
        let right = rest.contains("يمين"), left = rest.contains("شمال") || rest.contains("يسار")
        var side = ""
        // “From the right or the left” says that both are the same one.
        if ordinal != "middle", right != left {
            side = (rest.range(of: "(?:^| )من ", options: .regularExpression) != nil ? " from the " : " on the ") + (right ? "right" : "left")
        }
        return "open the \(ordinal) \(name)\(side)"
    }

    /// “هذا ليس فيديو. فتحت اول فيديو وكان اعلان. اقفل التاب”: what was wrong, then what to do.
    private static func correction(_ text: String, afterPick: Bool) -> String? {
        func has(_ pattern: String) -> Bool { text.range(of: "(?:^| )[وف]?(?:\(pattern))(?= |$)", options: .regularExpression) != nil }
        guard !has("ليه|ازاي|ابحث|دور|اكتب|اشرح|كل") else { return nil }
        let this = "ده|دا|دي|هذا|هذه|فتحت|فتحتلي|انت فتحت"
        let item = "(?:ال)?" + any(nouns)
        let isAd = has("(?:\(this)|كان|طلع)(?: \\S+){0,6} (?:ال)?اعلان")
        let wrong = has("(?:مش|ليس|ليست|مكانش|ماكانش)(?: هو| ده)?(?: (?:ال)?\(any(ordinals)))? \(item)") || has("\(item) (?:ال)?غلط|(?:ده|دي|دا) غلط|غلط")
        func number(_ lead: String) -> (ordinal: String, noun: String)? {
            if let m = groups("(?:^| )[وف]?(?:\(lead))(?: هو)? \(any(ordinals)) \(any(nouns))(?= |$)", text),
               let ordinal = english(m[1], in: ordinals), let noun = english(m[2], in: nouns) { return (ordinal, noun) }
            if let m = groups("(?:^| )[وف]?(?:\(lead))(?: هو)? ال\(any(nouns)) ال\(any(ordinals))(?= |$)", text),
               let ordinal = english(m[2], in: ordinals), let noun = english(m[1], in: nouns) { return (ordinal, noun) }
            return nil
        }
        let actual = number(this), asked = number(open)
        guard wrong || isAd || (actual != nil && asked != nil) else { return nil }
        let closes = has("\(close) \(tab)") || has("اقفلها|اقفله|اقفلو")
        guard wrong || isAd, closes || asked != nil || has("ارجع|ارجعلي|رجعني|رجعنا|ورجعتنا") || afterPick else {
            return actual == nil || asked == nil ? nil : "This is the \(actual!.ordinal) \(actual!.noun). Open the \(asked!.ordinal) \(asked!.noun)"
        }
        // “Close it and go back” asks for just that, not for another guess.
        if asked == nil, closes || !afterPick { return closes ? "close this tab" : nil }
        var parts: [String] = []
        if let actual { parts.append("This is the \(actual.ordinal) \(actual.noun)") }
        if wrong || actual == nil { parts.append("This is not the right \(actual?.noun ?? asked?.noun ?? "video")") }
        let todo = [closes ? "close this tab" : nil, asked.map { "open the \($0.ordinal) \($0.noun)" }].compactMap { $0 }.joined(separator: " and ")
        return (parts + (todo.isEmpty ? [] : ["So " + todo])).joined(separator: ". ")
    }

    // MARK: Unfinished commands

    /// “افتح” with nothing after it. Guessing led to a random click, so ask.
    static func missingTarget(_ raw: String) -> (arabic: String, english: String)? {
        let word = isArabic(raw) ? commandWords(raw) : raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " \t\n.,!?"))
        switch word {
        case "افتح", "افتحلي", "افتح تاني", "شغل", "open", "launch", "play": return ("أفتح إيه؟ قول اسم التطبيق أو الموقع أو رقم الفيديو.", "What should I open? Say the app, the site, or which video.")
        case "اقفل", "اغلق", "close": return ("أقفل إيه؟ التاب ولا النافذة؟", "What should I close, the tab or the window?")
        case "دوس", "اضغط", "دوس علي", "اضغط علي", "اختار", "click", "click on", "press", "tap": return ("أضغط على إيه؟ قول الاسم المكتوب عليه.", "What should I click? Say the words on it.")
        case "ابحث", "ابحث عن", "دور", "دور علي", "search", "search for": return ("أدور على إيه؟", "What should I search for?")
        case "اكتب", "type", "write": return ("أكتب إيه؟", "What should I type?")
        default: return nil
        }
    }
}
