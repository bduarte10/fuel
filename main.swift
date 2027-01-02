import AppKit
import ServiceManagement

/// Português se for o primeiro idioma do Mac; inglês nos demais.
let inPortuguese = Locale.preferredLanguages.first?.hasPrefix("pt") ?? false
func loc(_ en: String, _ pt: String) -> String { inPortuguese ? pt : en }

// MARK: - Dados

struct Quota {
    let label: String
    let remaining: Double // 0...1
    let reset: Date?
    var window: TimeInterval? = nil
}

struct Service {
    let name: String
    var quotas: [Quota] = []
    var error: String?
    var lowest: Double? { quotas.map(\.remaining).min() }
}

struct ReadError: Error {
    let message: String
    static let badFormat = ReadError(message: loc("Unexpected response format", "Resposta em formato inesperado"))
}

let cliFolders = ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

func isInstalled(_ command: String) -> Bool {
    cliFolders.contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(command)") }
}

/// Roda um CLI e devolve o stdout. A saída vai para arquivo, e não pipe, porque
/// um servidor filho que herde o pipe impediria o EOF.
/// Com `input`, a entrada fica aberta até a saída conter `reply`: o servidor do Codex sai sem responder se ela fechar antes.
func run(_ command: String, _ args: [String] = [], extraEnv: [String: String] = [:], input: String? = nil, reply: String = "", timeout: Double = 45) throws -> Data {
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
    env["PATH"] = cliFolders.joined(separator: ":")
    p.environment = env.merging(extraEnv) { $1 }
    let out = try FileHandle(forWritingTo: file)
    defer { try? out.close() }
    let stdin = input.map { _ in Pipe() }
    p.standardInput = stdin ?? FileHandle.nullDevice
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
    if let input, let pipe = stdin?.fileHandleForWriting {
        _ = fcntl(pipe.fileDescriptor, F_SETNOSIGPIPE, 1) // sem isto, um CLI que já saiu derrubaria o Fuel
        try? pipe.write(contentsOf: Data(input.utf8))
        while p.isRunning, try Data(contentsOf: file).range(of: Data(reply.utf8)) == nil { usleep(100_000) }
        try? pipe.close()
    }
    p.waitUntilExit()
    killer.cancel()
    if [126, 127].contains(p.terminationStatus) { throw ReadError(message: loc("Command not found", "Comando não encontrado")) }
    guard p.terminationStatus == 0 else { throw ReadError(message: loc("No response. Check your login", "Sem resposta. Confira o login")) }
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
        let window: TimeInterval?
        if raw == "session" { label = loc("Session (5h)", "Sessão (5h)"); window = 5 * 3600 }
        else if raw == "week (all models)" { label = loc("Weekly", "Semana"); window = 7 * 86400 }
        else {
            label = raw.replacingOccurrences(of: "week (", with: loc("Weekly ", "Semana ")).replacingOccurrences(of: ")", with: "")
            window = raw.hasPrefix("week") ? 7 * 86400 : nil
        }
        return Quota(label: label, remaining: max(0, 1 - Double(g(2)!)! / 100),
                     reset: g(3).flatMap { claudeDate($0, zone: g(4)) }, window: window)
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

func readCodex() throws -> [Quota] {
    let data = try run("codex", ["app-server"], input: """
        {"id":1,"method":"initialize","params":{"clientInfo":{"name":"fuel","title":"Fuel","version":"1.0"}}}
        {"method":"initialized"}
        {"id":2,"method":"account/rateLimits/read"}

        """, reply: #""id":2"#)
    let messages = data.split(separator: UInt8(ascii: "\n")).compactMap { try? json(Data($0)) }
    guard let answer = messages.first(where: { $0["id"] as? Int == 2 }) else { throw ReadError.badFormat }
    if answer["error"] != nil { throw ReadError(message: loc("No response. Check your login", "Sem resposta. Confira o login")) }
    guard let limits = (answer["result"] as? [String: Any])?["rateLimits"] as? [String: Any] else { throw ReadError.badFormat }
    return ["primary", "secondary"].compactMap { key in
        guard let w = limits[key] as? [String: Any], let used = w["usedPercent"] as? Double else { return nil }
        let minutes = w["windowDurationMins"] as? Int
        let label: String
        switch minutes {
        case 10080: label = loc("Weekly", "Semana")
        case 43200: label = loc("Monthly", "Mês")
        case let m? where m < 1440: label = loc("Session (\(m / 60)h)", "Sessão (\(m / 60)h)")
        case let m?: label = loc("\(m / 1440) days", "\(m / 1440) dias")
        case nil: label = loc("Limit", "Limite")
        }
        return Quota(label: label, remaining: max(0, min(1, 1 - used / 100)),
                     reset: (w["resetsAt"] as? Double).map(Date.init(timeIntervalSince1970:)),
                     window: minutes.map { Double($0) * 60 })
    }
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
            let duration: TimeInterval?
            if window == "weekly" { duration = 7 * 86400 }
            else if window == "daily" { duration = 86400 }
            else if window.hasSuffix("h"), let n = Int(window.dropLast()) { duration = Double(n) * 3600 }
            else if window.hasSuffix("d"), let n = Int(window.dropLast()) { duration = Double(n) * 86400 }
            else { duration = nil }
            return Quota(label: "\(name) \(window == "weekly" ? loc("weekly", "semana") : window)", remaining: r,
                         reset: (b["reset_time"] as? String).flatMap(iso.date), window: duration)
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
    let monthDays = Calendar(identifier: .gregorian).range(of: .day, in: .month, for: Date())?.count ?? 30
    let monthWindow = Double(monthDays) * 86400
    return [("premium_interactions", "Premium"), ("chat", "Chat"), ("completions", "Autocomplete")].compactMap { key, label in
        guard let s = snaps[key], let pct = s["percent_remaining"] as? Double else { return nil }
        if s["unlimited"] as? Bool == true { return Quota(label: loc("\(label) (unlimited)", "\(label) (ilimitado)"), remaining: 1, reset: nil) }
        guard s["has_quota"] as? Bool != false else { return nil }
        return Quota(label: label, remaining: max(0, min(1, pct / 100)), reset: reset, window: monthWindow)
    }
}

/// O próprio Muse grava este arquivo de hora em hora, por uma tarefa programada nele.
func readMuse() throws -> [Quota] {
    let path = NSHomeDirectory() + "/Developer/muse-quota/quota.json"
    guard let data = FileManager.default.contents(atPath: path) else {
        throw ReadError(message: loc("Muse file not found", "Arquivo do Muse não encontrado"))
    }
    let root = try json(data)
    let iso = ISO8601DateFormatter()
    func date(_ key: String) -> Date? { (root[key] as? String).flatMap(iso.date) }
    guard let used = root["weekly_usage_percent"] as? Double, let updated = date("updated_at") else {
        throw ReadError.badFormat
    }
    let reset = date("weekly_limit_resets_at")
    if let reset, reset < Date() { throw ReadError(message: loc("Waiting for Muse to update", "Aguardando o Muse atualizar")) }
    let hours = Int(-updated.timeIntervalSinceNow / 3600)
    return [Quota(label: hours >= 2 ? loc("Weekly (\(hours)h ago)", "Semana (há \(hours)h)") : loc("Weekly", "Semana"),
                  remaining: max(0, min(1, 1 - used / 100)), reset: reset, window: 7 * 86400)]
}

/// Só o CLI 2.x responde; o 1.x sai com erro.
func readGrok() throws -> [Quota] {
    let root = try json(run("grok", ["usage", "--json"]))
    guard let status = root["status"] as? String else { throw ReadError.badFormat }
    guard status == "ok" else { return [] }
    if let failure = root["partialFailure"], !(failure is NSNull) {
        throw ReadError(message: loc("Waiting for the service to update", "Aguardando o serviço atualizar"))
    }
    guard let used = root["usedPercent"] as? Double else { throw ReadError.badFormat }
    let label: String
    var window: TimeInterval?
    switch root["period"] as? String {
    case "weekly": label = loc("Weekly", "Semana"); window = 7 * 86400
    case "monthly": label = loc("Monthly", "Mês")
    default: label = loc("Limit", "Limite")
    }
    return [Quota(label: label, remaining: max(0, min(1, 1 - used / 100)),
                  reset: (root["resetsAt"] as? String).flatMap(ISO8601DateFormatter().date), window: window)]
}

func readMuseCode() throws -> [Quota] {
    let env = ["MUSE_LOGIN": "0", "MUSE_NO_AUTO_UPDATE": "1"]
    // Antes da 1.4.13, `usage` seria enviado ao modelo como pergunta e gastaria o limite.
    let help = String(decoding: try run("muse", ["--help"], extraEnv: env), as: UTF8.self)
    guard help.range(of: #"(?m)^\s+usage\s"#, options: .regularExpression) != nil else {
        throw ReadError(message: loc("Update Muse Code", "Atualize o Muse Code"))
    }
    let root = try json(run("muse", ["usage", "--json"], extraEnv: env))
    guard root["schemaVersion"] as? Int == 1 else { throw ReadError.badFormat }
    guard let allowance = root["allowance"] as? [String: Any] else {
        if root["reason"] as? String == "not_logged_in" {
            throw ReadError(message: loc("No response. Check your login", "Sem resposta. Confira o login"))
        }
        return []
    }
    return [("window", 300), ("weekly", 10080)].compactMap { key, defaultMinutes in
        guard let w = allowance[key] as? [String: Any], let used = w["usedPercent"] as? Double else { return nil }
        let minutes = w["windowDurationMins"] as? Int ?? defaultMinutes
        return Quota(label: key == "weekly" ? loc("Weekly", "Semana") : loc("Session (\(minutes / 60)h)", "Sessão (\(minutes / 60)h)"),
                     remaining: max(0, min(1, 1 - used / 100)),
                     reset: dateFromMilliseconds(w["resetsAtMs"]), window: Double(minutes) * 60)
    }
}

func dateFromMilliseconds(_ value: Any?) -> Date? {
    guard let ms = value as? Double, ms > 0 else { return nil }
    return Date(timeIntervalSince1970: ms / 1000)
}

func readMiniMax() throws -> [Quota] {
    let root = try json(run("mmx", ["quota", "show", "--output", "json"]))
    // Com chave de API avulsa, o CLI devolve o saldo em dinheiro, que não é um limite.
    guard let models = root["model_remains"] as? [[String: Any]] else { return [] }
    // Vídeo, imagem e voz têm cotas próprias, que zeradas deixariam o MiniMax em 0% mesmo com texto sobrando.
    guard let m = models.first(where: {
        let name = $0["model_name"] as? String ?? ""
        return name == "general" || name.hasPrefix("MiniMax-M")
    }) else { return [] }
    func isUnlimited(_ key: String) -> Bool { m["\(key)_status"] as? Int == 3 }
    func total(_ key: String) -> Double { m["\(key)_total_count"] as? Double ?? 0 }
    let windows = [("current_interval", "start_time", "end_time"), ("current_weekly", "weekly_start_time", "weekly_end_time")]
    // Sem limite nas duas janelas e sem total é como a API marca um modelo fora do plano.
    if windows.allSatisfy({ isUnlimited($0.0) && total($0.0) == 0 }) { return [] }
    return windows.compactMap { key, startKey, endKey in
        let reset = dateFromMilliseconds(m[endKey])
        let window = dateFromMilliseconds(m[startKey]).flatMap { start in reset.map { $0.timeIntervalSince(start) } }
        let hours = Int((window ?? 0) / 3600)
        let label = key == "current_weekly" ? loc("Weekly", "Semana")
            : hours > 0 ? loc("Session (\(hours)h)", "Sessão (\(hours)h)") : loc("Session", "Sessão")
        if isUnlimited(key) { return Quota(label: loc("\(label) (unlimited)", "\(label) (ilimitado)"), remaining: 1, reset: nil) }
        let remaining: Double
        if let percent = m["\(key)_remaining_percent"] as? Double { remaining = percent / 100 }
        // Sem a porcentagem, o campo "usage_count" traz o que resta, e não o que foi usado.
        else if let count = m["\(key)_usage_count"] as? Double, total(key) > 0 { remaining = count / total(key) }
        else { return nil }
        let boost = key == "current_weekly" ? (m["weekly_boost_permille"] as? Double ?? 1000) / 1000 : 1
        return Quota(label: label, remaining: max(0, min(1, remaining * boost)), reset: reset, window: window)
    }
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
            if date < Date() { throw ReadError(message: loc("Waiting for the service to update", "Aguardando o serviço atualizar")) }
            reset = date
        }
        let window = (q["window_hours"] as? Double).map { $0 * 3600 }
        return Quota(label: label, remaining: max(0, min(1, remaining / 100)), reset: reset, window: window)
    }
}

