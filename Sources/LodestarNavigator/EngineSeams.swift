import AppKit
import LodestarConfig
import LodestarEngine
import LodestarRecords
import LodestarShell
import LodestarWindows

package protocol EngineActions: AnyObject {
    func focusedAppInfo() -> (pid: pid_t, name: String)?
    func summon(_ target: GraphTarget, beside: Bool, via route: Observations.Route,
                phrase: LodePhase.Phrase?)
    func maximizeFocused(beside: Bool)
    func flipOrientation()
    func undoLayout()
    func redoLayout()
    func indexJump(_ digit: Int)
    func reorderFocused(toDigit digit: Int)
    func moveFocusedDisplay(direction: Int, beside: Bool)
    func graphGuideRows(_ node: GraphNode) -> [GuideRow]
    func icon(forAppNamed name: String) -> NSImage?
    func graphCheatRows(_ node: GraphNode, prefix: [String]) -> [GuideRow]
    func breathGuide(prefix: String) -> [GuideRow]
    func savedLayouts() -> [StarMap.Layout]
    func indexBadgeItems() -> [(index: Int, frame: CGRect)]
    func placedApps() -> [String]
    func breathChain(_ letters: [String]) -> ChainStep
    func bindBreath(_ letters: [String]) -> ChainStep
    func deleteBreathStep(_ letters: [String]) -> ChainStep
    func updateLatestBreath() -> ChainStep
}

extension Actions: EngineActions {}

package protocol BarSurface: AnyObject {
    var isVisible: Bool { get }
    func show()
    func hide()
    var keysShown: Bool { get }
    func toggleKeys(_ sections: [CheatSheet.Section])
    func hideKeys()
}

extension BarSurface {
    var keysShown: Bool {
        false
    }

    package func toggleKeys(_: [CheatSheet.Section]) {}
    func hideKeys() {}
}

package protocol SearcherSurface: BarSurface {
    func showWindowChooser(pid: pid_t, appName: String)
    func showLetter(_ letters: [String], opens: Bool, done: @escaping () -> Void)
}

package protocol WebBarSurface: BarSurface {
    var config: Config { get set }
}

extension SearcherController: SearcherSurface {}
extension WebBarController: WebBarSurface {}
extension CommandsBarController: BarSurface {}
