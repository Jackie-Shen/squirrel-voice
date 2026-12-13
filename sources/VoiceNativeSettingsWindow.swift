//
//  VoiceNativeSettingsWindow.swift
//  Squirrel (SquirrelVoice fork)
//
//  设置界面，仿 macOS「系统设置」：
//  - 左侧边栏：彩色图标 + 页面名（语音输入 / LLM 清洗 / 说话人过滤 / 输入法）
//  - 右侧详情：大图标头部卡片 + 分组圆角卡片（行内左标题、右控件）+ 灰色脚注
//  - 底部固定：状态栏 + 保存按钮
//
//  配置存储：UserDefaults（voice_native.*）+ ~/.squirrelvoice/credentials.yaml（API key，600）
//  + ~/Library/Rime/*.custom.yaml（输入法精简补丁，见 VoiceNativeRimeTweaks）。
//  纯程序化 Auto Layout，不依赖 xib/storyboard。
//

import AppKit
import AVFoundation

private final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// 窗口内容背景（跟随深浅色外观；离屏渲染时系统不替我们画窗口底色，必须自己填）。
private final class BackgroundView: NSView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
  }
}

/// 圆角卡片背景（跟随深浅色外观）。
private final class CardView: NSView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.cornerRadius = 10
    layer?.borderWidth = 0.5
    layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    layer?.borderColor = NSColor.separatorColor.cgColor
  }
}

final class VoiceNativeSettingsWindow: NSWindow, NSWindowDelegate {
  // 语音输入
  private var voiceEnabledSwitch: NSSwitch!
  private var hotkeyField: NSTextField!
  private var micPopup: NSPopUpButton!

  // LLM
  private var llmEnabledSwitch: NSSwitch!
  private var llmBaseUrlField: NSTextField!
  private var llmModelField: NSTextField!
  private var llmKeyField: NSSecureTextField!
  private var llmExtraParamsView: NSTextView!
  private var llmPromptView: NSTextView!
  private var llmTestButton: NSButton!
  private var llmStatusLabel: NSTextField!

  // 说话人过滤
  private var speakerEnabledSwitch: NSSwitch!
  private var speakerStatusLabel: NSTextField!
  private var registerButton: NSButton!

  // 输入法精简
  private var singleSchemaSwitch: NSSwitch!
  private var disableSwitcherSwitch: NSSwitch!
  private var lockSimplifiedSwitch: NSSwitch!
  private var disablePunctToggleSwitch: NSSwitch!
  private var disableShiftSwitch: NSSwitch!
  private var disableDeployHotkeySwitch: NSSwitch!
  private var hideHantSwitch: NSSwitch!

  // 通用
  private var statusLabel: NSTextField!

  // MARK: - 页面结构

