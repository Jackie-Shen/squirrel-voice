//
//  VoiceNativeTypes.swift
//  Squirrel (SquirrelVoice fork)
//
//  macOS 原生语音输入模块（无 Python 后端）的共享类型与配置存取。
//
//  架构：AVCaptureSession 采集 → SpeechAnalyzer(macOS26) 流式转写 →
//        FluidAudio 离线说话人过滤(松手后，可选) → 云端 LLM 清洗(可选) →
//        回调到输入控制器候选窗（Enter 提交 / Esc 丢弃）。
//
//  配置存储：
//  - 非密钥参数 → UserDefaults（suite 默认）
//  - LLM API key → ~/.squirrelvoice/credentials.yaml（权限 600，不进 yaml/UserDefaults）
//

import Foundation

/// 语音原生模块配置（从 UserDefaults 读取；API key 单独走 credentials.yaml）。
struct VoiceNativeConfig {
  var enabled: Bool
  /// 触发热键描述（如 "option+grave"）。默认 option+`（左手、单修饰、无冲突）。
  /// 不要用纯 cmd+`：它是 macOS 各应用「窗口」菜单的切换窗口快捷键
  /// （performKeyEquivalent），事件到不了输入法。可在设置窗口修改。
  var hotkey: String
  var llmEnabled: Bool
  var llmBaseUrl: String
  var llmModel: String
  /// 自定义 LLM 清洗系统提示词；空 = 用 VoiceNativeLLMPolisher.defaultSystemPrompt。
  var llmPrompt: String
  /// 额外 LLM 请求参数（JSON 对象字符串）；空 = 不附加。
  var llmExtraParams: String
  /// 录音麦克风设备 UID；空 = 跟随系统默认输入设备。
  var audioDeviceUID: String
  /// 说话人过滤（FluidAudio 离线 diarization + 声纹匹配）开关。
  var speakerFilterEnabled: Bool

  static let defaults = VoiceNativeConfig(
    enabled: true,
    hotkey: "option+grave",
    llmEnabled: false,
    llmBaseUrl: "",
    llmModel: "",
    llmPrompt: "",
    llmExtraParams: "",
    audioDeviceUID: "",
    speakerFilterEnabled: false
  )

  private enum Key {
    static let enabled = "voice_native.enabled"
    static let hotkey = "voice_native.hotkey"
    static let llmEnabled = "voice_native.llm_enabled"
    static let llmBaseUrl = "voice_native.llm_base_url"
    static let llmModel = "voice_native.llm_model"
    static let llmPrompt = "voice_native.llm_prompt"
    static let llmExtraParams = "voice_native.llm_extra_params"
    static let audioDeviceUID = "voice_native.audio_device_uid"
    static let speakerFilterEnabled = "voice_native.speaker_filter_enabled"
  }

  static func load() -> VoiceNativeConfig {
    let defaults = UserDefaults.standard
    return VoiceNativeConfig(
      enabled: defaults.object(forKey: Key.enabled) as? Bool ?? true,
      hotkey: defaults.string(forKey: Key.hotkey) ?? "option+grave",
      llmEnabled: defaults.object(forKey: Key.llmEnabled) as? Bool ?? false,
      llmBaseUrl: defaults.string(forKey: Key.llmBaseUrl) ?? "",
      llmModel: defaults.string(forKey: Key.llmModel) ?? "",
      llmPrompt: defaults.string(forKey: Key.llmPrompt) ?? "",
      llmExtraParams: defaults.string(forKey: Key.llmExtraParams) ?? "",
      audioDeviceUID: defaults.string(forKey: Key.audioDeviceUID) ?? "",
      speakerFilterEnabled: defaults.object(forKey: Key.speakerFilterEnabled) as? Bool ?? false
    )
  }

  func save() {
    let defaults = UserDefaults.standard
    defaults.set(enabled, forKey: Key.enabled)
    defaults.set(hotkey, forKey: Key.hotkey)
    defaults.set(llmEnabled, forKey: Key.llmEnabled)
    defaults.set(llmBaseUrl, forKey: Key.llmBaseUrl)
    defaults.set(llmModel, forKey: Key.llmModel)
    defaults.set(llmPrompt, forKey: Key.llmPrompt)
    defaults.set(llmExtraParams, forKey: Key.llmExtraParams)
    defaults.set(audioDeviceUID, forKey: Key.audioDeviceUID)
    defaults.set(speakerFilterEnabled, forKey: Key.speakerFilterEnabled)
  }
}

/// LLM API key 存取（~/.squirrelvoice/credentials.yaml，权限 600）。
/// LLM API key 文件约定（沿用第一代 Python 后端）：`llm_api_key: <key>`。
/// 密钥不进 UserDefaults / squirrel.yaml。
enum VoiceNativeCredentials {
  static func dir() -> URL {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return home.appendingPathComponent(".squirrelvoice", isDirectory: true)
  }

