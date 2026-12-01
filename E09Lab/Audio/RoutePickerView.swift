import AVKit
import SwiftUI

/// SwiftUI wrapper for the system audio-route button (`AVRoutePickerView`).
///
/// This is how an iOS app lets the user choose the glasses as output: the app cannot select a Bluetooth route
/// programmatically, only the user can, through this system control or the Control Centre.
struct RoutePickerView: UIViewRepresentable {

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.tintColor = .tintColor
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