  private struct SidebarEntry {
    let title: String
    let symbol: String
    let color: NSColor
  }
  private let sidebarEntries: [SidebarEntry] = [
    SidebarEntry(title: "语音输入", symbol: "mic.fill", color: .systemBlue),
    SidebarEntry(title: "LLM 清洗", symbol: "sparkles", color: .systemPurple),
    SidebarEntry(title: "说话人过滤", symbol: "person.wave.2.fill", color: .systemOrange),
    SidebarEntry(title: "输入法", symbol: "keyboard", color: .systemGray),
  ]
  private var panes: [NSView] = []
  private var paneContainer: NSView!
  private var sidebarTable: NSTableView!

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false
    )
    title = "SquirrelVoice 设置"
    isReleasedWhenClosed = false
    contentMinSize = NSSize(width: 720, height: 520)
    delegate = self
    installEditMenu()
    buildUI()
    center()
    reload()
  }

  /// 输入法进程平时没有主菜单，⌘C/⌘V/⌘X/⌘A 这些 key equivalent 无处解析，
  /// 文本框里就复制粘贴不了。打开设置窗口时装一个只含「编辑」菜单的最小
  /// 主菜单，动作沿响应链走到字段编辑器。
  private func installEditMenu() {
    guard NSApp.mainMenu == nil else { return }
    let mainMenu = NSMenu()
    let editItem = NSMenuItem()
    mainMenu.addItem(editItem)
    let editMenu = NSMenu(title: "编辑")
    editItem.submenu = editMenu
    editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
    editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    NSApp.mainMenu = mainMenu
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

  /// 声纹注册是否正在进行（防止重复点击 + 关窗重开时正确恢复按钮态）。
  private var isRegistering = false
  /// 是否正在录声纹（点「注册声纹」后进入录音态，按钮变「停止录音」）。
  private var isRecordingVoiceprint = false
  /// 声纹录音器（手动开始/停止，不限时长）。
  private let voiceprintRecorder = VoiceprintRecorder()

  override func makeKeyAndOrderFront(_ sender: Any?) {
    super.makeKeyAndOrderFront(sender)
    reload()
    // 窗口是单例复用：若上次注册已结束（成功/失败/异常），确保按钮恢复可点，
    // 避免"关窗重开后按钮仍灰着点不了"。注册进行中则保持禁用。
    if !isRegistering { registerButton.isEnabled = true }
  }

  func windowWillClose(_ notification: Notification) {
    // 关窗时若正在录声纹，停止录音释放麦克风，并复位按钮态（避免重开窗口卡在「停止录音」）。
    if isRecordingVoiceprint {
      isRecordingVoiceprint = false
      voiceprintRecorder.onTick = nil
      _ = voiceprintRecorder.stop()
      registerButton.title = "注册声纹"
      registerButton.isEnabled = true
    }
    if NSApp.activationPolicy() == .regular {
      NSApp.setActivationPolicy(.accessory)
    }
  }

  // MARK: - UI 构建

  private func buildUI() {
    panes = [buildVoicePane(), buildLLMPane(), buildSpeakerPane(), buildInputMethodPane()]

    // ── 详情区：页面容器 + 底部保存栏 ──
    paneContainer = NSView()
    paneContainer.translatesAutoresizingMaskIntoConstraints = false

    statusLabel = NSTextField(labelWithString: "")
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.font = .systemFont(ofSize: 12)
    statusLabel.lineBreakMode = .byTruncatingTail
    statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let saveButton = NSButton(title: "保存", target: self, action: #selector(saveTapped))
    saveButton.bezelStyle = .rounded
    saveButton.keyEquivalent = "\r"
    saveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
    saveButton.setContentHuggingPriority(.required, for: .horizontal)
    let sep = NSBox()
    sep.boxType = .separator
    sep.translatesAutoresizingMaskIntoConstraints = false
    let footer = NSStackView(views: [statusLabel, saveButton])
    footer.orientation = .horizontal
    footer.spacing = 12
    footer.distribution = .fill
    footer.edgeInsets = NSEdgeInsets(top: 8, left: 20, bottom: 10, right: 20)
    footer.translatesAutoresizingMaskIntoConstraints = false

    let detail = BackgroundView()
    detail.addSubview(paneContainer)
    detail.addSubview(sep)
    detail.addSubview(footer)
    NSLayoutConstraint.activate([
      paneContainer.topAnchor.constraint(equalTo: detail.topAnchor),
      paneContainer.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
      paneContainer.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
      paneContainer.bottomAnchor.constraint(equalTo: sep.topAnchor),
      sep.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
      sep.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
      sep.bottomAnchor.constraint(equalTo: footer.topAnchor),
      footer.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
      footer.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
      footer.bottomAnchor.constraint(equalTo: detail.bottomAnchor),
    ])

    // ── 侧边栏 ──
    sidebarTable = NSTableView()
    sidebarTable.headerView = nil
    sidebarTable.style = .sourceList
    sidebarTable.selectionHighlightStyle = .sourceList
    sidebarTable.rowSizeStyle = .custom
    sidebarTable.rowHeight = 32
    sidebarTable.intercellSpacing = NSSize(width: 0, height: 2)
    sidebarTable.dataSource = self
    sidebarTable.delegate = self
    let column = NSTableColumn(identifier: .init("sidebar"))
    sidebarTable.addTableColumn(column)
    let sidebarScroll = NSScrollView()
    sidebarScroll.documentView = sidebarTable
    sidebarScroll.hasVerticalScroller = true
    sidebarScroll.autohidesScrollers = true
    sidebarScroll.drawsBackground = false

    // ── 分栏 ──
    let sidebarItem = NSSplitViewItem(sidebarWithViewController: NSViewController())
    sidebarItem.viewController.view = sidebarScroll
    sidebarItem.minimumThickness = 190
    sidebarItem.maximumThickness = 230
    sidebarItem.canCollapse = false
    let detailItem = NSSplitViewItem(viewController: NSViewController())
    detailItem.viewController.view = detail
    detailItem.minimumThickness = 500
    let splitVC = NSSplitViewController()
    splitVC.addSplitViewItem(sidebarItem)
    splitVC.addSplitViewItem(detailItem)
    contentViewController = splitVC

    // 工具栏（unified 样式，标题压进工具栏区，接近系统设置）
    let toolbar = NSToolbar()
    toolbar.showsBaselineSeparator = false
    self.toolbar = toolbar
    toolbarStyle = .unified

    sidebarTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    selectPane(0)
  }

  /// 切换详情页：paneContainer 一次只装一个滚动页面。
  private func selectPane(_ index: Int) {
    guard index >= 0, index < panes.count else { return }
    paneContainer.subviews.forEach { $0.removeFromSuperview() }
    let pane = panes[index]
    pane.translatesAutoresizingMaskIntoConstraints = false
    paneContainer.addSubview(pane)
    NSLayoutConstraint.activate([
      pane.topAnchor.constraint(equalTo: paneContainer.topAnchor),
      pane.leadingAnchor.constraint(equalTo: paneContainer.leadingAnchor),
      pane.trailingAnchor.constraint(equalTo: paneContainer.trailingAnchor),
      pane.bottomAnchor.constraint(equalTo: paneContainer.bottomAnchor),
    ])
  }

}

// MARK: - 各页面内容

extension VoiceNativeSettingsWindow {

  private func buildVoicePane() -> NSView {
    voiceEnabledSwitch = NSSwitch()
    voiceEnabledSwitch.controlSize = .small
    hotkeyField = makeTextField(placeholder: "option+`")
    micPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    micPopup.target = self
    micPopup.action = #selector(micChangedTapped)
    let micWidth = NSLayoutConstraint(item: micPopup, attribute: .width, relatedBy: .equal,
                                      toItem: nil, attribute: .notAnAttribute, multiplier: 1, constant: 240)
    micWidth.isActive = true
    let refresh = NSButton(title: "刷新", target: self, action: #selector(refreshMicsTapped))
    refresh.bezelStyle = .rounded
    refresh.controlSize = .small
    let micControls = NSStackView(views: [refresh, micPopup])
    micControls.orientation = .horizontal
    micControls.spacing = 8

    return makePane(headerCard: makeHeaderCard(
      symbol: "mic.fill", color: .systemBlue, title: "语音输入",
      desc: "按热键开始录音、再按结束，转写文本显示在候选窗。Enter / 空格 / 数字 1 提交，Esc 丢弃。"), groups: [
      makeGroup(rows: [
        makeControlRow("启用语音输入", subtitle: "关闭后不再拦截热键，按键全部交给拼音输入", control: voiceEnabledSwitch),
        makeControlRow("快捷键", control: hotkeyField),
      ], footer: "按一次开始录音，再按一次结束。格式：修饰键+按键，如 option+`、ctrl+space、cmd+shift+f9。cmd+` 被系统「切换窗口」占用，勿用。"),
      makeGroup(header: "麦克风", rows: [
        makeControlRow("输入设备", control: micControls),
      ], footer: "选择后立即生效。默认跟随「系统设置 → 声音 → 输入」；指定设备拔掉后自动回落系统默认。"),
    ])
  }

  private func buildLLMPane() -> NSView {
    llmEnabledSwitch = NSSwitch()
    llmEnabledSwitch.controlSize = .small
    llmBaseUrlField = makeTextField(placeholder: "https://api.openai.com/v1")
    llmModelField = makeTextField(placeholder: "gpt-4o-mini / deepseek-chat / qwen-plus")
    llmKeyField = NSSecureTextField()
    llmKeyField.placeholderString = "未设置（sk-...）"
    llmKeyField.widthAnchor.constraint(equalToConstant: 240).isActive = true
    llmTestButton = NSButton(title: "测试连通性", target: self, action: #selector(testLlmTapped))
    llmTestButton.bezelStyle = .rounded
    llmTestButton.controlSize = .small
    llmStatusLabel = makeHint("尚未测试")

    let (extraScroll, extraView) = makeTextEditor(height: 64, monospaced: true)
    llmExtraParamsView = extraView
    let (promptScroll, promptView) = makeTextEditor(height: 200, monospaced: false)
    llmPromptView = promptView
    let resetPrompt = NSButton(title: "恢复默认", target: self, action: #selector(resetPromptTapped))
    resetPrompt.bezelStyle = .rounded
    resetPrompt.controlSize = .small

    return makePane(headerCard: makeHeaderCard(
      symbol: "sparkles", color: .systemPurple, title: "LLM 清洗",
      desc: "松手定稿后调用云端模型，去口水词、补标点、修正术语；任何失败都自动回退原文，不会丢字。"), groups: [
      makeGroup(rows: [
        makeControlRow("启用 LLM 清洗", control: llmEnabledSwitch),
      ]),
      makeGroup(header: "API", rows: [
        makeControlRow("API 端点", control: llmBaseUrlField),
        makeControlRow("模型名", control: llmModelField),
        makeControlRow("API Key", control: llmKeyField),
        makeControlRow("连通性", control: llmTestButton, subtitleLabel: llmStatusLabel),
      ], footer: "OpenAI 兼容接口，端点为 base_url（不带末尾 /chat/completions）。API Key 保存在 ~/.squirrelvoice/credentials.yaml（权限 600），留空表示保持不变。"),
      makeGroup(header: "高级", rows: [
        makeEditorRow("额外参数", editor: extraScroll),
        makeEditorRow("清洗提示词", editor: promptScroll, trailingButton: resetPrompt),
      ], footer: "额外参数为 JSON 对象，合并进请求体（model / messages / stream 除外），例如 {\"enable_thinking\":false}；留空不附加。提示词是 LLM 的 system prompt，改坏了点「恢复默认」。"),
    ])
  }

  private func buildSpeakerPane() -> NSView {
    speakerEnabledSwitch = NSSwitch()
    speakerEnabledSwitch.controlSize = .small
    speakerStatusLabel = makeHint("…")
    registerButton = NSButton(title: "注册声纹", target: self, action: #selector(registerTapped))
    registerButton.bezelStyle = .rounded
    registerButton.controlSize = .small
    let clear = NSButton(title: "清除声纹", target: self, action: #selector(clearSpeakerTapped))
    clear.bezelStyle = .rounded
    clear.controlSize = .small
    let buttons = NSStackView(views: [clear, registerButton])
    buttons.orientation = .horizontal
    buttons.spacing = 8

    return makePane(headerCard: makeHeaderCard(
      symbol: "person.wave.2.fill", color: .systemOrange, title: "说话人过滤",
      desc: "松手后在本地离线分析录音（FluidAudio 声纹匹配），只保留你本人的语音，过滤旁人插话。"), groups: [
      makeGroup(rows: [
        makeControlRow("启用说话人过滤", control: speakerEnabledSwitch),
      ], footer: "需要先注册声纹才能生效。"),
      makeGroup(header: "声纹", rows: [
        makeControlRow("声纹", control: buttons, subtitleLabel: speakerStatusLabel),
      ], footer: "点「注册声纹」开始录音，说完点「停止录音」。不限时长，建议录 10 秒以上，越长越准。"),
    ])
  }

  private func buildInputMethodPane() -> NSView {
    singleSchemaSwitch = NSSwitch()
    disableSwitcherSwitch = NSSwitch()
    lockSimplifiedSwitch = NSSwitch()
    disablePunctToggleSwitch = NSSwitch()
    disableShiftSwitch = NSSwitch()
    disableDeployHotkeySwitch = NSSwitch()
    hideHantSwitch = NSSwitch()
    for sw in [singleSchemaSwitch, disableSwitcherSwitch, lockSimplifiedSwitch,
               disablePunctToggleSwitch, disableShiftSwitch, disableDeployHotkeySwitch, hideHantSwitch] {
      sw!.controlSize = .small
    }

    return makePane(headerCard: makeHeaderCard(
      symbol: "keyboard", color: .systemGray, title: "输入法",
      desc: "关掉用不到的功能，避免误触快捷键切走。方案和快捷键改动在保存后写入 Rime 补丁并自动重新部署。"), groups: [
      makeGroup(header: "输入方案", rows: [
        makeControlRow("只保留「雾凇拼音」", subtitle: "方案列表只留简体全拼，隐藏双拼 / 九键等其他方案", control: singleSchemaSwitch),
        makeControlRow("禁用方案选单快捷键", subtitle: "屏蔽 F4、Ctrl+`、Ctrl+Shift+`，不再误触弹出方案菜单", control: disableSwitcherSwitch),
      ]),
      makeGroup(header: "快捷键", rows: [
        makeControlRow("锁定简体", subtitle: "屏蔽 Ctrl+Shift+4 简繁切换，新输入会话总是恢复简体", control: lockSimplifiedSwitch),
        makeControlRow("禁用中英标点切换", subtitle: "屏蔽 Ctrl+Shift+3", control: disablePunctToggleSwitch),
        makeControlRow("禁用 Shift 切换中英", subtitle: "左 Shift 不再切到英文模式（Caps Lock 仍可切换）", control: disableShiftSwitch),
        makeControlRow("禁用「重新部署」快捷键", subtitle: "屏蔽 Ctrl+Option+`（紧挨语音热键，误触会重新部署）；重新切换一次输入法后生效", control: disableDeployHotkeySwitch),
      ]),
      makeGroup(header: "系统", rows: [
        makeControlRow("隐藏「鼠须管 · 繁体」", subtitle: "从系统输入法列表移除繁体模式，切换输入法时不会切到它", control: hideHantSwitch),
      ], footer: "写入 ~/Library/Rime/default.custom.yaml 和 rime_ice.custom.yaml。如果这两个文件是你手写的，不会被覆盖。"),
    ])
  }

}

// MARK: - 布局辅助

extension VoiceNativeSettingsWindow {

  /// 一页：大图标头部卡片 + 纵向分组列表，可滚动。
  private func makePane(headerCard: NSView, groups: [NSView]) -> NSView {
    let stack = NSStackView(views: [headerCard] + groups)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 18
    stack.translatesAutoresizingMaskIntoConstraints = false
    let doc = FlippedView()
    doc.translatesAutoresizingMaskIntoConstraints = false
    doc.addSubview(stack)
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.documentView = doc
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 20),
      stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -24),
      stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -20),
      doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
      doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
    ])
    for view in [headerCard] + groups {
      view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    return scroll
  }

  /// 页面顶部：大彩色图标 + 粗体标题 + 灰色描述（系统设置风格头部卡片）。
  private func makeHeaderCard(symbol: String, color: NSColor, title: String, desc: String) -> NSView {
    let iconView = NSImageView(image: makeTileImage(symbol: symbol, color: color, size: 40, radius: 10, pointSize: 20))
    iconView.widthAnchor.constraint(equalToConstant: 40).isActive = true
    iconView.heightAnchor.constraint(equalToConstant: 40).isActive = true

    let titleLabel = NSTextField(labelWithString: title)
    titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
    let descLabel = makeHint(desc)
    descLabel.font = .systemFont(ofSize: 12)
    let texts = NSStackView(views: [titleLabel, descLabel])
    texts.orientation = .vertical
    texts.alignment = .leading
    texts.spacing = 4

    let row = NSStackView(views: [iconView, texts])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 14
    row.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
    row.translatesAutoresizingMaskIntoConstraints = false

    let card = CardView()
    card.addSubview(row)
    NSLayoutConstraint.activate([
      row.topAnchor.constraint(equalTo: card.topAnchor),
      row.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: card.trailingAnchor),
      row.bottomAnchor.constraint(equalTo: card.bottomAnchor),
    ])
    return card
  }

  /// 分组：可选小标题 + 圆角卡片 + 可选灰色脚注（系统设置 inset-grouped 结构）。
  private func makeGroup(header: String? = nil, rows: [NSView], footer: String? = nil) -> NSView {
    var views: [NSView] = []
    if let header {
      let headerLabel = NSTextField(labelWithString: header)
      headerLabel.font = .systemFont(ofSize: 12, weight: .semibold)
      headerLabel.textColor = .secondaryLabelColor
      views.append(headerLabel)
    }

    let inner = NSStackView()
    inner.orientation = .vertical
    inner.alignment = .leading
    inner.spacing = 0
    inner.translatesAutoresizingMaskIntoConstraints = false
    for (i, row) in rows.enumerated() {
      if i > 0 {
        // 细分隔线，左侧缩进与行内容对齐
        let sepContainer = NSView()
        let sep = NSBox()
        sep.boxType = .separator
        sep.translatesAutoresizingMaskIntoConstraints = false
        sepContainer.addSubview(sep)
        sepContainer.heightAnchor.constraint(equalToConstant: 1).isActive = true
        NSLayoutConstraint.activate([
          sep.leadingAnchor.constraint(equalTo: sepContainer.leadingAnchor, constant: 12),
          sep.trailingAnchor.constraint(equalTo: sepContainer.trailingAnchor),
          sep.centerYAnchor.constraint(equalTo: sepContainer.centerYAnchor),
        ])
        inner.addArrangedSubview(sepContainer)
        sepContainer.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
      }
      inner.addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
    }
    let card = CardView()
    card.addSubview(inner)
    NSLayoutConstraint.activate([
      inner.topAnchor.constraint(equalTo: card.topAnchor),
      inner.bottomAnchor.constraint(equalTo: card.bottomAnchor),
      inner.leadingAnchor.constraint(equalTo: card.leadingAnchor),
      inner.trailingAnchor.constraint(equalTo: card.trailingAnchor),
    ])
    views.append(card)

    if let footer {
      views.append(makeHint(footer))
    }
    let group = NSStackView(views: views)
    group.orientation = .vertical
    group.alignment = .leading
    group.spacing = 6
    for view in views {
      if view !== card {
        view.leadingAnchor.constraint(equalTo: group.leadingAnchor, constant: 12).isActive = true
      }
    }
    card.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
    return group
  }

  /// 行：左侧「标题 + 副标题」，右侧控件（开关/输入框/按钮），控件右对齐。
  private func makeControlRow(_ title: String, subtitle: String? = nil, control: NSView,
                              subtitleLabel: NSTextField? = nil) -> NSView {
    let titleLabel = NSTextField(labelWithString: title)
    titleLabel.font = .systemFont(ofSize: 13)
    var textViews: [NSView] = [titleLabel]
    if let subtitleLabel {
      textViews.append(subtitleLabel)
    } else if let subtitle {
      textViews.append(makeHint(subtitle))
    }
    let texts = NSStackView(views: textViews)
    texts.orientation = .vertical
    texts.alignment = .leading
    texts.spacing = 2
    texts.setContentHuggingPriority(.defaultLow, for: .horizontal)
    control.setContentHuggingPriority(.required, for: .horizontal)
    control.setContentCompressionResistancePriority(.required, for: .horizontal)
    let row = NSStackView(views: [texts, control])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = 16
    row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
    control.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -12).isActive = true
    return row
  }

  /// 编辑框行：标题行（可选右侧按钮）+ 占满整行的多行编辑框。
  private func makeEditorRow(_ title: String, editor: NSView, trailingButton: NSButton? = nil) -> NSView {
    let titleLabel = NSTextField(labelWithString: title)
    titleLabel.font = .systemFont(ofSize: 13)
    var titleLineViews: [NSView] = [titleLabel]
    if let trailingButton {
      trailingButton.setContentHuggingPriority(.required, for: .horizontal)
      titleLineViews.append(trailingButton)
    }
    let titleLine = NSStackView(views: titleLineViews)
    titleLine.orientation = .horizontal
    titleLine.alignment = .centerY
    titleLine.spacing = 8
    titleLine.distribution = .fill
    titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

    editor.setContentCompressionResistancePriority(.required, for: .vertical)
    let column = NSStackView(views: [titleLine, editor])
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 6
    column.edgeInsets = NSEdgeInsets(top: 9, left: 12, bottom: 10, right: 12)
    titleLine.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24).isActive = true
    editor.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24).isActive = true
    return column
  }

  private func makeTextField(placeholder: String) -> NSTextField {
    let field = NSTextField()
    field.placeholderString = placeholder
    field.font = .systemFont(ofSize: 13)
    field.widthAnchor.constraint(equalToConstant: 240).isActive = true
    return field
  }

  /// 多行纯文本编辑框（关闭智能引号等替换，避免把 JSON 的 " 改成 “”）。
  private func makeTextEditor(height: CGFloat, monospaced: Bool) -> (NSScrollView, NSTextView) {
    let scroll = NSTextView.scrollableTextView()
    scroll.borderType = .bezelBorder
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
    let textView = scroll.documentView as! NSTextView
    textView.font = monospaced
      ? .monospacedSystemFont(ofSize: 12, weight: .regular)
      : .systemFont(ofSize: 12)
    textView.isRichText = false
    textView.allowsUndo = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isContinuousSpellCheckingEnabled = false
    textView.textContainerInset = NSSize(width: 4, height: 6)
    return (scroll, textView)
  }

  /// 灰色说明文字：自动换行。
  private func makeHint(_ text: String) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: 11)
    label.textColor = .secondaryLabelColor
    label.isSelectable = false
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
  }

  /// 彩色圆角底 + 白色 SF Symbol 图标（系统设置风格）。
  private func makeTileImage(symbol: String, color: NSColor, size: CGFloat, radius: CGFloat, pointSize: CGFloat) -> NSImage {
    let side = NSSize(width: size, height: size)
    return NSImage(size: side, flipped: false) { rect in
      color.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return true }
      let configured = base.withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold)) ?? base
      // 先单独渲染符号，再用 sourceIn 把剪影刷成白色（避免影响底色）。
      let symbolSize = configured.size
      let whiteSymbol = NSImage(size: symbolSize, flipped: false) { symRect in
        configured.draw(in: symRect)
        NSColor.white.setFill()
        symRect.fill(using: .sourceIn)
        return true
      }
      let origin = NSPoint(x: (size - symbolSize.width) / 2, y: (size - symbolSize.height) / 2)
      whiteSymbol.draw(in: NSRect(origin: origin, size: symbolSize))
      return true
    }
  }

  /// 侧边栏行图标（小号 tile）。
  private func sidebarIcon(symbol: String, color: NSColor) -> NSImage {
    makeTileImage(symbol: symbol, color: color, size: 24, radius: 6, pointSize: 12)
  }

}