struct Provider {
    let id: String, name: String, app: String
    var bundleIDs: [String] = []
    var appNames: [String] = []
    /// Nome do processo no terminal. Quando o CLI é um link, é o nome do arquivo de destino.
    var cli: String?
    /// Sem serviços escolhidos, este só entra na lista se o comando existir no Mac.
    var requires: String?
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
    Provider(id: "claude", name: "Claude", app: "Claude",
             bundleIDs: ["com.anthropic.claudefordesktop", "com.anthropic.aibo.macOS"],
             appNames: ["Claude", "Claude Duet"],
             cli: "claude",
             read: readClaude),
    Provider(id: "codex", name: "Codex", app: "ChatGPT",
             bundleIDs: ["com.openai.codex"],
             appNames: ["ChatGPT", "Codex"],
             cli: "codex",
             read: readCodex),
    Provider(id: "antigravity", name: "Antigravity", app: "Antigravity",
             bundleIDs: ["com.google.antigravity"],
             appNames: ["Antigravity"],
             cli: "agy",
             read: readAntigravity),
    Provider(id: "copilot", name: "Copilot", app: "GitHub Copilot",
             bundleIDs: ["com.github.githubapp"],
             appNames: ["GitHub Copilot", "Copilot"],
             cli: "copilot",
             read: readCopilot),
    Provider(id: "muse", name: "Muse", app: "Muse",
             bundleIDs: ["com.meta.endo"],
             appNames: ["Muse"],
             read: readMuse),
    Provider(id: "grok", name: "Grok", app: "Grok",
             cli: "agent-host",
             requires: "grok",
             read: readGrok),
    Provider(id: "muse-code", name: "Muse Code", app: "Muse Code",
             cli: "muse",
             requires: "muse",
             read: readMuseCode),
    // No terminal, o mmx aparece como "node".
    Provider(id: "minimax", name: "MiniMax", app: "MiniMax",
             requires: "mmx",
             read: readMiniMax),
] + customProviders

