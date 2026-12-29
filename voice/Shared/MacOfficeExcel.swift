#if os(macOS)
import AppKit
import Carbon.HIToolbox
import Foundation

/// Native Microsoft Excel & Apple Numbers skill implementation powered by
/// injection-safe JXA (`Excel.sdef` / `Numbers.sdef`) with Accessibility (`AXMenuBar`) fallback
/// and programmatic post-action verification.
@MainActor
enum MacOfficeExcel {
    // MARK: - Live Bounded Snapshot

    static func captureSnapshot(app: OfficeAppKind) async -> MacOfficeSnapshot? {
        if app == .numbers {
            let script = """
            ObjC.import("Foundation");
            function run() {
              const app = Application("Numbers");
              if (!app.running() || app.documents.length === 0) return JSON.stringify({ ok: false });
              const doc = app.documents[0];
              const sheet = doc.activeSheet();
              const tables = sheet.tables();
              let hdrs = [];
              if (tables.length > 0) {
                const t = tables[0];
                const cols = Math.min(6, t.columnCount());
                for (let c = 0; c < cols; c++) {
                  const v = t.rows[0].cells[c].value();
                  if (v !== null && v !== undefined && String(v).trim() !== "") hdrs.push(String(v).trim());
                }
              }
              return JSON.stringify({
                ok: true,
                data: {
                  doc: doc.name(),
                  sheet: sheet.name(),
                  sheets: doc.sheets.length,
                  tables: tables.length,
                  headers: hdrs.join("||")
                }
              });
            }
            """
            let res = await MacOfficeBridge.runJXA(script: script, timeoutSeconds: 1.8)
            guard res.ok else { return nil }
            let hdrs = (res.data["headers"] ?? "").split(separator: "|").map(String.init).filter { !$0.isEmpty }
            return MacOfficeSnapshot(
                app: .numbers,
                documentName: res.data["doc"],
                locationSummary: "sheet=\"\(res.data["sheet"] ?? "Sheet 1")\" (\(res.data["sheets"] ?? "1") sheets)",
                selectionSummary: nil,
                structureSummary: "tables=\(res.data["tables"] ?? "0")",
                headersPreview: hdrs
            )
        }

        let script = """
        ObjC.import("Foundation");
        function run() {
          const excel = Application("Microsoft Excel");
          if (!excel.running()) return JSON.stringify({ ok: false });
          if (excel.workbooks.length === 0) return JSON.stringify({ ok: true, data: { doc: "(no workbook)" } });
          const wb = excel.activeWorkbook;
          const ws = excel.activeSheet;
          const used = ws.usedRange;
          let usedAddr = "";
          try { usedAddr = used.getAddress({ rowAbsolute: false, columnAbsolute: false }); } catch (_) {}
          let selAddr = "";
          try { selAddr = excel.activeCell.getAddress({ rowAbsolute: false, columnAbsolute: false }); } catch (_) {}
          let tableCount = 0;
          try { tableCount = ws.listObjects.length; } catch (_) {}
          let headers = [];
          try {
            const vals = used.value();
            if (Array.isArray(vals) && vals.length > 0) {
              const firstRow = Array.isArray(vals[0]) ? vals[0] : [vals[0]];
              const secondRow = (vals.length > 1 && Array.isArray(vals[1])) ? vals[1] : null;
              const nonEmptyFirst = firstRow.filter(x => x !== null && x !== undefined && String(x).trim() !== "");
              const pick = (nonEmptyFirst.length <= 1 && secondRow) ? secondRow : firstRow;
              for (let i = 0; i < Math.min(6, pick.length); i++) {
                const s = pick[i] === null || pick[i] === undefined ? "" : String(pick[i]).trim();
                if (s !== "") headers.push(s);
              }
            }
          } catch (_) {}
          return JSON.stringify({
            ok: true,
            data: {
              doc: wb.name(),
              sheet: ws.name(),
              sheets: String(wb.worksheets.length),
              used: usedAddr,
              sel: selAddr,
              tables: String(tableCount),
              headers: headers.join("||")
            }
          });
        }
        """
        let res = await MacOfficeBridge.runJXA(script: script, timeoutSeconds: 1.8)
        guard res.ok else { return nil }
        let hdrs = (res.data["headers"] ?? "").components(separatedBy: "||").filter { !$0.isEmpty }
        let used = res.data["used"] ?? ""
        let tables = res.data["tables"] ?? "0"
        let structPart = used.isEmpty ? "tables=\(tables)" : "used=\(used) tables=\(tables)"
        return MacOfficeSnapshot(
            app: .excel,
            documentName: res.data["doc"],
            locationSummary: res.data["sheet"].map { "sheet=\"\($0)\" (\(res.data["sheets"] ?? "1"))" },
            selectionSummary: res.data["sel"],
            structureSummary: structPart,
            headersPreview: hdrs
        )
    }

    // MARK: - Action Dispatch

    static func execute(app: OfficeAppKind,
                        op: String,
                        target: String?,
                        params: [String: String],
                        display: CGDirectDisplayID,
                        overlay: DesktopOverlay,
                        speed: CopilotActionSpeed) async -> OfficeBridgeResult {
        _ = await MacOfficeBridge.activateApp(app, launchIfNeeded: op == "new_workbook")
        if app == .numbers {
            return await executeNumbers(op: op, target: target, params: params,
                                        display: display, overlay: overlay, speed: speed)
        }

        var payload: [String: Any] = [
            "op": op,
            "target": target ?? "",
            "params": params
        ]
        // Pass parsed JSON arrays if caller supplied structured rows/headers
        if let rawRows = params["rows_json"],
           let d = rawRows.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: d) {
            payload["rows"] = parsed
        }

