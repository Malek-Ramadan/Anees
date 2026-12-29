#if os(macOS)
import Foundation

/// Zero-latency natural-language router for Microsoft Office (Excel, Word, PowerPoint)
/// and Apple iWork (Numbers, Pages, Keynote) in English and Arabic, including corrective
/// retry follow-ups (e.g. "It still exists. It's not deleted yet. Please try again.").
enum MacOfficeIntents {
    private static let leadInRegex = #"(?i)^(?:(?:hey\s+anees|anees|no|actually|wait|sorry|okay|ok|alright|all\s+right|now|so|just|well|hey|hi)[,\s]+)*(?:(?:please|police)[,\s]+)*(?:(?:try\s+(?:again\s+)?to|i\s+(?:asked|told)\s+you\s+to|i\s+(?:need|want|would\s+like)\s+(?:you\s+)?to|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and|let(?:'s|\s+us))\s+)*(?:(?:please|police|just)\s+)*"#

    private static func clean(_ raw: String) -> String {
        var text = AgentFastPath.deduplicateRepeatedSentence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, [".", "!", "?", "؟", "،"].contains(last) { text.removeLast() }
        if let r = text.range(of: leadInRegex, options: .regularExpression), !r.isEmpty {
            text = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func firstCaptures(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1 else { return nil }
        return (1..<match.numberOfRanges).map { idx in
            guard let r = Range(match.range(at: idx), in: text) else { return "" }
            return String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Detects corrective retry utterances like "It still exists. It's not deleted yet."
    /// or "The table still exists. Please try again." when an Office app is active.
    static func parseRetryFollowUp(_ raw: String,
                                   frontApp: String,
                                   visibleApp: String? = nil,
                                   recentContext: [String] = []) -> AgentStep? {
        guard let activeOffice = OfficeAppKind.detect(frontApp: frontApp, visibleApp: visibleApp) else { return nil }
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower.count <= 180 else { return nil }

        let looksLikeDeleteRetry = lower.range(
            of: #"\b(?:still\s+(?:exists?|there|here|visible|showing|on\s+(?:the\s+)?(?:screen|workbook|sheet))|not\s+(?:deleted|removed|cleared|erased|gone)\s*(?:yet)?|didn'?t\s+(?:delete|remove|clear|erase)|wasn'?t\s+(?:deleted|removed|cleared))\b"#,
            options: .regularExpression
        ) != nil || ["لسه موجود", "ما اتمسحش", "متمسحش", "لسة موجود", "لم يحذف", "ما اتحذفش"].contains { raw.contains($0) }
        guard looksLikeDeleteRetry else { return nil }

        let mentionsTableOrSheet = lower.range(
            of: #"\b(?:table|sheet|spreadsheet|workbook|cells?|grid)\b"#,
            options: .regularExpression
        ) != nil || raw.contains("الجدول") || raw.contains("الشيت")
        let priorContextLower = recentContext.suffix(3).joined(separator: " ").lowercased()
        let priorWasDelete = priorContextLower.range(
            of: #"\b(?:delete|remove|clear|erase|wipe|table|sheet)\b"#,
            options: .regularExpression
        ) != nil

        guard mentionsTableOrSheet || priorWasDelete else { return nil }
        if activeOffice.isSpreadsheet {
            return AgentStep(
                thought: "Removing table and formatting on the active \(activeOffice.displayName) sheet",
                action: .officeAction(app: activeOffice.rawValue, op: "clear_all", target: nil, params: [:])
            )
        }
        if activeOffice.isDocument && mentionsTableOrSheet {
            return AgentStep(
                thought: "Deleting tables in \(activeOffice.displayName)",
                action: .officeAction(app: activeOffice.rawValue, op: "delete_table", target: nil, params: [:])
            )
        }
        return nil
    }

    private static let undoPattern = #"^(?:undo|revert|reverse|roll\s*back|take\s+back)(?:\s+(?:it|that|this|those|the|my|your|last|latest|previous|recent|all|of|everything|what\s+you\s+(?:just\s+)?did))*(?:\s+(?:change|changes|action|actions|edit|edits|step|steps|one|thing|things))?(?:\s+(?:you\s+(?:just\s+)?(?:did|made)|again|please|now|in\s+(?:excel|the\s+sheet|the\s+workbook)))*$"#
    private static let arabicUndoPhrases = ["تراجع", "رجع اللي عملته", "رجع التغيير", "رجّع التغيير", "الغي اخر تعديل", "الغي آخر تعديل", "الغي التغيير", "ارجع خطوة", "ارجع خطوه"]

    private static let redoPattern = #"^(?:redo|re-do|redo\s+(?:it|that|this|the\s+(?:last\s+)?(?:change|step|edit|undo))|undo\s+(?:the|that|your|my)\s+undo)(?:\s+(?:please|now|again|in\s+(?:excel|the\s+sheet|the\s+workbook)))*$"#
    private static let arabicRedoPhrases = ["إعادة", "اعادة", "أعد التغيير", "اعد التغيير", "الغي التراجع", "ألغي التراجع"]

    /// “Undo”, “Undo the changes”, “Revert what you just did”, “تراجع” while a spreadsheet is
    /// active, and “Redo” / “إعادة”. Excel clicks its own Edit ▸ Undo/Redo, so the step comes
    /// off the same Undo history the person uses with Command+Z, with or without Anees running.
    static func parseUndo(_ raw: String, frontApp: String, visibleApp: String? = nil) -> AgentStep? {
        guard let sheetApp = OfficeAppKind.detect(frontApp: frontApp, visibleApp: visibleApp), sheetApp.isSpreadsheet else { return nil }
        let text = clean(raw)
        guard !text.isEmpty, text.count <= 60 else { return nil }
        let lower = text.lowercased()
        if lower.range(of: redoPattern, options: .regularExpression) != nil || arabicRedoPhrases.contains(text) {
            return AgentStep(
                thought: "Redoing the last undone change in \(sheetApp.displayName)",
                action: .officeAction(app: sheetApp.rawValue, op: "redo", target: nil, params: [:])
            )
        }
        let isUndo = lower.range(of: undoPattern, options: .regularExpression) != nil ||
            arabicUndoPhrases.contains { text.contains($0) }
        guard isUndo else { return nil }
        return AgentStep(
            thought: "Undoing the last change in \(sheetApp.displayName)",
            action: .officeAction(app: sheetApp.rawValue, op: "undo", target: nil, params: [:])
        )
    }

    private static let chartKinds = ["column", "bar", "line", "pie", "area", "scatter", "doughnut"]

    /// Table and chart requests for the active spreadsheet, so they never fall through to
    /// `create_spreadsheet` (which writes a separate new workbook file).
    static func parseSheetTableOrChart(_ raw: String, frontApp: String, visibleApp: String? = nil) -> AgentStep? {
        guard let sheetApp = OfficeAppKind.detect(frontApp: frontApp, visibleApp: visibleApp), sheetApp.isSpreadsheet else { return nil }
        let text = clean(raw)
        guard !text.isEmpty, text.count <= 200, !text.contains(where: \.isNewline) else { return nil }
        return parseTableOrChart(text, lower: text.lowercased(), sheetApp: sheetApp)
    }

    private static let tableTemplateWords = [
        "budget", "payroll", "invoice", "tracker", "schedule", "inventory", "expense", "sales", "report",
        "calendar", "timeline", "gantt", "checklist", "kpi", "template", "employee", "project", "student",
        "grade", "attendance", "financial", "profit", "empty", "blank"
    ]

    /// “Add a table with some random values and link it to a chart”, “Create a pie chart from the table”,
    /// “Draw a table”, “Draw a table of 4 columns and 5 rows”, “I can’t see any chart, link it to the table”.
    private static func parseTableOrChart(_ text: String, lower: String, sheetApp: OfficeAppKind) -> AgentStep? {
        guard text.count <= 160,
              lower.range(of: #"\b(?:delete|remove|clear|erase|wipe)\b"#, options: .regularExpression) == nil,
              lower.range(of: #"^(?:how|what|why|when|which|where\s+can|is|are|does|do\s+you\s+know)\b"#, options: .regularExpression) == nil else { return nil }
        let mentionsChart = lower.range(of: #"\b(?:charts?|graphs?)\b"#, options: .regularExpression) != nil
        let chartKind = firstCaptures(#"\b(column|bar|line|pie|area|scatter|doughnut)\s+(?:charts?|graphs?)\b"#, in: lower)?.first
            .flatMap { chartKinds.contains($0) ? $0 : nil }
        let range = firstCaptures(#"\b([a-z]{1,3}[0-9]{1,6}:[a-z]{1,3}[0-9]{1,6})\b"#, in: lower)?.first?.uppercased()
        let isExcel = sheetApp == .excel

        // “I can’t see any chart, I’ve asked you to draw a chart and link it to the current table.”
        if isExcel, mentionsChart {
            let complaint = lower.range(of: #"\b(?:can'?t|cannot|don'?t|do\s+not)\s+see\b|\bno\s+(?:chart|graph)s?\b|\bwhere(?:'s|\s+is)\s+(?:the|my)\s+(?:chart|graph)\b|\b(?:didn'?t|did\s+not|haven'?t|have\s+not)\s+(?:add|create|draw|insert|make|link)"#, options: .regularExpression) != nil
            let linksToTable = lower.range(of: #"\b(?:link|connect|attach|tie|bind)(?:ed|ing|s)?\b.*\btable\b"#, options: .regularExpression) != nil
            let createsTable = lower.range(of: #"^(?:draw|add|create|insert|make|build|generate|put)\s+(?:me\s+)?(?:(?:a|an|one|the|new|simple|small|basic|sample|random)\s+)*table\b"#, options: .regularExpression) != nil
            if (complaint || linksToTable) && !createsTable {
                return AgentStep(
                    thought: "Creating a \(chartKind ?? "column") chart from the table in \(sheetApp.displayName)",
                    action: .officeAction(app: sheetApp.rawValue, op: "create_chart", target: range, params: ["type": chartKind ?? "column"])
                )
            }
        }

        let createsSomething = lower.range(of: #"^(?:add|create|insert|make|build|generate|put|draw|plot)\b"#, options: .regularExpression) != nil
        guard createsSomething else { return nil }
        // The table must be the thing being created (“Add a table …”), not a target being filled
        // (“Add some random values to the table” is left to the agent).
        let mentionsTable = lower.range(of: #"^(?:add|create|insert|make|build|generate|draw|put)\s+(?:me\s+)?(?:a\s+|an\s+|one\s+|the\s+)?(?:new\s+)?(?:sample\s+|simple\s+|small\s+|random\s+|basic\s+)?table\b"#, options: .regularExpression) != nil
        let wantsSample = lower.range(of: #"\b(?:random|sample|dummy|test|fake|example)\s+(?:values?|data|numbers?|rows?|entries|figures)\b"#, options: .regularExpression) != nil
        let isTemplate = tableTemplateWords.contains { lower.contains($0) }

        if mentionsTable && wantsSample {
            var params = ["sample": "true"]
            if mentionsChart { params["chart"] = chartKind ?? "column" }
            return AgentStep(
                thought: mentionsChart ? "Creating a table with sample values and a linked chart" : "Creating a table with sample values",
                action: .officeAction(app: sheetApp.rawValue, op: "create_table", target: range, params: params)
            )
        }
        if isExcel && mentionsTable && !isTemplate {
            // “Draw a table of 4 columns and 5 rows”: the exact grid, in the open workbook.
            if let dims = AgentPromptBuilder.parseRequestedTableDimensions(text) {
                let cols = max(1, min(16, dims.columns))
                let rows = max(1, min(60, dims.rows))
                let grid = [(1...cols).map { "Column \($0)" }] +
                    (1...rows).map { r in ["Row \(r)"] + Array(repeating: "", count: cols - 1) }
                let json = (try? JSONSerialization.data(withJSONObject: grid)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                return AgentStep(
                    thought: "Creating a \(cols)-column by \(rows)-row table in the open workbook",
                    action: .officeAction(app: sheetApp.rawValue, op: "create_table", target: range, params: ["rows_json": json])
                )
            }
            // “Draw a table”, “Add a table here and link it to a chart”.
            let plain = lower.range(of: #"^(?:draw|add|create|insert|make|build|generate|put)\s+(?:me\s+)?(?:(?:a|an|one|the|new|simple|small|basic|excel)\s+)*table(?:\s+(?:here|please|now|for\s+me|in\s+(?:excel|(?:the|this)\s+(?:sheet|worksheet|workbook))|on\s+(?:the|this)\s+(?:sheet|worksheet)))*(?:\s+and\s+(?:then\s+)?(?:link|connect|add|draw|create|insert|attach|make)\s+(?:it\s+to\s+|it\s+with\s+)?(?:a\s+|an\s+|the\s+)?(?:(?:column|bar|line|pie|area|scatter|doughnut)\s+)?(?:charts?|graphs?)(?:\s+(?:to|for|from)\s+it)?)?$"#, options: .regularExpression) != nil
            if plain {
                var params = ["sample_if_empty": "true"]
                if mentionsChart { params["chart"] = chartKind ?? "column" }
                return AgentStep(
                    thought: mentionsChart ? "Creating a table and a linked chart in the open workbook" : "Creating a table in the open workbook",
                    action: .officeAction(app: sheetApp.rawValue, op: "create_table", target: range, params: params)
                )
            }
        }
        // A chart from existing data (“Add a column chart”, “Create a chart from the table”).
        let chartOnly = lower.range(of: #"^(?:add|create|insert|make|draw|plot|build|generate)\s+(?:a\s+|an\s+|the\s+|me\s+a\s+)?(?:new\s+)?(?:(?:column|bar|line|pie|area|scatter|doughnut)\s+)?(?:chart|graph)\b"#, options: .regularExpression) != nil
        if chartOnly && !wantsSample {
            return AgentStep(
                thought: "Creating a \(chartKind ?? "column") chart in \(sheetApp.displayName)",
                action: .officeAction(app: sheetApp.rawValue, op: "create_chart", target: range, params: ["type": chartKind ?? "column"])
            )
        }
        return nil
    }

    static func parse(_ raw: String,
                      frontApp: String,
                      visibleApp: String? = nil,
                      recentContext: [String] = []) -> AgentStep? {
        if let undo = parseUndo(raw, frontApp: frontApp, visibleApp: visibleApp) {
            return undo
        }
        if let retry = parseRetryFollowUp(raw, frontApp: frontApp, visibleApp: visibleApp, recentContext: recentContext) {
            return retry
        }

        let text = clean(raw)
        guard !text.isEmpty, text.count <= 200, !text.contains(where: \.isNewline) else { return nil }
        let lower = text.lowercased()
        let activeOffice = OfficeAppKind.detect(frontApp: frontApp, visibleApp: visibleApp)

        // --- 1. EXCEL & NUMBERS INTENTS ---
        let mentionsExcel = lower.contains("excel") || lower.contains("workbook") || lower.contains("worksheet") || lower.contains("spreadsheet") || raw.contains("اكسل") || raw.contains("إكسل") || raw.contains("الشيت")
        let targetSheetApp: OfficeAppKind? = (activeOffice?.isSpreadsheet == true) ? activeOffice : (mentionsExcel ? .excel : nil)

        if let sheetApp = targetSheetApp {
            if let tableOrChart = parseTableOrChart(text, lower: lower, sheetApp: sheetApp) {
                return tableOrChart
            }

            // Explicit range clear ("Delete the table starting from cell A1 until H10", "Clear A1:H10")
            if let caps = firstCaptures(#"^(?:remove|delete|clear|erase|wipe)\s+(?:(?:the\s+|this\s+)?(?:table|cells|range|data|content|contents)(?:\s+(?:exist|exists|existing))?(?:\s+(?:on|in|from)\s+(?:the\s+|this\s+|current\s+)?(?:workbook|sheet|screen|excel))?\s+)?(?:starting\s+)?(?:from\s+)?(?:cell\s+)?([a-z]{1,3}[0-9]{1,6})\s*(?:to|until|through|:|-)\s*(?:cell\s+)?([a-z]{1,3}[0-9]{1,6})$"#, in: lower),
               !caps[0].isEmpty, !caps[1].isEmpty {
                let rangeAddr = "\(caps[0].uppercased()):\(caps[1].uppercased())"
                return AgentStep(
                    thought: "Clear range \(rangeAddr) in \(sheetApp.displayName)",
                    action: .officeAction(app: sheetApp.rawValue, op: "clear_all", target: rangeAddr, params: [:])
                )
            }

            // Broad spoken table/sheet clear (including spoken grammar like "Delete the table Exist on the current workbook")
            let tableClearPat = #"^(?:remove|delete|clear|erase|wipe|empty)\s+(?:all\s+(?:of\s+)?)?(?:(?:the|this|that)\s+)?(?:(?:whole|entire|full|current|existing)\s+)?(?:table|tables|sheet|worksheet|spreadsheet|cells|content|contents|data)(?:[,\s]+(?:(?:that(?:'s|\s+is|\s+was)?\s+)?(?:currently\s+|already\s+)?(?:exist|exists|existing|there|here|open|present|shown|visible)))?(?:\s+(?:on|in|from|inside)\s+(?:the\s+|this\s+|that\s+|my\s+|current\s+)?(?:current\s+)?(?:screen|workbook|sheet|worksheet|spreadsheet|excel|page|document))?(?:\s+(?:here|there|again|now|please|completely|entirely|totally|all|for\s+me))*$"#
            let workbookClearPat = #"^(?:clear|erase|wipe|empty)\s+(?:all\s+(?:of\s+)?)?(?:(?:the|this|that)\s+)?(?:(?:whole|entire|full|current)\s+)?(?:workbook|everything)(?:\s+(?:on|in|from|inside)\s+(?:the\s+|this\s+|current\s+)?(?:screen|workbook|sheet|worksheet|spreadsheet|excel))?(?:\s+(?:again|now|please|completely|all))*$"#
            let arClearPrefixes = ["امسح الجدول", "احذف الجدول", "شيل الجدول", "امسح الشيت", "فضي الشيت", "نظف الشيت", "امسح الخلايا", "امسح البيانات"]
            let arCompound = text.contains(" و") && (text.contains("ارسم") || text.contains("اعمل") || text.contains("انشئ"))
            if lower.range(of: tableClearPat, options: .regularExpression) != nil ||
               lower.range(of: workbookClearPat, options: .regularExpression) != nil ||
               (!arCompound && arClearPrefixes.contains { text == $0 || text.hasPrefix($0 + " ") }) {
                return AgentStep(
                    thought: "Clear table and formatting in \(sheetApp.displayName)",
                    action: .officeAction(app: sheetApp.rawValue, op: "clear_all", target: nil, params: [:])
                )
            }

            // Clear formatting only
            if lower.range(of: #"^(?:clear|remove)\s+(?:all\s+)?(?:the\s+)?(?:formatting|formats|colors?|borders?|styles?)(?:\s+(?:on|in|from)\s+([a-z]{1,3}[0-9]+(?::[a-z]{1,3}[0-9]+)?|the\s+(?:sheet|table|workbook)))?$"#, options: .regularExpression) != nil {
                let cap = firstCaptures(#"(?:on|in|from)\s+([a-z]{1,3}[0-9]+(?::[a-z]{1,3}[0-9]+)?)"#, in: lower)?.first
                return AgentStep(
                    thought: "Clearing formatting in \(sheetApp.displayName)",
                    action: .officeAction(app: sheetApp.rawValue, op: "clear_formats", target: cap?.uppercased(), params: [:])
                )
            }

            // Add sheet ("Add a new sheet called Q2", "Insert a new worksheet")
            if let caps = firstCaptures(#"^(?:add|create|insert|make)\s+(?:a\s+)?(?:new\s+)?(?:work)?sheet(?:\s+(?:called|named)\s+(.+))?$"#, in: text) {
                let name = caps[0].trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                return AgentStep(
                    thought: name.isEmpty ? "Adding a new worksheet" : "Adding worksheet “\(name)”",
                    action: .officeAction(app: sheetApp.rawValue, op: "add_sheet", target: name.isEmpty ? nil : name, params: name.isEmpty ? [:] : ["name": name])
                )
            }

            // Rename sheet ("Rename this sheet to Revenue")
            if let caps = firstCaptures(#"^rename\s+(?:the\s+|this\s+|current\s+)?(?:work)?sheet\s+(?:to|as)\s+(.+)$"#, in: text), !caps[0].isEmpty {
                let name = caps[0].trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                return AgentStep(
                    thought: "Renaming worksheet to “\(name)”",
                    action: .officeAction(app: sheetApp.rawValue, op: "rename_sheet", target: name, params: ["name": name])
                )
            }

            // Switch sheet ("Switch to sheet Q2", "Go to worksheet Summary")
            if let caps = firstCaptures(#"^(?:switch|go)\s+to\s+(?:the\s+)?(?:work)?sheet\s+(.+)$"#, in: text), !caps[0].isEmpty {
                let name = caps[0].trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                return AgentStep(
                    thought: "Switching to worksheet “\(name)”",
                    action: .officeAction(app: sheetApp.rawValue, op: "switch_sheet", target: name, params: ["name": name])
                )
            }

            // Delete worksheet ("Delete this worksheet", "Delete sheet Q1")
            if let caps = firstCaptures(#"^(?:delete|remove)\s+(?:the\s+|this\s+|current\s+)?worksheet(?:\s+(.+))?$"#, in: text) {
                let name = caps[0].trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                return AgentStep(
                    thought: name.isEmpty ? "Deleting active worksheet" : "Deleting worksheet “\(name)”",
                    action: .officeAction(app: sheetApp.rawValue, op: "delete_sheet", target: name.isEmpty ? nil : name, params: name.isEmpty ? [:] : ["name": name])
                )
            }

            // Write formula or value into an explicit cell ("Put =SUM(B3:B10) in B11", "Set A1 to Total")
            if let caps = firstCaptures(#"^(?:put|write|set|enter|type)\s+(=.+?)\s+(?:in|into|at)\s+(?:cell\s+)?([a-z]{1,3}[0-9]{1,6})$"#, in: text),
               !caps[0].isEmpty, !caps[1].isEmpty {
                let formula = caps[0]
                let cell = caps[1].uppercased()
                return AgentStep(
                    thought: "Setting formula \(formula) in \(cell)",
                    action: .officeAction(app: sheetApp.rawValue, op: "set_formula", target: cell, params: ["formula": formula])
                )
            }
            if let caps = firstCaptures(#"^(?:set|put|write|enter)\s+(?:cell\s+)?([a-z]{1,3}[0-9]{1,6})\s+to\s+(.+)$"#, in: text),
               !caps[0].isEmpty, !caps[1].isEmpty {
                let cell = caps[0].uppercased()
                let val = caps[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                let op = val.hasPrefix("=") ? "set_formula" : "set_cell"
                return AgentStep(
                    thought: "Setting \(cell) to \(val)",
                    action: .officeAction(app: sheetApp.rawValue, op: op, target: cell, params: val.hasPrefix("=") ? ["formula": val] : ["value": val])
                )
            }

            // Insert / Delete rows or columns ("Delete row 5", "Insert row at 3", "Delete column C")
            if let caps = firstCaptures(#"^(?:delete|remove)\s+rows?\s+([0-9]+(?:\s*(?:to|-|:)\s*[0-9]+)?)$"#, in: lower), !caps[0].isEmpty {
                let spec = caps[0].replacingOccurrences(of: #"\s*(?:to|-)\s*"#, with: ":", options: .regularExpression)
                return AgentStep(
                    thought: "Deleting row(s) \(spec)",
                    action: .officeAction(app: sheetApp.rawValue, op: "delete_rows", target: spec, params: ["rows": spec])
                )
            }
            if let caps = firstCaptures(#"^(?:insert|add)\s+(?:a\s+)?(?:new\s+)?row\s+(?:at|before)\s+(?:row\s+)?([0-9]+)$"#, in: lower), !caps[0].isEmpty {
                return AgentStep(
                    thought: "Inserting row at \(caps[0])",
                    action: .officeAction(app: sheetApp.rawValue, op: "insert_rows", target: caps[0], params: ["row": caps[0]])
                )
            }
            if let caps = firstCaptures(#"^(?:delete|remove)\s+column\s+([a-z]{1,3})$"#, in: lower), !caps[0].isEmpty {
                let col = caps[0].uppercased()
                return AgentStep(
                    thought: "Deleting column \(col)",
                    action: .officeAction(app: sheetApp.rawValue, op: "delete_columns", target: col, params: ["column": col])
                )
            }

            // Auto-fit columns
            if lower.range(of: #"^(?:auto[- ]?fit|resize)\s+(?:all\s+)?(?:the\s+)?columns?(?:\s+(?:width|widths))?$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Auto-fitting columns in \(sheetApp.displayName)",
                    action: .officeAction(app: sheetApp.rawValue, op: "autofit", target: nil, params: [:])
                )
            }

            // Freeze / Unfreeze panes
            if lower.range(of: #"^freeze\s+(?:the\s+)?(?:top\s+row|first\s+row|header\s+row|panes)$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Freezing top row in \(sheetApp.displayName)",
                    action: .officeAction(app: sheetApp.rawValue, op: "freeze_panes", target: "top_row", params: ["mode": "top_row"])
                )
            }
            if lower.range(of: #"^unfreeze\s+(?:the\s+)?panes$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Unfreezing panes in \(sheetApp.displayName)",
                    action: .officeAction(app: sheetApp.rawValue, op: "freeze_panes", target: "unfreeze", params: ["mode": "unfreeze"])
                )
            }

            // Format column/range as currency / percent / date
            if let caps = firstCaptures(#"^format\s+(?:column\s+([a-z]{1,3})|([a-z]{1,3}[0-9]+:[a-z]{1,3}[0-9]+))\s+(?:as|to)\s+(currency|dollars?|usd|egp|eur|euro|percent|percentage|date|number|comma|integer)$"#, in: lower) {
                let col = caps[0].uppercased()
                let range = caps[1].uppercased()
                let fmt = caps[2]
                let targetRef = !range.isEmpty ? range : "\(col):\(col)"
                return AgentStep(
                    thought: "Formatting \(targetRef) as \(fmt)",
                    action: .officeAction(app: sheetApp.rawValue, op: "number_format", target: targetRef, params: ["format": fmt])
                )
            }

            // Sort table/sheet by column
            if let caps = firstCaptures(#"^sort\s+(?:(?:the\s+)?(?:table|sheet|data)\s+)?by\s+(?:column\s+)?([a-z]{1,3})(?:\s+(ascending|descending|asc|desc))?$"#, in: lower),
               !caps[0].isEmpty {
                let col = caps[0].uppercased()
                let order = caps[1].isEmpty ? "asc" : caps[1]
                return AgentStep(
                    thought: "Sorting by column \(col) (\(order))",
                    action: .officeAction(app: sheetApp.rawValue, op: "sort_range", target: nil, params: ["by": col, "order": order])
                )
            }

            // Export PDF / Save
            if lower.range(of: #"^(?:export|save)\s+(?:this\s+|the\s+)?(?:workbook|sheet|spreadsheet)?\s*(?:as|to)\s+pdf$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Exporting \(sheetApp.displayName) workbook to PDF",
                    action: .officeAction(app: sheetApp.rawValue, op: "export_pdf", target: nil, params: [:])
                )
            }
            if lower.range(of: #"^save\s+(?:the\s+|this\s+)?(?:workbook|sheet|spreadsheet|excel)$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Saving \(sheetApp.displayName) workbook",
                    action: .officeAction(app: sheetApp.rawValue, op: "save", target: nil, params: [:])
                )
            }
        }

        // --- 2. WORD & PAGES INTENTS ---
        let mentionsWord = lower.contains("word") || lower.contains("document") || raw.contains("وورد")
        let targetDocApp: OfficeAppKind? = (activeOffice?.isDocument == true) ? activeOffice : (mentionsWord && !mentionsExcel ? .word : nil)

        if let docApp = targetDocApp {
            if lower.range(of: #"^(?:(?:create|open|start|make)\s+)?(?:a\s+)?(?:new\s+)?(?:blank\s+)?(?:word\s+)?document$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Creating a new blank document in \(docApp.displayName)",
                    action: .officeAction(app: docApp.rawValue, op: "new_document", target: nil, params: [:])
                )
            }
            if let caps = firstCaptures(#"^(?:insert|add)\s+(?:a\s+)?heading(?:\s+([123]))?\s*[:\-]?\s+(.+)$"#, in: text), !caps[1].isEmpty {
                let level = caps[0].isEmpty ? "1" : caps[0]
                return AgentStep(
                    thought: "Inserting Heading \(level) in \(docApp.displayName)",
                    action: .officeAction(app: docApp.rawValue, op: "insert_heading", target: nil, params: ["level": level, "text": caps[1]])
                )
            }
            if lower.range(of: #"^(?:insert|add)\s+(?:a\s+)?page\s+break$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Inserting a page break in \(docApp.displayName)",
                    action: .officeAction(app: docApp.rawValue, op: "insert_page_break", target: nil, params: [:])
                )
            }
            if lower.range(of: #"^(?:remove|delete)\s+(?:the\s+|this\s+|all\s+)?tables?(?:\s+(?:in|on|from)\s+(?:the\s+|this\s+)?(?:document|page|word))?$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Deleting tables in \(docApp.displayName)",
                    action: .officeAction(app: docApp.rawValue, op: "delete_table", target: nil, params: [:])
                )
            }
            if lower.range(of: #"^(?:export|save)\s+(?:this\s+|the\s+)?(?:document|doc)?\s*(?:as|to)\s+pdf$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Exporting \(docApp.displayName) document to PDF",
                    action: .officeAction(app: docApp.rawValue, op: "export_pdf", target: nil, params: [:])
                )
            }
            if lower.range(of: #"^(?:how\s+many\s+words|word\s+count|check\s+word\s+count)"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Checking word count in \(docApp.displayName)",
                    action: .officeQuery(app: docApp.rawValue, topic: "word_count", target: nil)
                )
            }
        }

        // --- 3. POWERPOINT & KEYNOTE INTENTS ---
        let mentionsPpt = lower.contains("powerpoint") || lower.contains("presentation") || lower.contains("slide") || lower.contains("keynote") || raw.contains("باوربوينت") || raw.contains("شريحة")
        let targetPresApp: OfficeAppKind? = (activeOffice?.isPresentation == true) ? activeOffice : (mentionsPpt ? .powerpoint : nil)

        if let presApp = targetPresApp {
            if lower.range(of: #"^(?:(?:create|open|start|make)\s+)?(?:a\s+)?(?:new\s+)?(?:blank\s+)?(?:powerpoint\s+|keynote\s+)?presentation$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Creating a new presentation in \(presApp.displayName)",
                    action: .officeAction(app: presApp.rawValue, op: "new_presentation", target: nil, params: [:])
                )
            }
            if let caps = firstCaptures(#"^(?:add|insert|create|make)\s+(?:a\s+)?(?:new\s+)?slide(?:\s+(?:titled|called|named|with\s+title)\s+(.+))?$"#, in: text) {
                let title = caps[0].trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”"))
                return AgentStep(
                    thought: title.isEmpty ? "Adding a new slide" : "Adding slide “\(title)”",
                    action: .officeAction(app: presApp.rawValue, op: "add_slide", target: title.isEmpty ? nil : title, params: title.isEmpty ? [:] : ["title": title])
                )
            }
            if lower.range(of: #"^duplicate\s+(?:the\s+|this\s+|current\s+)?slide$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Duplicating current slide in \(presApp.displayName)",
                    action: .officeAction(app: presApp.rawValue, op: "duplicate_slide", target: nil, params: [:])
                )
            }
            if let caps = firstCaptures(#"^(?:delete|remove)\s+(?:(?:the\s+|this\s+|current\s+)?slide|slide\s+([0-9]+))$"#, in: lower) {
                let idx = caps[0]
                return AgentStep(
                    thought: idx.isEmpty ? "Deleting current slide" : "Deleting slide \(idx)",
                    action: .officeAction(app: presApp.rawValue, op: "delete_slide", target: idx.isEmpty ? nil : idx, params: idx.isEmpty ? [:] : ["slide": idx])
                )
            }
            if let caps = firstCaptures(#"^(?:go|jump|switch)\s+to\s+slide\s+([0-9]+)$"#, in: lower), !caps[0].isEmpty {
                return AgentStep(
                    thought: "Going to slide \(caps[0])",
                    action: .officeAction(app: presApp.rawValue, op: "goto_slide", target: caps[0], params: ["slide": caps[0]])
                )
            }
            if lower.range(of: #"^(?:start|play|begin)\s+(?:the\s+)?(?:slide\s*show|presentation)$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Starting slideshow in \(presApp.displayName)",
                    action: .officeAction(app: presApp.rawValue, op: "start_slideshow", target: nil, params: [:])
                )
            }
            if lower.range(of: #"^(?:end|stop|exit)\s+(?:the\s+)?(?:slide\s*show|presentation)$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Ending slideshow in \(presApp.displayName)",
                    action: .officeAction(app: presApp.rawValue, op: "end_slideshow", target: nil, params: [:])
                )
            }
            if lower == "next slide" {
                return AgentStep(
                    thought: "Advancing to next slide",
                    action: .officeAction(app: presApp.rawValue, op: "next_slide", target: nil, params: [:])
                )
            }
            if lower == "previous slide" || lower == "prev slide" {
                return AgentStep(
                    thought: "Returning to previous slide",
                    action: .officeAction(app: presApp.rawValue, op: "previous_slide", target: nil, params: [:])
                )
            }
            if lower.range(of: #"^(?:export|save)\s+(?:this\s+|the\s+)?(?:presentation|deck|slides?)?\s*(?:as|to)\s+pdf$"#, options: .regularExpression) != nil {
                return AgentStep(
                    thought: "Exporting \(presApp.displayName) presentation to PDF",
                    action: .officeAction(app: presApp.rawValue, op: "export_pdf", target: nil, params: [:])
                )
            }
        }

        return nil
    }
}
#endif
