import Foundation
import Observation

// MARK: - Shared environment

/// Owns every long-lived object of the app and hands them to the views and experiments.
///
/// One instance is created at launch (`E09LabApp`). Keeping the objects here, instead of in singletons, makes the
/// dependency of each experiment explicit and keeps the whole app constructible in a test.
@MainActor
@Observable
final class LabEnvironment {
    let log: LabLog
    let settings: LabSettings
    let ble: BLEManager
    let photos: PhotoService
    let wifi: GlassesWifi
    let audio: AudioRouteMonitor
    let network: NetworkWatcher
    let location: LocationAuthorizer
    let events: EventRecorder
    let questions: QuestionBroker
    let background: BackgroundTracker

    /// All experiments, in the order of the list on screen.
    let experiments: [ExperimentRunner]

    init() {
        let log = LabLog()
        let settings = LabSettings()
        let ble = BLEManager(log: log, settings: settings)
        self.log = log
        self.settings = settings
        self.ble = ble
        self.photos = PhotoService(ble: ble, log: log)
        self.wifi = GlassesWifi(log: log)
        self.audio = AudioRouteMonitor(log: log)
        self.network = NetworkWatcher()
        self.location = LocationAuthorizer()
        self.events = EventRecorder()
        self.questions = QuestionBroker()
        self.background = BackgroundTracker(log: log)
        self.experiments = [
            ConnectionExperiment.spec, MicrophoneExperiment.spec, PhotoExperiment.spec, WifiExperiment.spec,
            AudioExperiment.spec, AssistantExperiment.spec,
        ].map(ExperimentRunner.init(spec:))
        events.attach(to: ble)
        network.start()
        log.log("app", "launched; \(ExperimentReport.deviceInfo())")
    }
}
