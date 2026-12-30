#if os(macOS)
import CoreGraphics
import Foundation

// MARK: - Free-form drawing in paint apps
//
// "Draw a ship" is a picture, not a desktop action. A small local quant that has to emit every
// part in screen coordinates loses the picture: car bodies come out square and wheels float.
// The same model draws the same subject well as a small SVG in its own 200×200 box. So the
// request is split here: Swift reads what to draw and where, the model only draws the subject,
// and Swift scales the picture without distortion and puts it in free space on the canvas.

/// Arabic words for drawing and clearing, with the endings people say ("وترسم", "ارسملي") and the
/// spellings speech recognition produces for them ("ارسيم", "تمسع").
enum PaintWords {
    static let draw = #"(?<!\p{L})(?<!لا )(?<!ما )[وف]?(?:[اأإآ]رسي?م|[تن]رسم)(?:\s*ل[يى]|ي)?(?!\p{L})"#
    private static let clear = #"(?<!\p{L})(?<!لا )(?<!ما )[وف]?(?:[اأإآتن]مس[حع]|[تن]?نظف|[تن]?فض[يى])(?:\s*ل[يى]|ي)?\s+(?:كل\s+)?(?:ال(?:شاش[ةه]|شيش|لوح[ةه]|صفح[ةه]|رسم[ةه]?|رسومات|كل)|كل\s*(?:حاج[ةه]|ش[يئ]ء?))(?!\p{L})"#

