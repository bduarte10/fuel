import AppKit
import ServiceManagement

// MARK: - Dados

struct Quota {
    let label: String
    let remaining: Double // 0...1
    let reset: Date?
}

struct Service {
    let name: String
    var quotas: [Quota] = []
    var error: String?
    var lowest: Double? { quotas.map(\.remaining).min() }
}

struct ReadError: Error {
    let message: String
    static let badFormat = ReadError(message: "Resposta em formato inesperado")
}

/// Roda um CLI e devolve o stdout. A saída vai para arquivo, e não pipe, porque
/// um servidor filho que herde o pipe impediria o EOF.
func run(_ command: String, _ args: [String] = [], timeout: Double = 45) throws -> Data {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fuel", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent(UUID().uuidString)
    FileManager.default.createFile(atPath: file.path, contents: nil)
    defer { try? FileManager.default.removeItem(at: file) }

    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = [command] + args
    p.currentDirectoryURL = dir
    // Quem abre o Fuel pelo terminal passa a ele tokens e chaves, que trocariam a conta lida pelos CLIs.
    var env = ProcessInfo.processInfo.environment.filter { ["USER", "LOGNAME", "TMPDIR", "LANG"].contains($0.key) }
    env["HOME"] = NSHomeDirectory()
    env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    p.environment = env
    let out = try FileHandle(forWritingTo: file)
    defer { try? out.close() }
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    try p.run()
    let killer = DispatchWorkItem {
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    p.waitUntilExit()
    killer.cancel()
    if [126, 127].contains(p.terminationStatus) { throw ReadError(message: "Comando não encontrado") }
    guard p.terminationStatus == 0 else { throw ReadError(message: "Sem resposta. Confira o login") }
    return try Data(contentsOf: file)
}

func json(_ data: Data) throws -> [String: Any] {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw ReadError.badFormat
    }
    return o
}

func readClaude() throws -> [Quota] {
    let data = try run("claude", ["-p", "/usage", "--output-format", "json", "--no-session-persistence", "--strict-mcp-config", "--safe-mode"])
    guard let text = try json(data)["result"] as? String else { throw ReadError.badFormat }
    let re = try NSRegularExpression(pattern: #"^Current (.+?): (\d+(?:\.\d+)?)% used(?:.*?resets (.+?)(?: \((.+?)\))?)?$"#,
                                     options: .anchorsMatchLines)
    let ns = text as NSString
    return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
        func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
        let raw = g(1)!
        let label: String
        if raw == "session" { label = "Sessão (5h)" }
        else if raw == "week (all models)" { label = "Semana" }
        else { label = raw.replacingOccurrences(of: "week (", with: "Semana ").replacingOccurrences(of: ")", with: "") }
        return Quota(label: label, remaining: max(0, 1 - Double(g(2)!)! / 100),
                     reset: g(3).flatMap { claudeDate($0, zone: g(4)) })
    }
}

/// "Dec 29 at 12pm" ou "Dec 29 at 12:30pm", sem ano.
func claudeDate(_ s: String, zone: String?) -> Date? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
    let year = Calendar(identifier: .gregorian).component(.year, from: Date())
    for format in ["yyyy MMM d 'at' h:mma", "yyyy MMM d 'at' ha"] {
        f.dateFormat = format
        for y in [year, year + 1] {
            if let d = f.date(from: "\(y) \(s)"), d.timeIntervalSinceNow > -86400 { return d }
        }
    }
    return nil
}

func readAntigravity() throws -> [Quota] {
    let root = try json(run("agy", ["usage", "--json"]))
    let data = (root["command"] as? [String: Any])?["data"] as? [String: Any]
    guard let groups = data?["groups"] as? [[String: Any]] else { throw ReadError.badFormat }
    let iso = ISO8601DateFormatter()
    return groups.flatMap { group -> [Quota] in
        let name = (group["name"] as? String ?? "").hasPrefix("Gemini") ? "Gemini" : "Claude/GPT"
        return (group["buckets"] as? [[String: Any]] ?? []).compactMap { b in
            guard let r = b["remaining_fraction"] as? Double else { return nil }
            let window = b["window"] as? String ?? ""
            return Quota(label: "\(name) \(window == "weekly" ? "semana" : window)", remaining: r,
                         reset: (b["reset_time"] as? String).flatMap(iso.date))
        }
    }
}

