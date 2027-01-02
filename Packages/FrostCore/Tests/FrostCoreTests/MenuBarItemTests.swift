import Testing
import CoreGraphics
@testable import FrostCore

@Suite struct MenuBarItemTests {
    func item(title: String = "", bundle: String?, identifier: String? = nil, key: String? = "desc:Item") -> MenuBarItem {
        MenuBarItem(windowID: 1, frame: CGRect(x: 0, y: 0, width: 30, height: 24), isOnScreen: true,
                    windowTitle: title, bundleID: bundle, pid: 42, axDescription: nil, axIdentifier: identifier,
                    identityKey: bundle == nil ? nil : key)
    }

    @Test func identityCombinesBundleAndAXKey() {
        let i = item(title: "Item-0", bundle: "com.example.app", key: "desc:Weather")
        #expect(i.identity == ItemIdentity(bundleID: "com.example.app", key: "desc:Weather"))
    }

    @Test func identityDoesNotNeedATitle() {
        #expect(item(title: "", bundle: "com.example.app").identity != nil)
    }

    @Test func identityIsNilWhileUnresolved() {
        #expect(item(title: "X", bundle: nil).identity == nil)
        #expect(item(bundle: "com.example.app", key: nil).identity == nil)
    }

    @Test func withFrameKeepsEveryOtherAttribute() {
        let original = MenuBarItem(windowID: 7, frame: .zero, isOnScreen: false, windowTitle: "t", bundleID: "b",
                                   pid: 3, axDescription: "d", axTitle: "x", axIdentifier: "i", identityKey: "k")
        let moved = original.with(frame: CGRect(x: 5, y: 0, width: 9, height: 9), isOnScreen: true)
        #expect(moved.axTitle == "x" && moved.axIdentifier == "i" && moved.identityKey == "k")
        #expect(moved.isOnScreen && moved.frame.minX == 5)
    }

    // MARK: Immovable items

    @Test(arguments: [SystemItemRules.clockIdentifier, SystemItemRules.controlCenterIdentifier])
    func clockAndControlCenterAreImmovableByAXIdentifierWithoutTitles(identifier: String) {
        #expect(item(bundle: "com.apple.controlcenter", identifier: identifier).isMovable == false)
    }

    @Test func otherControlCenterModulesAreMovableWithoutTitles() {
        #expect(item(bundle: "com.apple.controlcenter", identifier: "com.apple.menuextra.wifi").isMovable)
    }

    @Test func thirdPartyClockIsMovable() {
        #expect(item(title: "Clock", bundle: "com.example.clock").isMovable)
        #expect(item(bundle: "com.example.clock", identifier: SystemItemRules.clockIdentifier).isMovable)
    }

    @Test func sectionsAreOrderedLeftToRight() {
        #expect(MenuBarSection.leftToRight == [.alwaysHidden, .hidden, .visible])
    }
}