    static func asksToDraw(_ text: String) -> Bool {
        text.contains("ارسم") || matches(text, #"(?i)\b(?:draw|drawing|sketch|paint)\b"#) || matches(text, draw)
    }

    static func asksToClear(_ text: String) -> Bool { matches(text, clear) }

    /// The whole request is to clear the canvas. "امسحشر" is how a quick "امسح الشاشة" was once heard.
    static func onlyClears(_ text: String) -> Bool {
        matches(text, #"^(?:(?:ممكن|عا[يو]زك|لو سمحت|من فضلك)[،,\s]+)*"# + clear + #"(?:[،,\s]+(?:كلها|كله|خالص|تاني|دلوقتي|لو سمحت|من فضلك))*$"#)
            || matches(text, #"^[اأإ]مسحش\p{L}{0,2}$"#)
    }
}

/// What to draw and where, read from a request such as "Please draw a car on the top".
struct PaintDrawingRequest: Equatable {
    enum Side: Equatable { case beside, left, right, above, below }
    enum Placement: Equatable {
        case automatic
        /// -1 left/top, 0 middle, 1 right/bottom. `nil` leaves that axis free.
        case region(horizontal: Int?, vertical: Int?)
        case relative(Side, to: String)
    }

    let subject: String
    let placement: Placement
    let small: Bool
    /// The transcribed word, when speech recognition heard a similar-sounding one.
    let heardAs: String?
    /// Parts the person asked for by name, as in "and don't forget the head and the tail".
    var details: String? = nil

    /// Returns nil for anything other than one new standalone picture: edits to an existing
    /// drawing, tool changes and requests with a further step stay with the agent loop.
    static func parse(_ goal: String, fromSpeech: Bool = false, drawn: [String] = []) -> PaintDrawingRequest? {
        guard goal.count <= 400, !AgentPromptBuilder.isQuestionGoal(goal), !matches(goal, #"^(?:هل|ليه|لماذا|[إا]زاي|كيف|[إا]يه|مين)\s"#) else { return nil }
        var text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        let verb = #"(?i)(?:\b(?:draw|drawing|sketch|illustrate)\b(?:\s+me\b)?|^(?:(?:please|okay|ok|now|so|and|can you|could you)[,\s]+)*paint\b(?:\s+me\b)?|"# + PaintWords.draw + #")\s+"#
        guard let found = text.range(of: verb, options: .regularExpression) else { return nil }
        text = String(text[found.upperBound...])

        let furtherSteps = #"(?i)\b(?:then|save|export|click|select|erase|delete|remove|undo|tool|pencil|brush|eraser)\b|(?<!\p{L})(?:ثم|احفظ|امسح|احذف)(?!\p{L})"#
        // "Don't forget the head" names parts of this picture. It is not part of the subject.
        var details: String?
        let reminder = #"(?i)[,،.!;\s]+(?:(?:and|but|also|please)[,\s]+)*(?:(?:don['’]?t|do\s+not|never)\s+forget|make\s+sure\s+(?:that\s+)?(?:it\s+has|you\s+(?:draw|add|include)|to\s+(?:draw|add|include)))(?:\s+(?:to\s+(?:draw|add|include)|about))?\s+|[,،.!\s]+[وف]?(?:لا\s+ت|ما\s*ت|مت)نس(?:اش|[ىي]ش?)\s+"#
        if let found = text.range(of: reminder, options: .regularExpression) {
            let named = String(text[found.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t,،;.!?؟"))
            // "Don't forget to save it" is a further step.
            guard !matches(named, #"(?i)^to\b|[.!?؟]"#), !matches(named, furtherSteps) else { return nil }
            if named.contains(where: \.isLetter) { details = String(named.prefix(120)) }
            text = String(text[..<found.lowerBound])
        }

        // Only the drawing sentence matters. A second instruction belongs to the agent loop.
        let sentences = text.components(separatedBy: CharacterSet(charactersIn: ".!?؟"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard let first = sentences.first else { return nil }
        let chatter = #"(?i)^(?:please|thank you|thanks|okay|ok|now|شكرا|من فضلك|لو سمحت|تمام)$"#
        guard sentences.dropFirst().allSatisfy({ matches($0, chatter) }) else { return nil }
        text = first

        let fillers = #"(?i)[,،\s]+(?:please|now|again|too|as well|also|for me|thanks|thank you|(?:in|on|using|with)\s+(?:the\s+|this\s+)?(?:its\s*paint|paint|canvas|screen|page)|من فضلك|لو سمحت|كمان|دلوقتي|بس|(?:مر[ةه]\s+)?(?:تاني[ةه]?|[أا]خرى)|من\s+(?:ال)?[أا]ول(?:\s+و\s*جديد)?|من\s+جديد|(?:على|في)\s+(?:الشاش[ةه]|اللوح[ةه]|الصفح[ةه]))$"#
        strip(fillers, from: &text)

        let refersToExisting = #"(?i)^(?:it|that|this|them|these|those|on|in|inside|over|around|under|from|to|with|a line|lines?|an edge|another one|the same|the rest|the missing|again)\b"#
        guard !matches(text, furtherSteps), !matches(text, refersToExisting) else { return nil }

        var placement = Placement.automatic
        if let region = leadingArabicRegion(in: text) {
            placement = .region(horizontal: region.horizontal, vertical: region.vertical)
            text = region.rest
        } else if matches(text, #"^(?:على|عل[يى]ه[ا]?|في|فيه[ا]?|فوق|تحت|جنب|جوا|بين)(?!\p{L})"#) {
            return nil // "ارسم على البيت قبعة" adds to a finished drawing.
        } else if let relation = relation(in: text, drawn: drawn) {
            placement = .relative(relation.side, to: relation.target)
            text = relation.rest
        } else if let region = region(in: text) {
            placement = .region(horizontal: region.horizontal, vertical: region.vertical)
            text = region.rest
        }
        strip(fillers, from: &text)

        // "a hat on it" or "a door on the house" adds to a finished drawing instead.
        guard !matches(text, #"(?i)\b(?:it|them)$"#) else { return nil }
        for name in drawn where matches(text, #"(?i)\b(?:on|to|inside|in|for|of)\s+(?:the|that|this)\s+"# + NSRegularExpression.escapedPattern(for: noun(name)) + #"$"#) {
            return nil
        }

        var heardAs: String?
        // Whisper often writes "ship" as "shape". Nobody asks for just any shape by voice.
        if fromSpeech, matches(text, #"(?i)^(?:(?:a|an|the|one)\s+)?shape$"#) {
            heardAs = "shape"
            text = "a ship"
        }
        let subject = String(text.trimmingCharacters(in: CharacterSet(charactersIn: " \t,،;:\"“”")).prefix(160))
        guard subject.contains(where: \.isLetter) else { return nil }
        return PaintDrawingRequest(subject: subject, placement: placement,
                                   small: matches(subject, #"(?i)\b(?:small|tiny|little|mini)\b|صغير"#), heardAs: heardAs, details: details)
    }

    /// The model sees only the subject, never the position or earlier drawings, and no example
    /// picture: a small quant copies an example whenever the request is unclear.
    func prompt(for model: String = "") -> String {
        // Only for animals: a fixed hint leaks into other subjects (a dog once grew wheels).
        let animal = matches(subject, #"(?i)\b(?:dog|puppy|cat|kitten|horse|pony|donkey|cow|bull|sheep|goat|lion|tiger|elephant|camel|deer|wolf|fox|bear|pig|zebra|giraffe)s?\b|كلب|قطة|قطه|حصان|حمار|بقرة|خروف|أسد|اسد|نمر|فيل|جمل"#)
        // Only for a person alone, so "a boy on a bike" keeps its own pose.
        let person = subject.split(whereSeparator: \.isWhitespace).count <= 3
            && matches(subject, #"(?i)\b(?:boy|girl|man|woman|child|kid|person)$|(?<!\p{L})(?:ولد|بنت|طفل[ةه]?|راجل|رجل|شخص|صبي|فتا[ةه])(?!\p{L})"#)
        let hint = animal ? " Side view: an ellipse for the body, a circle for the head overlapping one end of it, ears, an eye, four straight legs under the body and a tail at the other end."
            : person ? " Standing, front view: a round head with hair, two eyes and a smile, a neck, a clothed body, two arms, two legs and shoes." : ""
        let named = details.map { " It must show: \($0)." } ?? ""
        if model.hasPrefix("gemma") { return gemmaPrompt(hint: hint, named: named) }
        return """
        Draw this as a simple black outline picture: \(subject)
        Use viewBox="0 0 200 200" and 5-14 elements from path, circle, ellipse, rect, line, polygon. Show exactly this subject in its most typical view with correct proportions, and make the parts touch where they should.\(hint)\(named)
        \(Self.geometryOnly)
        """
    }

    private static let geometryOnly = "Write geometry attributes only, such as d, cx, cy, r, rx, ry, x, y, width, height or points. No fill, stroke, style, id, text or transform. Integer coordinates."

    /// Gemma 4 E4B takes "simple outline" literally and closes the picture after one shape: a car
    /// was a trapezoid and a butterfly a heart. Naming each part in a comment keeps it going, and
    /// plain shapes suit it better than freehand curves.
    private func gemmaPrompt(hint: String, named: String) -> String {
        """
        Draw this as a black outline picture: \(subject)
        Use viewBox="0 0 200 200" and fill most of it. Use 7-12 separate elements, one for each visible part, in its most typical view with correct proportions. Before each element, name the part in a comment, like <!-- part -->. Start with the largest part, then the parts that make the subject recognizable, then a few small details. Use circle or ellipse for round parts and rect or polygon for straight parts. Use path only for a simple curve. Each part must touch the part it belongs to.\(hint.isEmpty ? gemmaLayout : hint)\(named)
        \(Self.geometryOnly)
        """
    }

    /// Where the parts of a common subject go. Only for the subject alone, so that "a bird in a
    /// tree" keeps its own composition.
    private var gemmaLayout: String {
        let alone = subject.lowercased().components(separatedBy: " with ").first ?? subject
        guard alone.split(whereSeparator: \.isWhitespace).count <= 4 else { return "" }
        let layouts: [(String, String)] = [
            (#"\b(?:butterfly|moth)$|(?<!\p{L})فراش[ةه](?!\p{L})"#,
             "Seen from above, mirrored around x=100: a slim upright ellipse for the body at the center, a round head on top of it, two antennae from the head, two large ellipses for the upper wings and two smaller ones for the lower wings, each touching the body."),
            (#"\b(?:flower|rose|daisy|sunflower)$|(?<!\p{L})(?:ورد[ةه]|زهر[ةه])(?!\p{L})"#,
             "A small circle for the center, six round petals of the same size evenly around it and touching it, a long straight stem below the petals and a leaf on each side of the stem."),
            (#"\b(?:car|taxi)$|(?<!\p{L})(?:سيار[ةه]|عربي[ةه])(?!\p{L})"#,
             "Side view: a long low rect for the body, a polygon for the cabin on the middle of the body, narrower at its top, two windows inside the cabin, two equal wheels at the bottom edge of the body, a door line and a small headlight."),
            (#"\b(?:ship|boat|sailboat)$|(?<!\p{L})(?:سفين[ةه]|مركب|قارب)(?!\p{L})"#,
             "Side view: a wide hull as a polygon that is wider at the top than at the bottom, a tall straight mast standing on the hull, a large triangular sail on each side of the mast, a small flag on top, two round portholes in the hull and a water line under it."),
            (#"\btree$|(?<!\p{L})شجر[ةه](?!\p{L})"#,
             "A straight trunk at the bottom center, one large circle for the crown on top of it, a smaller overlapping circle on each side of the crown, two short branches and a ground line."),
            (#"\bfish$|(?<!\p{L})سمك[ةه](?!\p{L})"#,
             "Side view: one large ellipse for the body, a triangle for the tail fin touching one end of it, a small eye near the other end, a mouth, a fin on top, a fin below and a curved gill line."),
            (#"\bbird$|(?<!\p{L})(?:عصفور[ةه]?|طائر|طير)(?!\p{L})"#,
             "Side view facing right: an ellipse for the body, a smaller round head overlapping its upper right, a pointed triangle beak on the head, an eye, a wing ellipse inside the body, a tail polygon touching the left end of the body and two thin legs.")
        ]
        return layouts.first { matches(alone, $0.0) }.map { " " + $0.1 } ?? ""
    }

    var summary: String {
        var line = "Drew \(subject)."
        if let heardAs { line += " I heard “\(heardAs)” and took it as “ship”." }
        if matches(subject, #"(?i)\b(?:red|blue|green|yellow|orange|purple|pink|brown|gr[ae]y|white|colou?red|colou?rful)\b"#) {
            line += " It is an outline in the current color."
        }
        return line
    }

    // MARK: Position words

    private static func region(in text: String) -> (horizontal: Int?, vertical: Int?, rest: String)? {
        let place = #"(?:top|bottom|upper|lower|left|right|middle|center|centre)"#
        let pattern = #"(?i)[,\s]+(?:on|in|at|to|near|from)\s+(?:the\s+)?((?:"# + place + #")(?:[\s-]+(?:"# + place + #"))?)(?:\s+(?:hand\s+)?(?:corner|side|part|half|area|edge))?(?:\s+of\s+(?:(?:the\s+)?(?:screen|canvas|page|window|drawing)|this|that|it))?$"#
        guard let hit = capture(pattern, in: text) ?? capture(#"[،,\s]+"# + arabicPlace + "$", in: text) else { return nil }
        let axes = axes(hit.group.lowercased())
        return (axes.horizontal, axes.vertical, hit.rest)
    }

    /// "في الناحية اليمين", "على اليمين", "ناحية الشمال", "في أعلى يمين الشاشة" or "تحت على اليسار".
    private static let arabicPlace: String = {
        let word = #"(?:ال)?(?:[أا]على|فوق|[أا]سفل|تحت|يمين|يمنى|يسار|يسرى|شمال|وسط|نص|منتصف)"#
        let side = #"(?:ال)?(?:ناحي[ةه]|جه[ةه]|جانب|جزء|ركن|زاوي[ةه])"#
        let lead = #"(?:(?:على|علي|في|فى)\s+(?:"# + side + #"\s+)?|"# + side + #"\s+|(?=(?:فوق|تحت)(?!\p{L})))"#
        return lead + "(" + word + #"(?:\s+(?:(?:على|علي|في|فى)\s+)?"# + word + #")?)(?!\p{L})(?:\s+(?:من\s+)?(?:الشاش[ةه]|الصفح[ةه]|اللوح[ةه]|الرسم[ةه]?))?"#
    }()

    /// "ارسم على اليمين ولد" names the place first.
    private static func leadingArabicRegion(in text: String) -> (horizontal: Int?, vertical: Int?, rest: String)? {
        guard let place = text.range(of: "^" + arabicPlace + #"[،,\s]+"#, options: .regularExpression) else { return nil }
        let axes = axes(String(text[place]))
        return (axes.horizontal, axes.vertical, String(text[place.upperBound...]))
    }

    private static func axes(_ words: String) -> (horizontal: Int?, vertical: Int?) {
        func has(_ options: String...) -> Bool { options.contains { words.contains($0) } }
        let left = has("left", "يسار", "يسرى", "شمال"), right = has("right", "يمين", "يمنى")
        let top = has("top", "upper", "أعلى", "اعلى", "فوق"), bottom = has("bottom", "lower", "أسفل", "اسفل", "تحت")
        let middle = has("middle", "cent", "وسط", "نص", "منتصف")
        return (left ? -1 : right ? 1 : middle ? 0 : nil, top ? -1 : bottom ? 1 : middle ? 0 : nil)
    }

    /// Only "it" or something already drawn counts, so "a house by the sea" stays one picture.
    private static func relation(in text: String, drawn: [String]) -> (side: Side, target: String, rest: String)? {
        guard let last = drawn.last else { return nil }
        let words: [(String, Side)] = [
            (#"(?:(?:to|on|at)\s+)?(?:the\s+)?left\s+(?:side\s+)?of"#, .left), (#"(?:(?:to|on|at)\s+)?(?:the\s+)?right\s+(?:side\s+)?of"#, .right),
            (#"beside|besides|next\s+to|near|by|close\s+to"#, .beside),
            (#"above|over|on\s+top\s+of"#, .above), (#"under|below|beneath|underneath"#, .below),
            (#"جنب|بجانب|جمب"#, .beside), (#"فوق"#, .above), (#"تحت"#, .below)
        ]
        for (pattern, side) in words {
            guard let hit = capture(#"(?i)[,\s]+(?:"# + pattern + #")\s*((?:it|that|this|them|ه|ها|(?:the|that|this|my)\s+[\p{L} ]+))$"#, in: text) else { continue }
            let target = hit.group.lowercased()
            if ["it", "that", "this", "them", "ه", "ها"].contains(target) { return (side, last, hit.rest) }
            if let match = drawn.last(where: { noun($0) == noun(target) }) { return (side, match, hit.rest) }
        }
        return nil
    }

    /// "a big red car" and "the car" both name the car.
    static func noun(_ subject: String) -> String {
        subject.lowercased().components(separatedBy: " with ").first?
            .split(whereSeparator: \.isWhitespace).last.map(String.init) ?? ""
    }

    private static func capture(_ pattern: String, in text: String) -> (group: String, rest: String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(match.range, in: text), let group = Range(match.range(at: 1), in: text) else { return nil }
        let rest = String(text[..<whole.lowerBound])
        return rest.contains(where: \.isLetter) ? (String(text[group]), rest) : nil
    }

    private static func strip(_ pattern: String, from text: inout String) {
        while let range = text.range(of: pattern, options: .regularExpression), !range.isEmpty {
            text.removeSubrange(range)
        }
    }
}

private func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
}

/// A picture in the model's own coordinates, kept as exact outlines until it is placed.
struct PaintDrawing {
    let outlines: [[CGPoint]]
    let bounds: CGRect

    /// Reads a complete or cut-off `<svg>` reply. Elements after the cut-off are dropped.
    init?(svg reply: String) {
        guard let start = reply.range(of: "<svg", options: .caseInsensitive) else { return nil }
        let outlines = SVGPathTessellator.outlines(inSVG: String(reply[start.lowerBound...]))
            .map { $0.map { CGPoint(x: $0.0, y: $0.1) } }
            .filter { $0.count >= 2 && $0.allSatisfy { abs($0.x) < 100_000 && abs($0.y) < 100_000 } }
        let points = outlines.flatMap { $0 }
        guard let x0 = points.map(\.x).min(), let x1 = points.map(\.x).max(),
              let y0 = points.map(\.y).min(), let y1 = points.map(\.y).max(),
              max(x1 - x0, y1 - y0) >= 4 else { return nil }
        self.outlines = Array(outlines.prefix(80))
        bounds = CGRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0))
    }

    /// Fills `box` (canvas 0–1000 units, already in the picture's proportions) with the picture.
    func shapes(in box: CGRect) -> [CanvasShape] {
        outlines.map { outline in
            let points = outline.map {
                CanvasPoint(x: Int((box.minX + ($0.x - bounds.minX) / bounds.width * box.width).rounded()),
                            y: Int((box.minY + ($0.y - bounds.minY) / bounds.height * box.height).rounded()))
            }
            let xs = points.map(\.x), ys = points.map(\.y)
            return CanvasShape(kind: "outline", x: xs.min() ?? 0, y: ys.min() ?? 0,
                               width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0),
                               points: points)
        }
    }
}

/// Chooses where a new picture goes: as large as fits in blank space, near the requested place.
struct PaintLayout {
    /// Canvas width divided by its height, in pixels. Canvas units are 0–1000 on both axes.
    let aspect: CGFloat
    /// Existing ink, in canvas units.
    let ink: [CGPoint]

    func box(for size: CGSize, placement: PaintDrawingRequest.Placement, small: Bool = false,
             reference: CGRect? = nil) -> CGRect {
        let shape = size.width / size.height / max(0.1, aspect)
        let edge: CGFloat = 25
        var area = CGRect(x: edge, y: edge, width: 1000 - 2 * edge, height: 1000 - 2 * edge)
        var target = CGPoint(x: 500, y: 500)
        switch placement {
        case .automatic: break
        case .region(let horizontal, let vertical):
            if let horizontal {
                area.origin.x = [25, 200, 475][horizontal + 1]; area.size.width = horizontal == 0 ? 600 : 500
                target.x = [area.minX, 500, area.maxX][horizontal + 1]
            }
            if let vertical {
                area.origin.y = [25, 200, 475][vertical + 1]; area.size.height = vertical == 0 ? 600 : 500
                target.y = [area.minY, 500, area.maxY][vertical + 1]
            }
        case .relative(let side, _):
            guard let reference else { break }
            target = CGPoint(x: reference.midX, y: reference.midY)
            let gap: CGFloat = 12
            let left = CGRect(x: edge, y: edge, width: max(0, reference.minX - gap - edge), height: 1000 - 2 * edge)
            let right = CGRect(x: reference.maxX + gap, y: edge, width: max(0, 1000 - edge - reference.maxX - gap), height: 1000 - 2 * edge)
            let candidate: CGRect
            switch side {
            case .left: candidate = left
            case .right: candidate = right
            case .beside: candidate = right.width >= left.width ? right : left
            case .above: candidate = CGRect(x: edge, y: edge, width: 1000 - 2 * edge, height: max(0, reference.minY - gap - edge))
            case .below: candidate = CGRect(x: edge, y: reference.maxY + gap, width: 1000 - 2 * edge, height: max(0, 1000 - edge - reference.maxY - gap))
            }
            // Too little room on that side. Take the nearest free space instead.
            if candidate.width >= 100, candidate.height >= 100 { area = candidate }
        }

        let largest: CGFloat = ink.isEmpty && placement == .automatic ? 720 : 480
        let factor: CGFloat = small ? 0.5 : 1
        func fitted(_ limit: CGFloat, in area: CGRect) -> CGSize {
            let side = limit * factor
            let height = min(side, area.height, side / shape, area.width / shape)
            return CGSize(width: height * shape, height: height)
        }
        func best(_ size: CGSize, in area: CGRect) -> (box: CGRect, covered: Int) {
            var result = (box: CGRect(origin: area.origin, size: size), covered: Int.max, distance: CGFloat.infinity)
            let steps = 16
            for row in 0...steps {
                for column in 0...steps {
                    let box = CGRect(x: area.minX + (area.width - size.width) * CGFloat(column) / CGFloat(steps),
                                     y: area.minY + (area.height - size.height) * CGFloat(row) / CGFloat(steps),
                                     width: size.width, height: size.height)
                    let clearance = box.insetBy(dx: -12, dy: -12)
                    let covered = ink.reduce(0) { clearance.contains($1) ? $0 + 1 : $0 }
                    let distance = hypot((box.midX - target.x) * aspect, box.midY - target.y)
                    if covered < result.covered || (covered == result.covered && distance < result.distance) {
                        result = (box, covered, distance)
                    }
                }
            }
            return (result.box, result.covered)
        }

        for limit in stride(from: largest, through: 180, by: -60) {
            let found = best(fitted(limit, in: area), in: area)
            if found.covered == 0 { return found.box }
        }
        // The requested place is full: a named place still wins, otherwise overlap the least.
        return best(fitted(300, in: area), in: area).box
    }
}
#endif
