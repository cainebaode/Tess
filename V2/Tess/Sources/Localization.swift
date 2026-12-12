import Foundation

enum InterfaceLanguage: String, Codable, CaseIterable {
  case system, chinese, english
  var usesChinese: Bool {
    self == .chinese || (self == .system && Locale.preferredLanguages.first?.hasPrefix("zh") == true)
  }
}

struct AppPreferences: Codable {
  var language: InterfaceLanguage = .system
  var holdToRecord = true
  var alwaysPreview = false
  var fixedBrandColor: Bool? = nil
  var textMode: TextMode = .raw
  var textPrompts: TextPrompts? = nil
  var promptLibrary: [TextPrompt]? = nil
  var promptCatalogVersion: Int? = nil
  var custom1PromptID: String? = nil
  var custom2PromptID: String? = nil
  var recognitionLanguage = "auto"
  // Older versions cannot decode new enum keys in the original bindings dictionary.
  var bindings: [ShortcutAction: ShortcutBinding] = Dictionary(uniqueKeysWithValues:
    ShortcutAction.allCases.filter { !ShortcutAction.studioActions.contains($0) }.map { ($0, $0.defaults) })
  var studioBindings: [ShortcutAction: ShortcutBinding]?
  var activeBindings: [ShortcutAction: ShortcutBinding] {
    var combined = bindings
    for action in ShortcutAction.studioActions {
      if let value = studioBindings == nil ? action.defaults : studioBindings?[action],
         !combined.values.contains(value) { combined[action] = value }
    }
    return combined
  }
  mutating func assign(_ binding: ShortcutBinding?, to action: ShortcutAction) {
    if studioBindings == nil { studioBindings = activeBindings.filter { ShortcutAction.studioActions.contains($0.key) } }
    if ShortcutAction.studioActions.contains(action) { studioBindings?[action] = binding }
    else { bindings[action] = binding }
  }
  var shortcutVersion: Int? = nil
  var completedOnboarding = false
  var onboardingStep: Int? = nil
  var onboardingPracticePassed: Bool? = nil
  var asrModel: ASRModel? = nil
  var microphoneID: UInt32? = nil
  var speechVocabulary: SpeechVocabulary? = nil
  var contextCorrectionModes: [TextMode]? = nil
  var speechLearningEnabled: Bool? = nil

  func correctsContext(for mode: TextMode) -> Bool { contextCorrectionModes?.contains(mode) == true }

  var availablePrompts: [TextPrompt] { promptLibrary ?? TextPrompt.defaults }
  func prompt(for mode: TextMode) -> TextPrompt? {
    let id: String
    switch mode {
    case .custom1: id = custom1PromptID ?? "cleanup"
    case .custom2: id = custom2PromptID ?? "agent"
    default: return nil
    }
    return availablePrompts.first { $0.id == id }
  }

  mutating func migrate() {
    let hadSavedShortcuts = shortcutVersion != nil
    defer {
      migratePromptCatalog(preserveImplicitBindings: hadSavedShortcuts)
      if (shortcutVersion ?? 0) < 4 {
        let action = ShortcutAction.rewriteSelection
        if bindings[action] == nil, !bindings.values.contains(action.defaults) { bindings[action] = action.defaults }
        shortcutVersion = 4
      }
    }
    guard (shortcutVersion ?? 0) < 3 else { return }
    if (shortcutVersion ?? 0) < 2 {
      if shortcutVersion == nil, bindings[.record] == .legacyRecord { bindings[.record] = .fn }
      for action in [ShortcutAction.recordLight, .recordList, .recordPolish] {
        if bindings[action] == nil, !bindings.values.contains(action.defaults) { bindings[action] = action.defaults }
      }
      alwaysPreview = false
    }
    if promptLibrary == nil {
      var library = TextPrompt.legacyDefaults
      if let textPrompts {
        for mode in [TextMode.light, .list, .polish] {
          if let index = library.firstIndex(where: { $0.id == mode.rawValue }) {
            library[index].instructions = textPrompts.systemPrompt(for: mode)
          }
        }
      }
      promptLibrary = library
    }
    if let binding = bindings.removeValue(forKey: .recordLight) { bindings[.custom1] = binding }
    if let binding = bindings.removeValue(forKey: .recordPolish) { bindings[.custom2] = binding }
    bindings.removeValue(forKey: .recordList)
    bindings[.record] = .fn
    // Fn is reserved for plain dictation; conflicting legacy bindings stay unbound.
    for action in [ShortcutAction.custom1, .custom2] where bindings[action] == .fn {
      bindings[action] = nil
    }
    switch textMode {
    case .light: textMode = .custom1; custom1PromptID = "light"
    case .list: textMode = .custom2; custom2PromptID = "list"
    case .polish: textMode = .custom1; custom1PromptID = "polish"
    default: break
    }
    shortcutVersion = 3
  }

