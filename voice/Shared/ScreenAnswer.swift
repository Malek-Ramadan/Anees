#if os(macOS)
import AppKit
import Foundation

// MARK: - Explaining the screen
//
// The desktop agent can only reply with one JSON action. Asked to explain something, a small model
// scrolled, read the battery level or wrapped its answer in a malformed action. Questions therefore
// go to the same model as a question: it sees the live screen and replies in plain text, optionally
// followed by a flowchart or by the name of something to draw. Nothing here can click or type.

/// A request for an answer instead of an action, such as “Explain what you see on the screen”.
struct ScreenQuestion: Equatable {
    enum Visual: Equatable {
        case none
        /// A flowchart only if the answer turns out to be a process.
        case ifUseful
        case flowchart
        case drawing
    }

    let visual: Visual
    /// What to draw, when the request names it. Nil when it only says “this” or “it”.
    var subject: String? = nil

    private static let leadIn = #"^(?:(?:hey\s+anees|anees|cool|great|nice|awesome|okay|ok|alright|now|so|well|and|please|just|can\s+you|could\s+you|would\s+you|i\s+(?:want|need|would\s+like)\s+you\s+to|يا\s+[أا]نيس|[أا]نيس|ممكن|من\s+فضلك|لو\s+سمحت|طيب|طب)[,،\s]+)+"#
    private static let picture = #"(?:drawings?|pictures?|sketch(?:es)?|illustrations?)"#
    private static let chart = #"(?:flow\s*-?\s*charts?|diagrams?|mind\s*maps?|charts?)"#
    /// “with a small drawing”, “draw me a flowchart”. Without such a word before it, “this diagram” is
    /// something already on the screen.
    private static let making = #"\b(?:with|using|by|as|in|into|draw|drawing|show|make|create|give|add)\s+(?:(?:me|us|by|a|an|some|simple|small|quick|little|clear|drawing|making)\s+)*"#
    private static let actionVerb = #"(?:click|double[- ]?click|right[- ]?click|tap|open|close|scroll|type|write|press|play|pause|go|move|search|delete|remove|minimize|maximize|copy|paste|send)\b"#

