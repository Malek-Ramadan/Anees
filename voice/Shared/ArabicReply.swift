import Foundation

/// Says Anees's own fixed sentences in Egyptian Arabic.
///
/// Results, errors and progress are written in English in the code, where the log and the agent model
/// also read them. When Arabic is selected, they pass through here just before they are shown or
/// spoken. Text that no rule covers, such as a model's English summary, goes to the local model in
/// `VoiceSession.arabicText`. If that fails too, `unknown` still says in Arabic how the step ended.
enum ArabicReply {
    enum Outcome { case done, unconfirmed, cancelled, failed, message }

    /// Names quoted from the screen may stay in their own script, so they do not count.
    static func isArabic(_ text: String) -> Bool {
        let own = text.replacingOccurrences(of: #"“[^”]*”|«[^»]*»|"[^"]*"|https?://\S+"#, with: " ", options: .regularExpression)
        var arabic = 0, other = 0, startsArabic = false
        for scalar in own.unicodeScalars where scalar.properties.isAlphabetic {
            let isArabic = (0x0600...0x06FF).contains(scalar.value) || (0x0750...0x077F).contains(scalar.value)
            if arabic + other == 0 { startsArabic = isArabic }
            if isArabic { arabic += 1 } else { other += 1 }
        }
        // “فتحت Google Chrome” is an Arabic sentence. Digits alone need no translation.
        return arabic == 0 ? other == 0 : arabic * (startsArabic ? 6 : 2) >= other
    }

    static func unknown(_ outcome: Outcome) -> String {
        switch outcome {
        case .done: return "تم تنفيذ طلبك."
        case .unconfirmed: return "نفذت الخطوة، بس مش متأكد إنها نجحت."
        case .cancelled: return "اتلغت الخطوة ومعملتش حاجة."
        case .failed: return "حصلت مشكلة ومقدرتش أكمل. جرب تاني."
        case .message: return "حصلت مشكلة. جرب تاني."
        }
    }

    /// The whole reply for a finished turn. Nil when `detail` needs the model.
    static func reply(_ outcome: Outcome, detail: String) -> String? {
        guard let text = isArabic(detail) ? detail : known(detail) else { return nil }
        return wrap(outcome, text: text, detail: detail)
    }

    static func wrap(_ outcome: Outcome, text: String, detail: String) -> String {
        switch outcome {
        case .done, .message: return text
        case .cancelled: return text.hasPrefix("اتلغ") || text.contains("معملتش") ? text : "اتلغت الخطوة. " + text
        case .failed: return "معرفتش أكمل. " + text
        case .unconfirmed:
            // These already say that something did not work.
            let explains = #"^(?:I can't|I couldn't|I clicked|Stopped|Nothing changed|The page did|Could not|Couldn't|Reached|Sent |Attempted|Drew shapes, but|Moved pointer in .*but|Excel has|.* changed the screen)"#
            let says = plain(detail).range(of: explains, options: .regularExpression) != nil
                || text.range(of: #"مقدرتش|معرفتش|ملقيتش|مش متأكد|مش شايف|وقفت|لسه"#, options: .regularExpression) != nil
            return says ? text : text + " بس مش متأكد إنها نجحت."
        }
    }

    /// Nil when no rule covers the sentence.
    static func known(_ english: String) -> String? {
        let text = plain(english)
        guard !text.isEmpty else { return nil }
        if let exact = sentences[text] { return exact }
        for rule in rules {
            if let result = rule.apply(text) { return result }
        }
        // Two known sentences in a row, such as an error followed by what to do about it.
        if let split = text.range(of: #"(?<=[.!?])\s+(?=[A-Z])"#, options: .regularExpression),
           let first = known(String(text[..<split.lowerBound])), let second = known(String(text[split.upperBound...])) {
            return first + " " + second
        }
        return composed(text)
    }

    private static func plain(_ text: String) -> String {
        var text = text.replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, ".…".contains(last) { text.removeLast() }
        return text
    }

    // MARK: Rules

    private struct Rule {
        let regex: NSRegularExpression
        let template: String

        init(_ pattern: String, _ template: String) {
            regex = try! NSRegularExpression(pattern: "^(?:" + pattern + ")$", options: [.dotMatchesLineSeparators])
            self.template = template
        }

        /// `$1` keeps a name as it is. `{1}` says a known word or sentence in Arabic.
        func apply(_ text: String) -> String? {
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            var result = template
            for index in 1..<max(2, match.numberOfRanges) {
                let value = index < match.numberOfRanges ? Range(match.range(at: index), in: text).map { String(text[$0]) } ?? "" : ""
                if result.contains("{\(index)}") {
                    guard let said = ArabicReply.word(value) else { return nil }
                    result = result.replacingOccurrences(of: "{\(index)}", with: said)
                }
                result = result.replacingOccurrences(of: "$\(index)", with: value)
            }
            return result
        }
    }

    /// A part of a sentence. A capitalised name stays, a phrase must be known.
    private static func word(_ value: String) -> String? {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty || isArabic(key) { return key }
        if let said = words[key.lowercased()] { return said }
        if let said = known(key) { return said.hasSuffix(".") ? String(said.dropLast()) : said }
        return key.split(separator: " ").count <= 4 && key.first?.isUppercase == true ? key : nil
    }

    private static let words: [String: String] = [
        "on": "شغال", "off": "مقفول", "running": "شغال", "idle": "واقف", "dark": "الغامق", "light": "الفاتح",
        "desktop": "سطح المكتب", "downloads": "التنزيلات", "documents": "المستندات", "applications": "التطبيقات",
        "pictures": "الصور", "movies": "الأفلام", "music": "الموسيقى", "home": "المجلد الرئيسي", "folder": "المجلد",
        "right": "اليمين", "left": "الشمال", "up": "فوق", "down": "تحت", "bottom": "تحت", "top": "فوق",
        "first": "الأول", "second": "التاني", "third": "التالت", "fourth": "الرابع", "fifth": "الخامس", "middle": "اللي في النص",
        "video": "الفيديو", "result": "النتيجة", "search result": "نتيجة البحث", "link": "الرابط", "article": "المقال",
        "post": "البوست", "item": "العنصر", "minimize": "تصغير", "maximize": "تكبير", "hide": "إخفاء", "close": "قفل",
        "close_window": "قفل", "output": "الخرج", "input": "الدخل", "deliberate": "بهدوء", "balanced": "بسرعة متوسطة", "fast": "بسرعة",
        "the active window": "النافذة", "active window": "النافذة", "window": "النافذة", "canvas drawing": "الرسمة",
        "this app": "التطبيق ده", "a messaging app": "برنامج الرسايل", "manual input detected": "إنت حركت الماوس أو الكيبورد",
        "return": "Return", "space": "Space", "tab": "Tab", "escape": "Escape", "click": "ضغط", "double-click": "ضغط مرتين",
        "right-click": "ضغط يمين", "scroll": "التمرير", "key press": "ضغط الزرار"
    ]

    private static let sentences: [String: String] = [
        // Outcomes
        "Verified": "تم", "Sent (unverified)": "مش مؤكد", "Cancelled": "اتلغت", "Failed": "معرفتش أكمل", "Stopped": "وقفت", "Completed": "خلصت",
        "Finished the task": "خلصت المطلوب.", "Action was not performed": "معملتش الخطوة دي.", "Input was not sent": "معملتش الخطوة دي.",
        "The app changed. Please ask again": "التطبيق اتغير. اطلبها تاني لو سمحت.",
        "Unverified": "مش مؤكد",
        // Status line
        "Starting co-pilot": "ببدأ…", "Resuming task": "بكمل المهمة…", "Looking at the screen": "ببص على الشاشة…",
        "Waiting for the Skip button": "مستني زرار التخطي…", "Transcribing": "بكتب اللي قلته…", "Reading the screen": "بقرا الشاشة…",
        "Answering": "بجاوبك…", "Planning next step": "بفكر في الخطوة الجاية…", "Planning next action": "بفكر في الخطوة الجاية…",
        "Reading live screen": "بقرا الشاشة…", "Speaking": "بتكلم…", "Designing Excel template": "بجهز جدول الإكسل…",
        "Building Excel template": "بجهز جدول الإكسل…", "Designing draw.io diagram": "بجهز الرسم التوضيحي…", "Building draw.io diagram": "بجهز الرسم التوضيحي…",
        "Clearing canvas before drawing": "بمسح اللوحة قبل الرسم…", "Safety check — approve once or cancel": "مراجعة أمان: وافق مرة واحدة أو الغي",
        "Paused — user took control. Type to redirect or click Resume": "وقفت مؤقتًا عشان إنت مسكت الماوس. اكتب طلب جديد أو دوس Resume.",
        "Paused — user took control": "وقفت مؤقتًا عشان إنت مسكت الماوس",
        "Connecting live display stream": "بوصل بالشاشة…",
        // Session
        "Clear or send the draft and screen text before starting hands-free": "امسح أو ابعت المكتوب الأول قبل ما تبدأ المحادثة الصوتية.",
        "Live desktop and Mac actions are unavailable in remote mode": "التحكم في الماك مش متاح مع نموذج بعيد.",
        "No speech detected. Try again": "مسمعتش كلام. جرب تاني.", "Conversation stopped": "المحادثة وقفت.",
        "Review your words, then send": "راجع كلامك وبعدين ابعته.", "Emergency stop triggered (Esc×2)": "وقفت كل حاجة عشان دوست Esc مرتين.",
        "Cleared the highlight": "شلت التحديد.",
        "Enable Cursor and keyboard and wait for the desktop preview": "شغل التحكم في الماوس والكيبورد واستنى صورة الشاشة تظهر.",
        "Enable Cursor and keyboard before starting this sequence": "شغل التحكم في الماوس والكيبورد الأول.",
        "Unsupported command. Try “Open Safari” or “Highlight Search”": "الأمر ده مش مدعوم. جرب تقول افتح سفاري.",
        "Stop the active turn first": "وقف اللي شغال الأول.", "Stopped by the user": "وقفت بناءً على طلبك.",
        "OpenAI mode. Text and recent cloud turns are sent to the configured gateway": "وضع OpenAI. النص وآخر الرسايل بتتبعت للخدمة المضبوطة.",
        "Paired Mac mode. Text and recent paired turns are sent to the selected Mac": "وضع الماك المقترن. النص وآخر الرسايل بتتبعت للماك المختار.",
        "Review the image before sending to Qwen vision": "راجع الصورة قبل ما تبعتها.", "Please shorten your message": "الرسالة طويلة. قصرها لو سمحت.",
        "Please shorten the command": "الأمر طويل. قصره لو سمحت.", "App changed. Review and send again": "التطبيق اتغير. راجع وابعت تاني.",
        "No readable text. Choose Qwen or Gemma on a Mac for vision support, or import a readable screenshot": "ملقيتش نص مقروء. اختار Qwen أو Gemma عشان يشوف الصورة، أو هات صورة أوضح.",
        "Action proposal was too long": "الاقتراح طويل زيادة عن اللزوم.", "The request changed. Propose again": "الطلب اتغير. اطلبه تاني.",
        "No supported action was proposed": "ملقيتش خطوة مناسبة أعملها.", "Review this action. Nothing has been performed": "راجع الخطوة دي. لسه معملتش حاجة.",
        "The proposal expired": "الاقتراح وقته خلص.", "Action rejected": "رفضت الخطوة.", "The proposal is no longer valid": "الاقتراح مبقاش صالح.",
        "Voice muted": "كتمت صوتي.", "Voice unmuted": "رجعت صوتي.", "Opening another app is unavailable in this build": "فتح تطبيق تاني مش متاح في النسخة دي.",
        "Screen context was used for this answer only": "استخدمت صورة الشاشة للإجابة دي بس.", "No answer was returned": "مفيش إجابة رجعت. جرب تاني.",
        "No voice is installed for this language. Read the reply above": "مفيش صوت متسطب للغة دي. اقرا الرد فوق.",
        "The previous turn is still stopping. Try again shortly": "الطلب اللي فات لسه بيقف. جرب تاني بعد شوية.",
        // Agent
        "I can't see a Skip button, so I didn't click anything. Some ads can't be skipped": "مش شايف زرار التخطي، فمضغطتش على حاجة. فيه إعلانات مينفعش تتخطى.",
        "Cleared the canvas": "مسحت اللوحة.",
        "Sent Command+A and Backspace, but strokes still appear on the canvas": "حاولت أمسح اللوحة، بس لسه فيه خطوط ظاهرة.",
        "Attempted the Office action, but could not confirm the change on screen": "نفذت الخطوة في أوفيس، بس مقدرتش أتأكد إن حاجة اتغيرت.",
        "Drew shapes, but no visible change appeared on the canvas": "رسمت الأشكال، بس مفيش حاجة ظهرت على اللوحة. مش متأكد إنها نجحت.",
        "I clicked the item, but the page didn't change. It may have opened in another tab": "ضغطت عليه، بس الصفحة متغيرتش. ممكن يكون اتفتح في تاب تاني.",
        "Nothing changed. This tab has no other page to go to. If the page opened in its own tab, say “close this tab”": "مفيش حاجة اتغيرت. التاب ده مفيهوش صفحة تانية أرجع لها. لو الصفحة اتفتحت في تاب لوحدها، قول اقفل التاب.",
        "Scrolled until the page stopped moving": "نزلت لحد ما الصفحة وقفت.", "The page did not move": "الصفحة متحركتش.",
        "I couldn't find that item, so I stopped. Say its position, such as “open the second video”, or a few words of its title": "ملقيتش اللي طلبته، فوقفت. قول ترتيبه، زي افتح تاني فيديو، أو كام كلمة من عنوانه.",
        "Stopped alternating between the same clicks to avoid a loop": "وقفت عشان كنت بكرر نفس الضغطات من غير فايدة.",
        "Reached the 25-step limit. Say “continue” to keep going": "وصلت لآخر حد، خمسة وعشرين خطوة. قول كمل لو عايزني أكمل.",
        "Qwen returned an unreadable action step. Stopped safely": "مفهمتش الخطوة الجاية، فوقفت من غير ما أعمل حاجة غلط. قول الطلب تاني بشكل تاني.",
        "I couldn't put an answer together. Please ask again": "مقدرتش أجهز إجابة. اسألني تاني.",
        "The requested app isn't in front. Stopped after the first step": "التطبيق المطلوب مش ظاهر قدامي. وقفت بعد أول خطوة.",
        "Couldn't confirm the new app view. Please ask again": "مقدرتش أتأكد من شكل التطبيق الجديد. اطلبها تاني.",
        "The view changed. Ask again to highlight the new view": "الشاشة اتغيرت. اطلبها تاني.", "The target is unavailable": "المكان المطلوب مش متاح.",
        "Desktop control is off. Stop, enable Cursor and keyboard, then start again": "التحكم في الجهاز مقفول. وقف، وشغل الماوس والكيبورد، وابدأ تاني.",
        "Wait for the desktop preview, then ask again": "استنى صورة الشاشة تظهر واطلب تاني.",
        "The target app changed. Please ask again": "التطبيق اتغير. اطلبها تاني.", "The desktop changed. Please ask again": "الشاشة اتغيرت. اطلبها تاني.",
        "The target changed. Please ask again": "المكان المطلوب اتغير. اطلبها تاني.",
        "I couldn't match a visible label. Try an exact label or use Qwen for visual targeting": "ملقيتش كلمة مطابقة على الشاشة. قول الاسم زي ما هو مكتوب.",
        "I couldn't locate that control reliably": "مقدرتش أحدد مكانه بالظبط.", "I found multiple matches. Use a more specific target": "لقيت أكتر من واحد. حدد أكتر.",
        "This build lacks the local live vision provider": "النسخة دي مفيهاش قراءة الشاشة.",
        "Waiting for the live desktop. Ask again once the preview appears": "لسه مستني صورة الشاشة. اطلب تاني لما تظهر.", "No desktop context is available": "مش شايف الشاشة دلوقتي.",
        // Input and permissions. The words for each permission also pick the right settings page.
        "Accessibility is enabled, but macOS needs Anees to restart before sending clicks or typing. Quit Anees (⌘Q) and reopen it": "إمكانية الوصول متفعلة، بس لازم تقفل أنيس وتفتحه تاني عشان أقدر أضغط وأكتب.",
        "Allow this Anees app in System Settings → Privacy & Security → Accessibility. If Anees is already turned on after a rebuild, remove it (−), add this copy (+), then quit and reopen Anees": "اسمح لأنيس من إعدادات النظام، الخصوصية والأمان، إمكانية الوصول. لو متفعل بالفعل، شيله وضيفه تاني، وبعدين اقفل أنيس وافتحه.",
        "Allow Anees in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Anees": "اسمح لأنيس من إعدادات النظام، الخصوصية والأمان، تسجيل الشاشة، وبعدين افتح أنيس تاني.",
        "Use a supported browser or Mac app with a normal window on the main display": "افتح متصفح أو تطبيق بنافذة عادية على الشاشة الرئيسية.",
        "I couldn't confirm the same app, window and focus. Keep the target in front and ask again": "التطبيق أو النافذة اتغيرت. خلي المطلوب قدامي واطلب تاني.",
        "Choose a visible point inside the active window, away from the menu bar, Dock and screen edges": "المكان ده بره النافذة اللي قدامي، فمضغطتش عليه. قول اسم الحاجة أو ترتيبها.",
        "Use a normal editable text field. Secure input and protected controls are blocked": "محتاج خانة كتابة عادية. مش بكتب في خانات كلمات السر.",
        "This command is unsupported or needs a new review": "الأمر ده مش مدعوم أو محتاج مراجعة جديدة.", "I couldn't create the requested input event": "مقدرتش أنفذ الضغطة دي.",
        "Release modifier keys and mouse buttons, then ask again": "سيب أزرار الكيبورد والماوس واطلب تاني.",
        "Select 1–80 characters of ordinary single-line text and try again": "حدد نص قصير في سطر واحد وجرب تاني.",
        "Paused: secure password field is active": "وقفت عشان فيه خانة كلمة سر مفتوحة.", "Bring a target app window to the front": "خلي نافذة التطبيق المطلوب قدامي.",
        "The main display is unavailable": "الشاشة الرئيسية مش متاحة.", "The main display changed. Start sharing again": "الشاشة الرئيسية اتغيرت. ابدأ المشاركة تاني.",
        "I couldn't exclude Anees from screen capture. Close extra Anees windows and try again": "اقفل نوافذ أنيس الزيادة وجرب تاني.",
        "Sharing conditions changed. Start sharing again": "حالة المشاركة اتغيرت. ابدأ المشاركة تاني.", "Invalid display size": "مقاس الشاشة مش مدعوم.",
        "Display sharing stopped": "مشاركة الشاشة وقفت.", "Display sharing is no longer active": "مشاركة الشاشة مش شغالة.", "Display sharing was interrupted": "مشاركة الشاشة اتقطعت.",
        "The shared display stopped or went blank": "الشاشة المشاركة وقفت أو بقت سودا.", "Unsupported system audio format. Try sharing without audio": "صوت الجهاز بصيغة مش مدعومة. جرب المشاركة من غير صوت.",
        "Unsupported system audio format": "صوت الجهاز بصيغة مش مدعومة.", "System audio recognition failed": "مقدرتش أفهم صوت الجهاز.", "System audio recognition stalled": "فهم صوت الجهاز وقف.",
        "Automation permission is needed in System Settings → Privacy & Security → Automation": "محتاج إذن الأتمتة من إعدادات النظام، الخصوصية والأمان.",
        "Restarted": "اتعاد تشغيله.",
        // Microphone
        "Could not convert microphone audio": "حصلت مشكلة في صوت الميكروفون. جرب تاني.", "Audio conversion failed": "حصلت مشكلة في الصوت. جرب تاني.",
        "The speech worker stopped. Try again": "برنامج فهم الكلام وقف. جرب تاني.", "Invalid speech response": "حصلت مشكلة في فهم الكلام. جرب تاني.",
        "Update the speech worker": "برنامج فهم الكلام محتاج تحديث.", "Audio buffer unavailable": "حصلت مشكلة في الصوت. جرب تاني.", "No microphone audio": "مفيش صوت جاي من الميكروفون.",
        "Microphone access was denied": "مفيش إذن لاستخدام الميكروفون. فعله من إعدادات النظام.", "Microphone input format is unavailable": "الميكروفون مش متاح دلوقتي.",
        "Could not start the speech worker": "مقدرتش أشغل برنامج فهم الكلام.", "Recording reached the time limit. Try a shorter question": "الكلام كان طويل. جرب سؤال أقصر.",
        "Speech worker failed": "برنامج فهم الكلام فشل. جرب تاني.", "Recording has not started yet": "التسجيل لسه مبدأش.",
        "Recording was interrupted or too long. Please try again": "التسجيل اتقطع أو كان طويل. جرب تاني.",
        "Speech recognition stalled. The worker was stopped. Try again": "فهم الكلام وقف. جرب تاني.", "Recognition failed": "مقدرتش أفهم الكلام. جرب تاني.",
        // Screenshots
        "Select a readable screenshot under 16 MiB and 20 megapixels": "اختار صورة واضحة أصغر من ١٦ ميجا.", "Could not read the selected screenshot": "مقدرتش أقرا الصورة.",
        "Could not resize the selected frame": "مقدرتش أجهز الصورة.", "No readable text detected. Try a closer screenshot": "ملقيتش كلام مقروء. جرب صورة أقرب.",
        "Window sharing was cancelled": "مشاركة النافذة اتلغت.", "Window is unavailable": "النافذة مش متاحة.",
        // Apps
        "I couldn't find that application on this Mac": "ملقيتش التطبيق ده على الماك.", "I couldn't verify the publisher of that application": "مقدرتش أتأكد من مصدر التطبيق ده.",
        "I couldn't bring the requested app to the front": "مقدرتش أجيب التطبيق قدام.", "Outlook is open": "أوتلوك مفتوح.", "Opened the requested application": "فتحت التطبيق.",
        "Mute Anees Voice": "كتم صوت أنيس", "Unmute Anees Voice": "تشغيل صوت أنيس", "Bring Outlook forward and show unread mail in its current folder": "عرض الرسايل غير المقروءة في أوتلوك",
        "Review app action": "مراجعة الخطوة", "Cleared the overlay": "مسحت اللي على الشاشة.", "Updated overlay styling": "غيرت ألوان الكارت.", "Updated overlay card colors": "غيرت ألوان الكارت.",
        "Drew circle overlay": "رسمت دايرة.", "Drew box overlay": "رسمت مربع.", "Drew arrow overlay": "رسمت سهم.", "Spotlighted target area": "نورت المكان المطلوب.",
        "Couldn't encode the draw.io diagram URL": "مقدرتش أجهز الرسم التوضيحي.",
        // What a step does
        "Scroll up": "التمرير لفوق", "Scroll down": "التمرير لتحت", "Scrolling up": "بطلع لفوق", "Scrolling down": "بنزل لتحت",
        "Scrolled up": "طلعت لفوق.", "Scrolled down": "نزلت لتحت.",
        "Scrolling page up": "بطلع صفحة لفوق", "Scrolling page down": "بنزل صفحة لتحت", "Scrolling to top of page": "بطلع لأول الصفحة", "Scrolling to bottom of page": "بنزل لآخر الصفحة",
        "Navigating back": "برجع للصفحة اللي فاتت", "Going back": "برجع للصفحة اللي فاتت", "Navigating forward": "بروح للصفحة اللي بعدها", "Refreshing page": "بحدث الصفحة",
        "Opening new tab": "بفتح تاب جديد", "Closing tab": "بقفل التاب", "Closing this tab": "بقفل التاب", "Closing the tab it opened in": "بقفل التاب اللي اتفتح",
        "Clearing screen overlay": "بمسح اللي على الشاشة", "Updating overlay colors": "بغير ألوان الكارت", "Skipping the ad": "بتخطى الإعلان", "Clear overlay": "مسح اللي على الشاشة",
        "Copy and paste": "نسخ ولصق", "Explaining": "بشرح", "Answer": "إجابة", "Creating a new mail": "بعمل رسالة جديدة", "Selecting canvas": "بحدد اللوحة", "Clearing canvas": "بمسح اللوحة",
        "Selecting all content": "بحدد الكل", "Remove selected table content": "بمسح اللي متحدد", "Restore previous window layout": "ترجيع ترتيب النوافذ",
        "Clear active Excel sheet (contents, formatting, and tables)": "مسح ورقة الإكسل كلها",
        // Shortcuts
        "Pressed Command+W": "قفلت التاب.", "Press command+w": "قفل التاب", "Pressed Command+[": "رجعت للصفحة اللي فاتت.", "Press command+[": "الرجوع للصفحة اللي فاتت",
        "Pressed Command+]": "رحت للصفحة اللي بعدها.", "Press command+]": "الذهاب للصفحة اللي بعدها", "Pressed Command+T": "فتحت تاب جديد.", "Press command+t": "فتح تاب جديد",
        "Pressed Command+R": "حدثت الصفحة.", "Press command+r": "تحديث الصفحة",
        "Pressed Command+Up": "طلعت لأول الصفحة.", "Press command+up": "الطلوع لأول الصفحة", "Pressed Command+Down": "نزلت لآخر الصفحة.", "Press command+down": "النزول لآخر الصفحة",
        "Press page_down": "النزول صفحة", "Press page_up": "الطلوع صفحة",
        // System
        "Couldn't read audio status": "مقدرتش أقرا حالة الصوت.", "Wi-Fi is turned off": "الواي فاي مقفول.", "Wi-Fi is on, not connected to a network": "الواي فاي شغال بس مش متصل بشبكة.",
        "Couldn't read Wi-Fi status": "مقدرتش أقرا حالة الواي فاي.", "Bluetooth is turned off": "البلوتوث مقفول.", "Bluetooth is on (no devices currently connected)": "البلوتوث شغال ومفيش جهاز متوصل.",
        "Couldn't read Bluetooth status": "مقدرتش أقرا حالة البلوتوث.", "Couldn't read storage information": "مقدرتش أقرا مساحة التخزين.", "Couldn't read appearance mode": "مقدرتش أقرا وضع المظهر.",
        "No other user applications are currently open": "مفيش تطبيقات تانية مفتوحة.", "No printers are currently configured": "مفيش طابعات متضافة.",
        "Put display to sleep": "طفيت الشاشة.", "Put the display to sleep": "طفيت الشاشة.", "Increased screen brightness": "عليت إضاءة الشاشة.", "Decreased screen brightness": "وطيت إضاءة الشاشة.",
        "Adjusted screen brightness via hardware brightness keys": "عدلت إضاءة الشاشة.", "Toggled media playback": "شغلت أو وقفت التشغيل.", "Skipped to next track": "نقلت على اللي بعده.",
        "Went to previous track": "رجعت على اللي قبله.", "Locked the screen": "قفلت الشاشة.", "Started the screen saver": "شغلت شاشة التوقف.", "Keep-awake mode is already active": "الجهاز أصلًا مش هينام.",
        "Keep-awake enabled (display and system sleep paused until stopped or Voice ends)": "الجهاز مش هينام لحد ما توقفها أو تقفل المحادثة.", "Keep-awake disabled; normal sleep timers restored": "رجعت وضع النوم العادي.",
        "Putting Mac to sleep": "بنيم الماك.", "Initiating Mac restart": "بعيد تشغيل الماك.", "Initiating Mac shutdown": "بقفل الماك.", "Initiating log out": "بسجل الخروج.", "Emptied the Trash": "فضيت سلة المهملات.",
        "Increased keyboard backlight brightness": "عليت إضاءة الكيبورد.", "Decreased keyboard backlight brightness": "وطيت إضاءة الكيبورد.", "Turned off keyboard backlight": "طفيت إضاءة الكيبورد.",
        "Cancelled all queued print jobs": "لغيت كل أوامر الطباعة.", "Started Time Machine backup": "بدأت النسخ الاحتياطي.", "Stopped Time Machine backup": "وقفت النسخ الاحتياطي.",
        "Running on AC power (no internal battery detected; Low Power Mode is on)": "الجهاز شغال على الكهربا ووضع توفير الطاقة شغال.", "Running on AC power (no internal battery detected; Low Power Mode is off)": "الجهاز شغال على الكهربا.",
        "Erasing, resetting, or formatting macOS is permanently blocked for safety": "مسح الجهاز أو إعادة ضبطه ممنوع نهائيًا عشان الأمان.", "Emptying the Trash permanently deletes files": "تفريغ سلة المهملات بيحذف الملفات نهائيًا.",
        "Installing macOS software updates may restart your Mac": "تحديث النظام ممكن يعيد تشغيل الماك.", "Cancelling active print jobs requires confirmation": "إلغاء الطباعة محتاج موافقتك.",
        "Turning off Wi-Fi will disconnect this Mac from the network": "قفل الواي فاي هيفصل الماك عن الشبكة.",
        "Clearing the active Excel sheet removes all cell contents, formatting, and tables": "مسح الورقة هيشيل كل البيانات والتنسيق والجداول.",
        // Office
        "Excel has nothing left to undo": "مفيش حاجة تانية أتراجع عنها في إكسل.", "Excel has nothing to redo": "مفيش حاجة أعيدها في إكسل.", "Microsoft Excel is not running": "إكسل مش مفتوح.",
        "Open a workbook in Microsoft Excel first": "افتح ملف في إكسل الأول.", "The sheet is empty": "الورقة فاضية.", "Nothing is selected": "مفيش حاجة متحددة.", "Panes weren't frozen": "مفيش صفوف متثبتة أصلًا.",
        "There is no data to sort": "مفيش بيانات أرتبها.", "Office action failed": "الخطوة في أوفيس فشلت.",
        "Stopped: Excel is no longer the front app, so Anees did not click or type anything else": "وقفت عشان إكسل مبقاش قدامي، ومضغطتش على حاجة تانية.",
        "Paused: a password field is active, so Anees will not type": "وقفت عشان فيه خانة كلمة سر مفتوحة.",
        "Excel didn't answer when Anees read the workbook. Check that no Excel dialog is waiting, then ask again": "إكسل مردش. شوف لو فيه نافذة مستنية رد، واطلب تاني.",
        "Presentation has no slides": "العرض مفيهوش شرايح.", "Can't delete the only worksheet in the workbook": "مينفعش أحذف الورقة الوحيدة في الملف.",
        "Running Office macros, scripts, or changing Trust Center security is blocked": "تشغيل الماكرو أو تغيير أمان أوفيس ممنوع."
    ]

    private static let app = #"(.+?)"#
    private static let rules: [Rule] = [
        // Next to the pointer
        Rule(#"Anees · (?:Moving|Dragging|Dragged)"#, "أنيس · بحرك الماوس"), Rule(#"Anees · (?:Right-c|Double-c|C)licking"#, "أنيس · بضغط"), Rule(#"Anees · Drawing.*"#, "أنيس · برسم"),
        Rule(#"Anees · Typing"#, "أنيس · بكتب"), Rule(#"Anees · Scrolling up"#, "أنيس · بطلع لفوق"), Rule(#"Anees · Scrolling down"#, "أنيس · بنزل لتحت"), Rule(#"Anees · (?:Copying|Reading source|Select.*)"#, "أنيس · بنسخ"),
        Rule(#"Anees · (?:Pasting|Focusing target)"#, "أنيس · بلصق"), Rule(#"Anees · (?:Key )?(.+)"#, "أنيس · $1"),
        // Progress
        Rule(#"Step (\d+)(?:/\d+)? · Qwen planning.*"#, "خطوة $1 · بفكر في الخطوة الجاية…"),
        Rule(#"Step (\d+)(?:/\d+)?(?: ·|:) (.+)"#, "خطوة $1 · {2}"),
        Rule(#"Designing (.+)"#, "بجهز {1}"), Rule(#"Categorizing (.+?) files"#, "برتب ملفات {1}"), Rule(#"Organizing “.+” is restricted.*"#, "بقدر أرتب مجلداتك الشخصية بس، زي سطح المكتب والتنزيلات."),
        Rule(#"Organizing (.+)"#, "برتب {1}"), Rule(#"Drawing (.+)"#, "برسم $1"), Rule(#"Clearing canvas and drawing (.+)"#, "بمسح اللوحة وبرسم $1"),
        Rule(#"(?:Co-Pilot ready · )?Listening… \((.+)\)"#, "سامعك… ($1)"), Rule(#"(?:Co-Pilot ready · )?Watching display · (.+)"#, "جاهز · $1"),
        Rule(#"Acting \((.+)\)…?"#, "بنفذ {1}…"), Rule(#"Paused \((.+)\)\. Take over, type a redirect, or click Resume"#, "وقفت مؤقتًا عشان {1}. اكتب طلب جديد أو دوس Resume."),
        Rule(#"Stopped via global shortcut \((.+)\)"#, "وقفت عشان دوست $1."), Rule(#"Stopped at step (\d+)"#, "وقفت عند خطوة $1."),
        Rule(#"(?:Qwen Agent|Safety Check) · Step (\d+)"#, "مراجعة خطوة $1"),
        Rule(#"Gemini mode \((.+?)\)\..*"#, "وضع Gemini ($1). النص وآخر الرسايل بتتبعت لجوجل."), Rule(#"Switched Gemini model to (.+)"#, "حولت على $1."),
        Rule(#"New conversation for (.+)"#, "محادثة جديدة مع $1."),
        // Outcomes
        Rule(#"Verified · (.+)"#, "{1}."), Rule(#"Cancelled · (.+)"#, "اتلغت الخطوة. {1}."), Rule(#"Failed · (.+)"#, "معرفتش أكمل. {1}."),
        Rule(#"Error: (.+)"#, "حصل خطأ. {1}."), Rule(#"Could not confirm completion: .+"#, "مقدرتش أتأكد إن المطلوب اتعمل."),
        Rule(#"Stopped repeating the same (?:sequence|\d+-step).*"#, "وقفت عشان كنت بكرر نفس الخطوات من غير فايدة."), Rule(#"Stopped repeating.*to avoid a loop"#, "وقفت عشان كنت بكرر نفس الخطوة من غير فايدة."),
        Rule(#".+ changed the screen\. Stopped before clicking the same spot again"#, "ضغطت والشاشة اتغيرت، فوقفت قبل ما أضغط في نفس المكان تاني."),
        // Safety questions
        Rule(#"[^:]{3,40}: (Opening a payment.*|High-impact.*|Shortcut Command.*|Typing (?:sensitive|and pressing).*|Clearing the active.*|Sensitive System.*|Modifying security.*|Emptying.*|Turning off.*)"#, "{1}"),
        Rule(#"Opening a payment or checkout page.*"#, "ده هيفتح صفحة دفع."), Rule(#"Shortcut Command\+Return sends a message in (.+)"#, "ده هيبعت رسالة في {1}."), Rule(#"Shortcut Command\+Shift\+D sends an email.*"#, "ده هيبعت إيميل."),
        Rule(#"Shortcut .* can delete.*"#, "الاختصار ده ممكن يحذف ملفات."), Rule(#"Typing sensitive system command “(.+)”"#, "ده هيكتب أمر حساس في النظام: «$1»."), Rule(#"Typing and pressing Return in (.+) may send a message"#, "ده ممكن يبعت رسالة في {1}."),
        Rule(#"High-impact payment/purchase.*"#, "الضغطة دي ممكن تدفع أو تشتري حاجة."), Rule(#"High-impact delete/removal.*"#, "الضغطة دي ممكن تحذف حاجة."), Rule(#"High-impact system or security.*"#, "الضغطة دي ممكن تغير أمان الجهاز."),
        Rule(#"High-impact send/publish.*"#, "الضغطة دي ممكن تبعت أو تنشر حاجة."), Rule(#"(?:Sensitive System Settings change|Modifying security or privacy|Security or privacy change).*"#, "ده هيغير إعداد حساس في الجهاز ومحتاج موافقتك."),
        Rule(#"Power action .* will interrupt.*"#, "ده هيوقف اللي شغال وممكن تضيع حاجة متحفظتش."), Rule(#"Enabling macOS Sharing.*"#, "ده هيفتح الماك للشبكة."), Rule(#".*deletes or overwrites document content"#, "ده هيحذف أو يغير محتوى المستند."),
        // Opening
        Rule(#"Open apps \((\d+)\): (.+)"#, "فيه $1 تطبيقات مفتوحة: $2."), Rule(#"Opened lock screen shortcut"#, "قفلت الشاشة."),
        Rule(#"Opened System Settings → (.+?)(?:\.|,) .+"#, "فتحت إعدادات النظام على $1، بس لازم تكمل بنفسك."), Rule(#"Opened System Settings → (.+)"#, "فتحت إعدادات النظام على $1."),
        Rule(#"Opened Notifications settings for (.+?),.*"#, "فتحت إعدادات إشعارات $1، بس لازم تكمل بنفسك."),
        Rule(#"Opened “(.+)” in draw\.io.*"#, "رسمت «$1» في draw.io."), Rule(#"Opened (.+) folder in Finder"#, "فتحت مجلد {1}."), Rule(#"Opened “(.+)”"#, "فتحت «$1»."),
        Rule(#"(?:Already opened|Opened) (?:www\.)?youtube\.com"#, "فتحت يوتيوب."), Rule(#"(?:Already opened|Opened) (?:www\.)?google\.com"#, "فتحت جوجل."),
        Rule(#"(?:Already opened|Opened) \#(app)"#, "فتحت $1."), Rule(#"Opening (.+) folder in Finder"#, "بفتح مجلد {1}"), Rule(#"Opening System Settings.*"#, "بفتح إعدادات النظام"), Rule(#"Opening YouTube"#, "بفتح يوتيوب"),
        Rule(#"Opening \#(app)"#, "بفتح $1"), Rule(#"Searching (.+?) for “(.+)”"#, "بدور على «$2» في $1"), Rule(#"Bringing (.+) to the screen"#, "بجيب $1 قدام"),
        Rule(#"Open System Settings \((.+)\)"#, "فتح إعدادات النظام ($1)"), Rule(#"Open (.+) folder"#, "فتح مجلد {1}"), Rule(#"Open (.+?)(?: in ([A-Z][\w ]+))?"#, "فتح $1"),
        Rule(#"Blocked opening protected app (.+)"#, "مش مسموح لي أفتح $1."), Rule(#"(.+) is running, but no visible window appeared.*"#, "$1 شغال، بس مفيش نافذة ظاهرة. شوف الـDock أو سطح مكتب تاني."),
        Rule(#"I couldn't find (.+) installed on this Mac"#, "ملقيتش $1 متسطب على الماك."), Rule(#"Paused: (.+) is protected from autonomous input"#, "وقفت عشان $1 محمي ومش بتحكم فيه."),
        Rule(#"(.+) is protected and cannot be controlled"#, "$1 محمي ومش بتحكم فيه."), Rule(#"(.+) is not currently running"#, "$1 مش مفتوح."),
        // Pointer. Coordinates mean nothing to a listener.
        Rule(#"Click(?:ed)? at \(.*\)"#, "ضغطت في المكان المطلوب."), Rule(#"Double-click(?:ed)? at \(.*\)"#, "ضغطت مرتين في المكان المطلوب."), Rule(#"Right-click(?:ed)? at \(.*\)"#, "ضغطت بالزرار اليمين."),
        Rule(#"Clicking at .*"#, "بضغط في المكان المطلوب"), Rule(#"Double-clicking at .*"#, "بضغط مرتين في المكان المطلوب"), Rule(#"Right-clicking at .*"#, "بضغط بالزرار اليمين"),
        Rule(#"Clicking (first|second|third|fourth|fifth|middle) (.+?) \(“(.+)”\)"#, "بضغط على «$3»"), Rule(#"(?:Double-c|Right-c|C)licking “(.+)”"#, "بضغط على «$1»"), Rule(#"Click(?:ed)? “(.+)”"#, "ضغطت على «$1»."),
        Rule(#"Move(?:d)? (?:the )?(?:pointer|mouse) (?:to|at) \(?\d.*"#, "حركت الماوس."), Rule(#"Moving (?:the )?(?:pointer|mouse) to \(.*"#, "بحرك الماوس"), Rule(#"Mov(?:ing|ed) (?:the )?(?:pointer|mouse) to “(.+)”"#, "بحرك الماوس على «$1»"),
        Rule(#"Moving the pointer (right|left|up|down)"#, "بحرك الماوس ناحية {1}"), Rule(#"Drag(?:ged|ging)? \(.*"#, "سحبت بالماوس."),
        Rule(#"Moved pointer in (.+), but couldn't confirm cursor position"#, "حركت الماوس في $1، بس مش متأكد إنه وصل."), Rule(#"Moved pointer in (.+)"#, "حركت الماوس في $1."),
        Rule(#"Select (.+) tool"#, "اختيار أداة $1"), Rule(#"Selected (.+) tool .*"#, "اخترت أداة $1."), Rule(#"Tool (.+) is already selected"#, "أداة $1 متحددة بالفعل."),
        Rule(#"Couldn't find a “(.+)” tool in the paint toolbar"#, "ملقيتش أداة «$1» في برنامج الرسم."),
        // Keyboard
        Rule(#"Type “(.+)” and press Return"#, "كتابة «$1» والضغط على Return"), Rule(#"Type “(.+)”.*"#, "كتابة «$1»"), Rule(#"Typing “(.+)”.*"#, "بكتب «$1»"),
        Rule(#"Typed “(.+)”.*"#, "كتبت «$1»."), Rule(#"Typed into (.+)"#, "كتبت في $1."), Rule(#"Sent typing to (.+), but.*"#, "كتبت في $1، بس مش متأكد إن الكلام وصل."),
        Rule(#"Should I type “(.+)” into the document\?.*"#, "أكتب «$1» في المستند؟ قول اكتب وبعدها الكلام، أو قول لي محتاج إيه."), Rule(#"Not writing the request itself into the document"#, "مش هكتب الطلب نفسه في المستند"),
        Rule(#"Focusing (.+) field"#, "بروح لخانة $1"),
        Rule(#"Press(?:ed)? (.+)"#, "ضغطت $1."), Rule(#"Pressing (.+)"#, "بضغط $1"),
        Rule(#"Copied from (.+) and pasted into (.+)"#, "نسخت من $1 ولصقت في $2."), Rule(#"Copied text from (.+)"#, "نسخت النص من $1."), Rule(#"Pasted into (.+)"#, "لصقت في $1."),
        Rule(#"Copy from (.+) and paste into (.+)"#, "نسخ من $1 ولصق في $2"), Rule(#"Copy text from (.+)"#, "نسخ النص من $1"), Rule(#"Paste into (.+)"#, "لصق في $1"), Rule(#"Couldn't copy text from (.+)"#, "مقدرتش أنسخ النص من $1."),
        Rule(#"Unsupported (?:shortcut )?key (.+)"#, "الزرار $1 مش مدعوم."),
        Rule(#"(?:[\w-]+(?: [\w-]+)?) (?:changed focus|updated (?:control state|window layout|the view)) in (.+)"#, "تم في $1."), Rule(#"Sent .+ to (.+), but couldn't confirm a state change"#, "نفذتها في $1، بس مش متأكد إن حاجة اتغيرت."),
        Rule(#"Wait(?:ed)? \d+ ms"#, "استنيت شوية."),
        // Overlay
        Rule(#"(?:Annotated|Circled|Highlighted|Pointed to|Spotlighted) (.+)"#, "علمت على $1."), Rule(#"(?:Annotate|Circle|Highlight box|Point arrow|Spotlight) “(.+)”"#, "تعليم على «$1»"),
        Rule(#"(?:Draw (?:circle|box|arrow) overlay|Spotlight region|Update overlay colors|Show card.*)"#, "عرض على الشاشة"), Rule(#"That (?:circle|box|arrow|spotlight region|point) is outside the shared main display"#, "المكان ده بره الشاشة المشاركة."),
        // Windows and folders
        Rule(#"Minimized (.+)"#, "صغرت {1}."), Rule(#"Maximized (.+)"#, "كبرت {1}."), Rule(#"Hid (.+)"#, "خفيت {1}."), Rule(#"Closed (.+) window"#, "قفلت نافذة $1."),
        Rule(#"Minimizing (.+)"#, "بصغر {1}"), Rule(#"Maximizing (.+)"#, "بكبر {1}"), Rule(#"Hiding (.+)"#, "بخفي {1}"), Rule(#"Closing window (.+)"#, "بقفل {1}"), Rule(#"Closing (?:window )?(.+)"#, "بقفل {1}"),
        Rule(#"Minimize (.+)"#, "تصغير {1}"), Rule(#"Maximize (.+)"#, "تكبير {1}"), Rule(#"Hide (.+)"#, "إخفاء {1}"), Rule(#"Close window (.+)"#, "قفل {1}"), Rule(#"Close window active window"#, "قفل النافذة"),
        Rule(#"No active window found to (.+)"#, "ملقيتش نافذة أعمل لها {1}."), Rule(#"Couldn't (minimize|maximize|hide|close|close_window) (.+?)\. Ensure Accessibility.*"#, "مقدرتش أعمل {1} لـ$2. اتأكد إن إذن إمكانية الوصول متفعل."),
        Rule(#"Restored (\d+) windows? to their previous layout"#, "رجعت $1 نوافذ لمكانها."), Rule(#"Swapped pane.*"#, "بدلت مكان النافذتين."), Rule(#"(?:Tiled|Tile|Split|Arranged) .*"#, "رتبت النوافذ على الشاشة."),
        Rule(#"Moved (\d+) files? into (.+?) in (.+?)(?: \(.*)?"#, "نقلت $1 ملف إلى $2."), Rule(#"Organized (\d+) files? in (.+?) into (\d+) folders.*"#, "رتبت $1 ملف في $3 مجلدات."),
        Rule(#"Skipped (\d+) files?.*"#, "سبت $1 ملف زي ما هو عشان فيه نسخة بنفس الاسم."), Rule(#"No (?:matching )?(.*)found (?:to organize )?in (.+)"#, "ملقيتش ملفات مطابقة في {2}."),
        Rule(#"The (.+) folder was not found"#, "ملقيتش مجلد {1}."), Rule(#"Couldn't open the (.+) folder in Finder"#, "مقدرتش أفتح مجلد {1}."), Rule(#"(?:Unsupported folder|Folder) “(.+)”.*"#, "مجلد «$1» مش مسموح لي بيه."),
        Rule(#"(?:Organize|Move \d+) .*"#, "ترتيب الملفات"),
        // System
        Rule(#"Screen brightness is (\d+)%.*"#, "إضاءة الشاشة $1 في المية."), Rule(#"Screen brightness set to (\d+)%"#, "خليت إضاءة الشاشة $1 في المية."), Rule(#"System volume set to (\d+)%"#, "خليت الصوت $1 في المية."),
        Rule(#"(?:System v|V)olume is (?:at )?(\d+)%.*muted.*"#, "الصوت $1 في المية، ومكتوم."), Rule(#"(?:System v|V)olume is (?:at )?(\d+)%.*"#, "الصوت $1 في المية."),
        Rule(#"Battery is at (\d+)% \((?=.*(?:not charging|on battery|discharging)).*"#, "البطارية $1 في المية ومش على الشاحن."), Rule(#"Battery is at (\d+)% \((?=.*charging).*"#, "البطارية $1 في المية وبتشحن."), Rule(#"Battery is at (\d+)%.*"#, "البطارية $1 في المية."),
        Rule(#"Wi-Fi is on, connected to (.+?)(?: \(IP.*)?"#, "الواي فاي شغال ومتصل بشبكة $1."), Rule(#"Bluetooth is on\. Connected: (.+)"#, "البلوتوث شغال، ومتوصل: $1."),
        Rule(#"Storage: (.+) available of (.+)"#, "فاضي $1 من $2."), Rule(#"Appearance is currently set to (Dark|Light) Mode"#, "المظهر على الوضع {1}."), Rule(#"Appearance set to (Dark|Light) Mode"#, "غيرت المظهر للوضع {1}."),
        Rule(#"Active keyboard layout: (.+?) \(.*"#, "لغة الكيبورد $1."), Rule(#"Switched keyboard input to (.+)"#, "حولت الكيبورد على $1."),
        Rule(#"Time Machine is currently backing up.*"#, "النسخ الاحتياطي شغال دلوقتي."), Rule(#"Time Machine is .*Latest backup: (.+)"#, "آخر نسخة احتياطية: $1."), Rule(#"Time Machine is .*"#, "مفيش نسخة احتياطية ظاهرة."),
        Rule(#"Switched audio (output|input) to (.+)"#, "حولت الصوت على $2."), Rule(#"Set default printer to (.+)"#, "خليت الطابعة الأساسية $1."), Rule(#"Set AirDrop discoverability to .*"#, "غيرت إعداد AirDrop."),
        Rule(#"Moved Dock to the (.+)"#, "نقلت الـDock ناحية {1}."), Rule(#"Turned (?:on )?notifications for (.+?)(?: \(verified\))?"#, "شغلت إشعارات $1."), Rule(#"Turned on notifications for (.+?)(?: \(verified\))?"#, "شغلت إشعارات $1."),
        Rule(#"Turned off notifications for (.+?)(?: \(verified\))?"#, "قفلت إشعارات $1."), Rule(#"Notifications for (.+) are already turned on"#, "إشعارات $1 شغالة بالفعل."), Rule(#"Notifications for (.+) are already turned off"#, "إشعارات $1 مقفولة بالفعل."),
        Rule(#"Turned (.+) on"#, "شغلت $1."), Rule(#"Turned (.+) off"#, "قفلت $1."), Rule(#"(.+) (?:set to|turned) on(?: \(.*\))?"#, "شغلت $1."), Rule(#"(.+) (?:set to|turned) off(?: \(.*\))?"#, "قفلت $1."),
        Rule(#"Set (.+) to on(?: \(verified\))?"#, "شغلت $1."), Rule(#"Set (.+) to off(?: \(verified\))?"#, "قفلت $1."), Rule(#"Toggled notifications for (.+) in System Settings"#, "غيرت إشعارات $1."), Rule(#"(?:Updated|Toggled) (.+) in System Settings"#, "غيرت إعداد $1."), Rule(#"Set Dock .*"#, "غيرت إعداد الـDock."),
        Rule(#"Muted microphone input.*"#, "كتمت الميكروفون."), Rule(#"Unmuted microphone input.*"#, "شغلت الميكروفون."), Rule(#"Muted system audio"#, "كتمت الصوت."), Rule(#"Unmuted system audio"#, "رجعت الصوت."),
        Rule(#"Wi-Fi is on(?: \(.*\))?"#, "الواي فاي شغال."), Rule(#"Wi-Fi is off"#, "الواي فاي مقفول."), Rule(#"Bluetooth is on"#, "البلوتوث شغال."), Rule(#"Bluetooth is off"#, "البلوتوث مقفول."),
        Rule(#"Available audio (?:output|input) devices: (.+)"#, "أجهزة الصوت المتاحة: $1."), Rule(#"Showing hidden files in Finder"#, "الملفات المخفية ظاهرة دلوقتي."), Rule(#"Hiding hidden files in Finder"#, "الملفات المخفية مش ظاهرة دلوقتي."),
        Rule(#"Showing all filename extensions in Finder"#, "امتدادات الملفات ظاهرة دلوقتي."), Rule(#"Keyboard input “(.+)” isn't enabled.*"#, "لغة الكيبورد «$1» مش متفعلة."), Rule(#"Time Machine backup is running"#, "النسخ الاحتياطي شغال دلوقتي."),
        Rule(#"No (?:printers|VPN services) configured"#, "مفيش حاجة متضافة من دي على الجهاز."), Rule(#"Connecting VPN “(.+)”"#, "بوصل الـVPN «$1»."), Rule(#"(.+) is already (?:on|empty)"#, "$1 كده بالفعل."), Rule(#"(.+) is already off"#, "$1 مقفول بالفعل."),
        Rule(#"Checking (?:battery|screen|Wi-Fi|Bluetooth|available|macOS).*"#, "بشوف حالة الجهاز"), Rule(#"(?:Setting|Increasing|Decreasing|Adjusting) (?:screen brightness|keyboard backlight).*"#, "بعدل الإضاءة"),
        Rule(#"(?:Setting volume|Increasing volume|Decreasing volume|Muting|Unmuting).*"#, "بعدل الصوت"), Rule(#"Window tiling requires Accessibility.*|Anees needs Accessibility permission.*"#, "محتاج إذن إمكانية الوصول من إعدادات النظام، الخصوصية والأمان."),
        Rule(#"No movable open windows were found to tile|(.+) has no available window to tile"#, "ملقيتش نوافذ أرتبها."), Rule(#"There is no previous window layout to restore"#, "مفيش ترتيب قديم أرجع له."), Rule(#"No active display found"#, "ملقيتش شاشة شغالة."),
        Rule(#"(?:Tiling|Splitting|Swapping|Restoring) .*"#, "برتب النوافذ"), Rule(#"(.+) is protected and cannot be tiled"#, "$1 محمي ومش بتحكم فيه."), Rule(#"Pane numbers must be.*"#, "رقم النافذة مش موجود."),
        Rule(#"System \w+: .*|System Settings \(.*"#, "تغيير إعداد في النظام"), Rule(#"Check(?:ing)? system .*"#, "بشوف حالة الجهاز"),
        // Office errors
        Rule(#"Office app did not respond.*"#, "برنامج أوفيس مردش. شوف لو فيه نافذة مفتوحة مستنية رد."), Rule(#"Excel is showing “(.+)”, and.*"#, "إكسل عارض «$1» ومقدرتش أقفلها. اقفلها واطلب تاني."),
        Rule(#"No (?:Microsoft )?(\w+) (?:workbook|document|presentation|spreadsheet|\w+ document|\w+ presentation)?(?: is)? ?(?:currently )?open"#, "مفيش ملف $1 مفتوح."), Rule(#"No supported Office app.*"#, "مفيش برنامج أوفيس مفتوح."),
        Rule(#"Sent Undo.*"#, "اتراجعت عن آخر حاجة."), Rule(#"Sent Redo.*"#, "رجعت آخر حاجة."), Rule(#"Undid (.+) with Excel's Edit menu"#, "اتراجعت عن آخر تغيير في إكسل."), Rule(#"Redid (.+) with Excel's Edit menu"#, "رجعت آخر تغيير في إكسل."),
        Rule(#"Cells (.+?) already contain data.*"#, "الخلايا $1 فيها بيانات. اختار مكان فاضي."), Rule(#"Clear canvas and draw .*|Draw .* on canvas"#, "رسم على اللوحة"),
        Rule(#"(?:Cleared canvas and drew|Drew) (?:a |an |the )?(.+?) \(\d+ strokes?\)"#, "رسمت $1."), Rule(#"(?:Cleared canvas and drew|Drew) (.+)"#, "رسمت $1."),
        Rule(#"Anees couldn't read the workbook\. Allow.*"#, "مقدرتش أقرا ملف الإكسل. اسمح لأنيس من إعدادات النظام، الخصوصية والأمان، الأتمتة."), Rule(#"Stopped: the .* field didn't take the keyboard focus.*|Stopped before finishing in Excel"#, "وقفت قبل ما أخلص في إكسل، ومكتبتش حاجة غلط."),
        Rule(#"“(.+)” isn't a (?:cell address|range).*"#, "«$1» مش عنوان خلية صحيح."), Rule(#"No supported formatting was given.*"#, "قول لي التنسيق المطلوب، زي عريض أو لون."), Rule(#"No tables? (?:found|on) .*|The active Numbers sheet had no tables.*"#, "مفيش جداول هنا."),
        Rule(#"There (?:is|are) no .*"#, "مفيش بيانات مناسبة للخطوة دي."), Rule(#"(.+) is already Excel table .*"#, "$1 جدول بالفعل."), Rule(#"Applied (.+) to (.+) with Format.*"#, "عدلت تنسيق $2."), Rule(#"Cleared ([A-Z][\w$:!]*)(?: in .*)?"#, "مسحت $1."),
        Rule(#"Set ([A-Z]+\d+) to “(.+)”"#, "كتبت «$2» في $1."), Rule(#"(?:Specify|Provide) .*"#, "محتاج تفاصيل أكتر عشان أعمل ده."), Rule(#"Unsupported .*"#, "ده مش مدعوم.")
    ]

    // MARK: Verb and object

    private static let verbs: [(english: String, past: String, doing: String)] = [
        ("(?:Created|Creating|Create)", "عملت", "بعمل"), ("(?:Added|Adding|Add)", "ضفت", "بضيف"), ("(?:Inserted|Inserting|Insert)", "ضفت", "بضيف"),
        ("(?:Deleted|Deleting|Delete|Removed|Removing|Remove)", "حذفت", "بحذف"), ("(?:Cleared|Clearing|Clear)", "مسحت", "بمسح"),
        ("(?:Renamed|Renaming|Rename)", "غيرت اسم", "بغير اسم"), ("(?:Switched to|Switching to)", "رحت على", "بروح على"),
        ("(?:Duplicated|Duplicating|Duplicate)", "كررت", "بكرر"), ("(?:Saved|Saving|Save)", "حفظت", "بحفظ"), ("(?:Exported|Exporting|Export)", "صدرت", "بصدر"),
        ("(?:Sorted|Sorting|Sort)", "رتبت", "برتب"), ("(?:Replaced|Ran Replace All for)", "استبدلت", "بستبدل"), ("(?:Applied|Formatting|Format)", "عدلت", "بعدل"),
        ("(?:Updated|Updating)", "عدلت", "بعدل"), ("(?:Started|Starting|Start)", "بدأت", "ببدأ"), ("(?:Ended|Ending|End|Stopped)", "وقفت", "بوقف"),
        ("(?:Moved to|Going to|Advancing to|Returning to)", "رحت على", "بروح على"), ("(?:Froze|Freezing|Freeze)", "ثبتت", "بثبت"), ("(?:Unfroze|Unfreezing|Unfreeze)", "فكيت تثبيت", "بفك تثبيت"),
        ("(?:Pasted|Paste)", "لصقت", "بلصق"), ("(?:Entered|Set|Setting)", "كتبت", "بكتب"), ("(?:Auto-fitted|Auto-fitting|AutoFit)", "ظبطت عرض", "بظبط عرض"), ("(?:Undoing)", "اتراجعت عن", "بتراجع عن"), ("(?:Redoing)", "رجعت", "برجع")
    ]

    private static let objects: [(english: String, arabic: String)] = [
        ("template", "جدول إكسل"), ("page break", "فاصل صفحات"), ("speaker notes", "ملاحظات المتحدث"), ("slideshow", "العرض"), ("next slide", "الشريحة اللي بعدها"), ("previous slide", "الشريحة اللي قبلها"),
        ("last (?:undone )?change", "آخر تغيير"), ("chart", "الرسم البياني"), ("tables?", "الجدول"), ("worksheet|sheet", "الورقة"), ("formula", "المعادلة"), ("rows?", "الصفوف"), ("columns?", "الأعمدة"),
        ("panes", "الصفوف والأعمدة"), ("workbook|spreadsheet", "ملف الإكسل"), ("slide", "الشريحة"), ("presentation", "العرض"), ("heading", "العنوان"), ("text", "النص"), ("document", "المستند"),
        ("formatting", "التنسيق"), ("range|cells?|[A-Z]+\\d+(?::[A-Z]+\\d+)?", "الخلايا")
    ]

    /// “Added worksheet “Budget” with the + button”: the verb, what it acted on and its name.
    private static func composed(_ text: String) -> String? {
        let name = text.range(of: #"“[^”]+”"#, options: .regularExpression).map { "«" + text[$0].dropFirst().dropLast() + "»" }
        if text.range(of: #"^(?:I )?(?:couldn't|could not|can't|Couldn't|Could not|Can't) (?:find|locate|reach|read)\b"#, options: .regularExpression) != nil {
            return name.map { "ملقيتش \($0)." } ?? "ملقيتش المكان المطلوب."
        }
        if text.range(of: #"^(?:I )?(?:couldn't|Couldn't|Could not|Failed to|Can't)\b|^Excel(?:'s [\w &]+)? (?:didn't|isn't|rejected|command)|didn't open$"#, options: .regularExpression) != nil {
            return "مقدرتش أنفذ الخطوة دي" + (name.map { " على \($0)" } ?? "") + "."
        }
        for verb in verbs {
            guard let match = text.range(of: "^" + verb.english + #"\b"#, options: .regularExpression) else { continue }
            let rest = String(text[match.upperBound...])
            let object = objects.first { rest.range(of: #"\b(?:"# + $0.english + #")\b"#, options: .regularExpression) != nil }?.arabic
            guard object != nil || name != nil else { return nil }
            // “Delete rows” on an approval card has not happened yet.
            let doing = text[match].range(of: #"ed\b|^(?:Set|Ran|Froze|Unfroze)\b"#, options: .regularExpression) == nil
            return [doing ? verb.doing : verb.past, object, name].compactMap { $0 }.joined(separator: " ") + (doing ? "" : ".")
        }
        return nil
    }
}