  private mutating func migratePromptCatalog(preserveImplicitBindings: Bool) {
    guard (promptCatalogVersion ?? 0) < 1 else { return }
    if preserveImplicitBindings {
      custom1PromptID = custom1PromptID ?? "polish"
      custom2PromptID = custom2PromptID ?? "instruction"
    }
    let replacements = ["light": "cleanup", "polish": "rewrite", "instruction": "agent", "list": "outline", "summary": "digest"]
    var retained: [TextPrompt] = []
    for prompt in promptLibrary ?? (preserveImplicitBindings ? TextPrompt.legacyDefaults : []) {
      let old = TextPrompt.legacyDefaults.first { $0.id == prompt.id }
      let legacyMode = TextMode(rawValue: prompt.id)
      let untouched = old == prompt || (old?.name == prompt.name && old?.englishName == prompt.englishName
        && legacyMode.map { TextPrompts().systemPrompt(for: $0) == prompt.instructions } == true)
      if untouched, let replacement = replacements[prompt.id] {
        if custom1PromptID == prompt.id { custom1PromptID = replacement }
        if custom2PromptID == prompt.id { custom2PromptID = replacement }
      } else {
        retained.append(prompt)
      }
    }
    // User-edited presets keep their original IDs and bindings. New presets
    // use separate IDs so they remain available without overwriting any edits.
    promptLibrary = TextPrompt.defaults.filter { preset in !retained.contains { $0.id == preset.id } } + retained
    promptCatalogVersion = 1
  }
}

/// Local expansions are deliberately separate from prompts and speech hints.
struct VoiceSnippet: Codable, Equatable, Identifiable, Sendable {
  var id = UUID()
  var name = ""
  var text = ""
  var enabled = true
  var previewFirst = true

  static let limit = 100
  static let maxTextLength = 8_000

  var hasValidName: Bool {
    (1...40).contains(name.count) && name.contains { $0.isLetter || $0.isNumber }
      && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
  }
  var hasValidText: Bool {
    text.count <= Self.maxTextLength && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  var key: String { Self.normalized(name) }

  private static func normalized(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
  }

  static func validLibrary(_ items: [Self]) -> Bool {
    items.count <= limit && items.allSatisfy { $0.hasValidName && $0.hasValidText }
      && Set(items.map(\.id)).count == items.count && Set(items.map(\.key)).count == items.count
  }

  func command(chinese: Bool) -> String {
    (chinese ? "插入我的" : "Insert my ") + name
  }

  // Match only the final, complete utterance. Do not strip quotes, question
  // marks or other surrounding speech, even if it contains a known command.
  static func match(_ transcript: String, in items: [Self]) -> Self? {
    var line = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !line.contains(where: \.isNewline) else { return nil }
    if line.last == "。" || line.last == "." { line.removeLast() }
    let phrase = normalized(line)
    guard let prefix = ["插入我的", "insert my "].first(where: { phrase.hasPrefix($0) }) else { return nil }
    let key = normalized(String(phrase.dropFirst(prefix.count)))
    let matches = items.filter { $0.key == key }
    guard matches.count == 1, let item = matches.first, item.enabled, item.hasValidName, item.hasValidText else { return nil }
    return item
  }
}

struct SavedResult: Codable {
  var id = UUID()
  var createdAt = Date()
  var original: String
  var output: String
  var candidate: String?
  var imageName: String?
  var mode: TextMode
  var message: String?
  var origin: String
  var correction: CorrectionRecord? = nil
  var speechBaseline: SpeechBaseline? = nil
  var editRevision: Int? = nil
  var speechLearningExcluded: Bool? = nil
}