  static func fileURL() -> URL {
    dir().appendingPathComponent("credentials.yaml")
  }

  /// 读取已保存的 API key；未设置返回 nil。
  static func loadKey() -> String? {
    let url = fileURL()
    guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
    for line in content.split(separator: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("llm_api_key:") {
        let value = trimmed.dropFirst("llm_api_key:".count)
          .trimmingCharacters(in: .whitespaces)
          .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return value.isEmpty ? nil : String(value)
      }
    }
    return nil
  }

  /// 保存 API key（创建目录 + 写文件 + chmod 600）。返回 (成功, 错误)。
  @discardableResult
  static func saveKey(_ key: String) -> (Bool, String?) {
    do {
      let fm = FileManager.default
      try fm.createDirectory(at: dir(), withIntermediateDirectories: true)
      // 保留其他键：读旧内容，替换 llm_api_key 行。
      var lines: [String] = []
      if let old = try? String(contentsOf: fileURL(), encoding: .utf8) {
        lines = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
      }
      var replaced = false
      for i in lines.indices {
        let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("llm_api_key:") {
          lines[i] = "llm_api_key: \(key)"
          replaced = true
        }
      }
      if !replaced { lines.append("llm_api_key: \(key)") }
      let content = lines.joined(separator: "\n") + "\n"
      try content.write(to: fileURL(), atomically: true, encoding: .utf8)
      try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL().path)
      return (true, nil)
    } catch {
      return (false, error.localizedDescription)
    }
  }

  /// 脱敏展示（前 4 + 后 4，中间 ***）；过短只返回长度提示。
  static func mask(_ key: String) -> String {
    guard key.count > 8 else { return "已设置(\(key.count) 字符)" }
    let front = key.prefix(4), last = key.suffix(4)
    return "\(front)***\(last)"
  }
}

/// 语音会话事件（协调器 → 输入控制器；事件语义沿用第一代 SSE 管线的 start/partial/final）。
enum VoiceNativeEvent {
  case start
  case partial(text: String, confidence: Double?)
  case final(text: String, status: String?)
  case done
}

/// 输入法精简设置：关掉用不到的 Rime 方案 / 快捷键，避免误触切走。
///
/// Rime 部分写成 ~/Library/Rime/{default,rime_ice}.custom.yaml 补丁（带托管标记，
/// 保存后重新部署生效）；发现同名但无标记的手写文件时拒绝覆盖。
/// disableDeployHotkey 是前端开关（输入法菜单的 ⌃⌥` 重新部署），不涉及 Rime 文件。
struct VoiceNativeRimeTweaks: Equatable {
  /// 方案列表只保留 rime_ice（雾凇拼音全拼）。
  var singleSchema = false
  /// 屏蔽方案选单热键（F4 / Ctrl+` / Ctrl+Shift+`）。
  var disableSwitcherHotkeys = false
  /// 屏蔽 Ctrl+Shift+4 简繁切换，且新会话强制简体。
  var lockSimplified = false
  /// 屏蔽 Ctrl+Shift+3 中英标点切换。
  var disablePunctToggle = false
  /// 左 Shift 不再切换中英。
  var disableShiftAsciiToggle = false
  /// 屏蔽输入法菜单「重新部署」的 ⌃⌥` 快捷键（紧挨语音热键 ⌥`）。
  var disableDeployHotkey = false

  private enum Key {
    static let singleSchema = "voice_native.rime.single_schema"
    static let disableSwitcherHotkeys = "voice_native.rime.disable_switcher_hotkeys"
    static let lockSimplified = "voice_native.rime.lock_simplified"
    static let disablePunctToggle = "voice_native.rime.disable_punct_toggle"
    static let disableShiftAsciiToggle = "voice_native.rime.disable_shift_ascii_toggle"
    static let disableDeployHotkey = "voice_native.disable_deploy_hotkey"
  }

  static let managedMarker = "squirrel_voice_managed"

  static func load() -> VoiceNativeRimeTweaks {
    let defaults = UserDefaults.standard
    return VoiceNativeRimeTweaks(
      singleSchema: defaults.bool(forKey: Key.singleSchema),
      disableSwitcherHotkeys: defaults.bool(forKey: Key.disableSwitcherHotkeys),
      lockSimplified: defaults.bool(forKey: Key.lockSimplified),
      disablePunctToggle: defaults.bool(forKey: Key.disablePunctToggle),
      disableShiftAsciiToggle: defaults.bool(forKey: Key.disableShiftAsciiToggle),
      disableDeployHotkey: defaults.bool(forKey: Key.disableDeployHotkey)
    )
  }