/// `defaults write local.fuel providers -array claude copilot` escolhe o que aparece. Sem isso, aparecem todos os disponíveis.
let providers: [Provider] = {
    let ids = UserDefaults.standard.stringArray(forKey: "providers") ?? []
    let chosen = allProviders.filter { ids.contains($0.id) }
    return chosen.isEmpty ? allProviders.filter { $0.requires.map(isInstalled) ?? true } : chosen
}()

func providerIndex(for app: NSRunningApplication?) -> Int? {
    guard let app else { return nil }
    let bundleID = app.bundleIdentifier?.lowercased()
    let names = Set([
        app.localizedName?.lowercased(),
        app.bundleURL?.deletingPathExtension().lastPathComponent.lowercased(),
    ].compactMap { $0 })
    for (i, p) in providers.enumerated() {
        if let bundleID, p.bundleIDs.contains(where: { $0.lowercased() == bundleID }) {
            return i
        }
        let targetNames = Set(([p.app, p.name] + p.appNames).map { $0.lowercased() })
        if !names.isDisjoint(with: targetNames) {
            return i
        }
    }
    return nil
}

/// Comandos ligados a uma janela de terminal. Os que o Fuel abre para ler os limites não têm terminal.
func terminalCommands() -> Set<String> {
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_ALL], size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [] }
    size += size / 8 // processos que surgirem entre as duas chamadas
    var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
    size = procs.count * MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { return [] }
    return Set(procs.prefix(size / MemoryLayout<kinfo_proc>.stride).filter { $0.kp_eproc.e_tdev != -1 }.map { proc in
        withUnsafeBytes(of: proc.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    })
}

/// IAs com o app aberto ou em uso no terminal. Sem nenhuma aberta, todas.
func openProviders() -> [Int] {
    let apps = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }.compactMap(providerIndex))
    let commands = terminalCommands()
    func isRunning(_ cli: String) -> Bool { commands.contains { $0 == cli || $0.hasPrefix(cli + "-") } }
    let open = providers.indices.filter { i in
        // Um script sem app no Mac não tem como estar fechado.
        apps.contains(i) || providers[i].cli.map(isRunning) ?? (providerIcons[i] == nil)
    }
    return open.isEmpty ? Array(providers.indices) : open
}

func read(_ i: Int) -> Service {
    var s = Service(name: providers[i].name)
    do {
        s.quotas = try providers[i].read()
        if s.quotas.isEmpty { s.error = loc("No limits reported", "Nenhum limite informado") }
    } catch {
        s.error = (error as? ReadError)?.message ?? loc("Could not check", "Falha ao consultar")
    }
    return s
}

func until(_ d: Date) -> String {
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    if m >= 1440 { return "\(m / 1440)d \(m % 1440 / 60)h" }
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

// MARK: - Interface

enum Stage: Int {
    case collapsed = 0, peek = 1, expanded = 2
}

let cardWidth: CGFloat = 268
let screenMargin: CGFloat = 4

let peekDelay: TimeInterval = 0.12
let peekCollapseDelay: TimeInterval = 0.15
let cardCollapseDelay: TimeInterval = 0.25
let focusPeekDuration: TimeInterval = 3.0

func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
    lo <= hi ? min(max(v, lo), hi) : (lo + hi) / 2
}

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

let providerIcons: [NSImage?] = providers.map {
    let path = "/Applications/\($0.app).app"
    return FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
}

