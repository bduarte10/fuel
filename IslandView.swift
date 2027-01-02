import AppKit

// MARK: - Modo e Notch

enum DisplayMode: String {
    case edge
    case island
}

struct NotchMetrics: Equatable {
    let hasNotch: Bool
    let width: CGFloat
    let height: CGFloat
}

func notchMetrics(for screen: NSScreen) -> NotchMetrics {
    let topInset = screen.safeAreaInsets.top
    guard topInset > 0 else {
        return NotchMetrics(hasNotch: false, width: 0, height: 0)
    }
    let width: CGFloat
    if let auxL = screen.auxiliaryTopLeftArea, let auxR = screen.auxiliaryTopRightArea {
        width = clamp(auxR.minX - auxL.maxX, 140, 260)
    } else {
        width = 185
    }
    return NotchMetrics(hasNotch: true, width: width, height: topInset)
}

protocol FuelView: NSView {
    var services: [Service] { get set }
    var shown: [Int] { get set }
    var stage: Stage { get set }
    var suppressPeek: Bool { get set }
    var isRefreshing: Bool { get set }
    var progress: CGFloat { get set }
    var updated: Date? { get set }
    var onEnter: () -> Void { get set }
    var onExit: () -> Void { get set }
    var onMouseDown: () -> Void { get set }
    var onMouseDragged: () -> Void { get set }
    var onMouseUp: () -> Void { get set }
    func redraw()
    func layoutLayers()
    func isMouseNearBox(in panelFrame: NSRect) -> Bool
}

extension FuelView {
    var shownServices: [Service] { shown.map { services[$0] } }
}

/// Impede que o AppKit empurre o painel da Dynamic Island para baixo da barra de menus.
final class OverlayPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - Dynamic Island View

final class IslandView: NSView, FuelView {
    private enum HeaderButton: Equatable {
        case refresh, menu
    }

    private struct CardPlacement {
        let index: Int
        let rect: NSRect
    }

    private let shadowLayer = CAShapeLayer()
    private let contentContainer = CALayer()
    private let maskLayer = CAShapeLayer()
    private let borderLayer = CAShapeLayer()
    private let peekLayer = DrawLayer()
    private let expandedLayer = DrawLayer()

    var metrics = NotchMetrics(hasNotch: false, width: 0, height: 0) {
        didSet {
            if metrics != oldValue { redraw() }
        }
    }
    var maxScreenWidth: CGFloat = 1440 {
        didSet {
            if maxScreenWidth != oldValue { redraw() }
        }
    }
    var maxScreenHeight: CGFloat = 900 {
        didSet {
            if maxScreenHeight != oldValue { redraw() }
        }
    }

    var services = providers.map { Service(name: $0.name) } { didSet { redraw() } }
    var shown = Array(providers.indices) { didSet { redraw() } }
    var stage: Stage = .collapsed {
        didSet {
            if stage != oldValue { updateRefreshPulse() }
        }
    }
    var suppressPeek = false
    var isRefreshing = false {
        didSet {
            updateRefreshPulse()
            peekLayer.setNeedsDisplay()
            expandedLayer.setNeedsDisplay()
        }
    }
    var progress: CGFloat = 0 { didSet { layoutLayers() } }
    var updated: Date? {
        didSet {
            peekLayer.setNeedsDisplay()
            expandedLayer.setNeedsDisplay()
        }
    }

    var onEnter: () -> Void = {}
    var onExit: () -> Void = {}
    var onMouseDown: () -> Void = {}
    var onMouseDragged: () -> Void = {}
    var onMouseUp: () -> Void = {}
    var onRefresh: () -> Void = {}
    var onMenuButton: (NSPoint) -> Void = { _ in }

    private var hoveredButton: HeaderButton?
    private var pressedButton: HeaderButton?
    private var mouseInsideHitRect = false
    private var currentHitRect: NSRect = .zero

    var activeAppIcon: NSImage? {
        didSet {
            if activeAppIcon !== oldValue {
                peekLayer.setNeedsDisplay()
            }
        }
    }