    static func parse(_ raw: String, inPaintApp: Bool = false) -> ScreenQuestion? {
        let whole = ArabicCommand.clean(AgentFastPath.deduplicateRepeatedSentence(raw)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "’", with: "'")
        guard !whole.isEmpty, whole.count <= 600 else { return nil }
        var text = whole
        if let r = text.range(of: leadIn, options: .regularExpression) { text.removeSubrange(r) }
        guard !has(text, #"\b(?:draw\.?io|diagrams\.net|excel|spreadsheet|workbook)\b"#) else { return nil }

        let explains = has(text, #"^(?:explain|describe|clarify|elaborate|illustrate|summari[sz]e|walk\s+me\s+through|help\s+me\s+(?:to\s+)?understand|i\s+(?:don't|do\s+not|didn't)\s+(?:understand|get)|(?:give|tell)\s+me\s+(?:more|an?\s+(?:explanation|summary|overview))|more\s+details?|show\s+me\s+how|read\s+(?:me\s+|out\s+)?(?:the|this|that|what|it)\b|look\s+at)"#)
            || has(text, #"^(?:[اإ]شرح|وضح|فسر|لخص|[اأ]وصف|[اإ]قر[أاي]|فهمني|(?:عا[يو]ز|عا[يو]زك|محتاج)\s+[أات]*فهم)"#)
        let asks = has(text, #"^(?:what|what's|why|who|how|which|is|are|does|do\s+you\s+(?:see|know|understand)|see\s+(?:what|the)|tell\s+me)\b"#)
            || has(text, #"^(?:[إا]يه|ما\s+(?:هو|هي|هذا|هذه|الذي|معنى)|ماذا|ليه|لماذا|[إا]زاي|كيف|مين|هل|شا[يئ]ف\s+[إا]يه|قول\s*[يى]?\s*ل[يى])(?!\p{L})"#)
            // Arabic often puts the question word last: “عرفت ازاي؟”, “اسم الفيديو ده ايه”.
            || (has(text, #"(?<!\p{L})(?:[إا]يه|ليه|[إا]زاي|فين|مين|[إا]متى|[إا]متي|كام)[\s.!؟?]*$"#) && !namesAction(text))
        // “Draw a flowchart on the screen to explain this”. In a paint app, drawing means the canvas.
        let drawsToExplain = !inPaintApp && has(text, #"^(?:draw|show|make|create|give|sketch|ارسم)"#)
            && (has(text, making + "(?:" + chart + "|" + picture + ")") || has(text, #"^(?:ارسم|sketch)"#))
            && has(text, #"\b(?:explain\w*|clarif\w*|how|why|on\s+(?:the\s+|my\s+)?screen)\b|يشرح|يوضح|توضح|تشرح"#)
        // “Look, I speak Arabic. I want you to explain how a motor works.” Speech recognition also garbles
        // the first word (“عاوزك” became “اجتبك”), so the request can start anywhere before an action.
        let explainsLater = !explains && !asks && explainsBeforeActing(text)
        guard explains || asks || drawsToExplain || explainsLater else { return nil }

        // “Explain this, then open the first link” also asks for an action, which the agent handles.
        // “How do I open and close tabs?” does not.
        let isHow = has(text, #"\bhow\b|[إا]زاي|كيف"#)
        let joint = isHow ? #"(?:[.!?;]|,?\s+then)\s+"# : #"(?:[.,!?;]|\s+(?:and|then))\s+"#
        if has(text, joint + #"(?:(?:please|then|now|also|and)\s+)*"# + actionVerb) { return nil }
        if has(text, #"\s(?:و|ثم\s+|بعدين\s+|وبعدين\s+)"# + arabicAction) { return nil }

        let visual: Visual
        if has(text, making + "(?:[a-z]+\\s+)?" + chart) || has(text, #"فلو\s*تشارت|مخطط|ب?رسم\s+بياني"#) { visual = .flowchart }
        else if has(text, making + "(?:[a-z]+\\s+)?" + picture) || has(text, #"^(?:draw|sketch|illustrate)\b|\band\s+(?:draw|sketch)\b|(?:ب|مع\s+)رسم[ةه]|ارسم"#) { visual = .drawing }
        else if has(text, #"\bhow\s+(?:do|does|did|to|can|is|are|it|this|that|the)\b|\b(?:steps?|process|workflow|pipeline|stages|clarify|happens\s+when)\b|خطوات|[إا]زاي|كيف|وضح"#) { visual = .ifUseful }
        else { visual = .none }
        return ScreenQuestion(visual: visual, subject: visual == .drawing ? drawingSubject(text) : nil)
    }

    private static let arabicAction = #"[تاأإين]?(?:فتح|ضغط|قفل|كتب|نزل|طلع|دوس|شغل|بحث|دور|مسح|حذف|بعت|رسم|لغي|حرك)(?:ل[يهن]ا?|ها|ه)?(?!\p{L})"#

    private static func explainsBeforeActing(_ text: String) -> Bool {
        let verbs = #"(?<!\p{L})[وف]?[تاإني]?(?:شرح|وضح|فسر|لخص|وصف|فهم)(?:\s*ل[يهن]ا?|لنا|ن[يى]|ها|ه)?(?!\p{L})|(?:\byou(?:\s+to)?|\bplease|\bjust|\bwant\s+to\s+understand|[.,!?;])\s*(?:explain|describe|clarify|summari[sz]e|understand)\b"#
        guard let verb = text.range(of: verbs, options: .regularExpression) else { return false }
        return !namesAction(String(text[..<verb.lowerBound]))
    }

    private static func namesAction(_ text: String) -> Bool {
        has(text, #"\b"# + actionVerb) || has(text, #"(?<!\p{L})[وف]?"# + arabicAction)
            || has(text, #"\b(?:find|make|create|add|insert|put|set|turn|switch|change|save|rename|drag|drop|select|choose|skip|mute|unmute|undo|redo|draw|fill|format|reply|launch|start|stop|quit|exit|enable|disable|increase|decrease|raise|lower|resize|tile|split|hide|refresh|reload|highlight|point|order|buy|book|install|download|upload|cancel|clear|empty|run|watch|organi[sz]e|sort|navigate|visit|show|do|get|take|bring|use|try)\b"#)
    }

    /// Gemma described the open window when asked to explain an engine, so the prompt says which is meant.
    static func aboutScreen(_ question: String) -> Bool {
        let text = question.lowercased()
        return has(text, #"\b(?:screen|display|window|page|site|website|tab|video|picture|image|photo|app|desktop|menu|button|icon|error|dialog|message|email|article|document|file|folder|this|that|these|those|here|it|see|seeing|look(?:ing)?\s+at|shown|open)\b"#)
            || has(text, #"الشاش[ةه]|الصفح[ةه]|الموقع|الصور[ةه]|الفيديو|البرنامج|الرسال[ةه]|الملف|المقال|شا[يئ]ف|(?<!\p{L})(?:ده|دي|دا|دول|هذا|هذه|هنا|قدام[يك]*|مكتوب|المفتوح[ةه]?)(?!\p{L})"#)
    }

    /// For a request that `parse` did not recognize and the agent had no action for. Nil when the
    /// request names an action, because then the agent’s question to the person makes sense.
    static func fallback(_ raw: String) -> ScreenQuestion? {
        if let question = parse(raw) { return question }
        let text = raw.lowercased()
        guard text.split(whereSeparator: \.isWhitespace).count >= 3, !namesAction(text), !AgentPromptBuilder.isCorrection(raw) else { return nil }
        return ScreenQuestion(visual: .none)
    }

    /// Questions the agent already answers from live data instead of the picture.
    static func usesLiveData(_ goal: String, officeActive: Bool) -> Bool {
        let lower = goal.lowercased()
        let aboutScreen = has(lower, #"\b(?:explain|describe|clarify|screen|see|seeing)\b|اشرح|وضح|الشاشة|شايف"#)
        return !aboutScreen && (officeActive || AgentPromptBuilder.isSystemControlGoal(goal))
    }

    /// “Explain how a bicycle works with a drawing” draws a bicycle.
    private static func drawingSubject(_ text: String) -> String? {
        var subject = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t.,!?؟،"))
        for pattern in [
            #"[,\s]+(?:and\s+)?(?:with|using|by|as|in|into)\s+(?:(?:a|an|some|simple|small|quick|little|clear|drawing|making)\s+)*"# + picture + #"\b.*$"#,
            #"[,\s]+and\s+(?:draw|sketch)\b.*$"#,
            #"^(?:explain|describe|clarify|illustrate|show|draw|sketch|make|create|give)\s+(?:(?:to|for)\s+me\s+|me\s+)?"#,
            #"^(?:a|an)\s+(?:(?:simple|small|quick|clear)\s+)?"# + picture + #"\s+(?:of|to\s+explain|that\s+explains|explaining|showing)\s+"#,
            #"^(?:what\s+(?:is|are)|how\s+(?:do|does)?)\s*"#,
            #"\s+(?:works?|looks?\s+like|on\s+(?:the|my)\s+screen)$"#
        ] {
            if let r = subject.range(of: pattern, options: .regularExpression) { subject.removeSubrange(r) }
        }
        subject = subject.trimmingCharacters(in: CharacterSet(charactersIn: " \t.,!?؟،"))
        guard subject.contains(where: \.isLetter), subject.split(separator: " ").count <= 7,
              !has(subject, #"\b(?:this|that|it|these|those|what|you|screen|page|how)\b|\p{Arabic}"#) else { return nil }
        return subject
    }

    func prompt(question: String, app: String, window: String?, previousAnswer: String?, instructions: String, inArabic: Bool = false) -> String {
        var lines = ["Question: \(question)"]
        var place = "App in front: \(app)"
        if let window, !window.isEmpty { place += ", window “\(window.prefix(100))”" }
        lines.append(place)
        if let previousAnswer, !previousAnswer.isEmpty { lines.append("Your previous answer: \(previousAnswer.prefix(500))") }
        if !instructions.isEmpty { lines.append("Preferences: \(instructions.prefix(200))") }
        lines.append("The question may come from speech recognition. If a word looks wrong, use the likeliest meaning and answer it. Do not refuse, and do not ask what was meant.")
        lines.append((SpeechVoice.language(of: question) == "ar"
            ? "Answer only in Arabic, in the same dialect as the question. Use Egyptian Arabic for an Egyptian question."
            : inArabic ? "Answer only in Egyptian Arabic, whatever the language of the question or the screen."
            : "Answer in the language of the question.") + " Write 2 to 5 short sentences of plain text.")
        lines.append(Self.aboutScreen(question)
            ? "Describe what is visible on the screen: the app or page, its main content and anything that needs attention, such as an error, ad or dialog. Quote titles exactly and never guess at text you cannot read."
            : "This is a general question. Explain the topic itself from what you know: what it is and how it works. The picture only shows what else is open. Ignore it, unless it shows this very topic.")
        let format = """
        FLOW
        first step -> next step
        a check? -> one result | yes
        a check? -> other result | no
        """
        switch visual {
        case .none: break
        case .ifUseful:
            lines.append("Only if the answer is a process with at least 3 steps, add a flowchart of the process itself after the text, never of looking at the screen. Use 3 to 8 arrows, one per line, with at most 6 words per step, in exactly this form:\n\(format)")
        case .flowchart:
            lines.append("After the text, always add a flowchart of the process itself, never of looking at the screen. Use 3 to 8 arrows, one per line, with at most 6 words per step, in exactly this form:\n\(format)")
        case .drawing:
            if subject == nil {
                lines.append("After the text, add one last line that names the single object that best illustrates the answer, in at most 5 English words, in exactly this form:\nDRAW: a bicycle")
            }
        }
        return lines.joined(separator: "\n")
    }

    fileprivate static func has(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}

/// Steps and arrows that Anees shows next to an answer.
struct AnswerFlow: Equatable {
    struct Edge: Equatable { let from: Int, to: Int, label: String }
    private(set) var steps: [String] = []
    private(set) var edges: [Edge] = []

    static func isArrowLine(_ line: String) -> Bool { ["->", "→", "←"].contains(where: line.contains) }

    /// Reads `A -> B -> C | label` lines. Models also slip into Mermaid (`a[Start] -->|yes| b[End]`).
    init?(lines: [String]) {
        var names: [String: String] = [:]
        func clean(_ raw: String) -> String {
            var text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"“”*`;"))
            text = text.replacingOccurrences(of: #"^(?:[-•]\s+|\d{1,2}[.)]\s+)"#, with: "", options: .regularExpression)
            if let r = text.range(of: #"^\w+(?=[\[({]+.+[\])}]+$)"#, options: .regularExpression) {
                let id = String(text[r])
                let label = text[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "[](){}\"“” "))
                if !label.isEmpty { names[id] = label; text = label }
            } else if let known = names[text] { text = known }
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: "[]{} "))
            return String(text.prefix(60))
        }
        for line in lines where Self.isArrowLine(line) {
            var body = line.replacingOccurrences(of: "→", with: "->").replacingOccurrences(of: "←", with: "->")
                .replacingOccurrences(of: #"-{2,}>"#, with: "->", options: .regularExpression)
            var label = ""
            // Mermaid puts the label right after the arrow.
            if let r = body.range(of: #"->\s*\|[^|]*\|"#, options: .regularExpression) {
                label = body[r].trimmingCharacters(in: CharacterSet(charactersIn: "->| "))
                body.replaceSubrange(r, with: "->")
            } else if let bar = body.lastIndex(of: "|") {
                label = body[body.index(after: bar)...].trimmingCharacters(in: CharacterSet(charactersIn: " |\"."))
                body = String(body[..<bar])
            }
            let parts = body.components(separatedBy: "->").map(clean).filter { !$0.isEmpty }
            guard parts.count >= 2 else { continue }
            for (index, pair) in zip(parts, parts.dropFirst()).enumerated() {
                guard let from = add(pair.0), let to = add(pair.1), from != to,
                      !edges.contains(where: { $0.from == from && $0.to == to }), edges.count < 16 else { continue }
                edges.append(Edge(from: from, to: to, label: index == parts.count - 2 ? String(label.prefix(24)) : ""))
            }
        }
        guard steps.count >= 2, !edges.isEmpty else { return nil }
    }

    private mutating func add(_ step: String) -> Int? {
        if let known = steps.firstIndex(where: { $0.caseInsensitiveCompare(step) == .orderedSame }) { return known }
        guard steps.count < 12 else { return nil }
        steps.append(step)
        return steps.count - 1
    }

    /// Rows from top to bottom. A step sits below everything that leads to it. Arrows that go back
    /// up, as in a retry, do not count.
    var rows: [[Int]] {
        var row = [Int](repeating: 0, count: steps.count)
        var back = Set<Int>()
        var state = [Int](repeating: 0, count: steps.count)
        func visit(_ step: Int) {
            state[step] = 1
            for (index, edge) in edges.enumerated() where edge.from == step {
                if state[edge.to] == 1 { back.insert(index) }
                else if state[edge.to] == 0 { visit(edge.to) }
            }
            state[step] = 2
        }
        for step in steps.indices where state[step] == 0 { visit(step) }
        for _ in steps.indices {
            for (index, edge) in edges.enumerated() where !back.contains(index) {
                row[edge.to] = max(row[edge.to], row[edge.from] + 1)
            }
        }
        return (0...(row.max() ?? 0)).map { level in steps.indices.filter { row[$0] == level } }.filter { !$0.isEmpty }
    }
}

/// The model's reply, split into what is spoken and what is only shown.
struct ScreenAnswer: Equatable {
    let text: String
    let flow: AnswerFlow?
    let drawing: String?

    init?(reply: String) {
        var body = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        // A reply that is still an action object, such as {"action":"ask_user","query":"I see …"}.
        if body.hasPrefix("{"), let step = AgentStep.parse(body) {
            switch step.action {
            case .askUser(let said), .done(let said), .showText(let said, _, _, _, _): body = said
            default: return nil
            }
        }
        // The app marks a reply that hit its length limit with an ellipsis.
        let cut = body.hasSuffix("…")
        var spoken: [String] = [], arrows: [String] = [], drawing: String?
        for raw in body.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("```") { continue }
            if line.range(of: #"(?i)^\W*(?:flow(?:\s*chart)?(?:\s+(?:td|tb|lr))?|graph\s+(?:td|tb|lr)|mermaid)\W*$"#, options: .regularExpression) != nil { continue }
            if let r = line.range(of: #"(?i)^\W*draw(?:ing)?\s*:\s*"#, options: .regularExpression) {
                let name = line[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " .*\"“”…"))
                if !name.isEmpty { drawing = String(name.prefix(60)) }
                continue
            }
            if AnswerFlow.isArrowLine(line) { arrows.append(line); continue }
            spoken.append(line.replacingOccurrences(of: #"^(?:#+\s*|[*•-]\s+)|\*\*|__|`"#, with: "", options: .regularExpression))
        }
        if cut, !arrows.isEmpty { arrows.removeLast() }
        var text = spoken.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if cut, arrows.isEmpty, let end = text.dropLast().lastIndex(where: { ".!?؟".contains($0) }) {
            text = String(text[...end])
        }
        flow = AnswerFlow(lines: arrows)
        if text.isEmpty {
            guard let flow else { return nil }
            text = flow.steps.joined(separator: ", ") + "."
        }
        self.text = String(text.prefix(1400))
        self.drawing = drawing
    }

    /// Long enough to read, then it leaves on its own.
    var secondsOnScreen: Double {
        let words = Double(text.split(whereSeparator: \.isWhitespace).count)
        return min(90, max(15, words * 0.45 + 8 + (flow == nil && drawing == nil ? 0 : 20)))
    }
}

// MARK: - Card

/// An answer card with an optional flowchart or drawing below the text.
struct AnswerCard {
    enum Visual { case flow(AnswerFlow), drawing(PaintDrawing) }
    let text: String
    let visual: Visual?

    struct Box { let step: Int, rect: CGRect, label: NSAttributedString }

    private static let padding: CGFloat = 18

    static func styled(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, centered: Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = centered ? 1 : 3
        paragraph.paragraphSpacing = 4
        let arabic = text.first(where: \.isLetter)?.unicodeScalars.first.map { (0x0590...0x08FF).contains($0.value) } ?? false
        paragraph.baseWritingDirection = arabic ? .rightToLeft : .leftToRight
        paragraph.alignment = centered ? .center : arabic ? .right : .left
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph
        ])
    }

    private static func height(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: 4000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }

    /// Boxes in rows, measured from the top left of an area `width` wide.
    static func layout(_ flow: AnswerFlow, width: CGFloat, color: NSColor = .labelColor) -> (boxes: [Box], height: CGFloat) {
        let gapX: CGFloat = 16, gapY: CGFloat = 36
        var boxes: [Box] = []
        var y: CGFloat = 0
        for row in flow.rows {
            let count = CGFloat(row.count)
            let boxWidth = min(row.count == 1 ? 260 : 210, (width - gapX * (count - 1)) / count)
            let labels = row.map { styled(flow.steps[$0], size: count > 3 ? 11 : 13, weight: .medium, color: color, centered: true) }
            let boxHeight = max(34, (labels.map { height($0, width: boxWidth - 16) }.max() ?? 0) + 16)
            var x = (width - boxWidth * count - gapX * (count - 1)) / 2
            for (step, label) in zip(row, labels) {
                boxes.append(Box(step: step, rect: CGRect(x: x, y: y, width: boxWidth, height: boxHeight), label: label))
                x += boxWidth + gapX
            }
            y += boxHeight + gapY
        }
        return (boxes, max(0, y - gapY))
    }

    /// Draws in the top right corner of `visible`, in ordinary AppKit coordinates. Returns the card.
    @discardableResult
    func draw(in visible: CGRect, background: NSColor, foreground: NSColor, accent: NSColor) -> CGRect {
        let width = min(visual == nil ? 440 : 500, visible.width - 32)
        let inner = width - 2 * Self.padding
        let maxHeight = visible.height - 32
        let body = Self.styled(text, size: 14, weight: .medium, color: foreground)
        let visualHeight: CGFloat
        switch visual {
        case .flow(let flow): visualHeight = Self.layout(flow, width: inner).height
        case .drawing(let drawing): visualHeight = min(260, inner * drawing.bounds.height / drawing.bounds.width)
        case nil: visualHeight = 0
        }
        // The text keeps its size. A tall flowchart shrinks to what is left.
        let gap: CGFloat = visual == nil ? 0 : 16
        let textHeight = min(Self.height(body, width: inner), maxHeight - 2 * Self.padding - (visual == nil ? 0 : gap + min(visualHeight, 200)))
        let scale = visualHeight > 0 ? min(1, (maxHeight - 2 * Self.padding - textHeight - gap) / visualHeight) : 1
        let height = textHeight + gap + visualHeight * scale + 2 * Self.padding
        let card = CGRect(x: visible.maxX - width - 16, y: visible.maxY - height - 16, width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.38)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.set()
        let outline = NSBezierPath(roundedRect: card, xRadius: 14, yRadius: 14)
        background.setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
        foreground.withAlphaComponent(0.22).setStroke()
        outline.lineWidth = 1.2
        outline.stroke()

        let left = card.minX + Self.padding, top = card.maxY - Self.padding
        body.draw(with: CGRect(x: left, y: top - textHeight, width: inner, height: textHeight),
                  options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        guard let visual else { return card }

        // Work in points from the top left of the picture, then flip and scale onto the card.
        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.translateX(by: left + inner * (1 - scale) / 2, yBy: top - textHeight - gap)
        transform.scale(by: scale)
        transform.concat()
        switch visual {
        case .flow(let flow): Self.draw(flow, width: inner, foreground: foreground, accent: accent, background: background)
        case .drawing(let drawing):
            let factor = min(inner / drawing.bounds.width, visualHeight / drawing.bounds.height)
            let x = (inner - drawing.bounds.width * factor) / 2
            foreground.setStroke()
            for line in drawing.outlines {
                let path = NSBezierPath()
                path.lineWidth = 2.2
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                for (index, p) in line.enumerated() {
                    let at = CGPoint(x: x + (p.x - drawing.bounds.minX) * factor, y: -(p.y - drawing.bounds.minY) * factor)
                    index == 0 ? path.move(to: at) : path.line(to: at)
                }
                path.stroke()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return card
    }

    private static func draw(_ flow: AnswerFlow, width: CGFloat, foreground: NSColor, accent: NSColor, background: NSColor) {
        let boxes = layout(flow, width: width, color: foreground).boxes
        // Layout runs downward from 0, drawing runs upward.
        var rects: [Int: CGRect] = [:]
        for box in boxes {
            rects[box.step] = CGRect(x: box.rect.minX, y: -box.rect.maxY, width: box.rect.width, height: box.rect.height)
        }
        let rows = flow.rows
        func row(_ step: Int) -> Int { rows.firstIndex { $0.contains(step) } ?? 0 }
        var labels: [(NSAttributedString, CGPoint)] = []
        for edge in flow.edges {
            guard let from = rects[edge.from], let to = rects[edge.to] else { continue }
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineJoinStyle = .round
            let end: CGPoint, angle: CGFloat, middle: CGPoint
            if row(edge.to) == row(edge.from) + 1 {
                let start = CGPoint(x: from.midX, y: from.minY)
                end = CGPoint(x: to.midX, y: to.maxY)
                let half = (start.y + end.y) / 2
                path.move(to: start)
                path.line(to: CGPoint(x: start.x, y: half))
                path.line(to: CGPoint(x: end.x, y: half))
                path.line(to: end)
                angle = -.pi / 2
                middle = CGPoint(x: abs(start.x - end.x) < 4 ? end.x + 6 : end.x, y: half)
            } else {
                // Skips rows or goes back up, so it runs along the side, clear of the other boxes.
                let side = (from.midX + to.midX) / 2 >= width / 2 ? width - 3 : 3
                let right = side > width / 2
                let start = CGPoint(x: right ? from.maxX : from.minX, y: from.midY)
                end = CGPoint(x: right ? to.maxX : to.minX, y: to.midY)
                path.move(to: start)
                path.line(to: CGPoint(x: side, y: start.y))
                path.line(to: CGPoint(x: side, y: end.y))
                path.line(to: end)
                angle = right ? .pi : 0
                middle = CGPoint(x: side, y: (start.y + end.y) / 2)
            }
            accent.setStroke()
            path.stroke()
            let head = NSBezierPath()
            head.move(to: end)
            for wing in [angle + .pi * 5 / 6, angle - .pi * 5 / 6] {
                head.line(to: CGPoint(x: end.x + 9 * cos(wing), y: end.y + 9 * sin(wing)))
            }
            head.close()
            accent.setFill()
            head.fill()
            if !edge.label.isEmpty { labels.append((styled(edge.label, size: 11, weight: .semibold, color: foreground), middle)) }
        }
        for box in boxes {
            guard let rect = rects[box.step] else { continue }
            let path = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
            background.withAlphaComponent(1).setFill()
            path.fill()
            accent.withAlphaComponent(flow.steps[box.step].hasSuffix("?") ? 0.34 : 0.16).setFill()
            path.fill()
            accent.setStroke()
            path.lineWidth = 1.6
            path.stroke()
            let textHeight = height(box.label, width: rect.width - 16)
            box.label.draw(with: CGRect(x: rect.minX + 8, y: rect.midY - textHeight / 2, width: rect.width - 16, height: textHeight),
                           options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        for (label, point) in labels {
            let size = label.size()
            let x = min(max(0, point.x - size.width / 2 - 5), width - size.width - 10)
            let pill = CGRect(x: x, y: point.y - size.height / 2 - 1, width: size.width + 10, height: size.height + 2)
            background.withAlphaComponent(1).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
            label.draw(at: CGPoint(x: pill.minX + 5, y: pill.minY + 1))
        }
    }
}
#endif
