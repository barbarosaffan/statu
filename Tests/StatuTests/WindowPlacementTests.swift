import CoreGraphics
import Foundation
import Testing
import StatuCore

@Test func windowPresets() {
    let area = CGRect(x: -1200, y: -200, width: 1200, height: 800)
    for preset in WindowPreset.allCases {
        #expect(area.contains(preset.frame(in: area, current: area)))
    }
    #expect(WindowPreset.bottomRight.frame(in: area, current: area) == CGRect(x: -600, y: 200, width: 600, height: 400))
    #expect(WindowPreset.rightWide.frame(in: area, current: area).minX == -800)
    #expect(WindowPreset.center.frame(in: area, current: CGRect(x: 0, y: 0, width: 300, height: 200)).midX == area.midX)
}

@Test func layoutRestoresOnDifferentScreen() throws {
    let area = CGRect(x: 0, y: 30, width: 1000, height: 800)
    let placement = SavedWindowFrame(frame: CGRect(x: 520, y: 30, width: 500, height: 800), area: area, display: 3, desktop: 4)
    let saved = try JSONDecoder().decode(SavedWindowFrame.self, from: JSONEncoder().encode(placement))
    #expect(saved.display == 3)
    #expect(saved.desktop == 4)
    #expect(saved.frame(in: CGRect(x: -800, y: 0, width: 800, height: 600)) == CGRect(x: -400, y: 0, width: 400, height: 600))
}

@Test func layoutSavedBeforeDesktopsStillDecodes() throws {
    let old = Data(#"{"display":1,"relative":[[0.5,0],[0.5,1]]}"#.utf8)
    let saved = try JSONDecoder().decode(SavedWindowFrame.self, from: old)
    #expect(saved.desktop == nil)
    #expect(saved.frame(in: CGRect(x: 0, y: 0, width: 100, height: 100)) == CGRect(x: 50, y: 0, width: 50, height: 100))
}