// MARK: - 数据加载 / 保存

extension VoiceNativeSettingsWindow {

  /// 重建设备下拉列表；selectedUID 不在列表里（拔线等）时选中"系统默认"并提示。
  private func populateMics(selectedUID: String) {
    micPopup.removeAllItems()
    micPopup.addItem(withTitle: "系统默认（跟随声音设置）")
    micPopup.lastItem?.representedObject = ""
    var targetIndex = 0
    var matched = selectedUID.isEmpty
    for dev in VoiceNativeAudioDevices.inputDevices() {
      micPopup.addItem(withTitle: dev.name)
      micPopup.lastItem?.representedObject = dev.uid
      if dev.uid == selectedUID {
        matched = true
        targetIndex = micPopup.numberOfItems - 1
      }
    }
    micPopup.selectItem(at: targetIndex)
    if !matched {
      statusLabel.stringValue = "指定麦克风不在线，暂用系统默认"
    }
  }

  /// 下拉框一选即生效：立刻写入配置并 reload（语音输入、声纹注册都读这份配置），
  /// 不再依赖点「保存」——避免"选了没保存 → 还在用系统默认"的坑。
  @objc private func micChangedTapped() {
    var cfg = VoiceNativeConfig.load()
    cfg.audioDeviceUID = (micPopup.selectedItem?.representedObject as? String) ?? ""
    cfg.save()
    NSApp.squirrelAppDelegate.voiceNative?.reloadConfig()
    statusLabel.stringValue = "已切换麦克风：\(micPopup.titleOfSelectedItem ?? "")（立即生效）"
    SquirrelVoiceLog.write("设置：切换麦克风 → \(micPopup.titleOfSelectedItem ?? "") uid=\(cfg.audioDeviceUID)")
  }

