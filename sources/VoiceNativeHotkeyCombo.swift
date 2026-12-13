//
//  VoiceNativeHotkeyCombo.swift
//  Squirrel (SquirrelVoice fork)
//
//  热键组合的字符串解析与表示（如 "option+grave"、"cmd+shift+f9"）。
//
//  格式：修饰键+...+按键，用 + 连接。
//  - 修饰键：cmd/command、shift、option/alt/opt、ctrl/control（可多个）
//  - 按键：字母 a-z、数字 0-9、f1-f24、grave/space/tab/enter/esc/delete 等常用键
//  - 至少需要一个修饰键（避免单键全局劫持）
//

import AppKit
import CoreGraphics
import Foundation

struct VoiceNativeHotkeyCombo: Equatable {
  /// 必需的修饰键掩码（CGEventFlags，如 .maskCommand）。
  let modifiers: CGEventFlags
  /// 目标按键的虚拟键码。
  let keyCode: Int64
  /// 规范化字符串（用于回显与存储），如 "option+grave"。
  let display: String

  /// CGEventFlags → NSEvent.ModifierFlags（IME 侧按键回退匹配用）。
  var nsModifierFlags: NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    if modifiers.contains(.maskCommand) { flags.insert(.command) }
    if modifiers.contains(.maskShift) { flags.insert(.shift) }
    if modifiers.contains(.maskAlternate) { flags.insert(.option) }
    if modifiers.contains(.maskControl) { flags.insert(.control) }
    return flags
  }

  /// 解析；成功时 error 为 nil，失败时 combo 为 nil。
  static func parse(_ raw: String) -> (combo: VoiceNativeHotkeyCombo?, error: String?) {
    let parts = raw.lowercased()
      .split(separator: "+")
      .map { $0.trimmingCharacters(in: .whitespaces) }
    guard !parts.isEmpty else { return (nil, "热键为空") }

    var mods: CGEventFlags = []
    var keyName: String?
    for part in parts {
      switch part {
      case "cmd", "command": mods.insert(.maskCommand)
      case "shift": mods.insert(.maskShift)
      case "option", "alt", "opt": mods.insert(.maskAlternate)
      case "ctrl", "control": mods.insert(.maskControl)
      default:
        if keyName != nil { return (nil, "格式错误：多个按键（\(raw)）") }
        keyName = part
      }
    }
    guard let key = keyName else { return (nil, "缺少按键（如 option+grave）") }
    guard mods != [] else { return (nil, "至少需要一个修饰键（cmd/shift/option/ctrl）") }
    guard let code = keyCode(for: key) else { return (nil, "无法识别的按键：\(key)") }
    // 仅 shift + 普通键 = 打大写字母/符号，会吞掉正常输入。
    if mods == .maskShift, !(key.hasPrefix("f") && key.count > 1) {
      return (nil, "仅 shift 会占用正常打字（大写/符号），请再加 cmd/option/ctrl")
    }

    let display = Self.canonical(modifiers: mods, keyName: key)
    return (VoiceNativeHotkeyCombo(modifiers: mods, keyCode: code, display: display), nil)
  }

  /// 修饰键按固定顺序拼回显示串。
  static func canonical(modifiers: CGEventFlags, keyName: String) -> String {
    var names: [String] = []
    if modifiers.contains(.maskCommand) { names.append("cmd") }
    if modifiers.contains(.maskShift) { names.append("shift") }
    if modifiers.contains(.maskAlternate) { names.append("option") }
    if modifiers.contains(.maskControl) { names.append("ctrl") }
    // grave 显示为 ` 更直观（parse 两种写法都认）。
    names.append(keyName == "grave" ? "`" : keyName)
    return names.joined(separator: "+")
  }

  /// ANSI 虚拟键码表（macOS 标准键盘布局）。
  private static let keyCodes: [String: Int64] = [
    "grave": 50, "`": 50, "space": 49, "tab": 48,
    "delete": 51, "backspace": 51, "esc": 53, "escape": 53,
    "enter": 36, "return": 36, "capslock": 57,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
    "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7,
    "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16,
    "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24,
    "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32,
    "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41,
    "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
  ]

  static func keyCode(for name: String) -> Int64? {
    keyCodes[name]
  }
}
