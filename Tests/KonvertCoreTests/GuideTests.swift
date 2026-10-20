import Foundation
import Testing
import UniformTypeIdentifiers
@testable import KonvertCore

/// A UserDefaults suite of its own per test (never Konvert's `online.jonasjancke.konvert`): the suite name is a path
/// in the test's temp folder, so its plist lands there and not in ~/Library/Preferences.
private final class WelcomeDefaults {
    let name: String
    let defaults: UserDefaults

    init() throws {
        name = try Fixture.directory().appendingPathComponent("welcome-defaults").path
        defaults = try #require(UserDefaults(suiteName: name))
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}

/// A tool no registry ships, for files of one kind.
private struct FakeTool: Tool {
    var id = "fake-sharpen"
    var name = "Sharpen (fake)"
    var nameSuffix = " (sharpened)"
    var input: ToolInput = .video
    var anyFile = false
    var takesAnyFile: Bool { anyFile }
    func applies(to input: ToolInput) -> Bool { input == self.input }
    func run(_ request: ToolRequest) async throws -> ToolOutcome { throw ConversionError.nothingToGain("fake") }
}

/// Answers from a table and counts the questions; never touches the real TCC state.
private final class FakeProbe: PermissionProbe, @unchecked Sendable {
    let answers: [PrivacyPermission: PermissionAccess]
    private let lock = NSLock()
    private var _asked: [PrivacyPermission] = []
    var asked: [PrivacyPermission] { lock.withLock { _asked } }

    init(_ answers: [PrivacyPermission: PermissionAccess]) { self.answers = answers }

    func access(to permission: PrivacyPermission) -> PermissionAccess {
        lock.withLock { _asked.append(permission) }
        return answers[permission] ?? .notDetermined
    }
}

/// T17u: the welcome's first-run flag, the permission check and the "How to use" cheat sheet.
@Suite struct GuideTests {
    // MARK: cheat sheet