  @objc private func refreshMicsTapped() {
    statusLabel.stringValue = "设备列表已刷新"
    populateMics(selectedUID: VoiceNativeConfig.load().audioDeviceUID)
  }

  private func reload() {
    statusLabel.stringValue = ""
    let cfg = VoiceNativeConfig.load()
    voiceEnabledSwitch.state = cfg.enabled ? .on : .off
    // 显示规范化形式（grave → `），与保存后的回显一致。
    hotkeyField.stringValue = VoiceNativeHotkeyCombo.parse(cfg.hotkey).combo?.display ?? cfg.hotkey
    populateMics(selectedUID: cfg.audioDeviceUID)
    llmEnabledSwitch.state = cfg.llmEnabled ? .on : .off
    llmBaseUrlField.stringValue = cfg.llmBaseUrl
    llmModelField.stringValue = cfg.llmModel
    llmExtraParamsView.string = cfg.llmExtraParams
    // 框里直接显示当前生效的提示词：自定义为空时展示内置默认全文。
    llmPromptView.string = cfg.llmPrompt.isEmpty
      ? VoiceNativeLLMPolisher.defaultSystemPrompt : cfg.llmPrompt
    speakerEnabledSwitch.state = cfg.speakerFilterEnabled ? .on : .off

    llmKeyField.stringValue = ""
    if let key = VoiceNativeCredentials.loadKey() {
      llmKeyField.placeholderString = "已设置（\(VoiceNativeCredentials.mask(key))）；留空保持不变"
    } else {
      llmKeyField.placeholderString = "未设置（sk-...）"
    }

    let tweaks = VoiceNativeRimeTweaks.load()
    singleSchemaSwitch.state = tweaks.singleSchema ? .on : .off
    disableSwitcherSwitch.state = tweaks.disableSwitcherHotkeys ? .on : .off
    lockSimplifiedSwitch.state = tweaks.lockSimplified ? .on : .off
    disablePunctToggleSwitch.state = tweaks.disablePunctToggle ? .on : .off
    disableShiftSwitch.state = tweaks.disableShiftAsciiToggle ? .on : .off
    disableDeployHotkeySwitch.state = tweaks.disableDeployHotkey ? .on : .off
    hideHantSwitch.state = SquirrelInstaller().enabledModes().contains(.hant) ? .off : .on

    if !isRecordingVoiceprint && !isRegistering { refreshSpeakerStatus() }
  }

