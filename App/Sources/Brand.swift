import Foundation
import LightsKit

/// The product's name. It is set once, as APP_NAME in App/project.yml, and read back here.
enum Brand {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Lights"
}

/// A lights scene. SwiftUI has a `Scene` of its own, so views say this.
typealias LightScene = LightsKit.Scene
