import AppIntents
import SwiftUI
import WidgetKit

@available(iOS 18.0, *)
enum Root2LaunchTarget: String, AppEnum {
    case camera

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "root2 screen")
    static let caseDisplayRepresentations: [Root2LaunchTarget: DisplayRepresentation] = [
        .camera: "Camera"
    ]
}

@available(iOS 18.0, *)
struct OpenRoot2Intent: AppIntent, OpenIntent {
    static let title: LocalizedStringResource = "Open root2"

    @Parameter(title: "Screen")
    var target: Root2LaunchTarget

    init() {
        target = .camera
    }

    init(target: Root2LaunchTarget) {
        self.target = target
    }
}

@available(iOS 18.0, *)
struct Root2ControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.hubgre.root2.open-control") {
            ControlWidgetButton(action: OpenRoot2Intent(target: .camera)) {
                Label("root2", systemImage: "camera.fill")
            }
        }
        .displayName("Open root2")
        .description("Open the root2 camera from the Lock Screen.")
    }
}

@main
struct Root2ControlWidgetBundle: WidgetBundle {
    var body: some Widget {
        if #available(iOS 18.0, *) {
            Root2ControlWidget()
        }
    }
}
