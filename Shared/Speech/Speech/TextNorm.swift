import Foundation

/// Text to speakable words before stress and phonemes: numbers, dates, times, money, percent, a few symbols and
/// abbreviations, Russian and English. A port of a Python
/// textnorm.py (the shared check is its textnorm_golden_*.tsv files): change them together.
///
/// Russian words come with '+' before the stressed vowel: a '+' in the text wins over RUAccent, so numbers keep their
/// stress. A '+' of the text is a stress mark, never "плюс", except between digits (2+2). Cases beyond the nominative
/// (в 5 часов -> пяти) are not made, as espeak did not. The regular expressions are ICU's (NSRegularExpression), as
/// other ports use: Unicode \w, \d, \s and \b, as Python 3 has them.
enum TextNorm {
    // ---------------------------------------------------------------- Russian
    private static let RU_UNITS_M = ["н+оль", "од+ин", "дв+а", "тр+и", "ч+етыре", "п+ять", "ш+есть", "с+емь", "в+осемь", "д+евять"]
    private static let RU_UNITS_F = ["н+оль", "одн+а", "дв+е"] + RU_UNITS_M.dropFirst(3)
    private static let RU_TEENS = ["д+есять", "од+иннадцать", "двен+адцать", "трин+адцать", "чет+ырнадцать", "пятн+адцать",
                                   "шестн+адцать", "семн+адцать", "восемн+адцать", "девятн+адцать"]
    private static let RU_TENS = ["", "", "дв+адцать", "тр+идцать", "с+орок", "пятьдес+ят", "шестьдес+ят", "с+емьдесят",
                                  "в+осемьдесят", "девян+осто"]
    private static let RU_HUNDREDS = ["", "ст+о", "дв+ести", "тр+иста", "чет+ыреста", "пятьс+от", "шестьс+от", "семьс+от",
                                      "восемьс+от", "девятьс+от"]
    // forms for 1, 2-4, 5+ and whether the scale word is feminine
    private static let RU_SCALES: [([String], Bool)] = [(["т+ысяча", "т+ысячи", "т+ысяч"], true),
        (["милли+он", "милли+она", "милли+онов"], false), (["милли+ард", "милли+арда", "милли+ардов"], false),
        (["трилли+он", "трилли+она", "трилли+онов"], false)]
    /// 1000^5: from here a number is read digit by digit (Python's limit, also Long's safe range).
    private static let BIG: Int64 = 1_000_000_000_000_000