  private func refreshSpeakerStatus() {
    let filter = VoiceNativeSpeakerFilter()
    filter.loadVoiceprint()
    if filter.hasVoiceprint {
      speakerStatusLabel.stringValue = "已注册声纹"
    } else {
      speakerStatusLabel.stringValue = "未注册声纹（点「注册声纹」开始）"
    }
  }

  @objc private func saveTapped() {
    // 先做全部校验，任何一项不通过都不落盘，避免"存了一半"。
    let hotkeyRaw = hotkeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let (parsedCombo, hotkeyErr) = VoiceNativeHotkeyCombo.parse(hotkeyRaw)
    guard let combo = parsedCombo else {
      statusLabel.stringValue = "热键无效：\(hotkeyErr ?? "未知错误")"
      return
    }
    let extraParamsText = llmExtraParamsView.string.trimmingCharacters(in: .whitespacesAndNewlines)
    if let extraParamsError = VoiceNativeLLMPolisher.parseExtraParams(extraParamsText).1 {
      statusLabel.stringValue = "额外参数 JSON 无效：\(extraParamsError)"
      return
    }
    let keyText = llmKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    if !keyText.isEmpty {
      let (ok, err) = VoiceNativeCredentials.saveKey(keyText)
      guard ok else {
        statusLabel.stringValue = "API Key 保存失败：\(err ?? "")"
        return
      }
      llmKeyField.stringValue = ""
      llmKeyField.placeholderString = "已设置（\(VoiceNativeCredentials.mask(keyText))）；留空保持不变"
    }

    var cfg = VoiceNativeConfig.load()
    cfg.enabled = voiceEnabledSwitch.state == .on
    cfg.hotkey = combo.display
    cfg.audioDeviceUID = (micPopup.selectedItem?.representedObject as? String) ?? ""
    cfg.llmEnabled = llmEnabledSwitch.state == .on
    cfg.llmBaseUrl = llmBaseUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    cfg.llmModel = llmModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    cfg.llmExtraParams = extraParamsText
    // 与内置默认一致时存空串：继续跟随内置默认（将来默认升级自动受益）。
    let promptText = llmPromptView.string.trimmingCharacters(in: .whitespacesAndNewlines)
    cfg.llmPrompt = promptText == VoiceNativeLLMPolisher.defaultSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
      ? "" : promptText
    cfg.speakerFilterEnabled = speakerEnabledSwitch.state == .on
    cfg.save()
    hotkeyField.stringValue = combo.display

    // 通知协调器重新加载配置（开关语音输入即时生效）
    let delegate = NSApp.squirrelAppDelegate
    delegate.setVoiceNativeEnabled(cfg.enabled)
    delegate.voiceNative?.reloadConfig()

    var messages = ["已保存"]
    if cfg.llmEnabled && (cfg.llmBaseUrl.isEmpty || cfg.llmModel.isEmpty || VoiceNativeCredentials.loadKey() == nil) {
      messages.append("LLM 清洗缺端点/模型/Key，暂不生效")
    }
    if let imMessage = saveInputMethodTweaks() { messages.append(imMessage) }
    statusLabel.stringValue = messages.joined(separator: "；")
  }

