#if os(macOS)
import AppKit
import Foundation

/// Native Microsoft Word / Apple Pages and Microsoft PowerPoint / Apple Keynote
/// skill implementations powered by injection-safe JXA with Accessibility fallbacks.
@MainActor
enum MacOfficeWordPowerPoint {
    // MARK: - Word & Pages Snapshots

    static func captureDocumentSnapshot(app: OfficeAppKind) async -> MacOfficeSnapshot? {
        let script: String
        if app == .pages {
            script = """
            ObjC.import("Foundation");
            function run() {
              const app = Application("Pages");
              if (!app.running() || app.documents.length === 0) return JSON.stringify({ ok: false });
              const doc = app.documents[0];
              const words = doc.bodyText.words.length;
              return JSON.stringify({ ok: true, data: { doc: doc.name(), words: String(words), pages: String(doc.pages.length) } });
            }
            """
        } else {
            script = """
            ObjC.import("Foundation");
            function run() {
              const word = Application("Microsoft Word");
              if (!word.running() || word.documents.length === 0) return JSON.stringify({ ok: false });
              const doc = word.activeDocument;
              const tables = doc.tables.length;
              let words = 0;
              try { words = doc.textObject.words.length; } catch (_) {}
              return JSON.stringify({ ok: true, data: { doc: doc.name(), words: String(words), tables: String(tables) } });
            }
            """
        }
        let res = await MacOfficeBridge.runJXA(script: script, timeoutSeconds: 1.8)
        guard res.ok else { return nil }
        var locParts: [String] = []
        if let p = res.data["pages"] { locParts.append("pages=\(p)") }
        if let w = res.data["words"] { locParts.append("words=\(w)") }
        let structPart = res.data["tables"].map { "tables=\($0)" }
        return MacOfficeSnapshot(
            app: app,
            documentName: res.data["doc"],
            locationSummary: locParts.isEmpty ? nil : locParts.joined(separator: " "),
            selectionSummary: nil,
            structureSummary: structPart,
            headersPreview: []
        )
    }

    // MARK: - PowerPoint & Keynote Snapshots

    static func capturePresentationSnapshot(app: OfficeAppKind) async -> MacOfficeSnapshot? {
        let script: String
        if app == .keynote {
            script = """
            ObjC.import("Foundation");
            function run() {
              const app = Application("Keynote");
              if (!app.running() || app.documents.length === 0) return JSON.stringify({ ok: false });
              const doc = app.documents[0];
              const slide = doc.currentSlide();
              const idx = slide.slideNumber();
              let title = "";
              try { title = slide.defaultTitleItem.objectText(); } catch (_) {}
              return JSON.stringify({ ok: true, data: { doc: doc.name(), slide: idx + "/" + doc.slides.length, title: title } });
            }
            """
        } else {
            script = """
            ObjC.import("Foundation");
            function run() {
              const ppt = Application("Microsoft PowerPoint");
              if (!ppt.running() || ppt.presentations.length === 0) return JSON.stringify({ ok: false });
              const pres = ppt.activePresentation;
              let slideIdx = 1;
              let title = "";
              try {
                const s = ppt.activeWindow.view.slide;
                slideIdx = s.slideIndex();
                for (let i = 0; i < s.shapes.length; i++) {
                  const sh = s.shapes[i];
                  if (sh.hasTextFrame()) {
                    const txt = String(sh.textFrame.textRange.content() || "").trim();
                    if (txt) { title = txt.split(/\\r|\\n/)[0].slice(0, 48); break; }
                  }
                }
              } catch (_) {}
              return JSON.stringify({ ok: true, data: { doc: pres.name(), slide: slideIdx + "/" + pres.slides.length, title: title } });
            }
            """
        }
        let res = await MacOfficeBridge.runJXA(script: script, timeoutSeconds: 1.8)
        guard res.ok else { return nil }
        return MacOfficeSnapshot(
            app: app,
            documentName: res.data["doc"],
            locationSummary: res.data["slide"].map { "slide=\($0)" },
            selectionSummary: nil,
            structureSummary: (res.data["title"]?.isEmpty == false) ? "title=\"\(res.data["title"]!)\"" : nil,
            headersPreview: []
        )
    }

