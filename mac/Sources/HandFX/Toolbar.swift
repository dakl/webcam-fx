import AppKit
import PixelGrid

/// The controls under the picture: frame or portal mode, effect (with pixel art and ascii settings), black outside, hand gestures, help, removing a drawn
/// frame, and the status (fps, hands, camera). `refresh()` shows changes made by pinches and keys too.
final class Toolbar: NSView {
    private let mode = NSSegmentedControl(labels: ["Frame", "Portal"], trackingMode: .selectOne, target: nil, action: nil)
    private let jump = NSButton(title: JumpButton.idle.title, target: nil, action: nil)  // portal mode only
    private let effectLabel = NSTextField(labelWithString: "Effect")
    private let effect = NSPopUpButton()
    private let palette = NSPopUpButton()  // pixel art only
    private let blocks = NSPopUpButton()  // pixel art only
    private let characters = NSPopUpButton()  // ascii only
    private let colour = NSPopUpButton()  // ascii only
    private let columns = NSPopUpButton()  // ascii only
    private let black = NSButton(checkboxWithTitle: "Black outside", target: nil, action: nil)
    private let gestures = NSButton(checkboxWithTitle: "Hand gestures", target: nil, action: nil)
    private let help = NSButton(checkboxWithTitle: "Help", target: nil, action: nil)
    private let lock = NSButton(checkboxWithTitle: "Lock frame", target: nil, action: nil)
    private let removeFrame = NSButton(title: "Remove frame", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let tip = NSTextField(labelWithString: "")
    private let camera: Camera
    private let frameView: FrameView

    init(camera: Camera, frameView: FrameView) {
        self.camera = camera
        self.frameView = frameView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        effect.addItems(withTitles: effects.all.map(\.name))
        palette.addItems(withTitles: Palette.all.map(\.name))
        blocks.addItems(withTitles: PixelArt.blockChoices.map { "\($0) blocks" })
        characters.addItems(withTitles: AsciiArt.characterSets.map(\.name))
        colour.addItems(withTitles: AsciiArt.Colour.allCases.map(\.rawValue))
        columns.addItems(withTitles: AsciiArt.columnChoices.map { "\($0) columns" })
        for (control, action) in [
            (mode as NSControl, #selector(pickMode)), (jump, #selector(pressJump)), (effect, #selector(pickEffect)),
            (palette, #selector(pickPalette)),
            (blocks, #selector(pickBlocks)), (characters, #selector(pickCharacters)),
            (colour, #selector(pickColour)), (columns, #selector(pickColumns)), (black, #selector(setBlack)),
            (gestures, #selector(setGestures)), (help, #selector(setHelp)),
            (lock, #selector(setLock)), (removeFrame, #selector(remove)),
        ] {
            control.target = self
            control.action = action
            control.refusesFirstResponder = true  // keys keep going to the picture
        }
        tip.stringValue = "Drag in the picture to draw a frame"
        status.alignment = .right
        status.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        for label in [tip, status] {
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [
            mode, jump, effectLabel, effect, palette, blocks, characters, colour, columns, black, gestures, help,
            lock, removeFrame, tip, spacer, status,
        ])
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Show the current settings. Called many times a second, so it changes only what differs.
    func refresh() {
        let c = camera.controls
        let modeIndex = c.portalMode ? 1 : 0
        if mode.selectedSegment != modeIndex { mode.selectedSegment = modeIndex }
        // The frame's controls mean nothing in portal mode.
        for view in [effectLabel, effect, black, lock, removeFrame, tip] as [NSView] where view.isHidden != c.portalMode {
            view.isHidden = c.portalMode
        }
        if jump.isHidden == c.portalMode { jump.isHidden = !c.portalMode }
        if jump.title != c.jumpPhase.title { jump.title = c.jumpPhase.title }
        if jump.isEnabled == (c.jumpPhase == .returning) { jump.isEnabled = c.jumpPhase != .returning }
        if effect.indexOfSelectedItem != c.selected { effect.selectItem(at: c.selected) }
        let pixelArtOn = !c.portalMode && effects.all[c.selected].name == "pixel art"
        for popup in [palette, blocks] where popup.isHidden == pixelArtOn { popup.isHidden = !pixelArtOn }
        if palette.indexOfSelectedItem != c.palette { palette.selectItem(at: c.palette) }
        let blockIndex = PixelArt.blockChoices.firstIndex(of: c.blocksAcross) ?? 0
        if blocks.indexOfSelectedItem != blockIndex { blocks.selectItem(at: blockIndex) }
        let asciiOn = !c.portalMode && effects.all[c.selected].name == "ascii"
        for popup in [characters, colour, columns] where popup.isHidden == asciiOn { popup.isHidden = !asciiOn }
        if characters.indexOfSelectedItem != c.asciiCharacters { characters.selectItem(at: c.asciiCharacters) }
        if colour.indexOfSelectedItem != c.asciiColour { colour.selectItem(at: c.asciiColour) }
        let columnIndex = AsciiArt.columnChoices.firstIndex(of: c.asciiColumns) ?? 0
        if columns.indexOfSelectedItem != columnIndex { columns.selectItem(at: columnIndex) }
        for (box, on) in [(black, c.blackOutside), (gestures, c.gesturesOn), (help, c.showHelp)] {
            let state: NSControl.StateValue = on ? .on : .off
            if box.state != state { box.state = state }
        }
        if let text = frameView.scene?.status, status.stringValue != text { status.stringValue = text }
        let hasFrame = frameView.drawnBox != nil
        let canRemove = hasFrame && !frameView.frameLocked
        if removeFrame.isEnabled != canRemove { removeFrame.isEnabled = canRemove }
        let canLock = hasFrame || frameView.frameLocked
        if lock.isEnabled != canLock { lock.isEnabled = canLock }
        let locked: NSControl.StateValue = frameView.frameLocked ? .on : .off
        if lock.state != locked { lock.state = locked }
    }

    @objc private func pickMode() { camera.setPortalMode(mode.selectedSegment == 1) }
    @objc private func pressJump() { camera.pressJump() }
    @objc private func pickEffect() { camera.select(effect.indexOfSelectedItem) }
    @objc private func pickPalette() { camera.setPalette(palette.indexOfSelectedItem) }
    @objc private func pickBlocks() { camera.setBlocksAcross(PixelArt.blockChoices[blocks.indexOfSelectedItem]) }
    @objc private func pickCharacters() { camera.setAsciiCharacters(characters.indexOfSelectedItem) }
    @objc private func pickColour() { camera.setAsciiColour(colour.indexOfSelectedItem) }
    @objc private func pickColumns() { camera.setAsciiColumns(AsciiArt.columnChoices[columns.indexOfSelectedItem]) }
    @objc private func setBlack() { camera.setBlackOutside(black.state == .on) }
    @objc private func setGestures() { camera.setGestures(gestures.state == .on) }
    @objc private func setHelp() { camera.setShowHelp(help.state == .on) }
    @objc private func remove() { frameView.drawnBox = nil }
    @objc private func setLock() { frameView.frameLocked = lock.state == .on }
}