func readCopilot() throws -> [Quota] {
    let root = try json(run("gh", ["api", "/copilot_internal/user"]))
    guard let snaps = root["quota_snapshots"] as? [String: [String: Any]] else { throw ReadError.badFormat }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd"
    let reset = (root["quota_reset_date"] as? String).flatMap(f.date)
    return [("premium_interactions", "Premium"), ("chat", "Chat"), ("completions", "Autocomplete")].compactMap { key, label in
        guard let s = snaps[key], let pct = s["percent_remaining"] as? Double else { return nil }
        if s["unlimited"] as? Bool == true { return Quota(label: "\(label) (ilimitado)", remaining: 1, reset: nil) }
        guard s["has_quota"] as? Bool != false else { return nil }
        return Quota(label: label, remaining: max(0, min(1, pct / 100)), reset: reset)
    }
}

/// O próprio Muse grava este arquivo de hora em hora, por uma tarefa programada nele.
func readMuse() throws -> [Quota] {
    let path = NSHomeDirectory() + "/Developer/muse-quota/quota.json"
    guard let data = FileManager.default.contents(atPath: path) else {
        throw ReadError(message: "Arquivo do Muse não encontrado")
    }
    let root = try json(data)
    let iso = ISO8601DateFormatter()
    func date(_ key: String) -> Date? { (root[key] as? String).flatMap(iso.date) }
    guard let used = root["weekly_usage_percent"] as? Double, let updated = date("updated_at") else {
        throw ReadError.badFormat
    }
    let reset = date("weekly_limit_resets_at")
    if let reset, reset < Date() { throw ReadError(message: "Aguardando o Muse atualizar") }
    let hours = Int(-updated.timeIntervalSinceNow / 3600)
    return [Quota(label: hours >= 2 ? "Semana (há \(hours)h)" : "Semana",
                  remaining: max(0, min(1, 1 - used / 100)), reset: reset)]
}

/// Script da pessoa. Escreve {"quotas": [{"label": "Semana", "remaining": 72, "resets_at": "2027-01-03T09:00:00-03:00"}]}.
func readCustom(_ path: String) throws -> [Quota] {
    guard let quotas = try json(run(path))["quotas"] as? [[String: Any]] else {
        throw ReadError.badFormat
    }
    let iso = ISO8601DateFormatter()
    return try quotas.map { q in
        guard let label = q["label"] as? String, let remaining = q["remaining"] as? Double else {
            throw ReadError.badFormat
        }
        var reset: Date?
        if let raw = q["resets_at"] as? String {
            guard let date = iso.date(from: raw) else { throw ReadError.badFormat }
            if date < Date() { throw ReadError(message: "Aguardando o serviço atualizar") }
            reset = date
        }
        return Quota(label: label, remaining: max(0, min(1, remaining / 100)), reset: reset)
    }
}

struct Provider {
    let id: String, name: String, app: String
    let read: () throws -> [Quota]
}

/// Cada arquivo em ~/.config/fuel vira um serviço com o nome do arquivo.
let customProviders: [Provider] = {
    let dir = NSHomeDirectory() + "/.config/fuel"
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    return names.filter { !$0.hasPrefix(".") }.sorted().map { name in
        Provider(id: name.lowercased(), name: name, app: name) { try readCustom("\(dir)/\(name)") }
    }
}()

let allProviders = [
    Provider(id: "claude", name: "Claude", app: "Claude", read: readClaude),
    Provider(id: "antigravity", name: "Antigravity", app: "Antigravity", read: readAntigravity),
    Provider(id: "copilot", name: "Copilot", app: "GitHub Copilot", read: readCopilot),
    Provider(id: "muse", name: "Muse", app: "Muse", read: readMuse),
] + customProviders

/// `defaults write local.fuel providers -array claude copilot` escolhe o que aparece. Sem isso, aparecem todos.
let providers: [Provider] = {
    let ids = UserDefaults.standard.stringArray(forKey: "providers") ?? []
    let chosen = allProviders.filter { ids.contains($0.id) }
    return chosen.isEmpty ? allProviders : chosen
}()

func read(_ i: Int) -> Service {
    var s = Service(name: providers[i].name)
    do {
        s.quotas = try providers[i].read()
        if s.quotas.isEmpty { s.error = "Nenhum limite informado" }
    } catch {
        s.error = (error as? ReadError)?.message ?? "Falha ao consultar"
    }
    return s
}

