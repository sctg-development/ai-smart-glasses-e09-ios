import Foundation
import Observation

// MARK: - Experiment framework
//
// An *experiment* is a scripted measurement with a fixed protocol, a numeric parameter or two, human-readable
// progress, and a JSON report on disk. The set of experiments is the app's whole purpose: each one answers a
// question that could not be answered from a Mac (see docs/EXPERIMENTS.md for the question behind each).
//
// Experiments are plain values (`ExperimentSpec`) rather than a class hierarchy: `@Observable` and subclassing
// do not mix well, and a spec plus an async function is all an experiment needs.

/// A numeric parameter the tester can change before running an experiment.
struct ExperimentParameter: Identifiable {
    /// Key under which the value is passed to the experiment and stored in its report.
    let key: String
    let label: String
    let unit: String
    let defaultValue: Double
    let range: ClosedRange<Double>
    let step: Double

    var id: String { key }
}

/// Static description plus the body of one experiment.
struct ExperimentSpec: Identifiable {
    /// Short identifier, also the file-name prefix of its reports (`microphone`, `wifi`, ...).
    let id: String
    let title: String
    /// One sentence: what it measures.
    let summary: String
    /// What the tester must do (shown above the Run button). Be explicit about side effects on the glasses.
    let instructions: String
    let parameters: [ExperimentParameter]
    /// The experiment itself. It records everything in `context.report` and calls `context.progress(_:)`.
    let body: @MainActor (ExperimentContext) async -> Void
}

/// Everything an experiment can use while it runs.
@MainActor
final class ExperimentContext {
    let environment: LabEnvironment
    let report: ExperimentReport
    /// Parameter values chosen by the tester (defaults for those not changed).
    let parameters: [String: Double]
    private let progressSink: (String) -> Void

    init(environment: LabEnvironment, report: ExperimentReport, parameters: [String: Double], progress: @escaping (String) -> Void) {
        self.environment = environment
        self.report = report
        self.parameters = parameters
        self.progressSink = progress
    }

    /// Shows a progress line to the tester and logs it.
    func progress(_ text: String) {
        progressSink(text)
        environment.log.log(report.experiment, text)
    }

    /// Whether the tester pressed Stop.
    var isCancelled: Bool { Task.isCancelled }

    /// Value of a numeric parameter.
    func value(_ key: String) -> Double { parameters[key] ?? 0 }

    /// Asks the tester a yes/no question (for example "did you hear the tone on the glasses?").
    /// - Returns: the answer, or `nil` if the question was dismissed.
    func ask(_ question: String) async -> Bool? {
        report.note("asked: \(question)")
        let answer = await environment.questions.ask(question)
        report.note("answer: \(answer.map { $0 ? "yes" : "no" } ?? "no answer")")
        return answer
    }

    /// Fails the experiment cleanly when the glasses are not connected.
    /// - Returns: `true` if the experiment can proceed.
    func requireConnection() -> Bool {
        guard environment.ble.isReady else {
            report.verdict(.inconclusive, "the glasses are not connected: connect them from the Glasses screen first")
            return false
        }
        return true
    }
}

/// Runs one experiment and publishes its state to the UI.
@MainActor
@Observable
final class ExperimentRunner: Identifiable {

    enum Status: Equatable {
        case idle
        case running
        case finished(String)        // the overall verdict label
        case stopped
    }

    let spec: ExperimentSpec
    private(set) var status: Status = .idle
    /// The last progress lines, newest last.
    private(set) var progressLines: [String] = []
    private(set) var lastReportURL: URL?
    /// Current parameter values (editable in the UI).
    var parameters: [String: Double]

    @ObservationIgnored private var task: Task<Void, Never>?

    /// Stored (not computed from `spec`) so that the `Identifiable` conformance does not touch main-actor state.
    nonisolated let id: String

    init(spec: ExperimentSpec) {
        self.spec = spec
        self.id = spec.id
        parameters = Dictionary(uniqueKeysWithValues: spec.parameters.map { ($0.key, $0.defaultValue) })
    }

    var isRunning: Bool { status == .running }

    /// Starts the experiment (ignored if it is already running).
    func start(environment: LabEnvironment) {
        guard !isRunning else { return }
        status = .running
        progressLines = []
        let report = ExperimentReport(experiment: spec.id, log: environment.log)
        report.set("parameters", parameters)
        let context = ExperimentContext(environment: environment, report: report, parameters: parameters) { [weak self] line in
            guard let self else { return }
            self.progressLines.append(line)
            if self.progressLines.count > 60 { self.progressLines.removeFirst() }
        }
        task = Task { [weak self] in
            await self?.spec.body(context)
            guard let self else { return }
            let stopped = Task.isCancelled
            if stopped { report.verdict(.inconclusive, "stopped by the tester before the end") }
            self.lastReportURL = report.write()
            self.status = stopped ? .stopped : .finished(report.overall.label)
        }
    }

    /// Asks the running experiment to stop at its next checkpoint.
    func stop() { task?.cancel() }
}

// MARK: - Yes/no questions

/// Lets an experiment ask the tester a question and wait for the answer; the UI shows it as an alert.
@MainActor
@Observable
final class QuestionBroker {
    /// The question currently shown, if any.
    private(set) var pending: String?
    @ObservationIgnored private var continuation: CheckedContinuation<Bool?, Never>?

    /// Shows `question` and suspends until it is answered.
    func ask(_ question: String) async -> Bool? {
        await withCheckedContinuation { continuation in
            self.continuation?.resume(returning: nil)           // a previous unanswered question is dismissed
            self.continuation = continuation
            self.pending = question
        }
    }

    /// Delivers the tester's answer.
    func answer(_ value: Bool?) {
        pending = nil
        continuation?.resume(returning: value)
        continuation = nil
    }
}