  /// 保存「输入法」页；返回附加状态文案。Rime 补丁有变化时写文件并重新部署。
  private func saveInputMethodTweaks() -> String? {
    var result: String?
    let installer = SquirrelInstaller()
    let hideHant = hideHantSwitch.state == .on
    if hideHant == installer.enabledModes().contains(.hant) {
      if hideHant { installer.disable(modes: [.hant]) } else { installer.enable(modes: [.hant]) }
    }

    let old = VoiceNativeRimeTweaks.load()
    let tweaks = VoiceNativeRimeTweaks(
      singleSchema: singleSchemaSwitch.state == .on,
      disableSwitcherHotkeys: disableSwitcherSwitch.state == .on,
      lockSimplified: lockSimplifiedSwitch.state == .on,
      disablePunctToggle: disablePunctToggleSwitch.state == .on,
      disableShiftAsciiToggle: disableShiftSwitch.state == .on,
      disableDeployHotkey: disableDeployHotkeySwitch.state == .on
    )
    if !tweaks.sameRimePatch(as: old) {
      if let err = tweaks.writeRimeFiles() {
        return "输入法设置未生效：\(err)"
      }
      SquirrelVoiceLog.write("设置：输入法精简补丁已更新，重新部署")
      NSApp.squirrelAppDelegate.deploy()
      result = "输入法正在重新部署"
    }
    tweaks.save()
    return result
  }