    var activeProviderIndex: Int? {
        didSet {
            guard activeProviderIndex != oldValue else { return }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = 0.18
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                peekLayer.add(transition, forKey: "activeProviderFade")
            }
            peekLayer.setNeedsDisplay()
            expandedLayer.setNeedsDisplay()
        }
    }

    var isCalm: Bool {
        if let idx = activeProviderIndex, services.indices.contains(idx) {
            let s = services[idx]
            return s.lowest != nil && s.error == nil && (s.lowest ?? 1) >= 0.5
        }
        return shownServices.contains { $0.lowest != nil } && shownServices.allSatisfy { $0.error == nil && ($0.lowest ?? 1) >= 0.5 }
    }

    var topOffset: CGFloat {
        metrics.hasNotch ? 0 : lerp(4, 6, clamp(progress, 0, 1))
    }

    private func earRadius(for p: CGFloat, height: CGFloat) -> CGFloat {
        guard metrics.hasNotch else { return 0 }
        let raw: CGFloat = p <= 1 ? lerp(0, 8, max(0, p)) : lerp(8, 14, p - 1)
        return clamp(raw, 0, height * 0.35)
    }

    private func bottomRadius(for p: CGFloat, size: NSSize) -> CGFloat {
        let raw: CGFloat
        if metrics.hasNotch {
            raw = p <= 1 ? 10 : lerp(10, 24, p - 1)
        } else {
            raw = p <= 1 ? lerp(3, 14, max(0, p)) : lerp(14, 24, p - 1)
        }
        let maxR = metrics.hasNotch ? min(size.height, size.width) * 0.48 : min(size.height, size.width) * 0.5
        return clamp(raw, 0, maxR)
    }

    // MARK: - Métricas

    var wingsSize: NSSize {
        let barsWidth = CGFloat(max(1, shown.count)) * 6.5 - 2.5
        if metrics.hasNotch {
            let wingWidth = max(46, barsWidth + 22)
            return NSSize(width: metrics.width + 2 * wingWidth, height: metrics.height)
        } else {
            return NSSize(width: max(116, barsWidth + 74), height: 28)
        }
    }

    var collapsedSize: NSSize {
        if metrics.hasNotch {
            return NSSize(width: metrics.width, height: metrics.height)
        } else {
            return NSSize(width: 52, height: 6)
        }
    }

    var peekSize: NSSize {
        wingsSize
    }

    private var expandedHeaderHeight: CGFloat {
        metrics.hasNotch ? max(metrics.height, 34) : 38
    }

    private func cardHeight(for s: Service) -> CGFloat {
        38 + CGFloat(max(1, s.quotas.count)) * 31
    }

    var expandedWidth: CGFloat {
        if shown.count <= 1 {
            return metrics.hasNotch ? max(metrics.width + 160, 320) : 300
        }
        return min(520, max(320, maxScreenWidth - 48))
    }

    private func expandedGridLayout(width: CGFloat) -> (placements: [CardPlacement], height: CGFloat) {
        let sidePad: CGFloat = 13
        let colGap: CGFloat = 10
        let rowGap: CGFloat = 9
        let contentW = width - 2 * sidePad
        if shown.count == 1 {
            let h = cardHeight(for: services[shown[0]])
            let rect = NSRect(x: sidePad, y: 0, width: contentW, height: h)
            return ([CardPlacement(index: shown[0], rect: rect)], h)
        }
        let colW = (contentW - colGap) / 2
        var colHeights: [CGFloat] = [0, 0]
        var placements: [CardPlacement] = []
        for i in shown {
            let col = colHeights[0] <= colHeights[1] ? 0 : 1
            let x = sidePad + CGFloat(col) * (colW + colGap)
            let y = colHeights[col]
            let h = cardHeight(for: services[i])
            placements.append(CardPlacement(index: i, rect: NSRect(x: x, y: y, width: colW, height: h)))
            colHeights[col] = y + h + rowGap
        }
        let total = max(colHeights[0], colHeights[1]) - rowGap
        return (placements, max(0, total))
    }

    var expandedSize: NSSize {
        let width = expandedWidth
        let headerH = expandedHeaderHeight
        let gridH = expandedGridLayout(width: width).height
        let footerH: CGFloat = 28
        let height = min(max(120, maxScreenHeight - 24), headerH + 6 + gridH + footerH)
        return NSSize(width: width, height: height)
    }

    func targetSize(for s: Stage) -> NSSize {
        switch s {
        case .collapsed: return collapsedSize
        case .peek: return peekSize
        case .expanded: return expandedSize
        }
    }

    var currentSize: NSSize {
        let c = collapsedSize, pk = peekSize, ex = expandedSize
        if progress <= 1 {
            let p = max(0, progress)
            return NSSize(width: lerp(c.width, pk.width, p), height: lerp(c.height, pk.height, p))
        } else {
            let p = progress - 1
            return NSSize(width: lerp(pk.width, ex.width, p), height: lerp(pk.height, ex.height, p))
        }
    }

    func panelSize(for s: Stage) -> NSSize {
        let sz = targetSize(for: s)
        if metrics.hasNotch {
            switch s {
            case .collapsed:
                return NSSize(width: sz.width, height: sz.height)
            case .peek:
                return NSSize(width: sz.width + 2 * (8 + 12), height: sz.height)
            case .expanded:
                return NSSize(width: sz.width + 2 * (14 + 24), height: sz.height + 24)
            }
        }
        if s == .collapsed {
            return NSSize(width: sz.width + 16, height: max(22, sz.height + 4 + 8))
        }
        return NSSize(width: sz.width + 48, height: sz.height + 6 + 24)
    }

    // MARK: - Init & Layers

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true

        shadowLayer.fillColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        shadowLayer.shadowColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        shadowLayer.shadowOffset = CGSize(width: 0, height: -4)

        maskLayer.fillColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        contentContainer.mask = maskLayer

        borderLayer.fillColor = nil
        borderLayer.strokeColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
        borderLayer.lineWidth = 0.75

        peekLayer.body = { [unowned self] in drawPeek() }
        expandedLayer.body = { [unowned self] in drawExpanded() }

        for l in [peekLayer, expandedLayer] {
            l.contentsFormat = .RGBA8Uint
            l.contentsScale = 2
            contentContainer.addSublayer(l)
        }

        layer?.addSublayer(shadowLayer)
        layer?.addSublayer(contentContainer)
        layer?.addSublayer(borderLayer)
        redraw()
    }

    required init?(coder: NSCoder) { fatalError() }

    func redraw() {
        layoutLayers()
        peekLayer.setNeedsDisplay()
        expandedLayer.setNeedsDisplay()
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        layoutLayers()
    }

    private func buildPaths(centerX: CGFloat, topY: CGFloat, size: NSSize, earR: CGFloat, botR: CGFloat) -> (fill: CGPath, border: CGPath) {
        let minX = centerX - size.width / 2
        let maxX = centerX + size.width / 2
        let botY = topY - size.height

        if metrics.hasNotch {
            let fill = CGMutablePath()
            fill.move(to: CGPoint(x: minX - earR, y: topY))
            fill.addLine(to: CGPoint(x: maxX + earR, y: topY))
            fill.addQuadCurve(to: CGPoint(x: maxX, y: topY - earR), control: CGPoint(x: maxX, y: topY))
            fill.addLine(to: CGPoint(x: maxX, y: botY + botR))
            fill.addArc(tangent1End: CGPoint(x: maxX, y: botY), tangent2End: CGPoint(x: maxX - botR, y: botY), radius: botR)
            fill.addLine(to: CGPoint(x: minX + botR, y: botY))
            fill.addArc(tangent1End: CGPoint(x: minX, y: botY), tangent2End: CGPoint(x: minX, y: botY + botR), radius: botR)
            fill.addLine(to: CGPoint(x: minX, y: topY - earR))
            fill.addQuadCurve(to: CGPoint(x: minX - earR, y: topY), control: CGPoint(x: minX, y: topY))
            fill.closeSubpath()

            let border = CGMutablePath()
            border.move(to: CGPoint(x: maxX + earR, y: topY))
            border.addQuadCurve(to: CGPoint(x: maxX, y: topY - earR), control: CGPoint(x: maxX, y: topY))
            border.addLine(to: CGPoint(x: maxX, y: botY + botR))
            border.addArc(tangent1End: CGPoint(x: maxX, y: botY), tangent2End: CGPoint(x: maxX - botR, y: botY), radius: botR)
            border.addLine(to: CGPoint(x: minX + botR, y: botY))
            border.addArc(tangent1End: CGPoint(x: minX, y: botY), tangent2End: CGPoint(x: minX, y: botY + botR), radius: botR)
            border.addLine(to: CGPoint(x: minX, y: topY - earR))
            border.addQuadCurve(to: CGPoint(x: minX - earR, y: topY), control: CGPoint(x: minX, y: topY))
            return (fill, border)
        } else {
            let rect = CGRect(x: minX, y: botY, width: size.width, height: size.height)
            let p = CGPath(roundedRect: rect, cornerWidth: botR, cornerHeight: botR, transform: nil)
            return (p, p)
        }
    }

    func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let size = currentSize
        let earR = earRadius(for: progress, height: size.height)
        let botR = bottomRadius(for: progress, size: size)
        let centerX = bounds.width / 2
        let topY = bounds.height - topOffset

        let paths = buildPaths(centerX: centerX, topY: topY, size: size, earR: earR, botR: botR)

        shadowLayer.frame = bounds
        shadowLayer.path = paths.fill
        if metrics.hasNotch {
            shadowLayer.opacity = Float(lerp(0.01, 1.0, clamp(progress / 0.15, 0, 1)))
            let sp = clamp(progress - 1, 0, 1)
            shadowLayer.shadowOpacity = Float(lerp(0, 0.50, sp))
            shadowLayer.shadowRadius = lerp(0, 18, sp)
        } else {
            shadowLayer.opacity = Float(lerp(0.65, 1.0, clamp(progress / 0.4, 0, 1)))
            let sp = clamp(progress / 2, 0, 1)
            shadowLayer.shadowOpacity = Float(lerp(0.28, 0.48, sp))
            shadowLayer.shadowRadius = lerp(4, 16, sp)
        }

        contentContainer.frame = bounds
        maskLayer.frame = bounds
        maskLayer.path = paths.fill

        borderLayer.frame = bounds
        borderLayer.path = paths.border
        if metrics.hasNotch {
            borderLayer.opacity = Float(clamp((progress - 1) / 0.6, 0, 1))
        } else {
            borderLayer.opacity = 1
        }

        let pSize = peekSize
        let eSize = expandedSize

        peekLayer.frame = NSRect(x: centerX - pSize.width / 2, y: topY - pSize.height, width: pSize.width, height: pSize.height)
        expandedLayer.frame = NSRect(x: centerX - eSize.width / 2, y: topY - eSize.height, width: eSize.width, height: eSize.height)

        if suppressPeek {
            peekLayer.opacity = 0
            expandedLayer.opacity = Float(clamp((progress - 0.85) / 1.15, 0, 1))
        } else {
            peekLayer.opacity = progress <= 1
                ? Float(clamp((progress - 0.15) / 0.55, 0, 1))
                : Float(clamp(1 - (progress - 1) / 0.35, 0, 1))
            expandedLayer.opacity = Float(clamp((progress - 1.25) / 0.6, 0, 1))
        }

        let hitH = (!metrics.hasNotch && progress < 0.2) ? max(size.height, 18) : size.height
        currentHitRect = NSRect(x: centerX - size.width / 2 - earR, y: topY - hitH,
                                width: size.width + 2 * earR, height: hitH)

        CATransaction.commit()
    }

    func updateRefreshPulse() {
        peekLayer.removeAnimation(forKey: "refreshPulse")
        borderLayer.removeAnimation(forKey: "refreshPulse")
        guard isRefreshing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        if stage == .peek {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.45
            pulse.duration = 0.72
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            peekLayer.add(pulse, forKey: "refreshPulse")
        } else if stage == .expanded {
            let pulse = CABasicAnimation(keyPath: "strokeColor")
            pulse.fromValue = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14)
            pulse.toValue = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.48)
            pulse.duration = 0.75
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            borderLayer.add(pulse, forKey: "refreshPulse")
        }
    }

    // MARK: - Botões do Header

    private func headerButtonRects(in size: NSSize) -> (refresh: NSRect, menu: NSRect) {
        let headerH = expandedHeaderHeight
        let btnSize: CGFloat = 24
        let y = (headerH - btnSize) / 2
        let rightEdge = size.width - 13
        let menuRect = NSRect(x: rightEdge - btnSize, y: y, width: btnSize, height: btnSize)
        let refreshRect = NSRect(x: menuRect.minX - 6 - btnSize, y: y, width: btnSize, height: btnSize)
        return (refreshRect, menuRect)
    }

    private func buttonAt(viewPoint p: NSPoint) -> HeaderButton? {
        guard stage == .expanded else { return nil }
        let eSize = expandedSize
        let centerX = bounds.width / 2
        let topY = bounds.height - topOffset
        let lx = p.x - (centerX - eSize.width / 2)
        let ly = topY - p.y
        guard lx >= 0, lx <= eSize.width, ly >= 0, ly <= eSize.height else { return nil }
        let local = NSPoint(x: lx, y: ly)
        let rects = headerButtonRects(in: eSize)
        if rects.refresh.insetBy(dx: -2, dy: -2).contains(local) { return .refresh }
        if rects.menu.insetBy(dx: -2, dy: -2).contains(local) { return .menu }
        return nil
    }

    private func menuAnchorPoint() -> NSPoint {
        let eSize = expandedSize
        let centerX = bounds.width / 2
        let topY = bounds.height - topOffset
        let rects = headerButtonRects(in: eSize)
        let vx = (centerX - eSize.width / 2) + rects.menu.minX
        let vy = topY - rects.menu.maxY - 4
        return NSPoint(x: vx, y: vy)
    }

    // MARK: - Desenho

    private func drawSymbol(_ name: String, in rect: NSRect, pointSize: CGFloat, weight: NSFont.Weight = .semibold,
                            color: NSColor = .white, alpha: CGFloat = 1) {
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
            return
        }
        let target = NSSize(width: img.size.width, height: img.size.height)
        let scale = min(rect.width / max(1, target.width), rect.height / max(1, target.height))
        let w = target.width * scale
        let h = target.height * scale
        let drawRect = NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)

        let tinted = NSImage(size: target)
        tinted.lockFocus()
        color.withAlphaComponent(alpha).set()
        NSRect(origin: .zero, size: target).fill()
        img.draw(in: NSRect(origin: .zero, size: target), from: .zero, operation: .destinationIn, fraction: 1)
        tinted.unlockFocus()
        tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawServiceIcon(_ index: Int, in rect: NSRect, radius: CGFloat = 3.5, alpha: CGFloat = 1) {
        if let icon = providerIcons[index] {
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        } else {
            NSColor.white.withAlphaComponent(0.14 * alpha).setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            let initial = String(services[index].name.prefix(1)).uppercased()
            let textRect = NSRect(x: rect.minX, y: rect.midY - 5.5, width: rect.width, height: 11)
            drawText(initial, textRect, size: 9, weight: .semibold, alpha: 0.85 * alpha, align: .center)
        }
    }

    private func drawOverviewWings(size: NSSize) {
        let calmAlpha: CGFloat = (isCalm && !isRefreshing) ? 0.72 : 1.0
        let targetLowest = shownServices.compactMap(\.lowest).min()
        let hasError = shownServices.contains { $0.error != nil }
        let pctString = targetLowest.map { "\(Int(($0 * 100).rounded()))%" } ?? (hasError ? "!" : "…")
        let pctColor: NSColor = targetLowest.map { quotaColor($0) } ?? (hasError ? .init(srgbRed: 1, green: 0.42, blue: 0.4, alpha: 1) : .white)
        let pctAlpha: CGFloat = (targetLowest != nil ? calmAlpha : 0.65)

        let n = shown.count
        let barW: CGFloat = 4
        let barGap: CGFloat = 2.5
        let barH: CGFloat = metrics.hasNotch ? 14 : 12
        let barsWidth = CGFloat(max(1, n)) * (barW + barGap) - barGap

        if metrics.hasNotch {
            let wingW = (size.width - metrics.width) / 2
            let barY = (size.height - barH) / 2
            let barsStartX = (wingW - barsWidth) / 2
            for (i, s) in shownServices.enumerated() {
                let x = barsStartX + CGFloat(i) * (barW + barGap)
                let track = NSRect(x: x, y: barY, width: barW, height: barH)
                drawPill(track, .white.withAlphaComponent(0.22 * calmAlpha))
                guard let r = s.lowest else { continue }
                let h = max(3.5, barH * r)
                drawPill(NSRect(x: x, y: track.maxY - h, width: barW, height: h), quotaColor(r).withAlphaComponent(calmAlpha))
            }
            let rightWingX = size.width - wingW
            let textRect = NSRect(x: rightWingX + 2, y: (size.height - 14) / 2, width: wingW - 6, height: 14)
            drawText(pctString, textRect, size: 11, weight: .semibold, color: pctColor, alpha: pctAlpha, align: .center)
        } else {
            let barY = (size.height - barH) / 2
            let dividerX = size.width - 49
            let leftAreaW = dividerX - 10
            let barsStartX = 10 + max(0, (leftAreaW - barsWidth) / 2)
            for (i, s) in shownServices.enumerated() {
                let x = barsStartX + CGFloat(i) * (barW + barGap)
                let track = NSRect(x: x, y: barY, width: barW, height: barH)
                drawPill(track, .white.withAlphaComponent(0.22 * calmAlpha))
                guard let r = s.lowest else { continue }
                let h = max(3.5, barH * r)
                drawPill(NSRect(x: x, y: track.maxY - h, width: barW, height: h), quotaColor(r).withAlphaComponent(calmAlpha))
            }
            drawPill(NSRect(x: dividerX, y: (size.height - 10) / 2, width: 1, height: 10), .white.withAlphaComponent(0.14))
            let textRect = NSRect(x: dividerX + 4, y: (size.height - 14) / 2, width: size.width - dividerX - 12, height: 14)
            drawText(pctString, textRect, size: 11, weight: .semibold, color: pctColor, alpha: pctAlpha, align: .center)
        }
    }

    private func drawPeek() {
        let size = peekSize
        guard let idx = activeProviderIndex, services.indices.contains(idx) else {
            drawOverviewWings(size: size)
            return
        }

        let calmAlpha: CGFloat = (isCalm && !isRefreshing) ? 0.72 : 1.0
        let s = services[idx]
        let targetLowest = s.lowest
        let hasError = s.error != nil
        let pctString = targetLowest.map { "\(Int(($0 * 100).rounded()))%" } ?? (hasError ? "!" : "…")
        let pctColor: NSColor = targetLowest.map { quotaColor($0) } ?? (hasError ? .init(srgbRed: 1, green: 0.42, blue: 0.4, alpha: 1) : .white)
        let pctAlpha: CGFloat = (targetLowest != nil ? calmAlpha : 0.65)

        if metrics.hasNotch {
            let wingW = (size.width - metrics.width) / 2
            let iconSize: CGFloat = 17
            let iconRect = NSRect(x: (wingW - iconSize) / 2, y: (size.height - iconSize) / 2, width: iconSize, height: iconSize)
            if let icon = activeAppIcon {
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: calmAlpha, respectFlipped: true, hints: nil)
            } else {
                drawServiceIcon(idx, in: iconRect, radius: 4, alpha: calmAlpha)
            }
            let rightWingX = size.width - wingW
            let textRect = NSRect(x: rightWingX + 2, y: (size.height - 14) / 2, width: wingW - 6, height: 14)
            drawText(pctString, textRect, size: 11, weight: .semibold, color: pctColor, alpha: pctAlpha, align: .center)
        } else {
            let dividerX = size.width - 49
            let leftAreaW = dividerX - 10
            let iconSize: CGFloat = 15
            let iconRect = NSRect(x: 10 + max(0, (leftAreaW - iconSize) / 2), y: (size.height - iconSize) / 2, width: iconSize, height: iconSize)
            if let icon = activeAppIcon {
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: calmAlpha, respectFlipped: true, hints: nil)
            } else {
                drawServiceIcon(idx, in: iconRect, radius: 3.5, alpha: calmAlpha)
            }
            drawPill(NSRect(x: dividerX, y: (size.height - 10) / 2, width: 1, height: 10), .white.withAlphaComponent(0.14))
            let textRect = NSRect(x: dividerX + 4, y: (size.height - 14) / 2, width: size.width - dividerX - 12, height: 14)
            drawText(pctString, textRect, size: 11, weight: .semibold, color: pctColor, alpha: pctAlpha, align: .center)
        }
    }

    private func drawExpanded() {
        let size = expandedSize
        let headerH = expandedHeaderHeight

        let symRect = NSRect(x: 15, y: (headerH - 15) / 2, width: 15, height: 15)
        drawSymbol("fuelpump.fill", in: symRect, pointSize: 12, weight: .semibold,
                   color: .init(srgbRed: 0.36, green: 0.84, blue: 0.55, alpha: 1))
        drawText("Fuel", NSRect(x: 34, y: (headerH - 16) / 2, width: 100, height: 16), size: 13, weight: .semibold)

        let btns = headerButtonRects(in: size)
        for (btn, rect, symbol) in [(HeaderButton.refresh, btns.refresh, "arrow.clockwise"), (HeaderButton.menu, btns.menu, "ellipsis")] {
            let bgAlpha: CGFloat = (hoveredButton == btn) ? 0.16 : 0.08
            NSColor.white.withAlphaComponent(bgAlpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
            let symAlpha: CGFloat = (btn == .refresh && isRefreshing) ? 0.45 : 0.88
            drawSymbol(symbol, in: rect.insetBy(dx: 5.5, dy: 5.5), pointSize: 11, weight: .semibold, alpha: symAlpha)
        }

        let gridTop = headerH + 6
        let layout = expandedGridLayout(width: size.width)
        var hasAnyPace = false

        for placement in layout.placements {
            let i = placement.index
            let s = services[i]
            let cardRect = placement.rect.offsetBy(dx: 0, dy: gridTop)

            let isActive = (activeProviderIndex == i)
            let path = NSBezierPath(roundedRect: cardRect, xRadius: 12, yRadius: 12)
            NSColor.white.withAlphaComponent(isActive ? 0.10 : 0.07).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(isActive ? 0.24 : 0.06).setStroke()
            path.lineWidth = isActive ? 0.75 : 0.5
            path.stroke()

            let padX: CGFloat = 12
            let innerW = cardRect.width - 2 * padX
            let headY = cardRect.minY + 10
            var titleX = cardRect.minX + padX
            if providerIcons[i] != nil {
                drawServiceIcon(i, in: NSRect(x: titleX, y: headY, width: 16, height: 16), radius: 3.5)
                titleX += 22
            }
            if let low = s.lowest {
                let pct = "\(Int((low * 100).rounded()))%"
                drawText(pct, NSRect(x: cardRect.maxX - padX - 42, y: headY + 0.5, width: 42, height: 15),
                         size: 11.5, weight: .semibold, color: quotaColor(low), align: .right)
                drawText(s.name, NSRect(x: titleX, y: headY, width: max(20, cardRect.maxX - padX - 46 - titleX), height: 16),
                         size: 12.5, weight: .semibold)
            } else {
                drawText(s.name, NSRect(x: titleX, y: headY, width: max(20, cardRect.maxX - padX - titleX), height: 16),
                         size: 12.5, weight: .semibold)
            }

            var y = headY + 26
            if s.quotas.isEmpty {
                drawText(s.error ?? loc("Checking…", "Consultando…"), NSRect(x: cardRect.minX + padX, y: y, width: innerW, height: 16),
                         size: 11.5, alpha: 0.65)
            }
            for q in s.quotas {
                let labelW: CGFloat = q.reset != nil ? max(40, innerW - 96) : max(40, innerW - 40)
                drawText(q.label, NSRect(x: cardRect.minX + padX, y: y, width: labelW, height: 15),
                         size: 11.5, alpha: 0.85)
                if let d = q.reset {
                    drawText("↻ \(until(d))", NSRect(x: cardRect.minX + padX + innerW - 94, y: y + 0.5, width: 54, height: 14),
                             size: 10.5, alpha: 0.58, align: .right)
                }
                drawText("\(Int((q.remaining * 100).rounded()))%",
                         NSRect(x: cardRect.minX + padX + innerW - 38, y: y, width: 38, height: 15),
                         size: 11.5, weight: .semibold, align: .right)

                let track = NSRect(x: cardRect.minX + padX, y: y + 17.5, width: innerW, height: 4)
                drawPill(track, .white.withAlphaComponent(0.15))
                if q.remaining > 0 {
                    drawPill(NSRect(x: track.minX, y: track.minY, width: max(4, innerW * q.remaining), height: 4),
                             quotaColor(q.remaining))
                }
                if let reset = q.reset, let window = q.window, window > 0 {
                    hasAnyPace = true
                    let pace = reset.timeIntervalSinceNow / window
                    if pace > 0.02 && pace < 0.98 {
                        let tick = NSRect(x: track.minX + innerW * pace - 0.75, y: track.minY - 2, width: 1.5, height: 8)
                        drawPill(tick, .white.withAlphaComponent(0.78))
                    }
                }
                y += 31
            }
        }

        let footerY = size.height - 20
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let footerLeft = isRefreshing
            ? loc("% left · updating…", "% restante · atualizando…")
            : loc("% left", "% restante") + (updated.map { loc(" · updated \(f.string(from: $0))", " · atualizado \(f.string(from: $0))") } ?? "")
        drawText(footerLeft, NSRect(x: 15, y: footerY, width: size.width - 90, height: 14), size: 10.5, alpha: 0.52)
        if hasAnyPace {
            drawText(loc("│ pace", "│ ritmo"), NSRect(x: size.width - 75, y: footerY, width: 60, height: 14), size: 10.5, alpha: 0.45, align: .right)
        }
    }

    // MARK: - Hit Testing & Mouse

    func isMouseNearBox(in panelFrame: NSRect) -> Bool {
        let screenRect = currentHitRect.offsetBy(dx: panelFrame.minX, dy: panelFrame.minY).insetBy(dx: -2, dy: -2)
        return screenRect.contains(NSEvent.mouseLocation)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview != nil ? convert(point, from: superview) : point
        return currentHitRect.contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    private func setHoveredButton(_ btn: HeaderButton?) {
        guard hoveredButton != btn else { return }
        hoveredButton = btn
        expandedLayer.setNeedsDisplay()
    }

    override func mouseEntered(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let inside = currentHitRect.contains(p)
        mouseInsideHitRect = inside
        setHoveredButton(buttonAt(viewPoint: p))
        if inside { onEnter() }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let inside = currentHitRect.contains(p)
        setHoveredButton(buttonAt(viewPoint: p))
        if inside && !mouseInsideHitRect {
            mouseInsideHitRect = true
            onEnter()
        } else if !inside && mouseInsideHitRect {
            mouseInsideHitRect = false
            onExit()
        }
    }

    override func mouseExited(with event: NSEvent) {
        mouseInsideHitRect = false
        setHoveredButton(nil)
        onExit()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pressedButton = buttonAt(viewPoint: p)
        if pressedButton == nil {
            onMouseDown()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if pressedButton == nil {
            onMouseDragged()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let released = buttonAt(viewPoint: p)
        defer { pressedButton = nil }
        if let pressed = pressedButton {
            if pressed == released {
                switch pressed {
                case .refresh: onRefresh()
                case .menu: onMenuButton(menuAnchorPoint())
                }
            }
            return
        }
        onMouseUp()
    }

    // MARK: - Acessibilidade

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? {
        shownServices.map { s in
            s.name + ": " + (s.quotas.isEmpty ? (s.error ?? loc("checking", "consultando"))
                : s.quotas.map { "\($0.label) \(Int(($0.remaining * 100).rounded()))% " + loc("left", "restante") + ($0.reset.map { loc(", resets in \(until($0))", ", renova em \(until($0))") } ?? "") }.joined(separator: ", "))
        }.joined(separator: ". ")
    }
}