  func save() {
    let defaults = UserDefaults.standard
    defaults.set(singleSchema, forKey: Key.singleSchema)
    defaults.set(disableSwitcherHotkeys, forKey: Key.disableSwitcherHotkeys)
    defaults.set(lockSimplified, forKey: Key.lockSimplified)
    defaults.set(disablePunctToggle, forKey: Key.disablePunctToggle)
    defaults.set(disableShiftAsciiToggle, forKey: Key.disableShiftAsciiToggle)
    defaults.set(disableDeployHotkey, forKey: Key.disableDeployHotkey)
  }

  /// Rime 补丁是否相同（决定保存时要不要重新部署）。
  func sameRimePatch(as other: VoiceNativeRimeTweaks) -> Bool {
    var mine = self, theirs = other
    mine.disableDeployHotkey = false
    theirs.disableDeployHotkey = false
    return mine == theirs
  }

  /// rime-ice default.yaml 里启用的 key_binder 绑定（去掉被屏蔽的切换键后整体覆盖）。
  private static let baseBindings = [
    "{ when: composing, accept: Shift+Tab, send: Shift+Left }",
    "{ when: composing, accept: Tab, send: Shift+Right }",
    "{ when: composing, accept: Alt+Left, send: Shift+Left }",
    "{ when: composing, accept: Alt+Right, send: Shift+Right }",
    "{ when: has_menu, accept: minus, send: Page_Up }",
    "{ when: has_menu, accept: equal, send: Page_Down }",
  ]
  private static let punctBindings = [
    "{ when: always, toggle: ascii_punct, accept: Control+Shift+3 }",
    "{ when: always, toggle: ascii_punct, accept: Control+Shift+numbersign }",
  ]
  private static let tradBindings = [
    "{ when: always, toggle: traditionalization, accept: Control+Shift+4 }",
    "{ when: always, toggle: traditionalization, accept: Control+Shift+dollar }",
  ]
  private static let keypadBindings = (0...9).map { "{ when: composing, accept: KP_\($0), send: \($0) }" } + [
    "{ when: composing, accept: KP_Decimal, send: period }",
    "{ when: composing, accept: KP_Multiply, send: asterisk }",
    "{ when: composing, accept: KP_Add, send: plus }",
    "{ when: composing, accept: KP_Subtract, send: minus }",
    "{ when: composing, accept: KP_Divide, send: slash }",
    "{ when: composing, accept: KP_Enter, send: Return }",
  ]

  private var defaultPatchLines: [String] {
    var lines: [String] = []
    if singleSchema { lines += ["  schema_list:", "    - schema: rime_ice"] }
    if disableSwitcherHotkeys { lines.append("  switcher/hotkeys: []") }
    if disableShiftAsciiToggle { lines.append("  ascii_composer/switch_key/Shift_L: noop") }
    if lockSimplified {
      // 不再记忆简繁状态，否则从方案选单切过一次繁体会被一直恢复。
      lines.append("  switcher/save_options: [ascii_punct, emoji, full_shape, search_single_char]")
    }
    if lockSimplified || disablePunctToggle {
      let bindings = Self.baseBindings
        + (disablePunctToggle ? [] : Self.punctBindings)
        + (lockSimplified ? [] : Self.tradBindings)
        + Self.keypadBindings
      lines.append("  key_binder/bindings:")
      lines += bindings.map { "    - \($0)" }
    }
    return lines
  }

  private var schemaPatchLines: [String] {
    // rime_ice.schema.yaml switches：@0 ascii_mode、@1 ascii_punct、@2 traditionalization。
    lockSimplified ? ["  switches/@2/reset: 0"] : []
  }

  /// 写入 / 删除托管的补丁文件。返回错误描述；nil = 成功。
  func writeRimeFiles(userDir: URL = SquirrelApp.userDir) -> String? {
    let files = [("default.custom.yaml", defaultPatchLines), ("rime_ice.custom.yaml", schemaPatchLines)]
    // 先整体检查再写，避免写一半。
    for (name, lines) in files where !lines.isEmpty {
      let url = userDir.appendingPathComponent(name)
      if let old = try? String(contentsOf: url, encoding: .utf8), !old.contains(Self.managedMarker) {
        return "~/Library/Rime/\(name) 是手写配置，未覆盖；请手动合并或移走后重试"
      }
    }
    do {
      try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
      for (name, lines) in files {
        let url = userDir.appendingPathComponent(name)
        if lines.isEmpty {
          if let old = try? String(contentsOf: url, encoding: .utf8), old.contains(Self.managedMarker) {
            try FileManager.default.removeItem(at: url)
          }
          continue
        }
        let content = """
        # \(Self.managedMarker)：由 SquirrelVoice 设置页「输入法」生成，保存设置时会被覆盖。
        # 需要手写补丁请先在设置页关掉对应开关，再删除本文件后自行编辑。
        patch:
        \(lines.joined(separator: "\n"))

        """
        try content.write(to: url, atomically: true, encoding: .utf8)
      }
      return nil
    } catch {
      return error.localizedDescription
    }
  }
}