  @objc private func resetPromptTapped() {
    llmPromptView.string = VoiceNativeLLMPolisher.defaultSystemPrompt
    statusLabel.stringValue = "已填入默认提示词（点「保存」生效）"
  }

  @objc private func testLlmTapped() {
    let baseUrl = llmBaseUrlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let model = llmModelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let keyText = llmKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let key = keyText.isEmpty ? (VoiceNativeCredentials.loadKey() ?? "") : keyText
    let extraParamsText = llmExtraParamsView.string.trimmingCharacters(in: .whitespacesAndNewlines)

    if let extraParamsError = VoiceNativeLLMPolisher.parseExtraParams(extraParamsText).1 {
      setLLMStatus("额外参数 JSON 无效：\(extraParamsError)", ok: false)
      return
    }
    guard !baseUrl.isEmpty, !model.isEmpty, !key.isEmpty else {
      setLLMStatus("请先填写端点、模型和 API Key", ok: false)
      return
    }

    llmTestButton.isEnabled = false
    setLLMStatus("正在测试连通性…", ok: nil)
    let polisher = VoiceNativeLLMPolisher(baseURL: baseUrl, model: model, apiKey: key, extraParams: extraParamsText)
    Task { @MainActor in
      let (ok, err, latency) = await polisher.testConnectivity()
      if ok {
        setLLMStatus("连接成功（延迟 \(latency ?? 0) ms）", ok: true)
      } else {
        setLLMStatus("连接失败：\(err ?? "未知错误")", ok: false)
      }
      llmTestButton.isEnabled = true
    }
  }

  private func setLLMStatus(_ text: String, ok: Bool?) {
    llmStatusLabel.stringValue = text
    switch ok {
    case .some(true): llmStatusLabel.textColor = .systemGreen
    case .some(false): llmStatusLabel.textColor = .systemRed
    case .none: llmStatusLabel.textColor = .secondaryLabelColor
    }
  }

  // MARK: - 声纹管理

  /// 声纹注册按钮：两段式切换。
  ///   - 未录音 → 开始录音（不限时长，按钮变「停止录音」，实时显示已录秒数）；
  ///   - 录音中 → 停止并提取/保存声纹（按钮恢复「注册声纹」）。
  @objc private func registerTapped() {
    if isRecordingVoiceprint {
      stopAndEnroll()
    } else {
      startRecording()
    }
  }

  /// 开始录声纹：立即开麦（先确认麦克风可用，别让用户白说十几秒），不限时长。
  private func startRecording() {
    guard !isRegistering, !isRecordingVoiceprint else { return }
    do {
      try voiceprintRecorder.start()
    } catch {
      speakerStatusLabel.stringValue = "无法开始录音：\(error.localizedDescription)"
      return
    }
    isRecordingVoiceprint = true
    registerButton.title = "停止录音"
    registerButton.isEnabled = true
    // 每秒刷新已录时长；≥10s 提示已足够（模型只用前 10s）。
    voiceprintRecorder.onTick = { [weak self] secs in
      guard let self else { return }
      let hint = secs >= 10 ? "（已足够，可停止）" : ""
      self.speakerStatusLabel.stringValue = "正在录音…请说话，说完点「停止录音」（已录 \(secs)s）\(hint)"
    }
    speakerStatusLabel.stringValue = "正在录音…请说话，说完点「停止录音」（已录 0s）"
  }

  /// 停止录音并提取/保存声纹。
  private func stopAndEnroll() {
    guard isRecordingVoiceprint else { return }
    isRecordingVoiceprint = false
    voiceprintRecorder.onTick = nil
    let samples = voiceprintRecorder.stop()
    let secs = max(1, Int(Double(samples.count) / 16000.0))
    // 太短（<1s）声纹不可靠，提示重录。
    guard samples.count > 16000 else {
      registerButton.title = "注册声纹"
      speakerStatusLabel.stringValue = "录音太短（<1s），请重新录制"
      return
    }
    isRegistering = true
    registerButton.isEnabled = false
    speakerStatusLabel.stringValue = "正在提取声纹（\(secs)s 样本）…"
    Task { @MainActor in
      defer {
        // 无论成功 / 失败 / 异常，都恢复按钮——杜绝"卡灰点不了"。
        isRegistering = false
        registerButton.title = "注册声纹"
        registerButton.isEnabled = true
      }
      let filter = VoiceNativeSpeakerFilter()
      let (rok, rerr, _) = await filter.enroll(fromAudio16k: samples)
      if rok {
        speakerStatusLabel.stringValue = "声纹注册成功（\(secs)s 样本）"
        NSApp.squirrelAppDelegate.voiceNative?.reloadConfig()
      } else {
        speakerStatusLabel.stringValue = "注册失败：\(rerr ?? "")"
      }
    }
  }