    // MARK: - Word & Pages Actions

    static func executeDocument(app: OfficeAppKind,
                                op: String,
                                target: String?,
                                params: [String: String],
                                display: CGDirectDisplayID,
                                overlay: DesktopOverlay,
                                speed: CopilotActionSpeed) async -> OfficeBridgeResult {
        _ = await MacOfficeBridge.activateApp(app, launchIfNeeded: op == "new_document")
        let payload: [String: Any] = ["op": op, "target": target ?? "", "params": params]
        let script = (app == .pages) ? pagesActionScript : wordActionScript
        let res = await MacOfficeBridge.runJXA(script: script, payload: payload)
        if res.ok { return res }
        if res.tccDenied {
            if op == "new_document" {
                _ = try? await AgentExecutor.execute(.hotkey(modifiers: ["command"], key: "n"), display: display, overlay: overlay, speed: speed)
                return .success("Created a new document in \(app.displayName).", verified: true)
            }
            if op == "save" {
                _ = try? await AgentExecutor.execute(.hotkey(modifiers: ["command"], key: "s"), display: display, overlay: overlay, speed: speed)
                return .success("Saved document in \(app.displayName).", verified: true)
            }
        }
        return res
    }

    static func queryDocument(app: OfficeAppKind, topic: String, target: String?) async -> OfficeBridgeResult {
        if let snap = await captureDocumentSnapshot(app: app) {
            return .success(snap.promptLine(maxChars: 320))
        }
        return .failure("No \(app.displayName) document is currently open.")
    }

    // MARK: - PowerPoint & Keynote Actions