func quotaColor(_ r: Double) -> NSColor {
    r < 0.2 ? .init(srgbRed: 1, green: 0.42, blue: 0.4, alpha: 1)
        : r < 0.5 ? .init(srgbRed: 1, green: 0.78, blue: 0.3, alpha: 1)
        : .init(srgbRed: 0.36, green: 0.84, blue: 0.55, alpha: 1)
}

func drawText(_ s: String, _ rect: NSRect, size: CGFloat = 12, weight: NSFont.Weight = .regular,
              color: NSColor = .white, alpha: CGFloat = 1, align: NSTextAlignment = .left) {
    let p = NSMutableParagraphStyle()
    p.alignment = align
    p.lineBreakMode = .byTruncatingTail
    (s as NSString).draw(in: rect, withAttributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight),
        .foregroundColor: color.withAlphaComponent(alpha), .paragraphStyle: p,
    ])
}

func drawPill(_ r: NSRect, _ c: NSColor) {
    c.setFill()
    let radius = min(r.width, r.height) / 2
    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
}

final class EdgeView: NSView, FuelView {
    let box = CALayer(), tab = DrawLayer(), peek = DrawLayer(), card = DrawLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        box.backgroundColor = CGColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)
        box.borderColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
        box.borderWidth = 0.5
        box.masksToBounds = true
        tab.body = { [unowned self] in drawTab() }
        peek.body = { [unowned self] in drawPeek() }
        card.body = { [unowned self] in drawCard() }
        for l in [tab, peek, card] {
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
        peek.setNeedsDisplay()
        card.setNeedsDisplay()
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        layoutLayers()
    }

    /// Tudo é preso à borda da tela, de onde o painel desliza entre aba, prévia e painel completo.
    func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let size = currentSize, h = cardHeight
        let boxMinY: CGFloat, cornerRadius: CGFloat
        if progress <= 1 {
            let p = clamp(progress, 0, 1)
            boxMinY = lerp(tabLocalMinY, peekLocalMinY, p)
            cornerRadius = lerp(7, 10, p)
        } else {
            let p = clamp(progress - 1, 0, 1)
            boxMinY = lerp(peekLocalMinY, cardLocalMinY, p)
            cornerRadius = lerp(10, 14, p)
        }
        box.frame = NSRect(x: onLeft ? 0 : bounds.width - size.width, y: boxMinY,
                           width: size.width, height: size.height)
        box.cornerRadius = cornerRadius
        box.maskedCorners = onLeft ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        tab.frame = NSRect(x: onLeft ? 0 : size.width - tabSize.width, y: (size.height - tabSize.height) / 2,
                           width: tabSize.width, height: tabSize.height)
        peek.frame = NSRect(x: onLeft ? 0 : size.width - peekSize.width, y: (size.height - peekSize.height) / 2,
                            width: peekSize.width, height: peekSize.height)
        card.frame = NSRect(x: onLeft ? size.width - cardWidth : 0, y: (size.height - h) / 2, width: cardWidth, height: h)
        if suppressPeek {
            tab.opacity = Float(clamp(1 - progress / 0.5, 0, 1))
            peek.opacity = 0
            card.opacity = Float(clamp((progress - 0.8) / 1.2, 0, 1))
        } else {
            tab.opacity = Float(clamp(1 - progress / 0.35, 0, 1))
            peek.opacity = progress <= 1
                ? Float(clamp((progress - 0.25) / 0.5, 0, 1))
                : Float(clamp(1 - (progress - 1) / 0.35, 0, 1))
            card.opacity = Float(clamp((progress - 1.25) / 0.6, 0, 1))
        }
        let restingOpacity: CGFloat = (isCalm && !isDragging) ? 0.45 : 1.0
        box.opacity = Float(lerp(restingOpacity, 1.0, clamp(progress * 2, 0, 1)))
        CATransaction.commit()
    }

    var services = providers.map { Service(name: $0.name) } { didSet { redraw() } }
    var shown = Array(providers.indices) { didSet { redraw() } }
    var tabSize: NSSize { NSSize(width: 14, height: 13 + 25 * CGFloat(shown.count)) }
    var peekSize: NSSize { NSSize(width: 82, height: 14 + 28 * CGFloat(shown.count)) }
    var stage: Stage = .collapsed
    var suppressPeek = false
    var isDragging = false { didSet { layoutLayers() } }
    var isRefreshing = false { didSet { updateRefreshPulse(); card.setNeedsDisplay() } }
    var isCalm: Bool {
        shownServices.contains { $0.lowest != nil } && shownServices.allSatisfy { $0.error == nil && ($0.lowest ?? 1) >= 0.5 }
    }

    func updateRefreshPulse() {
        if isRefreshing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pulse = CABasicAnimation(keyPath: "borderColor")
            pulse.fromValue = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
            pulse.toValue = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.48)
            pulse.duration = 0.75
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            box.add(pulse, forKey: "refreshPulse")
        } else {
            box.removeAnimation(forKey: "refreshPulse")
        }
    }
    /// 0 = aba recolhida, 1 = prévia com %, 2 = painel aberto.
    var progress: CGFloat = 0 { didSet { layoutLayers() } }
    var tabLocalMinY: CGFloat = 0
    var peekLocalMinY: CGFloat = 0
    var cardLocalMinY: CGFloat = 0
    var currentSize: NSSize {
        if progress <= 1 {
            let p = clamp(progress, 0, 1)
            return NSSize(width: lerp(tabSize.width, peekSize.width, p),
                          height: lerp(tabSize.height, peekSize.height, p))
        } else {
            let p = clamp(progress - 1, 0, 1)
            return NSSize(width: lerp(peekSize.width, cardWidth, p),
                          height: lerp(peekSize.height, cardHeight, p))
        }
    }
    var onLeft = false { didSet { peek.setNeedsDisplay(); layoutLayers() } }
    var updated: Date?
    var onEnter: () -> Void = {}
    var onExit: () -> Void = {}
    var onMouseDown: () -> Void = {}
    var onMouseDragged: () -> Void = {}
    var onMouseUp: () -> Void = {}

    func isMouseNearBox(in panelFrame: NSRect) -> Bool {
        let screenBox = box.frame.offsetBy(dx: panelFrame.minX, dy: panelFrame.minY).insetBy(dx: -2, dy: -2)
        return screenBox.contains(NSEvent.mouseLocation)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onEnter() }
    override func mouseExited(with event: NSEvent) { onExit() }
    override func mouseDown(with event: NSEvent) { onMouseDown() }
    override func mouseDragged(with event: NSEvent) { onMouseDragged() }
    override func mouseUp(with event: NSEvent) { onMouseUp() }

    var cardHeight: CGFloat {
        shownServices.reduce(34) { $0 + groupHeight($1) + 8 }
    }

    func groupHeight(_ s: Service) -> CGFloat { 42 + CGFloat(max(1, s.quotas.count)) * 32 }

    let icons = providerIcons

    func color(_ r: Double) -> NSColor { quotaColor(r) }

    func text(_ s: String, _ rect: NSRect, size: CGFloat = 12, weight: NSFont.Weight = .regular,
              alpha: CGFloat = 1, align: NSTextAlignment = .left) {
        drawText(s, rect, size: size, weight: weight, alpha: alpha, align: align)
    }

    func pill(_ r: NSRect, _ c: NSColor) { drawPill(r, c) }

    func drawTab() {
        for (row, s) in shownServices.enumerated() {
            let track = NSRect(x: (tabSize.width - 4) / 2, y: 9 + CGFloat(row) * 25, width: 4, height: 20)
            pill(track, .white.withAlphaComponent(0.2))
            guard let r = s.lowest else { continue }
            let h = max(4, track.height * r)
            pill(NSRect(x: track.minX, y: track.maxY - h, width: 4, height: h), color(r))
        }
    }

    func drawPeek() {
        let iconX: CGFloat = onLeft ? 20 : 10
        let pctX: CGFloat = onLeft ? 37 : 27
        let barX: CGFloat = onLeft ? 8 : 68
        for (row, i) in shown.enumerated() {
            let s = services[i]
            let rowY: CGFloat = 10 + CGFloat(row) * 28
            let track = NSRect(x: barX, y: rowY, width: 6, height: 22)
            pill(track, .white.withAlphaComponent(0.2))
            if let r = s.lowest {
                let h = max(6, track.height * r)
                pill(NSRect(x: barX, y: track.maxY - h, width: 6, height: h), color(r))
            }
            let iconRect = NSRect(x: iconX, y: rowY + 4, width: 14, height: 14)
            if let icon = icons[i] {
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver,
                          fraction: 1, respectFlipped: true, hints: nil)
            } else {
                NSColor.white.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: iconRect, xRadius: 3.5, yRadius: 3.5).fill()
                let initial = String(s.name.prefix(1)).uppercased()
                text(initial, NSRect(x: iconX, y: rowY + 5.5, width: 14, height: 12),
                     size: 9, weight: .semibold, alpha: 0.85, align: .center)
            }
            let label = s.lowest.map { "\(Int(($0 * 100).rounded()))%" } ?? (s.error != nil ? "!" : "…")
            let weight: NSFont.Weight = s.lowest != nil || s.error != nil ? .semibold : .regular
            let alpha: CGFloat = s.lowest != nil ? 0.92 : (s.error != nil ? 0.55 : 0.5)
            text(label, NSRect(x: pctX, y: rowY + 4, width: 35, height: 15),
                 size: 11, weight: weight, alpha: alpha, align: .right)
        }
    }

    func drawCard() {
        let x: CGFloat = 22, w = cardWidth - 44
        var top: CGFloat = 10
        for i in shown {
            let s = services[i]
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
                text(s.error ?? loc("Checking…", "Consultando…"), NSRect(x: x, y: y, width: w, height: 16), alpha: 0.7)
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
                if let reset = q.reset, let window = q.window, window > 0 {
                    let pace = reset.timeIntervalSinceNow / window
                    if pace > 0.02 && pace < 0.98 {
                        let tick = NSRect(x: track.minX + w * pace - 0.75, y: track.minY - 2, width: 1.5, height: 8)
                        pill(tick, .white.withAlphaComponent(0.75))
                    }
                }
                y += 32
            }
            top = group.maxY + 8
        }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let footer = isRefreshing
            ? loc("% left · updating…", "% restante · atualizando…")
            : loc("% left", "% restante") + (updated.map { loc(" · updated \(f.string(from: $0))", " · atualizado \(f.string(from: $0))") } ?? "")
        text(footer, NSRect(x: x, y: top, width: w, height: 15), size: 11, alpha: 0.6)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? {
        shownServices.map { s in
            s.name + ": " + (s.quotas.isEmpty ? (s.error ?? loc("checking", "consultando"))
                : s.quotas.map { "\($0.label) \(Int(($0.remaining * 100).rounded()))% " + loc("left", "restante") + ($0.reset.map { loc(", resets in \(until($0))", ", renova em \(until($0))") } ?? "") }.joined(separator: ", "))
        }.joined(separator: ". ")
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let edgeView = EdgeView()
    let islandView = IslandView()
    let contextMenu = NSMenu()
    var mode: DisplayMode = .edge
    var activeView: FuelView { mode == .island ? islandView : edgeView }
    let panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    var reading: Set<Int> = []
    var readAt: [Int: Date] = [:]
    var screenAsleep = false
    var timer: Timer?
    var animation: Timer?
    var stage: Stage = .collapsed
    var hoverWork: DispatchWorkItem?
    var collapseWork: DispatchWorkItem?
    var focusPeekWork: DispatchWorkItem?
    var lastFocusedPID: pid_t?
    var menuOpen = false
    var yFraction: CGFloat = 0.5
    var preferredScreenID: UInt32?
    var islandScreenID: UInt32?
    var isDragging = false
    var didDrag = false
    var startedDragFromExpanded = false
    var dragStartMouse = NSPoint.zero
    var dragStartTabMinY: CGFloat = 0

    func screenID(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    func activeScreen() -> NSScreen? {
        if mode == .island {
            if let id = islandScreenID, let match = NSScreen.screens.first(where: { screenID($0) == id }) {
                return match
            }
            if let notched = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
                return notched
            }
            return NSScreen.screens.first
        }
        if let id = preferredScreenID, let match = NSScreen.screens.first(where: { screenID($0) == id }) {
            return match
        }
        return NSScreen.screens.first
    }

    func tabMinY(on screen: NSScreen) -> CGFloat {
        let vis = screen.visibleFrame
        let lo = vis.minY + screenMargin, hi = vis.maxY - screenMargin - edgeView.tabSize.height
        return lo <= hi ? lo + (hi - lo) * clamp(yFraction, 0, 1) : (lo + hi) / 2
    }

    func isMouseNearBox() -> Bool {
        activeView.isMouseNearBox(in: panel.frame)
    }

    func savePosition() {
        let d = UserDefaults.standard
        d.set(Double(yFraction), forKey: "yFraction")
        d.set(edgeView.onLeft, forKey: "onLeft")
        if let id = preferredScreenID { d.set(Int(id), forKey: "screenID") }
    }

    func applyMode() {
        animation?.invalidate()
        animation = nil
        hoverWork?.cancel()
        hoverWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        focusPeekWork?.cancel()
        focusPeekWork = nil
        isDragging = false
        didDrag = false
        edgeView.isDragging = false
        stage = .collapsed
        for v in [edgeView, islandView] as [FuelView] {
            v.stage = .collapsed
            v.suppressPeek = false
            v.progress = 0
        }
        panel.contentView = activeView
        if mode == .island {
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        } else {
            panel.level = .statusBar
        }
        activeView.redraw()
        place()
        panel.orderFrontRegardless()
        refreshVisible()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let d = UserDefaults.standard
        edgeView.onLeft = d.bool(forKey: "onLeft")
        if d.object(forKey: "yFraction") != nil {
            yFraction = clamp(CGFloat(d.double(forKey: "yFraction")), 0, 1)
        }
        if d.object(forKey: "screenID") != nil {
            preferredScreenID = UInt32(d.integer(forKey: "screenID"))
        }
        if d.object(forKey: "islandScreenID") != nil {
            islandScreenID = UInt32(d.integer(forKey: "islandScreenID"))
        }
        if let raw = d.string(forKey: "mode"), let saved = DisplayMode(rawValue: raw) {
            mode = saved
        } else if NSScreen.screens.contains(where: { $0.safeAreaInsets.top > 0 }) {
            mode = .island
        }
        contextMenu.delegate = self
        for v in [edgeView, islandView] as [FuelView] {
            v.onEnter = { [weak self] in self?.handleEnter() }
            v.onExit = { [weak self] in self?.handleExit() }
            v.onMouseDown = { [weak self] in self?.handleMouseDown() }
            v.onMouseDragged = { [weak self] in self?.handleMouseDragged() }
            v.onMouseUp = { [weak self] in self?.handleMouseUp() }
            v.menu = contextMenu
        }
        islandView.onRefresh = { [weak self] in self?.refresh() }
        islandView.onMenuButton = { [weak self] pt in
            guard let self else { return }
            self.contextMenu.popUp(positioning: nil, at: pt, in: self.islandView)
        }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        applyMode()
        updateActiveProvider(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(frontmostAppChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshVisible), name: name, object: nil)
        }
        for (name, action) in [(NSWorkspace.screensDidSleepNotification, #selector(screensDidSleep)),
                               (NSWorkspace.screensDidWakeNotification, #selector(screensDidWake))] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: action, name: name, object: nil)
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in self?.refreshVisible() }
        timer?.tolerance = 60
    }

    @objc func frontmostAppChanged(_ n: Notification) {
        let app = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            ?? NSWorkspace.shared.frontmostApplication
        updateActiveProvider(app)
    }

    @objc func screensDidSleep() { screenAsleep = true }
    @objc func screensDidWake() {
        screenAsleep = false
        // A rede demora alguns segundos para voltar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.refreshVisible() }
    }

    func triggerFocusPeek() {
        guard mode == .island, !menuOpen, !isDragging, stage != .expanded else { return }
        hoverWork?.cancel()
        hoverWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        focusPeekWork?.cancel()
        if stage == .collapsed {
            setStage(.peek, autoCollapse: false)
        } else {
            islandView.redraw()
            place()
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.focusPeekWork = nil
            guard self.mode == .island, self.stage == .peek, !self.menuOpen, !self.isDragging else { return }
            if self.isMouseNearBox() {
                self.scheduleCollapse()
            } else {
                self.setStage(.collapsed)
            }
        }
        focusPeekWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + focusPeekDuration, execute: item)
        refreshVisible()
    }

    func updateActiveProvider(_ app: NSRunningApplication?) {
        if let myID = Bundle.main.bundleIdentifier, app?.bundleIdentifier == myID {
            return
        }
        let pid = app?.processIdentifier
        let changedApp = (pid != lastFocusedPID)
        lastFocusedPID = pid
        let idx = providerIndex(for: app)
        islandView.activeAppIcon = idx != nil ? app?.icon : nil
        islandView.activeProviderIndex = idx
        if idx != nil {
            if changedApp {
                triggerFocusPeek()
            }
        } else if focusPeekWork != nil {
            focusPeekWork?.cancel()
            focusPeekWork = nil
            if !isMouseNearBox() && stage == .peek {
                setStage(.collapsed)
            }
        }
    }

    @objc func place() {
        guard let screen = activeScreen() else { return }
        if mode == .island {
            islandView.metrics = notchMetrics(for: screen)
            islandView.maxScreenWidth = screen.frame.width
            islandView.maxScreenHeight = screen.visibleFrame.height
            let frameSize: NSSize
            if stage == .collapsed && islandView.progress == 0 {
                frameSize = islandView.panelSize(for: .collapsed)
            } else if stage != .expanded && islandView.progress <= 1.05 {
                let p = islandView.panelSize(for: .peek)
                let c = islandView.panelSize(for: .collapsed)
                frameSize = NSSize(width: max(p.width, c.width), height: max(p.height, c.height))
            } else {
                let e = islandView.panelSize(for: .expanded)
                let p = islandView.panelSize(for: .peek)
                frameSize = NSSize(width: max(e.width, p.width), height: max(e.height, p.height))
            }
            let x = round(screen.frame.midX - frameSize.width / 2)
            let y = screen.frame.maxY - frameSize.height
            panel.setFrame(NSRect(x: x, y: y, width: frameSize.width, height: frameSize.height), display: true)
            islandView.layoutLayers()
            return
        }

        let vis = screen.visibleFrame
        let tMinY = tabMinY(on: screen)
        let tCenterY = tMinY + edgeView.tabSize.height / 2
        let pMinY = clamp(tCenterY - edgeView.peekSize.height / 2, vis.minY + screenMargin, vis.maxY - screenMargin - edgeView.peekSize.height)
        let cH = edgeView.cardHeight
        let cMinY = clamp(tCenterY - cH / 2, vis.minY + screenMargin, vis.maxY - screenMargin - cH)
        let panelW: CGFloat, panelMinY: CGFloat, panelH: CGFloat
        if stage == .collapsed && edgeView.progress == 0 {
            panelW = edgeView.tabSize.width
            panelMinY = tMinY
            panelH = edgeView.tabSize.height
        } else if stage != .expanded && edgeView.progress <= 1 {
            panelW = edgeView.peekSize.width
            panelMinY = min(tMinY, pMinY)
            panelH = max(tMinY + edgeView.tabSize.height, pMinY + edgeView.peekSize.height) - panelMinY
        } else {
            panelW = cardWidth
            panelMinY = min(tMinY, pMinY, cMinY)
            panelH = max(tMinY + edgeView.tabSize.height, pMinY + edgeView.peekSize.height, cMinY + cH) - panelMinY
        }
        edgeView.tabLocalMinY = tMinY - panelMinY
        edgeView.peekLocalMinY = pMinY - panelMinY
        edgeView.cardLocalMinY = cMinY - panelMinY
        let x = edgeView.onLeft ? screen.frame.minX : screen.frame.maxX - panelW
        panel.setFrame(NSRect(x: x, y: panelMinY, width: panelW, height: panelH), display: true)
        edgeView.layoutLayers()
    }

    func handleEnter() {
        guard !isDragging, !menuOpen else { return }
        focusPeekWork?.cancel()
        focusPeekWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        if stage == .collapsed {
            hoverWork?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.isDragging, !self.menuOpen, self.stage == .collapsed, self.isMouseNearBox() else { return }
                self.setStage(.peek)
            }
            hoverWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + peekDelay, execute: item)
        } else {
            scheduleCollapse()
        }
    }

    func handleExit() {
        guard !isDragging, !menuOpen else { return }
        if !isMouseNearBox() {
            hoverWork?.cancel()
            hoverWork = nil
        }
        if stage != .collapsed && focusPeekWork == nil { scheduleCollapse() }
    }

    func setStage(_ next: Stage, autoCollapse: Bool = true) {
        guard stage != next else { return }
        let v = activeView
        let from = v.progress
        stage = next
        v.stage = next
        v.suppressPeek = (next == .collapsed && from > 1.05)
        if next == .peek {
            if mode == .edge { edgeView.peek.setNeedsDisplay() } else { islandView.redraw() }
        }
        if next == .expanded {
            if mode == .edge { edgeView.card.setNeedsDisplay() } else { islandView.redraw() }
        }
        if next != .collapsed { refreshVisible() }
        place()
        animate()
        if next != .collapsed {
            if autoCollapse { scheduleCollapse() }
        } else {
            collapseWork?.cancel()
            collapseWork = nil
            focusPeekWork?.cancel()
            focusPeekWork = nil
        }
    }

    /// Parte do ponto atual, então inverter no meio do caminho não dá salto.
    func animate() {
        animation?.invalidate()
        let v = activeView
        let from = v.progress, to = CGFloat(stage.rawValue)
        let start = CACurrentMediaTime()
        let useSpring = (mode == .island && to > from)
        let duration: TimeInterval
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            duration = 0
        } else if mode == .island {
            switch stage {
            case .peek: duration = to > from ? 0.26 : 0.22
            case .expanded: duration = 0.36
            case .collapsed: duration = from > 1.05 ? 0.26 : 0.22
            }
        } else {
            switch stage {
            case .peek: duration = 0.16
            case .expanded: duration = from < 0.5 ? 0.28 : 0.24
            case .collapsed: duration = from > 1.05 ? 0.22 : 0.16
            }
        }
        let omega: Double = 10.5
        let zeta: Double = 8.5
        func springRaw(_ t: Double) -> Double {
            1 - exp(-zeta * t) * (cos(omega * t) + (zeta / omega) * sin(omega * t))
        }
        let springEnd = springRaw(1)

        let tick = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            let t = duration == 0 ? 1 : min(1, (CACurrentMediaTime() - start) / duration)
            let eased: CGFloat
            if t >= 1 {
                eased = 1
            } else if useSpring {
                eased = CGFloat(springRaw(t) / springEnd)
            } else {
                eased = CGFloat(1 - pow(1 - t, 3))
            }
            self.activeView.progress = from + (to - from) * eased
            if t >= 1 {
                timer.invalidate()
                self.activeView.suppressPeek = false
                self.place()
            }
        }
        animation = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    func scheduleCollapse() {
        collapseWork?.cancel()
        guard stage != .collapsed else { return }
        let delay = stage == .peek ? peekCollapseDelay : cardCollapseDelay
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.stage != .collapsed, !self.menuOpen, !self.isDragging else { return }
            // Confere de novo enquanto aberto: o evento de saída pode se perder quando a janela muda de tamanho.
            if self.isMouseNearBox() {
                self.scheduleCollapse()
            } else {
                self.hoverWork?.cancel()
                self.hoverWork = nil
                self.setStage(.collapsed)
            }
        }
        collapseWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func handleMouseDown() {
        hoverWork?.cancel()
        hoverWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        focusPeekWork?.cancel()
        focusPeekWork = nil
        guard mode == .edge else { return }
        dragStartMouse = NSEvent.mouseLocation
        dragStartTabMinY = activeScreen().map { tabMinY(on: $0) } ?? 0
        didDrag = false
        startedDragFromExpanded = (stage == .expanded)
    }

    func handleMouseDragged() {
        guard mode == .edge else { return }
        let mouse = NSEvent.mouseLocation
        if !didDrag {
            guard hypot(mouse.x - dragStartMouse.x, mouse.y - dragStartMouse.y) > 3 else { return }
            didDrag = true
            isDragging = true
            edgeView.isDragging = true
            NSCursor.closedHand.push()
            hoverWork?.cancel()
            hoverWork = nil
            collapseWork?.cancel()
            collapseWork = nil
            if stage != .collapsed { setStage(.collapsed) }
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? activeScreen() else { return }
        preferredScreenID = screenID(screen)
        let newOnLeft = mouse.x < screen.frame.midX
        if edgeView.onLeft != newOnLeft { edgeView.onLeft = newOnLeft }
        let newTabMinY = startedDragFromExpanded ? (mouse.y - edgeView.tabSize.height / 2) : (dragStartTabMinY + (mouse.y - dragStartMouse.y))
        let vis = screen.visibleFrame
        let usable = max(1, vis.height - 2 * screenMargin - edgeView.tabSize.height)
        yFraction = clamp((newTabMinY - vis.minY - screenMargin) / usable, 0, 1)
        place()
    }

    func handleMouseUp() {
        if mode == .island {
            hoverWork?.cancel()
            hoverWork = nil
            setStage(stage == .expanded ? .collapsed : .expanded)
            return
        }
        if didDrag {
            NSCursor.pop()
            isDragging = false
            edgeView.isDragging = false
            didDrag = false
            savePosition()
        } else if stage != .expanded {
            hoverWork?.cancel()
            hoverWork = nil
            setStage(.expanded)
        } else {
            scheduleCollapse()
        }
    }

    @objc func refresh() {
        updateShown()
        startReading(edgeView.shown)
    }

    func updateShown() {
        let open = openProviders()
        guard open != edgeView.shown else { return }
        for v in [edgeView, islandView] as [FuelView] { v.shown = open }
        updateReadTime()
        place()
    }

    func updateReadTime() {
        let oldest = edgeView.shown.compactMap { readAt[$0] }.min()
        for v in [edgeView, islandView] as [FuelView] { v.updated = oldest }
    }

    /// Cada leitura abre um CLI que chega a 200 MB por alguns segundos, então lê só o que aparece na tela.
    @objc func refreshVisible() {
        guard !screenAsleep else { return }
        updateShown()
        let visible: [Int]
        if mode == .edge || stage == .expanded {
            visible = edgeView.shown
        } else if let active = islandView.activeProviderIndex {
            visible = [active]
        } else {
            visible = stage == .peek ? edgeView.shown : []
        }
        startReading(visible.filter { Date().timeIntervalSince(readAt[$0] ?? .distantPast) > 120 })
    }

    func startReading(_ indices: [Int]) {
        let new = indices.filter { !reading.contains($0) }
        guard !new.isEmpty else { return }
        reading.formUnion(new)
        edgeView.isRefreshing = true
        islandView.isRefreshing = true
        for i in new {
            DispatchQueue.global(qos: .utility).async {
                let s = read(i)
                DispatchQueue.main.async {
                    self.reading.remove(i)
                    self.readAt[i] = Date()
                    self.updateReadTime()
                    for v in [self.edgeView, self.islandView] as [FuelView] {
                        v.services[i] = s
                        if self.reading.isEmpty { v.isRefreshing = false }
                    }
                    self.place()
                    if i == self.islandView.activeProviderIndex, self.focusPeekWork != nil { self.triggerFocusPeek() }
                }
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, on: Bool = false, tag: Int = 0) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            item.isEnabled = action != nil
            item.tag = tag
        }
        if !reading.isEmpty {
            add(loc("Updating…", "Atualizando…"), nil)
        } else {
            add(loc("Refresh now", "Atualizar agora"), #selector(refresh))
        }
        menu.addItem(.separator())
        add(loc("Side tab", "Aba lateral"), #selector(selectEdgeMode), on: mode == .edge)
        add("Dynamic Island", #selector(selectIslandMode), on: mode == .island)
        menu.addItem(.separator())
        if mode == .edge {
            add(loc("Show on the left", "Mostrar à esquerda"), #selector(toggleSide), on: edgeView.onLeft)
            add(loc("Center vertically", "Centralizar na vertical"), #selector(centerVertical))
        } else if NSScreen.screens.count > 1 {
            let currentID = activeScreen().flatMap(screenID)
            for screen in NSScreen.screens {
                let id = screenID(screen) ?? 0
                add(screen.localizedName, #selector(selectIslandScreen(_:)), on: id == currentID, tag: Int(id))
            }
        }
        add(loc("Open at login", "Abrir ao iniciar o Mac"), #selector(toggleLogin), on: SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        add(loc("Quit", "Sair"), #selector(quit))
    }
    func menuWillOpen(_ menu: NSMenu) {
        menuOpen = true
        hoverWork?.cancel()
        hoverWork = nil
        collapseWork?.cancel()
        collapseWork = nil
        focusPeekWork?.cancel()
        focusPeekWork = nil
    }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false; scheduleCollapse() }

    @objc func selectEdgeMode() {
        guard mode != .edge else { return }
        mode = .edge
        UserDefaults.standard.set(mode.rawValue, forKey: "mode")
        applyMode()
    }
    @objc func selectIslandMode() {
        guard mode != .island else { return }
        mode = .island
        UserDefaults.standard.set(mode.rawValue, forKey: "mode")
        applyMode()
    }
    @objc func selectIslandScreen(_ sender: NSMenuItem) {
        islandScreenID = UInt32(sender.tag)
        UserDefaults.standard.set(sender.tag, forKey: "islandScreenID")
        place()
    }
    @objc func toggleSide() {
        edgeView.onLeft.toggle()
        savePosition()
        place()
    }
    @objc func centerVertical() {
        yFraction = 0.5
        savePosition()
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