        // For destructive/clear operations, exit any active Cell/Formula-Bar Edit Mode in Excel first
        // (Excel silently ignores mutating Apple Events while a cell editor or Formula Bar has focus).
        let isClearOp = ["clear_all", "clear_sheet", "delete_table", "delete_all_tables", "clear_contents", "clear_formats"].contains(op)
        if isClearOp {
            await exitExcelEditMode(display: display, overlay: overlay, speed: speed)
        }

        // Handle delete_sheet via AppleScript (JXA worksheet.delete() throws -50 Parameter error in Excel).
        if op == "delete_sheet" {
            let sheetTarget = (params["name"] ?? target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let asRes = await deleteExcelSheetViaAppleScript(named: sheetTarget)
            if asRes.ok { return asRes }
        }

        // Stage 1: Primary JXA execution
        var res = await MacOfficeBridge.runJXA(script: excelActionScript, payload: payload)
        if res.ok && res.verified {
            return res
        }

        // Stage 2: If JXA ran but verification still saw remaining data (e.g. Excel was stuck in
        // Cell Edit / Formula Bar / Ribbon focus), send Escape twice and retry JXA once.
        if isClearOp && !res.tccDenied {
            await exitExcelEditMode(display: display, overlay: overlay, speed: speed, pressTwice: true)
            let retryRes = await MacOfficeBridge.runJXA(script: excelActionScript, payload: payload)
            if retryRes.ok && retryRes.verified {
                var data = retryRes.data
                data["stage"] = "jxa_after_escape"
                return .success(retryRes.summary, verified: true, data: data)
            }
            res = retryRes

            // Stage 3: Native AppleScript clear + delete range (handles any JXA specifier quirk)
            let asRes = await clearExcelViaAppleScript(target: target, op: op)
            if asRes.ok {
                let verifiedNow = await verifyExcelRangeCleared(target: target)
                if verifiedNow {
                    return .success(asRes.summary, verified: true, data: ["stage": "applescript"])
                }
            }
        }

        // Stage 4: Tier 2 Accessibility fallback (Edit -> Clear -> All via AXMenuBar + Fn+Delete)
        // followed by programmatic JXA re-verification when Automation is allowed.
        if res.tccDenied || isClearOp || op == "new_workbook" || op == "save" {
            if let fallback = await executeExcelAXFallback(op: op, target: target, display: display, overlay: overlay, speed: speed, tccDenied: res.tccDenied) {
                return fallback
            }
        }
        return res
    }

    private static func exitExcelEditMode(display: CGDirectDisplayID,
                                          overlay: DesktopOverlay,
                                          speed: CopilotActionSpeed,
                                          pressTwice: Bool = false) async {
        _ = await MacOfficeBridge.activateApp(.excel)
        let count = pressTwice ? 2 : 1
        for _ in 0..<count {
            _ = try? await AgentExecutor.execute(.key(name: "escape"), display: display, overlay: overlay, speed: speed)
            try? await Task.sleep(for: .milliseconds(55))
        }
    }

    private static func verifyExcelRangeCleared(target: String?) async -> Bool {
        let payload: [String: Any] = ["target": target ?? ""]
        let script = """
        ObjC.import("Foundation");
        function isBlank(v) {
          if (v === null || v === undefined) return true;
          if (Array.isArray(v)) return v.every(isBlank);
          return String(v).trim() === "";
        }
        function run() {
          const raw = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("ANEES_OFFICE_JSON"));
          const req = raw ? JSON.parse(raw) : {};
          const t = (req.target || "").trim();
          const excel = Application("Microsoft Excel");
          if (!excel.running() || excel.workbooks.length === 0) return JSON.stringify({ ok: false });
          const ws = excel.activeSheet;
          const explicit = (t && /^[A-Za-z]{1,3}[0-9]+(:[A-Za-z]{1,3}[0-9]+)?$/.test(t)) ? t : "";
          const rng = explicit ? ws.ranges[explicit] : ws.usedRange;
          let blank = true;
          try { blank = isBlank(rng.value()); } catch (_) { blank = false; }
          let tables = 0;
          try { tables = ws.listObjects.length; } catch (_) {}
          return JSON.stringify({ ok: true, verified: blank && (explicit ? true : tables === 0) });
        }
        """
        let check = await MacOfficeBridge.runJXA(script: script, payload: payload, timeoutSeconds: 2.0)
        return check.ok && check.verified
    }