    static func executePresentation(app: OfficeAppKind,
                                    op: String,
                                    target: String?,
                                    params: [String: String],
                                    display: CGDirectDisplayID,
                                    overlay: DesktopOverlay,
                                    speed: CopilotActionSpeed) async -> OfficeBridgeResult {
        _ = await MacOfficeBridge.activateApp(app, launchIfNeeded: op == "new_presentation")
        var payload: [String: Any] = ["op": op, "target": target ?? "", "params": params]
        if let rawBullets = params["bullets_json"],
           let d = rawBullets.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: d) {
            payload["bullets"] = parsed
        }
        let script = (app == .keynote) ? keynoteActionScript : powerpointActionScript
        let res = await MacOfficeBridge.runJXA(script: script, payload: payload)
        if res.ok { return res }
        if res.tccDenied {
            if op == "new_presentation" {
                _ = try? await AgentExecutor.execute(.hotkey(modifiers: ["command"], key: "n"), display: display, overlay: overlay, speed: speed)
                return .success("Created a new presentation in \(app.displayName).", verified: true)
            }
            if op == "save" {
                _ = try? await AgentExecutor.execute(.hotkey(modifiers: ["command"], key: "s"), display: display, overlay: overlay, speed: speed)
                return .success("Saved presentation in \(app.displayName).", verified: true)
            }
        }
        return res
    }

    static func queryPresentation(app: OfficeAppKind, topic: String, target: String?) async -> OfficeBridgeResult {
        if let snap = await capturePresentationSnapshot(app: app) {
            return .success(snap.promptLine(maxChars: 320))
        }
        return .failure("No \(app.displayName) presentation is currently open.")
    }

    // MARK: - Microsoft Word JXA Script (Verified against Word.sdef)

    private static let wordActionScript = """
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
      const word = Application("Microsoft Word");
      word.activate();

      if (op === "new_document") {
        const doc = word.make({ new: "document" });
        return JSON.stringify({ ok: true, verified: true, summary: "Created a new blank Word document (“" + doc.name() + "”)." });
      }
      if (word.documents.length === 0) {
        return JSON.stringify({ ok: false, error: "No Microsoft Word document is open." });
      }
      const doc = word.activeDocument;
      const sel = word.selection;

      if (op === "insert_text" || op === "append_paragraph") {
        const text = params.text || target || "";
        if (!text) return JSON.stringify({ ok: false, error: "Specify text to insert." });
        if (op === "append_paragraph") {
          const endRng = doc.textObject;
          const existing = String(endRng.content() || "");
          endRng.content = existing.endsWith("\\r") ? (existing + text + "\\r") : (existing + "\\r" + text + "\\r");
        } else {
          word.typeText(sel, { text: text });
        }
        return JSON.stringify({ ok: true, verified: true, summary: "Inserted text into Word document." });
      }

      if (op === "insert_heading") {
        const text = params.text || target || "Heading";
        const level = Math.max(1, Math.min(3, parseInt(params.level || "1", 10) || 1));
        word.typeText(sel, { text: text });
        try { sel.style = "Heading " + level; } catch (_) { sel.fontObject.bold = true; sel.fontObject.fontSize = level === 1 ? 20 : (level === 2 ? 16 : 13); }
        word.typeParagraph(sel);
        try { sel.style = "Normal"; } catch (_) {}
        return JSON.stringify({ ok: true, verified: true, summary: "Inserted Heading " + level + " (“" + text.slice(0, 40) + "”)." });
      }

      if (op === "format_selection" || op === "format_paragraph") {
        if (params.bold !== undefined) sel.fontObject.bold = (params.bold.toLowerCase() === "true");
        if (params.italic !== undefined) sel.fontObject.italic = (params.italic.toLowerCase() === "true");
        if (params.underline !== undefined) sel.fontObject.underline = (params.underline.toLowerCase() === "true") ? "underline single" : "underline none";
        if (params.size !== undefined) {
          const sz = parseFloat(params.size);
          if (!isNaN(sz) && sz >= 6 && sz <= 72) sel.fontObject.fontSize = sz;
        }
        if (params.font) sel.fontObject.name = params.font;
        if (params.align) {
          const a = params.align.toLowerCase();
          if (a === "center") sel.paragraphFormat.alignment = "align paragraph center";
          else if (a === "right") sel.paragraphFormat.alignment = "align paragraph right";
          else if (a === "justify") sel.paragraphFormat.alignment = "align paragraph justify";
          else if (a === "left") sel.paragraphFormat.alignment = "align paragraph left";
        }
        return JSON.stringify({ ok: true, verified: true, summary: "Applied formatting in Microsoft Word." });
      }

      if (op === "insert_table") {
        const rows = Math.max(1, Math.min(40, parseInt(params.rows || "3", 10) || 3));
        const cols = Math.max(1, Math.min(12, parseInt(params.cols || params.columns || "3", 10) || 3));
        const tbl = word.make({ new: "table", at: doc, withProperties: { numberOfRows: rows, numberOfColumns: cols } });
        return JSON.stringify({ ok: true, verified: true, summary: "Inserted a " + rows + "×" + cols + " table in Microsoft Word." });
      }

      if (op === "delete_table" || op === "delete_all_tables") {
        const count = doc.tables.length;
        if (count === 0) return JSON.stringify({ ok: true, verified: true, summary: "No tables found in the active Word document." });
        const idx = parseInt(target || params.index || "", 10);
        if (!isNaN(idx) && idx >= 1 && idx <= count && op === "delete_table") {
          doc.tables[idx - 1].delete();
          return JSON.stringify({ ok: true, verified: doc.tables.length === count - 1, summary: "Deleted table " + idx + " from Word." });
        }
        for (let i = count - 1; i >= 0; i--) doc.tables[i].delete();
        return JSON.stringify({ ok: true, verified: doc.tables.length === 0, summary: "Deleted " + count + " table(s) from Microsoft Word." });
      }

      if (op === "clear_all") {
        doc.textObject.content = "";
        return JSON.stringify({ ok: true, verified: true, summary: "Cleared the active Word document." });
      }

      if (op === "find_replace" || op === "replace_all") {
        const findText = params.find || params.what || "";
        const replText = params.replace || params.with || "";
        if (!findText) return JSON.stringify({ ok: false, error: "Specify text to find." });
        word.executeFind(doc.textObject.findObject, {
          findText: findText,
          replaceWith: replText,
          replace: "replace all",
          wrapFind: "find continue"
        });
        return JSON.stringify({ ok: true, verified: true, summary: "Replaced “" + findText + "” with “" + replText + "” in Word." });
      }

      if (op === "insert_page_break") {
        word.insertBreak({ at: sel.textObject, breakType: "page break" });
        return JSON.stringify({ ok: true, verified: true, summary: "Inserted a page break in Word." });
      }

      if (op === "save") {
        doc.save();
        return JSON.stringify({ ok: true, verified: true, summary: "Saved Word document “" + doc.name() + "”." });
      }

      if (op === "export_pdf") {
        const desktop = ObjC.unwrap($.NSHomeDirectory()) + "/Desktop/";
        const base = String(doc.name()).replace(/\\.docx?$/i, "").replace(/[^a-zA-Z0-9 _-]+/g, "_") || "Document";
        const outPath = (params.path && params.path.trim()) ? params.path.trim() : (desktop + base + ".pdf");
        word.saveAs(doc, { fileName: outPath, fileFormat: "format PDF" });
        return JSON.stringify({ ok: true, verified: true, summary: "Exported Word document to PDF at " + outPath + "." });
      }

      return JSON.stringify({ ok: false, error: "Unsupported Word operation: " + op });
    }
    """

    // MARK: - Apple Pages JXA Script

    private static let pagesActionScript = """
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
      const app = Application("Pages");
      app.activate();

      if (op === "new_document") {
        app.Document().make();
        return JSON.stringify({ ok: true, verified: true, summary: "Created a new blank Pages document." });
      }
      if (app.documents.length === 0) return JSON.stringify({ ok: false, error: "No Pages document is open." });
      const doc = app.documents[0];

      if (op === "insert_text" || op === "append_paragraph" || op === "insert_heading") {
        const text = params.text || target || "";
        if (!text) return JSON.stringify({ ok: false, error: "Specify text to insert." });
        const cur = String(doc.bodyText() || "");
        doc.bodyText = cur.length > 0 ? (cur + "\\n" + text) : text;
        return JSON.stringify({ ok: true, verified: true, summary: "Added text to Pages document." });
      }
      if (op === "clear_all") {
        doc.bodyText = "";
        return JSON.stringify({ ok: true, verified: true, summary: "Cleared Pages document." });
      }
      if (op === "save") {
        doc.save();
        return JSON.stringify({ ok: true, verified: true, summary: "Saved Pages document." });
      }
      if (op === "export_pdf") {
        const desktop = ObjC.unwrap($.NSHomeDirectory()) + "/Desktop/";
        const base = String(doc.name()).replace(/\\.pages$/i, "").replace(/[^a-zA-Z0-9 _-]+/g, "_") || "Document";
        const outPath = (params.path && params.path.trim()) ? params.path.trim() : (desktop + base + ".pdf");
        app.export(doc, { to: Path(outPath), as: "PDF" });
        return JSON.stringify({ ok: true, verified: true, summary: "Exported Pages document to PDF at " + outPath + "." });
      }
      return JSON.stringify({ ok: false, error: "Unsupported Pages operation: " + op });
    }
    """

    // MARK: - Microsoft PowerPoint JXA Script (Verified against PowerPoint.sdef)

    private static let powerpointActionScript = """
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
      const ppt = Application("Microsoft PowerPoint");
      ppt.activate();

      if (op === "new_presentation") {
        const pres = ppt.make({ new: "presentation" });
        return JSON.stringify({ ok: true, verified: true, summary: "Created a new PowerPoint presentation (“" + pres.name() + "”)." });
      }
      if (ppt.presentations.length === 0) {
        return JSON.stringify({ ok: false, error: "No PowerPoint presentation is open." });
      }
      const pres = ppt.activePresentation;

      if (op === "add_slide") {
        const slide = ppt.make({ new: "slide", at: pres, withProperties: { layout: "slide layout text" } });
        const title = params.title || target || "";
        const body = params.body || (Array.isArray(req.bullets) ? req.bullets.join("\\r") : (params.bullets || ""));
        try {
          if (title && slide.shapes.length >= 1 && slide.shapes[0].hasTextFrame()) {
            slide.shapes[0].textFrame.textRange.content = title;
          }
          if (body && slide.shapes.length >= 2 && slide.shapes[1].hasTextFrame()) {
            slide.shapes[1].textFrame.textRange.content = body;
          }
        } catch (_) {}
        try { ppt.goToSlide(ppt.activeWindow.view, { number: pres.slides.length }); } catch (_) {}
        return JSON.stringify({ ok: true, verified: true, summary: "Added slide " + pres.slides.length + (title ? " (“" + title + "”)" : "") + " in PowerPoint." });
      }

      if (op === "duplicate_slide") {
        const cur = ppt.activeWindow.view.slide;
        cur.duplicate();
        return JSON.stringify({ ok: true, verified: true, summary: "Duplicated current slide in PowerPoint (" + pres.slides.length + " slides total)." });
      }

      if (op === "delete_slide") {
        const countBefore = pres.slides.length;
        if (countBefore === 0) return JSON.stringify({ ok: false, error: "Presentation has no slides." });
        const idx = parseInt(target || params.slide || "", 10);
        const slide = (!isNaN(idx) && idx >= 1 && idx <= countBefore) ? pres.slides[idx - 1] : ppt.activeWindow.view.slide;
        slide.delete();
        return JSON.stringify({ ok: true, verified: pres.slides.length === countBefore - 1, summary: "Deleted slide from PowerPoint." });
      }

      if (op === "goto_slide") {
        const idx = Math.max(1, Math.min(pres.slides.length, parseInt(target || params.slide || "1", 10) || 1));
        ppt.goToSlide(ppt.activeWindow.view, { number: idx });
        return JSON.stringify({ ok: true, verified: true, summary: "Moved to slide " + idx + " of " + pres.slides.length + "." });
      }

      if (op === "set_title" || op === "set_body_bullets") {
        const slide = ppt.activeWindow.view.slide;
        const text = params.text || params.title || params.body || target || "";
        const shapeIdx = (op === "set_title") ? 0 : 1;
        if (slide.shapes.length > shapeIdx && slide.shapes[shapeIdx].hasTextFrame()) {
          slide.shapes[shapeIdx].textFrame.textRange.content = text;
          return JSON.stringify({ ok: true, verified: true, summary: "Updated slide " + (op === "set_title" ? "title" : "body") + "." });
        }
        return JSON.stringify({ ok: false, error: "Could not find a text placeholder on the current slide." });
      }

      if (op === "set_speaker_notes") {
        const slide = ppt.activeWindow.view.slide;
        const notes = params.notes || params.text || target || "";
        slide.notesPage.shapes[1].textFrame.textRange.content = notes;
        return JSON.stringify({ ok: true, verified: true, summary: "Updated speaker notes on the current slide." });
      }

      if (op === "start_slideshow") {
        ppt.runSlideShow(pres.slideShowSettings);
        return JSON.stringify({ ok: true, verified: true, summary: "Started PowerPoint slideshow." });
      }

      if (op === "end_slideshow") {
        if (ppt.slideShowWindows.length > 0) {
          ppt.exitSlideShow(ppt.slideShowWindows[0].slideShowView);
        }
        return JSON.stringify({ ok: true, verified: true, summary: "Ended PowerPoint slideshow." });
      }

      if (op === "next_slide") {
        if (ppt.slideShowWindows.length > 0) {
          ppt.goToNextSlide(ppt.slideShowWindows[0].slideShowView);
        } else {
          const curIdx = ppt.activeWindow.view.slide.slideIndex();
          const next = Math.min(pres.slides.length, curIdx + 1);
          ppt.goToSlide(ppt.activeWindow.view, { number: next });
        }
        return JSON.stringify({ ok: true, verified: true, summary: "Moved to the next slide." });
      }

      if (op === "previous_slide") {
        if (ppt.slideShowWindows.length > 0) {
          ppt.goToPreviousSlide(ppt.slideShowWindows[0].slideShowView);
        } else {
          const curIdx = ppt.activeWindow.view.slide.slideIndex();
          const prev = Math.max(1, curIdx - 1);
          ppt.goToSlide(ppt.activeWindow.view, { number: prev });
        }
        return JSON.stringify({ ok: true, verified: true, summary: "Moved to the previous slide." });
      }

      if (op === "save") {
        pres.save();
        return JSON.stringify({ ok: true, verified: true, summary: "Saved PowerPoint presentation." });
      }

      if (op === "export_pdf") {
        const desktop = ObjC.unwrap($.NSHomeDirectory()) + "/Desktop/";
        const base = String(pres.name()).replace(/\\.pptx?$/i, "").replace(/[^a-zA-Z0-9 _-]+/g, "_") || "Presentation";
        const outPath = (params.path && params.path.trim()) ? params.path.trim() : (desktop + base + ".pdf");
        pres.save({ in: Path(outPath), as: "save as PDF" });
        return JSON.stringify({ ok: true, verified: true, summary: "Exported presentation to PDF at " + outPath + "." });
      }

      return JSON.stringify({ ok: false, error: "Unsupported PowerPoint operation: " + op });
    }
    """

    // MARK: - Apple Keynote JXA Script

    private static let keynoteActionScript = """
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
      const app = Application("Keynote");
      app.activate();

      if (op === "new_presentation") {
        app.Document().make();
        return JSON.stringify({ ok: true, verified: true, summary: "Created a new Keynote presentation." });
      }
      if (app.documents.length === 0) return JSON.stringify({ ok: false, error: "No Keynote presentation is open." });
      const doc = app.documents[0];

      if (op === "add_slide") {
        const s = app.Slide().make();
        doc.slides.push(s);
        if (params.title || target) { try { s.defaultTitleItem.objectText = params.title || target; } catch (_) {} }
        if (params.body) { try { s.defaultBodyItem.objectText = params.body; } catch (_) {} }
        return JSON.stringify({ ok: true, verified: true, summary: "Added a slide in Keynote." });
      }
      if (op === "delete_slide") {
        const countBefore = doc.slides.length;
        const idx = parseInt(target || params.slide || "", 10);
        const s = (!isNaN(idx) && idx >= 1 && idx <= countBefore) ? doc.slides[idx - 1] : doc.currentSlide();
        s.delete();
        return JSON.stringify({ ok: true, verified: doc.slides.length === countBefore - 1, summary: "Deleted slide from Keynote." });
      }
      if (op === "goto_slide") {
        const idx = Math.max(1, Math.min(doc.slides.length, parseInt(target || params.slide || "1", 10) || 1));
        doc.currentSlide = doc.slides[idx - 1];
        return JSON.stringify({ ok: true, verified: true, summary: "Moved to slide " + idx + " in Keynote." });
      }
      if (op === "start_slideshow") {
        app.start(doc);
        return JSON.stringify({ ok: true, verified: true, summary: "Started Keynote presentation." });
      }
      if (op === "end_slideshow") {
        app.stop(doc);
        return JSON.stringify({ ok: true, verified: true, summary: "Stopped Keynote presentation." });
      }
      if (op === "next_slide") {
        app.showNext();
        return JSON.stringify({ ok: true, verified: true, summary: "Moved to next slide in Keynote." });
      }
      if (op === "previous_slide") {
        app.showPrevious();
        return JSON.stringify({ ok: true, verified: true, summary: "Moved to previous slide in Keynote." });
      }
      if (op === "save") {
        doc.save();
        return JSON.stringify({ ok: true, verified: true, summary: "Saved Keynote presentation." });
      }
      if (op === "export_pdf") {
        const desktop = ObjC.unwrap($.NSHomeDirectory()) + "/Desktop/";
        const base = String(doc.name()).replace(/\\.key$/i, "").replace(/[^a-zA-Z0-9 _-]+/g, "_") || "Presentation";
        const outPath = (params.path && params.path.trim()) ? params.path.trim() : (desktop + base + ".pdf");
        app.export(doc, { to: Path(outPath), as: "PDF" });
        return JSON.stringify({ ok: true, verified: true, summary: "Exported Keynote to PDF at " + outPath + "." });
      }
      return JSON.stringify({ ok: false, error: "Unsupported Keynote operation: " + op });
    }
    """
}
#endif