    @Test func cheatSheetListsEveryCatalogFormatAndTool() {
        let sheet = CheatSheet.make()
        #expect(sheet.kinds.map(\.kind) == WheelKind.allCases)
        for kind in sheet.kinds {
            #expect(kind.formats == ConversionEngine.shared.catalog(for: kind.kind).map(\.name), "\(kind.kind)")
            #expect(kind.tools == ToolRegistry.shared.catalog(for: kind.kind).map(\.name), "\(kind.kind)")
        }
        let image = sheet.kinds.first { $0.kind == .image }
        #expect(image?.formats.contains("JPG") == true)
        #expect(image?.tools.contains("Compress") == true)
        let pdf = sheet.kinds.first { $0.kind == .pdf }
        #expect(pdf?.tools.contains("Split pages") == true)
        #expect(pdf?.tools.contains("Searchable PDF") == true)
        // Every Finder service is named in the ways in.
        let services = sheet.waysIn.shortcuts.map(\.action).joined(separator: " ")
        for service in KonvertService.allCases { #expect(services.contains(service.menuTitle)) }
        #expect(sheet.plainText.contains("Rename…"))
    }

    @Test func aNewToolShowsUpByItself() {
        let video = FakeTool()
        let anything = FakeTool(id: "fake-tag", name: "Tag (fake)", nameSuffix: "", input: .audio, anyFile: true)
        let registry = ToolRegistry(tools: ToolRegistry.shared.tools + [video, anything])
        let sheet = CheatSheet.make(registry: registry)
        for kind in sheet.kinds {
            // The video-only fake lands under videos only (and only while ffmpeg is there, like the wheel).
            let expectsVideo = kind.kind == .video && MediaConverter.available
            #expect(kind.tools.contains(video.name) == expectsVideo, "\(kind.kind)")
            #expect(kind.tools.contains(anything.name), "a tool for any file is listed for \(kind.kind)")
        }
        #expect(sheet.plainText.contains(anything.name))
        #expect(!CheatSheet.make().plainText.contains(anything.name), "the shared registry doesn't have it")
    }

    @Test func gestureRowsNameTheChosenKeys() {
        let shift = CheatSheet.make(gesture: .shift).waysIn.shortcuts.map(\.keys)
        let control = CheatSheet.make(gesture: .shiftControl).waysIn.shortcuts.map(\.keys)
        #expect(shift.prefix(2) == ["⇧ + drag", "⇧⌥ + drag"])
        #expect(control.prefix(2) == ["⇧⌃ + drag", "⇧⌃⌥ + drag"])
    }

    /// The keys a row promises are keys the window really takes.
    @Test func everyShortcutRowParses() throws {
        let sheet = CheatSheet.make()
        #expect(sheet.groups.map(\.parser) == [.clickWheel, .trim, .rename, .none])
        for group in sheet.groups {
            for row in group.shortcuts {
                switch group.parser {
                case .clickWheel:
                    #expect(!row.presses.isEmpty || row.keys == "Click", "\(row.keys)")
                    for press in row.presses {
                        #expect(WheelPicker.Key(keyCode: press.keyCode, characters: press.characters, shift: press.shift) != nil,
                                "\(row.keys): key \(press.keyCode)")
                    }
                case .trim:
                    #expect(!row.presses.isEmpty, "\(row.keys)")
                    for press in row.presses {
                        #expect(TrimEditor.Key(keyCode: press.keyCode, characters: press.characters, shift: press.shift) != nil,
                                "\(row.keys): key \(press.keyCode)")
                    }
                case .rename:
                    let sample = try #require(row.sample)
                    _ = try RenameTemplate(sample)
                case .none:
                    #expect(row.presses.isEmpty)
                }
            }
        }
        // The click wheel rows mean what they say.
        let click = sheet.groups[0].shortcuts
        let digits = try #require(click.first { $0.keys.hasPrefix("1") })
        #expect(digits.presses.map { WheelPicker.Key(keyCode: $0.keyCode, characters: $0.characters, shift: $0.shift) }
                == [.digit(1), .digit(9), .digit(0)])
        let esc = try #require(click.first { $0.keys == "Esc" })
        #expect(WheelPicker.Key(keyCode: esc.presses[0].keyCode, characters: nil, shift: false) == .cancel)
        let marks = try #require(sheet.groups[1].shortcuts.first { $0.keys.hasPrefix("I") })
        #expect(marks.presses.map { TrimEditor.Key(keyCode: $0.keyCode, characters: $0.characters, shift: $0.shift) }
                == [.markIn, .markOut])
    }

    // MARK: first run

    @Test func welcomeOpensOncePerVersionFamily() throws {
        let store = try WelcomeDefaults()
        let defaults = store.defaults
        #expect(WelcomeGate.shouldShow(in: defaults, version: "0.2.0"), "first launch")
        WelcomeGate.markSeen(in: defaults, version: "0.2.0")
        #expect(!WelcomeGate.shouldShow(in: defaults, version: "0.2.0"), "second launch")
        #expect(!WelcomeGate.shouldShow(in: defaults, version: "0.2.7"), "a patch release")
        #expect(WelcomeGate.shouldShow(in: defaults, version: "0.3.0"), "a new 0.x family")
        WelcomeGate.markSeen(in: defaults, version: "0.3.0")
        WelcomeGate.markSeen(in: defaults, version: "1.0.0")
        #expect(!WelcomeGate.shouldShow(in: defaults, version: "1.4.2"), "1.x is one family")
        #expect(WelcomeGate.shouldShow(in: defaults, version: "2.0"))
        WelcomeGate.reset(in: defaults)
        #expect(WelcomeGate.shouldShow(in: defaults, version: "1.4.2"), "reset: next launch shows it again")
        #expect(defaults.string(forKey: WelcomeGate.seenKey) == nil)
        // Never the real app's defaults.
        #expect(store.name.hasPrefix(FileManager.default.temporaryDirectory.path)
                || store.name.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path))
    }

    @Test func versionFamilies() {
        #expect(WelcomeGate.family(of: "0.2.0") == "0.2")
        #expect(WelcomeGate.family(of: "0.12") == "0.12")
        #expect(WelcomeGate.family(of: "1.4.2") == "1")
        #expect(WelcomeGate.family(of: "3") == "3")
        #expect(WelcomeGate.family(of: nil) == "dev")
        #expect(WelcomeGate.family(of: " ") == "dev")
        #expect(WelcomeGate.family(of: "beta") == "beta")
    }

    // MARK: permissions

    @Test func theGestureNeedsNoPermissionTodayAndAsksNothing() {
        let probe = FakeProbe([.accessibility: .denied, .inputMonitoring: .denied])
        let state = GesturePermissions.state(probe: probe)
        #expect(GesturePermissions.required.isEmpty)
        #expect(state == .notNeeded)
        #expect(probe.asked.isEmpty, "nothing required: TCC isn't even preflighted")
        #expect(state.paneToOpen == nil)
        #expect(!state.isMissing)
        #expect(state.headline == "No permission needed")
    }

    @Test func permissionStateMapping() {
        let both: [PrivacyPermission] = [.accessibility, .inputMonitoring]
        let granted = FakeProbe([.accessibility: .granted, .inputMonitoring: .granted])
        #expect(GesturePermissions.state(required: both, probe: granted) == .granted(both))
        #expect(GesturePermissions.state(required: both, probe: granted).paneToOpen == nil)

        let noAX = FakeProbe([.accessibility: .denied, .inputMonitoring: .granted])
        let missingAX = GesturePermissions.state(required: both, probe: noAX)
        #expect(missingAX == .missing([.accessibility]))
        #expect(missingAX.paneToOpen?.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        #expect(missingAX.headline == "The gesture needs Accessibility")
        #expect(missingAX.explanation.contains("Privacy & Security → Accessibility"))

        // Never asked yet counts as missing, too: only the pane opens, no prompt.
        let unasked = FakeProbe([.accessibility: .granted])
        let missingInput = GesturePermissions.state(required: both, probe: unasked)
        #expect(missingInput == .missing([.inputMonitoring]))
        #expect(missingInput.paneToOpen?.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")

        let none = FakeProbe([:])
        let missingBoth = GesturePermissions.state(required: both, probe: none)
        #expect(missingBoth == .missing(both))
        #expect(missingBoth.paneToOpen == PrivacyPermission.accessibility.paneURL, "the first one's pane")
        #expect(none.asked == both, "each asked once")
    }
}
