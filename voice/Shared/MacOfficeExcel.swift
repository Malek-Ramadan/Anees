#if os(macOS)
import AppKit
import Carbon.HIToolbox
import Foundation

/// Microsoft Excel & Apple Numbers skill. Excel is changed only through its own interface
/// (`ExcelUIActions`) and read through injection-safe, read-only JXA; Numbers uses JXA.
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

    /// Maps common model spellings of non-destructive spreadsheet operations onto the
    /// canonical op names. Destructive ops are never aliased, so safety classification,
    /// which runs on the raw op, cannot be bypassed by a synonym.
    nonisolated static func normalizedSpreadsheetOp(_ op: String) -> String {
        switch op {
        case "undo", "undo_last", "undo_last_change", "undo_change", "undo_changes", "undo_action",
             "revert", "revert_last", "revert_change", "revert_changes":
            return "undo"
        case "redo", "redo_last", "redo_change", "redo_last_change":
            return "redo"
        case "add_table", "insert_table", "make_table", "format_as_table", "new_table":
            return "create_table"
        case "add_chart", "insert_chart", "make_chart", "new_chart", "chart":
            return "create_chart"
        default:
            return op
        }
    }

    /// Excel actions run through Excel’s own interface (the visible pointer, Name Box, menus and
    /// dialogs; see `ExcelUIActions`), so each change is recorded in Excel’s Undo history and can
    /// be undone in Excel even after Anees is closed. Anees keeps no undo records of its own.
    static func execute(app: OfficeAppKind,
                        op rawOp: String,
                        target: String?,
                        params: [String: String],
                        display: CGDirectDisplayID,
                        overlay: DesktopOverlay,
                        speed: CopilotActionSpeed) async -> OfficeBridgeResult {
        let op = normalizedSpreadsheetOp(rawOp)
        guard app == .numbers else {
            return await ExcelUIActions.run(op: op, target: target, params: params,
                                            display: display, overlay: overlay, speed: speed)
        }
        _ = await MacOfficeBridge.activateApp(.numbers, launchIfNeeded: op == "new_workbook")
        if op == "undo" || op == "redo" {
            let modifiers = op == "undo" ? ["command"] : ["command", "shift"]
            _ = try? await AgentExecutor.execute(.hotkey(modifiers: modifiers, key: "z"), display: display, overlay: overlay, speed: speed)
            return .success(op == "undo" ? "Sent Undo (Command+Z) to Numbers." : "Sent Redo (Shift+Command+Z) to Numbers.",
                            verified: false, data: ["method": "native_undo"])
        }
        return await executeNumbers(op: op, target: target, params: params,
                                    display: display, overlay: overlay, speed: speed)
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

    // MARK: - Microsoft Excel JXA Query Script (read-only)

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