  @objc private func clearSpeakerTapped() {
    let alert = NSAlert()
    alert.messageText = "清除声纹"
    alert.informativeText = "将删除已注册的声纹（voiceprint_native.json），此操作不可撤销。确定继续？"
    alert.addButton(withTitle: "清除")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let filter = VoiceNativeSpeakerFilter()
    filter.clearVoiceprint()
    // 协调器内存里还缓存着旧声纹，必须重载，否则清除后仍按旧声纹过滤。
    NSApp.squirrelAppDelegate.voiceNative?.reloadConfig()
    speakerStatusLabel.stringValue = "声纹已清除"
  }
}

/// 声纹录音器：手动控制开始/停止，累积 16kHz mono 采样。
///
/// 【关键】必须复用 VoiceNativeAudioSource（AVCaptureSession），不能用 AVAudioEngine！
/// 实测：注册用 AVAudioEngine、过滤用 AVCaptureSession，两者系统音频处理不同（降噪/AGC），
/// 同一人说话产出的 embedding 方向都不同 → 声纹 vs 过滤段 sim 掉到 ~0.03（而注册内部各段
/// 互相 sim 0.888）。改用和过滤完全相同的采集+降采样路径后，两条路径音频特征一致，sim 才可靠。
///
/// 为什么不限时、让用户自己录十几秒：FluidAudio 声纹模型固定吃 160_000 采样（=16kHz×10s）。
/// 短音频会被「重复填充」到 10s（3s 录音 → 同一段话重复 3 遍），embedding 被稀释、质量差；
/// 录满 ~10s 真实语音则填满 buffer，声纹更稳。超过 10s 的部分会被截断（无害）。所以让用户
/// 自由录到满意为止（十几秒最佳），比固定 3s 效果好得多。
private final class VoiceprintRecorder {
    // 【关键】每次 start 都新建 VoiceNativeAudioSource：它的 configureAndStart() 有
    // `guard !configured else { return }`，同一实例只能 start 一次（stop 不重置 configured）。
    // 复用单例会导致第二次录音 session 不重启 → 0 采样。所以每次录音用全新实例。
    private var source: VoiceNativeAudioSource?
    private var accumulated: [Float] = []
    private let lock = NSLock()
    private var timer: Timer?
    private var startTime: Date?
    private var drainTask: Task<Void, Never>?
    private var lastLogCount = 0

    /// 每秒回调，参数为已录秒数（供 UI 显示进度）。
    var onTick: ((Int) -> Void)?

    func start() throws {
        lock.lock(); accumulated = []; lastLogCount = 0; lock.unlock()
        SquirrelVoiceLog.write("VoiceprintRecorder [诊断] start：开始 AVCaptureSession 采集")
        // 每次录音用全新实例（见 source 属性注释）。
        let src = VoiceNativeAudioSource(deviceUID: VoiceNativeConfig.load().audioDeviceUID)
        self.source = src
        // 与过滤路径完全相同：onFloat16k 旁路累积 16kHz mono（同一 AVCaptureSession + 同一降采样）。
        src.onFloat16k = { [weak self] samples in
            guard let self else { return }
            self.lock.lock()
            self.accumulated.append(contentsOf: samples)
            let total = self.accumulated.count
            // 每累积 ~1s（16000 采样）记一次，确认 onFloat16k 在触发。
            if total - self.lastLogCount >= 16000 {
                self.lastLogCount = total
                SquirrelVoiceLog.write("VoiceprintRecorder [诊断] onFloat16k 累积 \(total) 采样（\(String(format: "%.1f", Double(total)/16000.0))s）")
            }
            self.lock.unlock()
        }
        // start() 返回的 PCM stream 是给 ASR 消费的；这里只靠 onFloat16k 旁路，
        // 但必须排空 stream（否则 continuation 无限缓冲 PCM buffer）。
        let stream = src.start()
        drainTask = Task { [weak self] in
            do { for try await _ in stream { /* 丢弃 PCM，只要 onFloat16k */ } }
            catch { SquirrelVoiceLog.write("VoiceprintRecorder [诊断] stream 结束/出错：\(String(describing: (error as? Error)?.localizedDescription))") }
            self?.drainTask = nil
        }
        startTime = Date()
        // 每秒刷新一次已录时长（主 runloop）。
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, let start = self.startTime else { return }
            self.onTick?(Int(Date().timeIntervalSince(start)))
        }
    }

    /// 停止录音，返回累积的 16kHz mono 采样（已由 onFloat16k 降好采样）。
    func stop() -> [Float] {
        timer?.invalidate()
        timer = nil
        if let src = source {
            Task { await src.stop() }   // 异步停 AVCaptureSession + finish stream
        }
        lock.lock()
        let result = accumulated
        lock.unlock()
        SquirrelVoiceLog.write("VoiceprintRecorder [诊断] stop：共累积 \(result.count) 采样（\(String(format: "%.2f", Double(result.count)/16000.0))s）")
        return result
    }

    /// 已录秒数（供 UI / 关窗时判断）。
    var elapsedSeconds: Int {
        guard let start = startTime else { return 0 }
        return Int(Date().timeIntervalSince(start))
    }
}

// MARK: - 侧边栏数据源

extension VoiceNativeSettingsWindow: NSTableViewDataSource, NSTableViewDelegate {
  func numberOfRows(in tableView: NSTableView) -> Int {
    sidebarEntries.count
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let entry = sidebarEntries[row]
    let cell = NSTableCellView()
    let imageView = NSImageView(image: sidebarIcon(symbol: entry.symbol, color: entry.color))
    imageView.translatesAutoresizingMaskIntoConstraints = false
    imageView.widthAnchor.constraint(equalToConstant: 24).isActive = true
    imageView.heightAnchor.constraint(equalToConstant: 24).isActive = true
    let label = NSTextField(labelWithString: entry.title)
    label.font = .systemFont(ofSize: 13)
    label.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(imageView)
    cell.addSubview(label)
    NSLayoutConstraint.activate([
      imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
      imageView.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      label.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 8),
      label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
    ])
    return cell
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    selectPane(sidebarTable.selectedRow)
  }
}