    /// 0: один рубль, 1: два рубля, 2: пять рублей.
    static func ruForm(_ number: Int64) -> Int {
        let n = abs(number)
        if n % 10 == 1 && n % 100 != 11 { return 0 }
        if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return 1 }
        return 2
    }

    private static func ruTriple(_ n: Int, _ feminine: Bool) -> [String] {
        var words: [String] = []
        let h = n / 100
        let rest = n % 100
        if h != 0 { words.append(RU_HUNDREDS[h]) }
        if (10...19).contains(rest) { words.append(RU_TEENS[rest - 10]) } else {
            if rest / 10 != 0 { words.append(RU_TENS[rest / 10]) }
            if rest % 10 != 0 { words.append((feminine ? RU_UNITS_F : RU_UNITS_M)[rest % 10]) }
        }
        return words
    }

    /// Digit by digit, leading zeros too (a fraction's "05").
    private static func digits(_ number: String, _ units: [String]) -> String {
        number.map { units[$0.wholeNumberValue ?? 0] }.joined(separator: " ")
    }

    /// A run of digits as a number (Kotlin's toLong; 0 for what is not one).
    static func long(_ text: String) -> Int64 { longOrNil(text) ?? 0 }

    static func longOrNil(_ text: String) -> Int64? {
        var n: Int64 = 0
        var negative = false
        var any = false
        for (i, c) in text.enumerated() {
            if i == 0 && c == "-" { negative = true; continue }
            guard let d = c.wholeNumberValue, d < 10 else { return nil }
            let (m, o1) = n.multipliedReportingOverflow(by: 10)
            let (s, o2) = m.addingReportingOverflow(Int64(d))
            if o1 || o2 { return nil }
            n = s
            any = true
        }
        return any ? (negative ? -n : n) : nil
    }

    /// The form (ruForm) of a run of digits of any length: its last two digits decide.
    private static func ruFormOf(_ number: String) -> Int { ruForm(long(String(number.suffix(2)))) }

    /// A run of digits as a number, or nil when it is beyond BIG (read digit by digit then).
    private static func big(_ number: String) -> Int64? {
        let trimmed = String(number.drop { $0 == "0" })
        return trimmed.count > 15 ? nil : long(trimmed.isEmpty ? "0" : trimmed)
    }

    static func ruCardinal(_ number: Int64, _ feminine: Bool = false) -> String {
        if number < 0 { return "м+инус " + ruCardinal(-number, feminine) }
        if number == 0 { return RU_UNITS_M[0] }
        if number >= BIG { return digits(String(number), RU_UNITS_M) }
        var n = number
        var words: [String] = []
        var scale = 0
        while n != 0 {
            let triple = Int(n % 1000)
            n /= 1000
            if triple != 0 {
                let part: [String]
                if scale == 0 { part = ruTriple(triple, feminine) }
                else if scale == 1 && triple == 1 { part = [RU_SCALES[0].0[0]] }  // т+ысяча, not одн+а т+ысяча
                else {
                    let (forms, fem) = RU_SCALES[scale - 1]
                    part = ruTriple(triple, fem) + [forms[ruForm(Int64(triple))]]
                }
                words = part + words
            }
            scale += 1
        }
        return words.joined(separator: " ")
    }

    private static func ruCardinal(_ number: String, _ feminine: Bool = false) -> String {
        big(number).map { ruCardinal($0, feminine) } ?? digits(String(number.drop { $0 == "0" }), RU_UNITS_M)
    }

    // ordinal stems (stem, kind): "h" hard (п+ятый), "s" stressed ending (втор+ой), "t" like тр+етий
    private static let RU_ORD_UNITS: [(String, String)?] = [nil, ("п+ерв", "h"), ("втор", "s"), ("тр+ет", "t"), ("четвёрт", "h"),
        ("п+ят", "h"), ("шест", "s"), ("седьм", "s"), ("восьм", "s"), ("дев+ят", "h")]
    private static let RU_ORD_TEENS: [(String, String)] = [("дес+ят", "h"), ("од+иннадцат", "h"), ("двен+адцат", "h"),
        ("трин+адцат", "h"), ("чет+ырнадцат", "h"), ("пятн+адцат", "h"), ("шестн+адцат", "h"), ("семн+адцат", "h"),
        ("восемн+адцат", "h"), ("девятн+адцат", "h")]
    private static let RU_ORD_TENS: [(String, String)?] = [nil, nil, ("двадц+ат", "h"), ("тридц+ат", "h"), ("сороков", "s"),
        ("пятидес+ят", "h"), ("шестидес+ят", "h"), ("семидес+ят", "h"), ("восьмидес+ят", "h"), ("девян+ост", "h")]
    private static let RU_ORD_HUNDREDS: [(String, String)?] = [nil, ("с+от", "h"), ("двухс+от", "h"), ("трёхс+от", "h"),
        ("четырёхс+от", "h"), ("пятис+от", "h"), ("шестис+от", "h"), ("семис+от", "h"), ("восьмис+от", "h"), ("девятис+от", "h")]
    private static let RU_GEN_PREFIX = ["", "", "двух", "трёх", "четырёх", "пяти", "шести", "семи", "восьми", "девяти"]
    private static let RU_ORD_SCALES = ["т+ысячн", "милли+онн", "милли+ардн", "трилли+онн"]
    // endings by the suffix after the hyphen: 2-й, 2-я, 2-е, 2-го, 2-му, 2-м, 2-х, 2-ю
    private static let RU_ENDINGS: [String: [String: String]] = [
        "h": ["й": "ый", "я": "ая", "е": "ое", "го": "ого", "му": "ому", "м": "ом", "х": "ых", "ю": "ую"],
        "s": ["й": "+ой", "я": "+ая", "е": "+ое", "го": "+ого", "му": "+ому", "м": "+ом", "х": "+ых", "ю": "+ую"],
        "t": ["й": "ий", "я": "ья", "е": "ье", "го": "ьего", "му": "ьему", "м": "ьем", "х": "ьих", "ю": "ью"],
    ]
    private static let RU_LONG_SUFFIX = ["ый": "й", "ой": "й", "ий": "й", "ая": "я", "ья": "я", "ое": "е",
        "ье": "е", "ого": "го", "его": "го", "ому": "му", "ему": "му", "ом": "м", "ем": "м", "ым": "м",
        "ых": "х", "их": "х", "ую": "ю", "ью": "ю"]

    /// 2, "го" -> втор+ого; 2026, "го" -> две т+ысячи двадц+ать шест+ого.
    static func ruOrdinal(_ n: Int64, _ suffix: String = "й") -> String {
        var ending = RU_LONG_SUFFIX[suffix] ?? suffix
        if RU_ENDINGS["h"]![ending] == nil { ending = "й" }
        if n <= 0 || n >= BIG { return ruCardinal(n) }
        if n % 1000 == 0 {  // 1000, 2000, 1000000: one compound word
            var scale = 0
            var k = n
            while k % 1000 == 0 && scale < RU_ORD_SCALES.count { k /= 1000; scale += 1 }
            let stem = RU_ORD_SCALES[scale - 1] + RU_ENDINGS["h"]![ending]!
            if k < 10 { return k > 1 ? RU_GEN_PREFIX[Int(k)] + stem : stem }
            return ruCardinal(k) + " " + stem
        }
        let rest = Int(n % 100)
        let stemKind: (String, String)
        let head: Int64
        if rest == 0 { stemKind = RU_ORD_HUNDREDS[Int((n / 100) % 10)]!; head = n - n % 1000 }
        else if (10...19).contains(rest) { stemKind = RU_ORD_TEENS[rest - 10]; head = n - Int64(rest) }
        else if rest % 10 == 0 { stemKind = RU_ORD_TENS[rest / 10]!; head = n - Int64(rest) }
        else { stemKind = RU_ORD_UNITS[rest % 10]!; head = n - Int64(rest % 10) }
        let word = stemKind.0 + RU_ENDINGS[stemKind.1]![ending]!
        return head != 0 ? ruCardinal(head) + " " + word : word
    }

    private static let RU_MONTHS = ["", "январ+я", "феврал+я", "м+арта", "апр+еля", "м+ая", "и+юня", "и+юля", "+августа",
                                    "сентябр+я", "октябр+я", "ноябр+я", "декабр+я"]
    private static let RU_MONEY = ["₽": ["р+убль", "рубл+я", "рубл+ей"], "$": ["д+оллар", "д+оллара", "д+олларов"],
                                   "€": ["+евро", "+евро", "+евро"], "%": ["проц+ент", "проц+ента", "проц+ентов"]]
    /// Money with a fraction of up to two digits is said in its small coins, as $1.05 in English: 1062,5 рубля ->
    /// т+ысяча шестьдес+ят дв+а рубл+я пятьдес+ят коп+еек; forms after 1, 2, 5 and whether the number is feminine.
    private static let RU_MONEY_CENTS: [String: ([String], Bool)] = ["₽": (["коп+ейка", "коп+ейки", "коп+еек"], true),
        "$": (["ц+ент", "ц+ента", "ц+ентов"], false), "€": (["ц+ент", "ц+ента", "ц+ентов"], false)]
    private static let RU_ABBREV: [(String, String)] = [("т.е.", "то +есть"), ("т.д.", "так д+алее"), ("т.п.", "том+у подобное"),
        ("т.к.", "так как"), ("др.", "друг+ие"), ("тыс.", "т+ысяч"), ("млн", "милли+онов"), ("млрд", "милли+ардов"),
        ("коп.", "коп+еек"), ("ул.", "+улица"), ("д.", "дом"), ("кв.", "кварт+ира"), ("обл.", "+область"), ("им.", "+имени"),
        ("см.", "смотр+и"), ("стр.", "стран+ица"), ("мин.", "мин+ут"), ("сек.", "сек+унд")]

    /// A unit after a number: its forms after 1, 2 and 5 (ruForm), and whether the number before it is feminine.
    private struct UnitForms {
        let one: String, two: String, five: String
        var feminine = false
        func form(_ i: Int) -> String { [one, two, five][i] }
    }

    private static let RU_UNITS: [(String, UnitForms)] = {
        var list: [(String, UnitForms)] = [
            ("м/с", UnitForms(one: "м+етр в сек+унду", two: "м+етра в сек+унду", five: "м+етров в сек+унду")),
            ("км/ч", UnitForms(one: "килом+етр в ч+ас", two: "килом+етра в ч+ас", five: "килом+етров в ч+ас")),
            ("мм", UnitForms(one: "миллим+етр", two: "миллим+етра", five: "миллим+етров")),
            ("см", UnitForms(one: "сантим+етр", two: "сантим+етра", five: "сантим+етров")),
            ("м", UnitForms(one: "м+етр", two: "м+етра", five: "м+етров")),
            ("км", UnitForms(one: "килом+етр", two: "килом+етра", five: "килом+етров")),
            ("мг", UnitForms(one: "миллигр+амм", two: "миллигр+амма", five: "миллигр+аммов")),
            ("кг", UnitForms(one: "килогр+амм", two: "килогр+амма", five: "килогр+аммов")),
            ("мл", UnitForms(one: "миллил+итр", two: "миллил+итра", five: "миллил+итров")),
            ("л", UnitForms(one: "л+итр", two: "л+итра", five: "л+итров")),
            ("мс", UnitForms(one: "миллисек+унда", two: "миллисек+унды", five: "миллисек+унд", feminine: true)),
            ("сек", UnitForms(one: "сек+унда", two: "сек+унды", five: "сек+унд", feminine: true)),
            ("мин", UnitForms(one: "мин+ута", two: "мин+уты", five: "мин+ут", feminine: true)),
            ("ч", UnitForms(one: "ч+ас", two: "час+а", five: "час+ов")),
            ("кб", UnitForms(one: "килоб+айт", two: "килоб+айта", five: "килоб+айт")),
            ("мб", UnitForms(one: "мегаб+айт", two: "мегаб+айта", five: "мегаб+айт")),
            ("гб", UnitForms(one: "гигаб+айт", two: "гигаб+айта", five: "гигаб+айт")),
            ("тб", UnitForms(one: "тераб+айт", two: "тераб+айта", five: "тераб+айт")),
            ("гц", UnitForms(one: "г+ерц", two: "г+ерца", five: "г+ерц")),
            ("кгц", UnitForms(one: "килог+ерц", two: "килог+ерца", five: "килог+ерц")),
            ("мгц", UnitForms(one: "мегаг+ерц", two: "мегаг+ерца", five: "мегаг+ерц")),
            ("ггц", UnitForms(one: "гигаг+ерц", two: "гигаг+ерца", five: "гигаг+ерц")),
            ("вт", UnitForms(one: "в+атт", two: "в+атта", five: "в+атт")),
            ("квт", UnitForms(one: "килов+атт", two: "килов+атта", five: "килов+атт")),
            ("°c", UnitForms(one: "гр+адус Ц+ельсия", two: "гр+адуса Ц+ельсия", five: "гр+адусов Ц+ельсия")),
            ("°", UnitForms(one: "гр+адус", two: "гр+адуса", five: "гр+адусов")),
            ("коп", UnitForms(one: "коп+ейка", two: "коп+ейки", five: "коп+еек", feminine: true)),
        ]
        let table = Dictionary(list, uniquingKeysWith: { a, _ in a })
        for (alias, key) in [("°с", "°c"), ("kb", "кб"), ("mb", "мб"), ("gb", "гб"), ("tb", "тб"), ("ghz", "ггц"), ("mhz", "мгц")] {
            list.append((alias, table[key]!))
        }
        return list
    }()
    private static let RU_UNIT_TABLE = Dictionary(RU_UNITS, uniquingKeysWith: { a, _ in a })

    /// A noun after a fractional number, in any form the answer gives it (1.5 часов, 2,5 дня) -> its genitive
    /// singular (after another fraction: ... дес+ятых ч+аса), its form after N,5 counted by 1 or 2 (полтор+а час+а,
    /// дв+а с полов+иной час+а - like дв+а час+а, where the stress of a few nouns moves) and by 5 (п+ять с
    /// полов+иной час+ов), and whether it is feminine.
    private static let RU_COUNTED = ["ч+аса": "час+а"]
    private static let RU_FRACTION_NOUNS: [String: UnitForms] = {
        var out: [String: UnitForms] = [:]
        let table: [(String, String, String, Bool)] = [
            ("час часа часов", "ч+аса", "час+ов", false), ("минута минуты минут минуту", "мин+уты", "мин+ут", true),
            ("секунда секунды секунд секунду", "сек+унды", "сек+унд", true), ("день дня дней", "дн+я", "дн+ей", false),
            ("неделя недели недель неделю", "нед+ели", "нед+ель", true), ("месяц месяца месяцев", "м+есяца", "м+есяцев", false),
            ("год года лет", "г+ода", "л+ет", false), ("километр километра километров", "килом+етра", "килом+етров", false),
            ("метр метра метров", "м+етра", "м+етров", false), ("сантиметр сантиметра сантиметров", "сантим+етра", "сантим+етров", false),
            ("литр литра литров", "л+итра", "л+итров", false), ("килограмм килограмма килограммов", "килогр+амма", "килогр+аммов", false),
            ("грамм грамма граммов", "гр+амма", "гр+аммов", false), ("тонна тонны тонн", "т+онны", "т+онн", true),
            ("градус градуса градусов", "гр+адуса", "гр+адусов", false), ("процент процента процентов", "проц+ента", "проц+ентов", false),
            ("тысяча тысячи тысяч", "т+ысячи", "т+ысяч", true), ("миллион миллиона миллионов", "милли+она", "милли+онов", false),
            ("миллиард миллиарда миллиардов", "милли+арда", "милли+ардов", false), ("раз раза", "р+аза", "р+аз", false),
        ]
        for (forms, sg, pl, fem) in table {
            for f in forms.split(separator: " ") { out[String(f)] = UnitForms(one: sg, two: RU_COUNTED[sg] ?? sg, five: pl, feminine: fem) }
        }
        return out
    }()

    /// N,5 as people say it before a noun: the words and which of the noun's forms (0, 1, 2: after 1, 2, 5) follows
    /// - 1,5 -> полтор+а (1), 2,5 -> дв+а с полов+иной (1), 5,5 -> п+ять с полов+иной (2); nil for another number.
    private static func ruAndHalf(_ num: String, _ feminine: Bool) -> (String, Int)? {
        let parts = splitOnce(String(num.drop { $0 == "-" }).replacingOccurrences(of: ",", with: "."), ".")
        guard let w = longOrNil(parts[0]) else { return nil }
        if parts.count < 2 || parts[1] != "5" || w == 0 { return nil }
        let neg = num.hasPrefix("-") ? "м+инус " : ""
        if w == 1 { return (neg + (feminine ? "полтор+ы" : "полтор+а"), 1) }
        return (neg + ruCardinal(w, feminine) + " с полов+иной", ruForm(w) == 2 ? 2 : 1)
    }

    /// Kotlin's split(separator, limit = 2).
    private static func splitOnce(_ text: String, _ separator: Character) -> [String] {
        guard let i = text.firstIndex(of: separator) else { return [text] }
        return [String(text[..<i]), String(text[text.index(after: i)...])]
    }

    private static func ruFractionNoun(_ m: ReMatch) -> String {
        guard let forms = RU_FRACTION_NOUNS[m.named("noun")!.lowercased()] else { return m.value }
        let num = m.named("num")!
        if let half = ruAndHalf(num, forms.feminine) { return "\(half.0) \(forms.form(half.1))" }
        return "\(num) \(forms.one)"
    }

    /// The nouns a whole number before them is feminine for (дв+е т+ысячи, одн+а нед+еля), in any form.
    private static let RU_FEMININE = Set(RU_FRACTION_NOUNS.filter { $0.value.feminine }.keys)
    private static let RU_NEXT_WORD = re(#"\s+([а-яё+]+)"#, true)
    private static let RU_SYMBOLS: [(String, String)] = [("&", " и "), ("@", " с+обака "), ("#", " решётка "), ("=", " равн+о "),
        ("№", " н+омер "), ("%", " проц+ентов "), ("°", " гр+адусов ")]

    static func ruDecimal(_ whole: String, _ frac: String) -> String {
        if frac.count > 3 { return ruCardinal(whole) + " запят+ая " + digits(frac, RU_UNITS_M) }
        let f = long(frac)
        let unit = [1: "дес+ят", 2: "с+от", 3: "т+ысячн"][frac.count]! + (ruForm(f) == 0 ? "ая" : "ых")
        let integer = ruFormOf(whole) == 0 ? "ц+елая" : "ц+елых"
        return "\(ruCardinal(whole, true)) \(integer) \(ruCardinal(f, true)) \(unit)"
    }

    private static func ruTime(_ m: ReMatch) -> String {
        let h = long(m.group(1))
        let mi = m.group(2)
        if mi == "00" { return ruCardinal(h) + " н+оль н+оль" }
        return ruCardinal(h) + " " + (mi.first == "0" ? "н+оль " + RU_UNITS_M[Int(long(mi))] : ruCardinal(long(mi)))
    }

    private static func ruDate(_ m: ReMatch) -> String {
        let d = Int(long(m.group(1)))
        let mo = Int(long(m.group(2)))
        let y = m.group(3)
        if !(1...31).contains(d) || !(1...12).contains(mo) { return m.value.replacingOccurrences(of: ".", with: " ") }
        let year = long(y) + (y.count == 2 ? 2000 : 0)
        // its case by the word before it, as a day before a month's name (03.12.2026, as the shared rules have it: Он родился 15.07.1990 ->
        // пятн+адцатого и+юля; the nominative was wrong Russian)
        let head = m.source.substring(to: m.range.location)
        let before = RU_WORD_BEFORE.firstMatch(in: head, range: NSRange(location: 0, length: (head as NSString).length))
            .map { (head as NSString).substring(with: $0.range(at: 1)).lowercased() }
        return "\(ruOrdinal(Int64(d), before.flatMap { RU_DAY_CASE[$0] } ?? "го")) \(RU_MONTHS[mo]) \(ruOrdinal(year, "го")) г+ода"
    }

    private static func ruMoney(_ num: String, _ unit: String) -> String {
        let u = unit.lowercased()
        let key = u.hasPrefix("р") ? "₽" : u
        guard let forms = RU_MONEY[key] else { return num + " " + unit }
        let wholeText = String(num.drop { $0 == "-" }.prefix { $0 != "," && $0 != "." })
        let parts = splitOnce(num.replacingOccurrences(of: ",", with: "."), ".")
        let frac = parts.count > 1 ? parts[1] : ""
        if let (coins, feminine) = RU_MONEY_CENTS[key], !frac.isEmpty, frac.count <= 2 {
            // 1062,5 рубля -> ... дв+а рубл+я пятьдес+ят коп+еек
            let whole = long(wholeText), c = long(frac.padding(toLength: 2, withPad: "0", startingAt: 0))
            var said = whole == 0 && c != 0 ? [] : [ruCardinal(whole) + " " + forms[ruForm(whole)]]
            if c != 0 { said.append(ruCardinal(c, feminine) + " " + coins[ruForm(c)]) }
            return (num.hasPrefix("-") ? "м+инус " : "") + said.joined(separator: " ")
        }
        if let (words, i) = ruAndHalf(num, false) { return "\(words) \(forms[i])" }
        let form = num.contains(",") || num.contains(".") ? forms[1] : forms[ruFormOf(wholeText)]
        return "\(num) \(form)"
    }

    /// 3 м/с -> тр+и м+етра в сек+унду; a masculine number stays digits for RU_NUM, a feminine one is said here.
    private static func ruUnit(_ m: ReMatch) -> String {
        let num = m.named("num")!
        guard let unit = RU_UNIT_TABLE[unitKey(m)] else { return m.value }
        let parts = splitOnce(String(num.drop { $0 == "-" }).replacingOccurrences(of: ",", with: "."), ".")
        let whole = parts[0]
        let frac = parts.count > 1 ? parts[1] : nil
        let noun = RU_FRACTION_NOUNS[unit.one.replacingOccurrences(of: "+", with: "")]  // 2,25 ч -> ... с+отых ч+аса, not час+а
        let form = frac != nil ? (noun?.one ?? unit.two) : [unit.one, unit.two, unit.five][ruFormOf(whole)]
        let neg = num.hasPrefix("-") ? "м+инус " : ""
        // 1,5 мин -> полтор+ы мин+уты, 1,5 ч -> полтор+а час+а
        if let (words, i) = ruAndHalf(num, unit.feminine) { return "\(words) \(unit.form(i))" }
        if !unit.feminine { return "\(num) \(form)" }
        let said = frac.map { ruDecimal(whole, $0) } ?? ruCardinal(whole, true)
        return neg + said + " " + form
    }

    private static func unitKey(_ m: ReMatch) -> String {
        String(String.UnicodeScalarView(m.named("unit")!.unicodeScalars.filter { !$0.properties.isWhitespace })).lowercased()
    }

    private static func ruNumber(_ m: ReMatch) -> String {
        let neg = m.named("sign") != nil ? "м+инус " : ""
        let whole = m.named("whole")!
        if let suffix = m.named("suffix") { return neg + (big(whole).map { ruOrdinal($0, suffix.lowercased()) } ?? ruCardinal(whole)) }
        if let frac = m.named("frac") { return neg + ruDecimal(whole, frac) }
        // a feminine noun after it: дв+е т+ысячи, одн+а мин+ута (owner 02.12: «162 тысячи», not «дв+а тысячи»)
        let end = m.range.location + m.range.length
        let after = RU_NEXT_WORD.firstMatch(in: m.source as String, options: .anchored, range: NSRange(location: end, length: m.source.length - end))
            .map { m.source.substring(with: $0.range(at: 1)).lowercased().replacingOccurrences(of: "+", with: "") }
        return neg + ruCardinal(whole, after.map(RU_FEMININE.contains) ?? false)
    }

    // ---------------------------------------------------------------- English
    private static let EN_UNITS = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
        "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let EN_TENS = ["", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]
    private static let EN_SCALES = ["thousand", "million", "billion", "trillion"]
    private static let EN_ORD = ["one": "first", "two": "second", "three": "third", "five": "fifth",
                                 "eight": "eighth", "nine": "ninth", "twelve": "twelfth"]
    private static let EN_MONEY = ["$": ["dollar", "dollars", "cent", "cents"], "€": ["euro", "euros", "cent", "cents"],
                                   "£": ["pound", "pounds", "penny", "pence"], "₽": ["ruble", "rubles", "kopeck", "kopecks"]]
    private static let EN_MONTHS = ["", "January", "February", "March", "April", "May", "June", "July", "August",
                                    "September", "October", "November", "December"]
    private static let EN_ABBREV: [(String, String)] = [("e.g.", "for example"), ("i.e.", "that is"), ("etc.", "et cetera"),
        ("vs.", "versus"), ("Dr.", "doctor"), ("Mr.", "mister"), ("Mrs.", "missus"), ("Ms.", "miz"), ("St.", "saint"),
        ("No.", "number"), ("approx.", "approximately")]
    /// A unit after a number: after 1, after any other.
    private static let EN_UNITS_OF: [(String, (String, String))] = [
        ("m/s", ("meter per second", "meters per second")), ("km/h", ("kilometer per hour", "kilometers per hour")),
        ("mph", ("mile per hour", "miles per hour")), ("mm", ("millimeter", "millimeters")),
        ("cm", ("centimeter", "centimeters")), ("km", ("kilometer", "kilometers")), ("mg", ("milligram", "milligrams")),
        ("kg", ("kilogram", "kilograms")), ("ml", ("milliliter", "milliliters")), ("ms", ("millisecond", "milliseconds")),
        ("sec", ("second", "seconds")), ("min", ("minute", "minutes")), ("kb", ("kilobyte", "kilobytes")),
        ("mb", ("megabyte", "megabytes")), ("gb", ("gigabyte", "gigabytes")), ("tb", ("terabyte", "terabytes")),
        ("hz", ("hertz", "hertz")), ("khz", ("kilohertz", "kilohertz")), ("mhz", ("megahertz", "megahertz")),
        ("ghz", ("gigahertz", "gigahertz")), ("kw", ("kilowatt", "kilowatts")),
        ("°c", ("degree Celsius", "degrees Celsius")), ("°f", ("degree Fahrenheit", "degrees Fahrenheit")),
        ("°", ("degree", "degrees"))]
    private static let EN_UNIT_TABLE = Dictionary(EN_UNITS_OF, uniquingKeysWith: { a, _ in a })
    private static let EN_SYMBOLS: [(String, String)] = [("&", " and "), ("@", " at "), ("#", " number "), ("=", " equals "),
        ("%", " percent "), ("°", " degrees "), ("№", " number ")]

    private static func enTriple(_ n: Int) -> [String] {
        var words: [String] = []
        let h = n / 100
        let rest = n % 100
        if h != 0 { words += [EN_UNITS[h], "hundred"] }
        if rest >= 20 { words.append(EN_TENS[rest / 10] + (rest % 10 != 0 ? " " + EN_UNITS[rest % 10] : "")) }
        else if rest != 0 { words.append(EN_UNITS[rest]) }
        return words
    }

    static func enCardinal(_ number: Int64) -> String {
        if number < 0 { return "minus " + enCardinal(-number) }
        if number == 0 { return "zero" }
        if number >= BIG { return digits(String(number), EN_UNITS) }
        var n = number
        var words: [String] = []
        var scale = 0
        while n != 0 {
            let triple = Int(n % 1000)
            n /= 1000
            if triple != 0 { words = enTriple(triple) + (scale != 0 ? [EN_SCALES[scale - 1]] : []) + words }
            scale += 1
        }
        return words.joined(separator: " ")
    }

    private static func enCardinal(_ number: String) -> String {
        big(number).map { enCardinal($0) } ?? digits(String(number.drop { $0 == "0" }), EN_UNITS)
    }

    static func enOrdinal(_ n: Int64) -> String {
        var words = enCardinal(n).components(separatedBy: " ")
        let last = words.removeLast()
        words.append(EN_ORD[last] ?? (last.hasSuffix("y") ? String(last.dropLast()) + "ieth" : last + "th"))
        return words.joined(separator: " ")
    }

    /// 1990 -> nineteen ninety, 2026 -> twenty twenty six, 2005 -> two thousand five, 1900 -> nineteen hundred.
    static func enYear(_ n: Int64) -> String {
        if (2000...2009).contains(n) || !(1100...2099).contains(n) { return enCardinal(n) }
        let hi = n / 100
        let lo = Int(n % 100)
        if lo == 0 { return enCardinal(hi) + " hundred" }
        return enCardinal(hi) + " " + (lo < 10 ? "oh " + EN_UNITS[lo] : enCardinal(Int64(lo)))
    }

    private static func enNumber(_ m: ReMatch) -> String {
        let neg = m.named("sign") != nil ? "minus " : ""
        let whole = m.named("whole")!
        let frac = m.named("frac")
        if m.named("suffix") != nil && frac == nil { return neg + (big(whole).map(enOrdinal) ?? enCardinal(whole)) }
        if let frac { return neg + enCardinal(whole) + " point " + digits(frac, EN_UNITS) }
        if whole.count == 4 && (1100...2099).contains(long(whole)) && neg.isEmpty { return enYear(long(whole)) }
        return neg + enCardinal(whole)
    }

    private static func enUnit(_ m: ReMatch) -> String {
        let num = m.named("num")!
        guard let (one, many) = EN_UNIT_TABLE[unitKey(m)] else { return m.value }
        return "\(num) \(String(num.drop { $0 == "-" }) == "1" ? one : many)"
    }

    private static func enMoney(_ m: ReMatch) -> String {
        let names = EN_MONEY[m.named("cur")!]!
        let wholeText = m.named("whole")!
        let whole = big(wholeText)
        let cents = m.named("cents").map { Int(long($0)) } ?? 0
        var out = enCardinal(wholeText) + " " + names[whole == 1 ? 0 : 1]
        if cents != 0 { out += " " + enCardinal(Int64(cents)) + " " + names[cents == 1 ? 2 : 3] }
        return out
    }

    private static func enTime(_ m: ReMatch) -> String {
        let h = long(m.group(1))
        let mi = m.group(2)
        if mi == "00" { return enCardinal(h) + " o'clock" }
        return enCardinal(h) + " " + (mi.first == "0" ? "oh " + EN_UNITS[Int(long(mi))] : enCardinal(long(mi)))
    }

    private static func enDate(_ m: ReMatch) -> String {
        let mo = Int(long(m.group(1)))
        let d = Int(long(m.group(2)))
        if !(1...12).contains(mo) || !(1...31).contains(d) { return m.value.replacingOccurrences(of: "/", with: " ") }
        return "\(EN_MONTHS[mo]) \(enOrdinal(Int64(d))) \(m.group(3))"
    }

    // ---------------------------------------------------------------- the text
    private static let URL_RE = re(#"\b(?:https?://|www\.)\S+"#, true)
    private static let EMAIL = re(#"\b[\w.-]+@[\w-]+(?:\.[\w-]+)+\b"#)
    private static let TIME = re(#"(?<![\d:])([01]?\d|2[0-3]):([0-5]\d)(?![\d:])"#)
    private static let PLUS = re(#"(?<=\d)\s?\+\s?(?=\d)"#)
    private static let RANGE = re(#"(?<=\d)\s?[-–—]\s?(?=\d)"#)
    private static let RU_DATE = re(#"(?<![\d.])(\d{1,2})\.(\d{1,2})\.(\d{4}|\d{2})(?!\d)(?!\.\d)"#)
    // a day before a month's name is an ordinal, its case by the word before it (owner 03.12.2026: «второго декабря»,
    // not «два декабря»; the month's stress is RUAccent's): 2 декабря -> втор+ого декабря; сегодня 2 декабря -> втор+ое; к 2 -> втор+ому; о 2 -> втор+ом;
    // на/по/за 2 -> втор+ое; a range 2–5 декабря and с 2 по 5 декабря -> со втор+ого по п+ятое; a year right after it
    // without «год» -> шест+ого г+ода
    private static let RU_MONTH_NAME = #"(?:январ|феврал|сентябр|октябр|ноябр|декабр)я|марта|апреля|мая|июня|июля|августа"#
    private static let RU_DAY_MONTH = re(#"(?<![\w.,:+-])(?:(?<pre>[а-яё]+)(?<sep>[ \t,—–]+))?(?<day>\d{1,2})"# +
        #"(?:\s*[-–—]\s*(?<day2>\d{1,2}))?(?<gap>\s+)(?<month>"# + RU_MONTH_NAME + #")(?![а-яё])"# +
        #"(?:(?<ygap>\s+)(?<year>\d{4})(?!\d)(?![.,]\d)(?!\s*г))?"#, true)
    private static let RU_DAY_FROM = re(#"(?<![а-яё])(?<pre>со?)\s+(?<day>\d{1,2})\s+по\s+(?=\d{1,2}\s+(?:"# + RU_MONTH_NAME + #")(?![а-яё]))"#, true)
    private static let RU_DAY_CASE: [String: String] = ["к": "му", "ко": "му", "о": "м", "об": "м", "обо": "м", "на": "е", "по": "е",
        "за": "е", "про": "е", "сегодня": "е", "завтра": "е", "вчера": "е", "послезавтра": "е", "позавчера": "е"]

    private static let RU_WORD_BEFORE = re(#"(?<![\w.,:+-])([а-яё]+)[ \t,—–]+$"#, true)

    /// с 2 -> со втор+ого, с 5 -> с п+ятого; С at the start of a sentence stays a capital.
    private static func ruFrom(_ day: Int64, _ pre: String = "") -> String {
        let said = ruOrdinal(day, "го")
        let word = said.hasPrefix("втор") ? "со" : "с"
        return (pre.first?.isUppercase == true ? word.capitalized : word) + " " + said
    }

    private static func ruDayMonth(_ m: ReMatch) -> String {
        let pre = m.named("pre") ?? "", sep = m.named("sep") ?? ""
        let day = long(m.named("day")!), month = m.named("month")!
        guard (1...31).contains(day) else { return m.value }
        var year = ""
        if let y = m.named("year") { year = m.named("ygap")! + ruOrdinal(long(y), "го") + " г+ода" }
        if let d2 = m.named("day2") {
            let to = long(d2)
            guard (1...31).contains(to) else { return m.value }
            // на 2–5 декабря -> на втор+ое — п+ятое декабря, not «на со втор+ого по»
            if let c = RU_DAY_CASE[pre.lowercased()] {
                return pre + sep + ruOrdinal(day, c) + " — " + ruOrdinal(to, c) + m.named("gap")! + month + year
            }
            let lead = ["с", "со", "от"].contains(pre.lowercased()) || pre.isEmpty ? "" : pre + sep
            return lead + ruFrom(day, lead.isEmpty ? pre : "") + " по " + ruOrdinal(to, "е") + m.named("gap")! + month + year
        }
        return pre + sep + ruOrdinal(day, RU_DAY_CASE[pre.lowercased()] ?? "го") + m.named("gap")! + month + year
    }

    /// The day-before-a-month checks (`--date-speech-test`): what failed, empty when all passed.
    static func dayMonthTest() -> [String] {
        let cases: [(String, String)] = [
            ("Остановка 2 декабря.", "Остановка \(ruOrdinal(2, "го")) декабря."),
            ("Сегодня 2 декабря", "Сегодня \(ruOrdinal(2, "е")) декабря"),
            ("Сегодня, 2 декабря, всё хорошо", "Сегодня, \(ruOrdinal(2, "е")) декабря, всё хорошо"),
            ("к 5 мая", "к \(ruOrdinal(5, "му")) мая"),
            ("о 3 марта", "о \(ruOrdinal(3, "м")) марта"),
            ("на 21 июня", "на \(ruOrdinal(21, "е")) июня"),
            ("с 2 по 5 декабря", "со \(ruOrdinal(2, "го")) по \(ruOrdinal(5, "е")) декабря"),
            ("2–5 декабря", "со \(ruOrdinal(2, "го")) по \(ruOrdinal(5, "е")) декабря"),
            ("1 января 2026", "\(ruOrdinal(1, "го")) января \(ruOrdinal(2026, "го")) г+ода"),
            ("С 2 по 5 декабря", "Со \(ruOrdinal(2, "го")) по \(ruOrdinal(5, "е")) декабря"),
            ("на 2–5 декабря", "на \(ruOrdinal(2, "е")) — \(ruOrdinal(5, "е")) декабря"),
            ("Отпуск 2–5 декабря", "Отпуск со \(ruOrdinal(2, "го")) по \(ruOrdinal(5, "е")) декабря"),
            ("Он родился 15.07.1990", "Он родился \(ruOrdinal(15, "го")) и+юля \(ruOrdinal(1990, "го")) г+ода"),
            ("сегодня 02.12.1998", "сегодня \(ruOrdinal(2, "е")) декабр+я \(ruOrdinal(1998, "го")) г+ода"),
            ("30 ноября 2026 года", "\(ruOrdinal(30, "го")) ноября \(ruOrdinal(2026, "го")) года"),
        ]
        var failed: [String] = []
        for (text, expected) in cases {
            let got = normalizeRu(text)
            if got != expected { failed.append("«\(text)»: got «\(got)», expected «\(expected)»") }
        }
        // not a date: a count stays a count
        for text in ["2 дома", "в 2 часа", "40 майских"] where normalizeRu(text).contains("+ого") || normalizeRu(text).contains("+ое") {
            failed.append("«\(text)» read as a date: «\(normalizeRu(text))»")
        }
        return failed
    }

    // 1812 году -> т+ысяча восемьс+от двен+адцатом г+оду: a year before год is an ordinal
    private static let RU_YEAR = re(#"(?<![\d,.-])(\d{1,4})(\s+)(г+?од(?:у|а|ом)?)(?![а-яё])"#, true)
    private static let RU_YEAR_ENDING = ["год": "й", "году": "м", "года": "го", "годом": "м"]
    private static let RU_GROUPED = re(#"(?<![\d,.])\d{1,3}(?:[ ]\d{3})+(?!\d)"#)
    private static let RU_MONEY_RE = re(#"(?<num>-?\d+(?:[,.]\d+)?)\s?(?<unit>%|₽|\$|€|рубл[а-яё]*|руб\.?)"# +
        #"|(?<cur>[$€₽])\s?(?<num2>\d+(?:[,.]\d+)?)"#, true)
    private static let RU_NUM = re(#"(?<sign>(?<![\w-])-)?(?<whole>\d+)(?:[,.](?<frac>\d+))?"# +
        #"(?:-(?<suffix>ого|его|ому|ему|ый|ой|ий|ая|ья|ое|ье|ом|ем|ым|ых|их|ую|ью|го|му|й|я|е|м|х|ю)(?![а-яё]))?"#, true)
    /// number, unit (the longest first), not inside a word; a dot after it goes when a lowercase word (5 мин. назад)
    /// or , ; : follows, else it may end the sentence (5 мин. Потом: case-sensitive although the unit is not). The
    /// keys are letters, / and °: nothing to escape.
    private static func units(_ keys: [String]) -> NSRegularExpression {
        re(#"(?<![\d,.])(?<num>-?\d+(?:[,.]\d+)?)\s?(?<unit>"# +
           longestFirst(keys).map { $0.replacingOccurrences(of: "°", with: #"°\s?"#) }.joined(separator: "|") +
           #")(?![\w/])(?:\.(?=(?-i:\s+[a-zа-яё])|[,;:]))?"#, true)
    }
    /// Kotlin's sortedByDescending { it.length }: stable, the length in UTF-16 units.
    static func longestFirst(_ keys: [String]) -> [String] {
        keys.enumerated().sorted { a, b in
            a.element.utf16.count != b.element.utf16.count ? a.element.utf16.count > b.element.utf16.count : a.offset < b.offset
        }.map(\.element)
    }
    private static let RU_UNIT = units(RU_UNITS.map(\.0))
    private static let RU_FRACTION_NOUN = re(#"(?<![\d,.])(?<num>-?\d+[,.]\d+)\s+(?<noun>"# +
        longestFirst(RU_FRACTION_NOUNS.keys.sorted()).joined(separator: "|") + #")(?![а-яё])"#, true)
    private static let EN_UNIT = units(EN_UNITS_OF.map(\.0))
    private static let SIGN_PLUS = re(#"(?<![\w+])\+(?=\d)"#)  // +25 °C: not 2+2 (PLUS) and not the stress mark
    private static let EN_DATE = re(#"(?<![\d/])(\d{1,2})/(\d{1,2})/(\d{4})(?![\d/])"#)
    private static let EN_GROUPED = re(#"(?<![\d.,])\d{1,3}(?:,\d{3})+(?![\d,]\d)"#)
    private static let EN_MONEY_RE = re(#"(?<cur>[$€£₽])\s?(?<whole>\d+)(?:\.(?<cents>\d{2}))?(?!\d)"#)
    private static let EN_NUM = re(#"(?<sign>(?<![\w-])-)?(?<whole>\d+)(?:\.(?<frac>\d+))?(?<suffix>st|nd|rd|th)?(?![a-z])"#, true)

    private static let RU_ABBREV_RES = abbrevs(RU_ABBREV, true)
    private static let EN_ABBREV_RES = abbrevs(EN_ABBREV, false)

    private static func abbrevs(_ table: [(String, String)], _ ignoreCase: Bool) -> [(NSRegularExpression, String)] {
        let values = Dictionary(table, uniquingKeysWith: { a, _ in a })
        return longestFirst(table.map(\.0)).map { k in
            (re(#"(?<![\w.])"# + NSRegularExpression.escapedPattern(for: k) + #"(?!\w)"#, ignoreCase), values[k]!)
        }
    }

    private static func abbrev(_ text: String, _ table: [(NSRegularExpression, String)]) -> String {
        var out = text
        for (pattern, value) in table { out = pattern.replace(out) { _ in value } }
        return out
    }

    private static func symbols(_ text: String, _ table: [(String, String)]) -> String {
        var out = text
        for (k, v) in table { out = out.replacingOccurrences(of: k, with: v, options: .literal) }
        return out
    }

    /// "часа" is stressed by whether it is counted: два, полтора, N с половиной час+а, and часа в три, часа два
    /// (about three) - but от ч+аса до двух, около ч+аса, четверть ч+аса; RUAccent errs on it (owner 22.11).
    private static let RU_HOUR = re(#"(?<![\p{L}\d_+])[Чч]аса(?![\p{L}\d_+])"#)
    private static let RU_HOUR_BEFORE = re(#"([\p{L}\d_+]+)\s+$"#)
    private static let RU_HOUR_AFTER = re(#"^\s+(?:(?:в|через|на)\s+)?([\p{L}\d_+]+)"#, true)
    private static let RU_HOUR_COUNTED: Set<String> = ["два", "три", "четыре", "полтора", "оба", "половиной"]

    private static func ruHour(_ m: ReMatch, _ t: String) -> String {
        let ns = t as NSString
        let before = RU_HOUR_BEFORE.first(ns.substring(to: m.range.location))?.group(1)
        let after = RU_HOUR_AFTER.first(ns.substring(from: NSMaxRange(m.range)))?.group(1)
        let b = before?.replacingOccurrences(of: "+", with: "").lowercased()
        let a = after?.replacingOccurrences(of: "+", with: "").lowercased()
        let counted = (b.map { RU_HOUR_COUNTED.contains($0) } ?? false) ||
            (a.map { RU_HOUR_COUNTED.contains($0) && $0 != "оба" && $0 != "половиной" } ?? false)
        let w = m.value
        return counted ? w.u16(0, 3) + "+" + w.u16(3) : w.u16(0, 1) + "+" + w.u16(1)
    }

    /// "связи" is связ+и only after в (в связи с этим); otherwise св+язи: на св+язи, о св+язи, нет св+язи; RUAccent
    /// gave на связ+и (owner 22.11).
    private static let RU_LINK = re(#"(?<![\p{L}\d_+])([Вв]\s+)?([Сс]вязи)(?![\p{L}\d_+])"#)

    private static func ruLink(_ m: ReMatch) -> String {
        let v = m.group(1)
        let w = m.group(2)
        return v + (!v.isEmpty ? w.u16(0, 4) + "+" + w.u16(4) : w.u16(0, 2) + "+" + w.u16(2))
    }

    /// Names and words RUAccent tiny stresses wrong in some cases (Р+устама, Р+устаму... - owner 23.11; ток+енов —
    /// owner 02.12): the "+" is fixed in every case form (noun endings below); a "+" written in the text keeps the word
    /// as is.
    private static let RU_NAMES = ["Руст+ам", "т+окен"]
    private static let RU_NAME_ENDINGS = "а|у|ом|е|ы|ов|ам|ами|ах"
    private static let RU_NAME = re(#"(?<![\p{L}\d_+])(?:"# + RU_NAMES.map { $0.replacingOccurrences(of: "+", with: "") }
        .joined(separator: "|") + ")(?:" + RU_NAME_ENDINGS + #")?(?![\p{L}\d_+])"#, true)
    private static let RU_NAME_STRESS: [(String, Int)] = RU_NAMES.map {
        ($0.replacingOccurrences(of: "+", with: "").lowercased(), ($0 as NSString).range(of: "+").location)
    }

    private static func ruName(_ m: ReMatch) -> String {
        let w = m.value
        guard let i = RU_NAME_STRESS.first(where: { w.lowercased().hasPrefix($0.0) })?.1 else { return w }
        return w.u16(0, i) + "+" + w.u16(i)
    }

    static func normalizeRu(_ text: String) -> String {
        var t = URL_RE.replace(text) { _ in " ссылка " }
        t = EMAIL.replace(t) { _ in " адрес п+очты " }
        t = RU_DATE.replace(t, ruDate)
        t = RU_DAY_FROM.replace(t) { m in ruFrom(long(m.named("day")!), m.named("pre")!) + " по " }
        t = RU_DAY_MONTH.replace(t, ruDayMonth)
        t = RU_YEAR.replace(t) { m in
            ruOrdinal(long(m.group(1)), RU_YEAR_ENDING[m.group(3).lowercased().replacingOccurrences(of: "+", with: "")] ?? "й") +
                m.group(2) + m.group(3)
        }
        t = TIME.replace(t, ruTime)
        t = RU_GROUPED.replace(t) { $0.value.replacingOccurrences(of: " ", with: "") }
        t = PLUS.replace(t) { _ in " плюс " }
        t = SIGN_PLUS.replace(t) { _ in "плюс " }
        t = RANGE.replace(t) { _ in " — " }
        t = RU_MONEY_RE.replace(t) { m in
            if let num = m.named("num") { return ruMoney(num, m.named("unit")!) }
            return ruMoney(m.named("num2")!, m.named("cur")!)
        }
        t = RU_UNIT.replace(t, ruUnit)
        t = RU_FRACTION_NOUN.replace(t, ruFractionNoun)
        t = abbrev(t, RU_ABBREV_RES)
        t = LATIN_DIGITS.replace(t) { _ in " " }
        t = RU_NUM.replace(t, ruNumber)
        let numbered = t
        t = RU_HOUR.replace(numbered) { ruHour($0, numbered) }
        t = RU_LINK.replace(t, ruLink)
        t = RU_NAME.replace(t, ruName)
        return symbols(t, RU_SYMBOLS)
    }

    static func normalizeEn(_ text: String) -> String {
        var t = URL_RE.replace(text) { _ in " link " }
        t = EMAIL.replace(t) { _ in " email address " }
        t = EN_DATE.replace(t, enDate)
        t = TIME.replace(t, enTime)
        t = EN_GROUPED.replace(t) { $0.value.replacingOccurrences(of: ",", with: "") }
        t = PLUS.replace(t) { _ in " plus " }
        t = SIGN_PLUS.replace(t) { _ in "plus " }
        t = RANGE.replace(t) { _ in " to " }
        t = EN_MONEY_RE.replace(t, enMoney)
        t = EN_UNIT.replace(t, enUnit)
        t = abbrev(t, EN_ABBREV_RES)
        t = LATIN_DIGITS.replace(t) { _ in " " }
        t = EN_NUM.replace(t, enNumber)
        return symbols(t, EN_SYMBOLS)
    }

    /// A sentence of the other language is normalized by that language's rules (as the Python
    /// reference does): a bilingual voice may be a Russian one, and "I have 3 apples." must say "three", not «тр+и»
    /// (owner 27.11.2026). A sentence is of the other language when it has letters of that script and none of the
    /// voice's own («Открой Telegram на 5 минут» stays Russian); a sentence without letters goes with the one before
    /// it, else the first known after it. Sentences end at . ! ? … before a space and at a line break; a text of one
    /// language is normalized whole, as before.
    static func normalize(_ text: String, _ lang: String) -> String {
        guard lang == "ru" || lang == "en" else { return text }
        // sentence, separator, sentence, … (Python's re.split with a capturing group)
        var parts: [String] = []
        var last = text.startIndex
        for m in SENTENCE_END.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            parts.append(String(text[last..<r.lowerBound]))
            parts.append(String(text[r]))
            last = r.upperBound
        }
        parts.append(String(text[last...]))
        let sentences = stride(from: 0, to: parts.count, by: 2).map { parts[$0] }
        let langs = sentences.map { sentenceLang($0, lang) }
        let known = langs.compactMap { $0 }
        if Set(known).count < 2 { return one(known.first ?? lang, text) }
        var filled: [String] = []
        for x in langs { filled.append(x ?? filled.last ?? known[0]) }
        var out = "", run = "", runLang = filled[0]
        for (i, sentence) in sentences.enumerated() {
            if filled[i] != runLang {
                out += one(runLang, run)
                run = ""
                runLang = filled[i]
            }
            run += sentence + (2 * i + 1 < parts.count ? parts[2 * i + 1] : "")
        }
        return out + one(runLang, run)
    }

    /// Latin letters glued to digits go apart after units (64GB stays a unit): 5G -> 5 G, H200 -> H 200, MP3 -> MP 3;
    /// the letters are then spelled (Spelling), the number said (owner 28.11.2026: "H200" was "Hдв+ести", its H lost).
    /// English ordinals stay whole (1st). The Python reference's _LATIN_DIGITS.
    private static let LATIN_DIGITS = re(#"(?<=[A-Za-z])(?=\d)|(?<=\d)(?=[A-Za-z])(?!(?:st|nd|rd|th)(?![A-Za-z]))"#)
    private static let SENTENCE_END = re("((?<=[.!?…])\\s+|\\s*\\n\\s*)")
    private static let SCRIPT = ["ru": re("[а-яё]", true), "en": re("[a-z]", true)]

    private static func one(_ lang: String, _ text: String) -> String { lang == "ru" ? normalizeRu(text) : normalizeEn(text) }

    private static func sentenceLang(_ sentence: String, _ lang: String) -> String? {
        let other = lang == "ru" ? "en" : "ru"
        func has(_ l: String) -> Bool {
            SCRIPT[l]!.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)) != nil
        }
        if has(lang) { return lang }
        return has(other) ? other : nil
    }
}

// ---------------------------------------------------------------- regular expressions as the Kotlin re()

/// A pattern with ICU's Unicode \w, \d, \s and \b (Python 3's); ignoreCase: Python's re.I (Unicode case too).
func re(_ pattern: String, _ ignoreCase: Bool = false) -> NSRegularExpression {
    // swiftlint:disable:next force_try
    try! NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
}

/// One match: its text, groups by number (Kotlin's groupValues: "" when a group took no part) or name (nil then).
struct ReMatch {
    let result: NSTextCheckingResult
    let source: NSString
    var range: NSRange { result.range }
    var value: String { source.substring(with: result.range) }
    func group(_ i: Int) -> String {
        let r = result.range(at: i)
        return r.location == NSNotFound ? "" : source.substring(with: r)
    }
    func named(_ name: String) -> String? {
        let r = result.range(withName: name)
        return r.location == NSNotFound ? nil : source.substring(with: r)
    }
}

extension NSRegularExpression {
    func all(_ text: String) -> [ReMatch] {
        let ns = text as NSString
        return matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ReMatch(result: $0, source: ns) }
    }

    func first(_ text: String) -> ReMatch? {
        let ns = text as NSString
        return firstMatch(in: text, range: NSRange(location: 0, length: ns.length)).map { ReMatch(result: $0, source: ns) }
    }

    func has(_ text: String) -> Bool { first(text) != nil }

    /// Kotlin's Regex.replace(input) { transform }: each match by what transform gives, taken literally.
    func replace(_ text: String, _ transform: (ReMatch) -> String) -> String {
        let ns = text as NSString
        let found = matches(in: text, range: NSRange(location: 0, length: ns.length))
        if found.isEmpty { return text }
        var out = ""
        var last = 0
        for r in found {
            out += ns.substring(with: NSRange(location: last, length: r.range.location - last))
            out += transform(ReMatch(result: r, source: ns))
            last = NSMaxRange(r.range)
        }
        return out + ns.substring(from: last)
    }
}

extension String {
    /// Kotlin's substring(from, to): UTF-16 offsets.
    func u16(_ from: Int, _ to: Int? = nil) -> String {
        let ns = self as NSString
        let end = min(to ?? ns.length, ns.length)
        return from >= end ? "" : ns.substring(with: NSRange(location: from, length: end - from))
    }
}