func until(_ d: Date) -> String {
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    if m >= 1440 { return "\(m / 1440)d \(m % 1440 / 60)h" }
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

// MARK: - Interface

let tabSize = NSSize(width: 14, height: 13 + 25 * CGFloat(providers.count))
let cardWidth: CGFloat = 268

/// Desenha o conteúdo uma vez; depois a animação só move a imagem pronta.
final class DrawLayer: CALayer {
    var body: () -> Void = {}
    override func draw(in ctx: CGContext) {
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }
}

final class EdgeView: NSView {
    let box = CALayer(), tab = DrawLayer(), card = DrawLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        box.backgroundColor = CGColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)
        box.borderColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
        box.borderWidth = 0.5
        box.masksToBounds = true
        tab.body = { [unowned self] in drawTab() }
        card.body = { [unowned self] in drawCard() }
        for l in [tab, card] {
            l.contentsFormat = .RGBA8Uint
            l.contentsScale = 2
            box.addSublayer(l)
        }
        layer?.addSublayer(box)
        redraw()
    }
    required init?(coder: NSCoder) { fatalError() }

    func redraw() {
        layoutLayers()
        tab.setNeedsDisplay()
        card.setNeedsDisplay()
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        layoutLayers()
    }

    /// Tudo é centrado na vertical e preso à borda da tela, de onde o painel desliza.
    func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let size = currentSize, h = cardHeight
        box.frame = NSRect(x: onLeft ? 0 : bounds.width - size.width, y: (bounds.height - size.height) / 2,
                           width: size.width, height: size.height)
        box.cornerRadius = 7 + 7 * progress
        box.maskedCorners = onLeft ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        tab.frame = NSRect(x: onLeft ? 0 : size.width - tabSize.width, y: (size.height - tabSize.height) / 2,
                           width: tabSize.width, height: tabSize.height)
        card.frame = NSRect(x: onLeft ? size.width - cardWidth : 0, y: (size.height - h) / 2, width: cardWidth, height: h)
        tab.opacity = Float(max(0, 1 - progress * 3))
        card.opacity = Float(max(0, progress * 1.5 - 0.5))
        CATransaction.commit()
    }

    var services = providers.map { Service(name: $0.name) } { didSet { redraw() } }
    var expanded = false
    /// 0 = aba recolhida, 1 = painel aberto.
    var progress: CGFloat = 0 { didSet { layoutLayers() } }
    var currentSize: NSSize {
        NSSize(width: tabSize.width + (cardWidth - tabSize.width) * progress,
               height: tabSize.height + (cardHeight - tabSize.height) * progress)
    }
    var onLeft = false { didSet { layoutLayers() } }
    var updated: Date?
    var onEnter: () -> Void = {}
    var onExit: () -> Void = {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onEnter() }
    override func mouseExited(with event: NSEvent) { onExit() }

    var cardHeight: CGFloat {
        services.reduce(34) { $0 + groupHeight($1) + 8 }
    }

    func groupHeight(_ s: Service) -> CGFloat { 42 + CGFloat(max(1, s.quotas.count)) * 32 }

    let icons: [NSImage?] = providers.map {
        let path = "/Applications/\($0.app).app"
        return FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
    }

    func color(_ r: Double) -> NSColor {
        r < 0.2 ? .init(srgbRed: 1, green: 0.42, blue: 0.4, alpha: 1)
            : r < 0.5 ? .init(srgbRed: 1, green: 0.78, blue: 0.3, alpha: 1)
            : .init(srgbRed: 0.36, green: 0.84, blue: 0.55, alpha: 1)
    }

    func text(_ s: String, _ rect: NSRect, size: CGFloat = 12, weight: NSFont.Weight = .regular,
              alpha: CGFloat = 1, align: NSTextAlignment = .left) {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byTruncatingTail
        (s as NSString).draw(in: rect, withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha), .paragraphStyle: p,
        ])
    }

    func pill(_ r: NSRect, _ c: NSColor) {
        c.setFill()
        let radius = min(r.width, r.height) / 2
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }

    func drawTab() {
        for (i, s) in services.enumerated() {
            let track = NSRect(x: (tabSize.width - 4) / 2, y: 9 + CGFloat(i) * 25, width: 4, height: 20)
            pill(track, .white.withAlphaComponent(0.2))
            guard let r = s.lowest else { continue }
            let h = max(4, track.height * r)
            pill(NSRect(x: track.minX, y: track.maxY - h, width: 4, height: h), color(r))
        }
    }

    func drawCard() {
        let x: CGFloat = 22, w = cardWidth - 44
        var top: CGFloat = 10
        for (i, s) in services.enumerated() {
            let group = NSRect(x: 10, y: top, width: cardWidth - 20, height: groupHeight(s))
            NSColor.white.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: group, xRadius: 10, yRadius: 10).fill()
            var y = top + 12
            var titleX = x
            if let icon = icons[i] {
                icon.draw(in: NSRect(x: x, y: y, width: 18, height: 18), from: .zero, operation: .sourceOver,
                          fraction: 1, respectFlipped: true, hints: nil)
                titleX += 25
            }
            text(s.name, NSRect(x: titleX, y: y, width: w - titleX + x, height: 18), size: 13, weight: .semibold)
            y += 28
            if s.quotas.isEmpty {
                text(s.error ?? "Consultando…", NSRect(x: x, y: y, width: w, height: 16), alpha: 0.7)
            }
            for q in s.quotas {
                text(q.label, NSRect(x: x, y: y, width: 120, height: 16), alpha: 0.85)
                if let d = q.reset {
                    text("↻ \(until(d))", NSRect(x: x + w - 108, y: y + 1, width: 64, height: 15), size: 11, alpha: 0.6, align: .right)
                }
                text("\(Int((q.remaining * 100).rounded()))%", NSRect(x: x + w - 42, y: y, width: 42, height: 16), weight: .semibold, align: .right)
                let track = NSRect(x: x, y: y + 18, width: w, height: 4)
                pill(track, .white.withAlphaComponent(0.15))
                if q.remaining > 0 {
                    pill(NSRect(x: x, y: track.minY, width: max(4, w * q.remaining), height: 4), color(q.remaining))
                }
                y += 32
            }
            top = group.maxY + 8
        }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        text("% restante" + (updated.map { " · atualizado \(f.string(from: $0))" } ?? ""),
             NSRect(x: x, y: top, width: w, height: 15), size: 11, alpha: 0.6)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? {
        services.map { s in
            s.name + ": " + (s.quotas.isEmpty ? (s.error ?? "consultando")
                : s.quotas.map { "\($0.label) \(Int(($0.remaining * 100).rounded()))% restante" + ($0.reset.map { ", renova em \(until($0))" } ?? "") }.joined(separator: ", "))
        }.joined(separator: ". ")
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let view = EdgeView()
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    var pending = 0
    var lastStart = Date.distantPast
    var timer: Timer?
    var animation: Timer?
    var collapse: DispatchWorkItem?
    var menuOpen = false

    func applicationDidFinishLaunching(_ n: Notification) {
        view.onLeft = UserDefaults.standard.bool(forKey: "onLeft")
        view.onEnter = { [weak self] in self?.setExpanded(true) }
        view.onExit = { [weak self] in self?.scheduleCollapse() }
        let menu = NSMenu()
        menu.delegate = self
        view.menu = menu
        panel.contentView = view
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        place()
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 60
    }

    @objc func place() {
        guard let screen = NSScreen.screens.first else { return }
        // A janela fica no tamanho final durante a animação; só as camadas se movem.
        let open = view.expanded || view.progress > 0
        let size = open ? NSSize(width: cardWidth, height: view.cardHeight) : tabSize
        let x = view.onLeft ? screen.frame.minX : screen.frame.maxX - size.width
        panel.setFrame(NSRect(x: x, y: screen.visibleFrame.midY - size.height / 2, width: size.width, height: size.height), display: true)
    }

    func setExpanded(_ on: Bool) {
        collapse?.cancel()
        guard view.expanded != on else { return }
        view.expanded = on
        if on { view.card.setNeedsDisplay() } // atualiza os tempos até renovar
        place()
        animate()
        if on { scheduleCollapse() }
        if on, Date().timeIntervalSince(lastStart) > 120 { refresh() }
    }

    /// Parte do ponto atual, então inverter no meio do caminho não dá salto.
    func animate() {
        animation?.invalidate()
        let from = view.progress, to: CGFloat = view.expanded ? 1 : 0
        let start = CACurrentMediaTime()
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : (view.expanded ? 0.28 : 0.2)
        let tick = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let t = duration == 0 ? 1 : min(1, (CACurrentMediaTime() - start) / duration)
            self.view.progress = from + (to - from) * (1 - pow(1 - t, 3))
            if t >= 1 {
                timer.invalidate()
                self.place()
            }
        }
        animation = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    func scheduleCollapse() {
        collapse?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.view.expanded, !self.menuOpen else { return }
            // Confere de novo enquanto aberto: o evento de saída pode se perder quando a janela muda de tamanho.
            if self.panel.frame.contains(NSEvent.mouseLocation) { self.scheduleCollapse() }
            else { self.setExpanded(false) }
        }
        collapse = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    @objc func refresh() {
        guard pending == 0 else { return }
        pending = providers.count
        lastStart = Date()
        for i in providers.indices {
            DispatchQueue.global(qos: .utility).async {
                let s = read(i)
                DispatchQueue.main.async {
                    self.view.services[i] = s
                    self.view.updated = Date()
                    self.pending -= 1
                    self.place()
                }
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, on: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
        }
        add("Atualizar agora", #selector(refresh))
        add("Mostrar à esquerda", #selector(toggleSide), on: view.onLeft)
        add("Abrir ao iniciar o Mac", #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        add("Sair", #selector(quit))
    }
    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false; scheduleCollapse() }

    @objc func toggleSide() {
        view.onLeft.toggle()
        UserDefaults.standard.set(view.onLeft, forKey: "onLeft")
        place()
    }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }
    @objc func quit() { NSApp.terminate(nil) }
}

// MARK: - Entrada

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let delegate = App()
app.delegate = delegate
app.run()