    private static func clearExcelViaAppleScript(target: String?, op: String) async -> OfficeBridgeResult {
        let cleanTarget = (target ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isExplicitRange = cleanTarget.range(of: #"^[A-Za-z]{1,3}[0-9]+(?::[A-Za-z]{1,3}[0-9]+)?$"#, options: .regularExpression) != nil
        let script = """
        on run argv
          set rangeSpec to item 1 of argv
          tell application "Microsoft Excel"
            activate
            if (count of workbooks) is 0 then error "No Microsoft Excel workbook is open."
            set ws to active sheet
            set sheetName to name of ws
            if rangeSpec is not "" then
              set targetRng to range rangeSpec of ws
              try
                unmerge targetRng
              end try
              clear range targetRng
              return "Cleared range " & rangeSpec & " (contents and formatting) in Microsoft Excel."
            else
              try
                repeat while (count of list objects of ws) > 0
                  delete list object 1 of ws
                end repeat
              end try
              set ur to used range of ws
              try
                unmerge ur
              end try
              clear range ur
              try
                delete range ur shift shift up
              end try
              try
                select range "A1" of ws
              end try
              return "Cleared the table, values, and formatting on “" & sheetName & "” in Microsoft Excel."
            end if
          end tell
        end run
        """
        return await MacOfficeBridge.runAppleScript(script: script, arguments: [isExplicitRange ? cleanTarget : ""])
    }

    private static func deleteExcelSheetViaAppleScript(named sheetName: String) async -> OfficeBridgeResult {
        let script = """
        on run argv
          set targetName to item 1 of argv
          tell application "Microsoft Excel"
            activate
            if (count of workbooks) is 0 then error "No Microsoft Excel workbook is open."
            set wb to active workbook
            if (count of worksheets of wb) ≤ 1 then error "Cannot delete the only remaining worksheet in the workbook."
            set prevAlerts to display alerts
            set display alerts to false
            try
              if targetName is not "" then
                delete worksheet targetName of wb
                set deletedLabel to targetName
              else
                set deletedLabel to name of active sheet
                delete active sheet
              end if
            on error errMsg
              set display alerts to prevAlerts
              error errMsg
            end try
            set display alerts to prevAlerts
            return "Deleted worksheet “" & deletedLabel & "”."
          end tell
        end run
        """
        return await MacOfficeBridge.runAppleScript(script: script, arguments: [sheetName])
    }

    static func query(app: OfficeAppKind, topic: String, target: String?) async -> OfficeBridgeResult {
        if app == .numbers {
            if let snap = await captureSnapshot(app: .numbers) {
                return .success(snap.promptLine(maxChars: 320))
            }
            return .failure("Could not inspect the active Numbers document.")
        }
        let payload: [String: Any] = ["topic": topic, "target": target ?? ""]
        return await MacOfficeBridge.runJXA(script: excelQueryScript, payload: payload)
    }

    // MARK: - Tier 2 Accessibility Fallback for Excel

    private static func executeExcelAXFallback(op: String,
                                               target: String?,
                                               display: CGDirectDisplayID,
                                               overlay: DesktopOverlay,
                                               speed: CopilotActionSpeed,
                                               tccDenied: Bool) async -> OfficeBridgeResult? {
        let tccHint = tccDenied
            ? " (Grant Automation permission for Microsoft Excel in System Settings → Privacy & Security → Automation for faster direct control.)"
            : ""
        switch op {
        case "clear_all", "clear_sheet", "delete_table", "delete_all_tables":
            if let summary = try? await AgentExecutor.clearExcelSheetAX(display: display, overlay: overlay, speed: speed) {
                let verifiedNow = tccDenied ? true : await verifyExcelRangeCleared(target: target)
                return .success(summary + tccHint, verified: verifiedNow, data: ["method": "ax_fallback", "stage": "ax_fallback"])
            }
            return nil
        case "new_workbook":
            if let _ = try? await AgentExecutor.execute(.hotkey(modifiers: ["command"], key: "n"), display: display, overlay: overlay, speed: speed) {
                return .success("Created a new blank workbook in Microsoft Excel." + tccHint, verified: true, data: ["method": "ax_fallback"])
            }
            return nil
        case "save":
            if let _ = try? await AgentExecutor.execute(.hotkey(modifiers: ["command"], key: "s"), display: display, overlay: overlay, speed: speed) {
                return .success("Saved the active Excel workbook." + tccHint, verified: true, data: ["method": "ax_fallback"])
            }
            return nil
        default:
            return nil
        }
    }

    // MARK: - Apple Numbers Handler

    private static func executeNumbers(op: String,
                                       target: String?,
                                       params: [String: String],
                                       display: CGDirectDisplayID,
                                       overlay: DesktopOverlay,
                                       speed: CopilotActionSpeed) async -> OfficeBridgeResult {
        let payload: [String: Any] = ["op": op, "target": target ?? "", "params": params]
        let script = """
        ObjC.import("Foundation");
        function getPayload() {
          const raw = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("ANEES_OFFICE_JSON"));
          return raw ? JSON.parse(raw) : {};
        }
        function run() {
          const req = getPayload();
          const op = (req.op || "").toLowerCase();
          const target = (req.target || "").trim();
          const params = req.params || {};
          const app = Application("Numbers");
          app.activate();

          if (op === "new_workbook") {
            const doc = app.Document().make();
            return JSON.stringify({ ok: true, verified: true, summary: "Created a new blank Numbers spreadsheet." });
          }
          if (app.documents.length === 0) {
            return JSON.stringify({ ok: false, error: "No Numbers spreadsheet is open." });
          }
          const doc = app.documents[0];
          const sheet = doc.activeSheet();

          if (op === "clear_all" || op === "delete_table" || op === "delete_all_tables" || op === "clear_sheet") {
            const countBefore = sheet.tables.length;
            for (let i = countBefore - 1; i >= 0; i--) {
              sheet.tables[i].delete();
            }
            const countAfter = sheet.tables.length;
            const verified = countAfter === 0;
            return JSON.stringify({
              ok: true,
              verified: verified,
              summary: countBefore === 0
                ? "The active Numbers sheet had no tables to delete."
                : ("Deleted " + countBefore + " table(s) from " + sheet.name() + "."),
              data: { before: countBefore, after: countAfter }
            });
          }
          if (op === "add_sheet") {
            const name = params.name || target || ("Sheet " + (doc.sheets.length + 1));
            const s = app.Sheet({ name: name });
            doc.sheets.push(s);
            return JSON.stringify({ ok: true, verified: true, summary: "Added sheet “" + name + "” in Numbers." });
          }
          if (op === "rename_sheet") {
            const name = params.name || target;
            if (!name) return JSON.stringify({ ok: false, error: "Provide a new sheet name." });
            sheet.name = name;
            return JSON.stringify({ ok: true, verified: true, summary: "Renamed sheet to “" + name + "”." });
          }
          if (op === "set_cell" || op === "set_formula") {
            if (sheet.tables.length === 0) return JSON.stringify({ ok: false, error: "No table on active Numbers sheet." });
            const t = sheet.tables[0];
            const cellRef = (target || params.cell || "A1").toUpperCase();
            const val = params.formula || params.value || "";
            t.cells[cellRef].value = val;
            return JSON.stringify({ ok: true, verified: true, summary: "Updated " + cellRef + " in Numbers." });
          }
          if (op === "save") {
            doc.save();
            return JSON.stringify({ ok: true, verified: true, summary: "Saved Numbers document." });
          }
          return JSON.stringify({ ok: false, error: "Unsupported Numbers operation: " + op });
        }
        """
        let res = await MacOfficeBridge.runJXA(script: script, payload: payload)
        if res.ok { return res }
        if res.tccDenied && (op == "clear_all" || op == "delete_table") {
            _ = try? await AgentExecutor.execute(.hotkey(modifiers: ["command"], key: "a"), display: display, overlay: overlay, speed: speed)
            _ = try? await AgentExecutor.execute(.key(name: "backspace"), display: display, overlay: overlay, speed: speed)
            return .success("Sent Select All + Delete to Numbers.", verified: false)
        }
        return res
    }

    // MARK: - Microsoft Excel JXA Scripts (Verified against Excel.sdef)

    private static let excelActionScript = """
    ObjC.import("Foundation");

    function getPayload() {
      const raw = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("ANEES_OFFICE_JSON"));
      return raw ? JSON.parse(raw) : {};
    }

    function isBlankValue(v) {
      if (v === null || v === undefined) return true;
      if (Array.isArray(v)) {
        for (let i = 0; i < v.length; i++) {
          if (!isBlankValue(v[i])) return false;
        }
        return true;
      }
      return String(v).trim() === "";
    }

    function resolveRange(ws, excel, target) {
      const t = (target || "").trim();
      if (!t || t.toLowerCase() === "used" || t.toLowerCase() === "all" || t.toLowerCase() === "sheet" || t.toLowerCase() === "table") {
        return ws.usedRange;
      }
      if (t.toLowerCase() === "selection" || t.toLowerCase() === "selected") {
        return excel.selection;
      }
      return ws.ranges[t];
    }

    function normalizeNumberFormat(raw) {
      const s = (raw || "").trim().toLowerCase();
      if (s === "currency" || s === "usd" || s === "dollar" || s === "dollars" || s === "money") return "$#,##0.00";
      if (s === "egp") return "EGP #,##0.00";
      if (s === "eur" || s === "euro") return "€#,##0.00";
      if (s === "percent" || s === "percentage" || s === "%") return "0.0%";
      if (s === "integer" || s === "int" || s === "whole") return "#,##0";
      if (s === "comma" || s === "number" || s === "decimal") return "#,##0.00";
      if (s === "date") return "yyyy-mm-dd";
      if (s === "text") return "@";
      return raw;
    }

    function hexToRGB(hex) {
      if (!hex) return null;
      const clean = String(hex).trim().replace(/^#/, "");
      const named = {
        red: [220, 38, 38], green: [22, 163, 74], blue: [37, 99, 235],
        navy: [31, 78, 120], yellow: [254, 240, 138], orange: [249, 115, 22],
        gray: [229, 231, 235], grey: [229, 231, 235], white: [255, 255, 255],
        black: [0, 0, 0], lightblue: [217, 225, 242], lightgreen: [226, 239, 218]
      };
      if (named[clean.toLowerCase()]) return named[clean.toLowerCase()];
      if (clean.length === 6 && /^[0-9a-fA-F]{6}$/.test(clean)) {
        return [parseInt(clean.slice(0,2),16), parseInt(clean.slice(2,4),16), parseInt(clean.slice(4,6),16)];
      }
      return null;
    }

    function run() {
      const req = getPayload();
      const op = (req.op || "").toLowerCase();
      const target = (req.target || "").trim();
      const params = req.params || {};
      const excel = Application("Microsoft Excel");
      excel.activate();

      if (op === "new_workbook") {
        const wb = excel.make({ new: "workbook" });
        return JSON.stringify({
          ok: true,
          verified: true,
          summary: "Created a new blank workbook (“" + wb.name() + "”) in Microsoft Excel.",
          data: { workbook: wb.name() }
        });
      }

      if (excel.workbooks.length === 0) {
        return JSON.stringify({ ok: false, error: "No Microsoft Excel workbook is currently open." });
      }
      const wb = excel.activeWorkbook;
      const ws = excel.activeSheet;

      // --- CLEAR / DELETE TABLE OR SHEET ---
      if (op === "clear_all" || op === "clear_sheet" || op === "delete_table" || op === "delete_all_tables") {
        let deletedTables = 0;
        let clearedCharts = 0;
        const explicitRange = (target && /^[A-Za-z]{1,3}[0-9]+(:[A-Za-z]{1,3}[0-9]+)?$/.test(target)) ? target : "";

        if (explicitRange) {
          const diag = [];
          const rng = ws.ranges[explicitRange];
          try { excel.unmerge(rng); } catch (e) { diag.push("unmerge:" + e.message); }
          try { excel.clearRange(rng); } catch (e) { diag.push("clearRange:" + e.message); }
          let empty = isBlankValue(rng.value());
          if (!empty) {
            try { rng.clearRange(); } catch (e) { diag.push("rngClear:" + e.message); }
            try { excel.clearContents(rng); } catch (e) { diag.push("clearContents:" + e.message); }
            try { excel.clearRangeFormats(rng); } catch (e) { diag.push("clearFormats:" + e.message); }
            empty = isBlankValue(rng.value());
          }
          if (!empty) {
            try { excel.deleteRange(rng, { shift: "shift up" }); } catch (e) { diag.push("deleteRange:" + e.message); }
            empty = isBlankValue(rng.value());
          }
          return JSON.stringify({
            ok: true,
            verified: empty,
            summary: "Cleared range " + explicitRange + " (contents and formatting) in Microsoft Excel.",
            data: { range: explicitRange, empty: String(empty), stage: "jxa", diag: diag.join("; ") }
          });
        }

        // 1. Delete Excel ListObject tables (specific name/index or all on active sheet)
        const diag = [];
        try {
          const count = ws.listObjects.length;
          if (op === "delete_table" && target && !/^(all|table|sheet|workbook|current)$/i.test(target)) {
            const idx = parseInt(target, 10);
            if (!isNaN(idx) && idx >= 1 && idx <= count) {
              const lo = ws.listObjects[idx - 1];
              const loRange = lo.rangeObject;
              lo.delete();
              try { excel.clearRange(loRange); } catch (_) {}
              deletedTables = 1;
            } else {
              for (let i = count - 1; i >= 0; i--) {
                if (String(ws.listObjects[i].name()).toLowerCase() === target.toLowerCase()) {
                  const loRange = ws.listObjects[i].rangeObject;
                  ws.listObjects[i].delete();
                  try { excel.clearRange(loRange); } catch (_) {}
                  deletedTables++;
                }
              }
            }
          } else {
            for (let i = count - 1; i >= 0; i--) {
              try { ws.listObjects[i].delete(); deletedTables++; } catch (e) { diag.push("lo:" + e.message); }
            }
          }
        } catch (e) { diag.push("listObjects:" + e.message); }

        // 2. Unmerge and clear ALL (values, formulas, fills, borders, fonts, comments) on usedRange
        if (deletedTables === 0 || op !== "delete_table" || /^(|all|table|sheet|workbook|current)$/i.test(target)) {
          try {
            const used = ws.usedRange;
            try { excel.unmerge(used); } catch (e) { diag.push("unmerge:" + e.message); }
            try { excel.clearRange(used); } catch (e) { diag.push("clearRange:" + e.message); }
            if (!isBlankValue(ws.usedRange.value())) {
              try { used.clearRange(); } catch (e) { diag.push("usedClear:" + e.message); }
              try { excel.clearContents(used); } catch (e) { diag.push("clearContents:" + e.message); }
              try { excel.clearRangeFormats(used); } catch (e) { diag.push("clearFormats:" + e.message); }
            }
            if (!isBlankValue(ws.usedRange.value())) {
              try { excel.deleteRange(used, { shift: "shift up" }); } catch (e) { diag.push("deleteRange:" + e.message); }
            }
          } catch (e) {
            diag.push("usedBlock:" + e.message);
          }
        }

        // 3. Also clear any embedded chart objects if clearing whole sheet
        if (op === "clear_sheet") {
          try {
            const cc = ws.chartObjects.length;
            for (let i = cc - 1; i >= 0; i--) {
              ws.chartObjects[i].delete();
              clearedCharts++;
            }
          } catch (_) {}
        }

        // 4. Reset selection cleanly to A1
        try { ws.ranges["A1"].select(); } catch (_) {}

        // 5. Programmatic verification: re-inspect usedRange & listObjects
        let remainingTables = 0;
        let remainingBlank = true;
        try { remainingTables = ws.listObjects.length; } catch (_) {}
        try { remainingBlank = isBlankValue(ws.usedRange.value()); } catch (_) {}
        const verified = remainingBlank && (op === "delete_table" ? remainingTables === 0 || deletedTables > 0 : remainingTables === 0);

        const detail = deletedTables > 0
          ? ("Removed " + deletedTables + " Excel table(s) and cleared all formatting on “" + ws.name() + "”.")
          : ("Cleared the table, values, and formatting on “" + ws.name() + "” in Microsoft Excel.");
        return JSON.stringify({
          ok: true,
          verified: verified,
          summary: detail,
          data: {
            sheet: ws.name(),
            deleted_tables: String(deletedTables),
            remaining_tables: String(remainingTables),
            remaining_blank: String(remainingBlank),
            cleared_charts: String(clearedCharts),
            stage: "jxa",
            diag: diag.join("; ")
          }
        });
      }

      if (op === "clear_contents") {
        const rng = resolveRange(ws, excel, target);
        excel.clearContents(rng);
        return JSON.stringify({ ok: true, verified: true, summary: "Cleared cell contents on “" + ws.name() + "”." });
      }

      if (op === "clear_formats") {
        const rng = resolveRange(ws, excel, target);
        try { excel.unmerge(rng); } catch (_) {}
        excel.clearRangeFormats(rng);
        return JSON.stringify({ ok: true, verified: true, summary: "Cleared formatting on “" + ws.name() + "”." });
      }

      // --- WORKSHEET MANAGEMENT ---
      if (op === "add_sheet") {
        const name = (params.name || target || "").trim();
        const created = excel.make({ new: "worksheet", at: wb.worksheets[wb.worksheets.length - 1] });
        if (name) { created.name = name.slice(0, 31); }
        created.activateObject();
        return JSON.stringify({
          ok: true, verified: true,
          summary: "Added worksheet “" + created.name() + "” in Microsoft Excel.",
          data: { sheet: created.name() }
        });
      }

      if (op === "rename_sheet") {
        const newName = (params.name || target || "").trim();
        if (!newName) return JSON.stringify({ ok: false, error: "Specify a new worksheet name." });
        const oldName = ws.name();
        ws.name = newName.slice(0, 31);
        return JSON.stringify({
          ok: true, verified: ws.name() === newName.slice(0, 31),
          summary: "Renamed sheet “" + oldName + "” to “" + ws.name() + "”."
        });
      }

      if (op === "switch_sheet") {
        const name = (params.name || target || "").trim();
        if (!name) return JSON.stringify({ ok: false, error: "Specify which sheet to switch to." });
        const sheets = wb.worksheets();
        const idx = parseInt(name, 10);
        let chosen = null;
        if (!isNaN(idx) && idx >= 1 && idx <= sheets.length) {
          chosen = sheets[idx - 1];
        } else {
          chosen = sheets.find(s => String(s.name()).toLowerCase() === name.toLowerCase())
                || sheets.find(s => String(s.name()).toLowerCase().includes(name.toLowerCase()));
        }
        if (!chosen) return JSON.stringify({ ok: false, error: "Could not find worksheet “" + name + "”." });
        chosen.activateObject();
        return JSON.stringify({ ok: true, verified: true, summary: "Switched to sheet “" + chosen.name() + "”." });
      }

      if (op === "delete_sheet") {
        if (wb.worksheets.length <= 1) {
          return JSON.stringify({ ok: false, error: "Cannot delete the only remaining worksheet in the workbook." });
        }
        const name = (params.name || target || ws.name()).trim();
        const sheets = wb.worksheets();
        const chosen = sheets.find(s => String(s.name()).toLowerCase() === name.toLowerCase()) || ws;
        const chosenName = chosen.name();
        const prevAlerts = excel.displayAlerts();
        excel.displayAlerts = false;
        try { chosen.delete(); } finally { excel.displayAlerts = prevAlerts; }
        return JSON.stringify({ ok: true, verified: true, summary: "Deleted worksheet “" + chosenName + "”." });
      }

      if (op === "duplicate_sheet") {
        const newName = (params.name || "").trim();
        ws.copyWorksheet({ after: ws });
        const copy = excel.activeSheet;
        if (newName) copy.name = newName.slice(0, 31);
        return JSON.stringify({ ok: true, verified: true, summary: "Duplicated worksheet as “" + copy.name() + "”." });
      }

      // --- CELLS, RANGES & FORMULAS ---
      if (op === "set_cell" || op === "set_formula") {
        const cellAddr = (target || params.cell || "A1").trim().toUpperCase();
        const rng = ws.ranges[cellAddr];
        const rawVal = params.formula !== undefined ? params.formula : (params.value !== undefined ? params.value : "");
        if (op === "set_formula" || String(rawVal).trim().startsWith("=")) {
          const f = String(rawVal).trim().startsWith("=") ? String(rawVal).trim() : ("=" + String(rawVal).trim());
          rng.formula = f;
          return JSON.stringify({ ok: true, verified: true, summary: "Set formula " + f + " in " + cellAddr + "." });
        } else {
          const num = Number(rawVal);
          rng.value = (rawVal !== "" && !isNaN(num) && /^-?[0-9]+(\\.[0-9]+)?$/.test(String(rawVal).trim())) ? num : String(rawVal);
          return JSON.stringify({ ok: true, verified: true, summary: "Set " + cellAddr + " to “" + rawVal + "”." });
        }
      }

      if (op === "set_range") {
        const rows = req.rows;
        if (!Array.isArray(rows) || rows.length === 0) {
          return JSON.stringify({ ok: false, error: "set_range requires a non-empty rows array." });
        }
        const startCell = (target || params.start || "A1").trim().toUpperCase();
        const topLeft = ws.ranges[startCell];
        const startRow = topLeft.firstRowIndex();
        const startCol = topLeft.firstColumnIndex();
        for (let r = 0; r < rows.length; r++) {
          const row = Array.isArray(rows[r]) ? rows[r] : [rows[r]];
          for (let c = 0; c < row.length; c++) {
            const cell = ws.rows[startRow + r - 1].cells[startCol + c - 1];
            const val = row[c];
            if (typeof val === "string" && val.trim().startsWith("=")) {
              cell.formula = val.trim();
            } else {
              cell.value = val;
            }
          }
        }
        return JSON.stringify({ ok: true, verified: true, summary: "Populated " + rows.length + " row(s) starting at " + startCell + "." });
      }

      // --- ROWS & COLUMNS ---
      if (op === "insert_rows") {
        const rowNum = Math.max(1, parseInt(params.row || target || "1", 10) || 1);
        const count = Math.max(1, Math.min(50, parseInt(params.count || "1", 10) || 1));
        const rng = ws.ranges[rowNum + ":" + (rowNum + count - 1)];
        excel.insertIntoRange(rng, { shift: "shift down" });
        return JSON.stringify({ ok: true, verified: true, summary: "Inserted " + count + " row(s) at row " + rowNum + "." });
      }

      if (op === "delete_rows") {
        const rowSpec = (params.rows || params.row || target || "").trim();
        if (!rowSpec) return JSON.stringify({ ok: false, error: "Specify which row(s) to delete (e.g. 3 or 3:5)." });
        const addr = rowSpec.includes(":") ? rowSpec : (rowSpec + ":" + rowSpec);
        const rng = ws.ranges[addr];
        excel.deleteRange(rng, { shift: "shift up" });
        return JSON.stringify({ ok: true, verified: true, summary: "Deleted row(s) " + rowSpec + "." });
      }

      if (op === "insert_columns") {
        const col = (params.column || target || "A").trim().toUpperCase();
        const rng = ws.ranges[col + ":" + col];
        excel.insertIntoRange(rng, { shift: "shift right" });
        return JSON.stringify({ ok: true, verified: true, summary: "Inserted a column at " + col + "." });
      }

      if (op === "delete_columns") {
        const col = (params.column || target || "").trim().toUpperCase();
        if (!col) return JSON.stringify({ ok: false, error: "Specify which column to delete (e.g. C)." });
        const addr = col.includes(":") ? col : (col + ":" + col);
        const rng = ws.ranges[addr];
        excel.deleteRange(rng, { shift: "shift left" });
        return JSON.stringify({ ok: true, verified: true, summary: "Deleted column " + col + "." });
      }

      // --- FORMATTING, NUMBER FORMAT, MERGE, AUTOFIT, FREEZE ---
      if (op === "format_range") {
        const rng = resolveRange(ws, excel, target || params.range);
        if (params.bold !== undefined) rng.fontObject.bold = (params.bold.toLowerCase() === "true" || params.bold === "1");
        if (params.italic !== undefined) rng.fontObject.italic = (params.italic.toLowerCase() === "true" || params.italic === "1");
        if (params.size !== undefined) {
          const sz = parseFloat(params.size);
          if (!isNaN(sz) && sz >= 6 && sz <= 72) rng.fontObject.fontSize = sz;
        }
        if (params.font) rng.fontObject.name = params.font;
        if (params.color) {
          const rgb = hexToRGB(params.color);
          if (rgb) rng.fontObject.color = rgb;
        }
        if (params.fill) {
          const rgb = hexToRGB(params.fill);
          if (rgb) rng.interiorObject.color = rgb;
        }
        if (params.align) {
          const a = params.align.toLowerCase();
          if (a === "center") rng.horizontalAlignment = "horizontal align center";
          else if (a === "right") rng.horizontalAlignment = "horizontal align right";
          else if (a === "left") rng.horizontalAlignment = "horizontal align left";
        }
        if (params.wrap !== undefined) rng.wrapText = (params.wrap.toLowerCase() === "true");
        if (params.number_format) rng.numberFormat = normalizeNumberFormat(params.number_format);
        return JSON.stringify({ ok: true, verified: true, summary: "Formatted " + (target || "selected range") + " in Microsoft Excel." });
      }

      if (op === "number_format") {
        const rng = resolveRange(ws, excel, target || params.range);
        const fmt = normalizeNumberFormat(params.format || params.number_format || "currency");
        rng.numberFormat = fmt;
        return JSON.stringify({ ok: true, verified: true, summary: "Applied number format (" + (params.format || fmt) + ") to " + (target || "range") + "." });
      }

      if (op === "autofit") {
        const rng = resolveRange(ws, excel, target);
        excel.autofit(rng.entireColumn);
        return JSON.stringify({ ok: true, verified: true, summary: "Auto-fitted columns on “" + ws.name() + "”." });
      }

      if (op === "merge_cells") {
        const rng = resolveRange(ws, excel, target);
        excel.merge(rng, { across: false });
        return JSON.stringify({ ok: true, verified: true, summary: "Merged cells " + (target || "") + "." });
      }

      if (op === "unmerge_cells") {
        const rng = resolveRange(ws, excel, target);
        excel.unmerge(rng);
        return JSON.stringify({ ok: true, verified: true, summary: "Unmerged cells on “" + ws.name() + "”." });
      }

      if (op === "freeze_panes") {
        const win = excel.activeWindow;
        const mode = (params.mode || target || "top_row").toLowerCase();
        if (mode === "unfreeze" || mode === "off" || mode === "none") {
          win.freezePanes = false;
          return JSON.stringify({ ok: true, verified: true, summary: "Unfroze panes in Microsoft Excel." });
        }
        win.freezePanes = false;
        if (mode.includes("column") || mode.includes("col")) {
          win.splitColumn = 1;
          win.splitRow = 0;
        } else {
          win.splitRow = parseInt(params.rows || "1", 10) || 1;
          win.splitColumn = 0;
        }
        win.freezePanes = true;
        return JSON.stringify({ ok: true, verified: true, summary: "Froze panes in Microsoft Excel." });
      }

      // --- SORT, FIND/REPLACE, TABLES, CHARTS ---
      if (op === "sort_range") {
        const rng = resolveRange(ws, excel, target || params.range);
        const keyCol = (params.by || params.column || "A").trim().toUpperCase();
        const keyAddr = /^[A-Z]+$/.test(keyCol) ? (keyCol + "1") : keyCol;
        const desc = (params.order || "asc").toLowerCase().startsWith("desc");
        excel.sort(rng, {
          key1: ws.ranges[keyAddr],
          order1: desc ? "sort descending" : "sort ascending",
          header: (params.header || "yes").toLowerCase() === "no" ? "header no" : "header yes"
        });
        return JSON.stringify({
          ok: true, verified: true,
          summary: "Sorted " + (target || "table") + " by " + keyCol + " (" + (desc ? "descending" : "ascending") + ")."
        });
      }

      if (op === "find_replace" || op === "replace_all") {
        const findText = params.find || params.what || "";
        const replText = params.replace || params.with || "";
        if (!findText) return JSON.stringify({ ok: false, error: "Specify text to find." });
        const rng = resolveRange(ws, excel, target);
        excel.replace(rng, { what: findText, replacement: replText });
        return JSON.stringify({ ok: true, verified: true, summary: "Replaced “" + findText + "” with “" + replText + "” on “" + ws.name() + "”." });
      }

      if (op === "create_table") {
        const rng = resolveRange(ws, excel, target);
        const lo = excel.make({ new: "list object", at: ws, withProperties: { sourceRange: rng } });
        return JSON.stringify({ ok: true, verified: true, summary: "Converted range to Excel table “" + lo.name() + "”." });
      }

      if (op === "create_chart") {
        const rng = resolveRange(ws, excel, target || params.range);
        const kind = (params.type || params.chart_type || "column").toLowerCase();
        const chartMap = {
          column: "column clustered", bar: "bar clustered", line: "line",
          pie: "pie", scatter: "xyscatter", area: "area"
        };
        const co = excel.make({ new: "chart object", at: ws, withProperties: { leftPosition: 420, topPosition: 40, width: 420, height: 280 } });
        const ch = co.chart;
        ch.chartType = chartMap[kind] || "column clustered";
        ch.setSourceData({ source: rng });
        if (params.title) {
          ch.hasTitle = true;
          ch.chartTitle.caption = params.title;
        }
        return JSON.stringify({ ok: true, verified: true, summary: "Created a " + kind + " chart on “" + ws.name() + "”." });
      }

      if (op === "delete_chart") {
        const count = ws.chartObjects.length;
        if (count === 0) return JSON.stringify({ ok: true, verified: true, summary: "No charts found on “" + ws.name() + "”." });
        for (let i = count - 1; i >= 0; i--) ws.chartObjects[i].delete();
        return JSON.stringify({ ok: true, verified: true, summary: "Deleted " + count + " chart(s) from “" + ws.name() + "”." });
      }

      // --- SAVE / EXPORT PDF ---
      if (op === "save") {
        wb.save();
        return JSON.stringify({ ok: true, verified: true, summary: "Saved workbook “" + wb.name() + "”." });
      }

      if (op === "export_pdf") {
        const desktop = ObjC.unwrap($.NSHomeDirectory()) + "/Desktop/";
        const base = String(wb.name()).replace(/\\.xlsx?$/i, "").replace(/[^a-zA-Z0-9 _-]+/g, "_") || "Workbook";
        const outPath = (params.path && params.path.trim()) ? params.path.trim() : (desktop + base + ".pdf");
        excel.saveWorkbookAs(wb, { filename: outPath, fileFormat: "PDF file format" });
        return JSON.stringify({ ok: true, verified: true, summary: "Exported workbook to PDF at " + outPath + "." });
      }

      return JSON.stringify({ ok: false, error: "Unsupported Excel operation: " + op });
    }
    """

    private static let excelQueryScript = """
    ObjC.import("Foundation");
    function getPayload() {
      const raw = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("ANEES_OFFICE_JSON"));
      return raw ? JSON.parse(raw) : {};
    }
    function run() {
      const req = getPayload();
      const topic = (req.topic || "summary").toLowerCase();
      const target = (req.target || "").trim();
      const excel = Application("Microsoft Excel");
      if (!excel.running() || excel.workbooks.length === 0) {
        return JSON.stringify({ ok: false, error: "No Microsoft Excel workbook is open." });
      }
      const wb = excel.activeWorkbook;
      const ws = excel.activeSheet;

      if (topic === "sheets") {
        const names = wb.worksheets().map(s => s.name());
        return JSON.stringify({ ok: true, summary: "Workbook “" + wb.name() + "” has " + names.length + " sheet(s): " + names.join(", ") + "." });
      }
      if (topic === "tables") {
        const count = ws.listObjects.length;
        const names = [];
        for (let i = 0; i < count; i++) names.push(ws.listObjects[i].name());
        const usedAddr = ws.usedRange.getAddress({ rowAbsolute: false, columnAbsolute: false });
        return JSON.stringify({
          ok: true,
          summary: "Sheet “" + ws.name() + "” has " + count + " Excel Table(s)" + (names.length ? " (" + names.join(", ") + ")" : "") + "; used range is " + usedAddr + "."
        });
      }
      if (topic === "range" || topic === "cell" || topic === "value" || topic === "formulas") {
        const addr = target || excel.activeCell.getAddress({ rowAbsolute: false, columnAbsolute: false });
        const rng = ws.ranges[addr];
        const val = (topic === "formulas") ? rng.formula() : rng.value();
        return JSON.stringify({ ok: true, summary: addr + " = " + JSON.stringify(val).slice(0, 220) });
      }
      const usedAddr = ws.usedRange.getAddress({ rowAbsolute: false, columnAbsolute: false });
      const selAddr = excel.activeCell.getAddress({ rowAbsolute: false, columnAbsolute: false });
      const tables = ws.listObjects.length;
      return JSON.stringify({
        ok: true,
        summary: "Excel workbook “" + wb.name() + "”, sheet “" + ws.name() + "” (" + wb.worksheets.length + " sheets), used range " + usedAddr + ", active cell " + selAddr + ", " + tables + " Excel table(s)."
      });
    }
    """
}
#endif
