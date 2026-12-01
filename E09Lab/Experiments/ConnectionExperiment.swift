import E09Core
import Foundation

// MARK: - E1 — Connection and identity

/// Records what the glasses advertise and expose, and how quickly they answer.
///
/// ## Question it answers
/// On the macOS research tool the glasses were identified by name prefix `E09-` plus manufacturer company identifier
/// `0x05D6` because the `AA12` service is not advertised. Does an **iPhone** see the same advertisement, and does
/// CoreBluetooth on iOS expose the same GATT layout (`AE00`, `AA12`, `180F`)? How fast do queries come back over the
/// iOS stack?
///
/// ## What it does
/// 1. Reads the identity gathered by the connection handshake (project, customer, firmware, capability mask).
/// 2. Stores the advertisement and GATT layout.
/// 3. Compares the proprietary battery answer with the standard Battery Service (`2A19`).
/// 4. Times ten `GET_BATTERY` round trips.
///
/// It sends only read-only queries and changes nothing on the glasses.
enum ConnectionExperiment {

    static let spec = ExperimentSpec(
        id: "connection",
        title: "E1 · Connection & identity",
        summary: "What the iPhone sees of the glasses: advertisement, GATT layout, identity, query latency.",
        instructions: "Connect the glasses from the Glasses screen first. Read-only: nothing is changed on the glasses.",
        parameters: [],
        body: run)

    @MainActor
    static func run(_ context: ExperimentContext) async {
        let report = context.report
        let env = context.environment
        guard context.requireConnection() else { return }

        // 1. Advertisement (only known if this session scanned the device; a reconnect by identifier has none).
        let advertisement = env.ble.connectedAdvertisement
        report.set("advertisement", advertisement)
        let services = advertisement["advertisedServices"] as? [String] ?? []
        if advertisement.isEmpty {
            report.note("no advertisement captured: this connection did not come from this session's scan (reconnect by identifier)")
        } else if services.isEmpty {
            report.verdict(.warn, "AA12 is not advertised: only the name and manufacturer data identify the device")
        } else {
            report.note("advertised services: \(services)")
        }
        if let hex = advertisement["manufacturerDataHex"] as? String, hex.count >= 4 {
            let bytes = stride(from: 0, to: min(hex.count, 4), by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) }
            if bytes.count == 2 {
                report.set("companyIdentifier", String(format: "0x%04X", UInt16(bytes[1]) << 8 | UInt16(bytes[0])))
            }
        }

        // 2. GATT layout actually exposed after connecting.
        report.set("gatt", env.ble.gatt)
        let hasAA12 = env.ble.gatt.contains { ($0["service"] as? String)?.uppercased().contains("AA12") == true }
        report.set("hasAA12Service", hasAA12)
        if !hasAA12 { report.verdict(.fail, "service AA12 is missing after connecting") }

        // 3. Identity from the handshake.
        let identity = env.ble.identity
        report.set("project", identity.project)
        report.set("customer", identity.customer)
        report.set("pidVidHex", identity.pidVidHex)
        report.set("btVersion", identity.btVersion)
        report.set("ispVersion", identity.ispVersion)
        report.set("deviceVersion", identity.deviceVersion)
        report.set("capabilityMask", identity.capabilityMask.map { String(format: "0x%08X", $0) })
        report.set("connectedName", env.ble.connectedName)
        if identity.project == nil { report.note("PID/VID query got no answer") }

        // 4. Battery cross-check: proprietary command against the standard service.
        context.progress("Reading the standard battery level…")
        var standard: Int?
        let token = env.ble.addObserver { notification in
            if case .standardBattery(let level) = notification { standard = level }
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        env.ble.removeObserver(token)
        report.set("batteryProprietaryPercent", env.ble.batteryPercent)
        report.set("batteryStandardPercent", standard)
        if let proprietary = env.ble.batteryPercent, let standard, abs(proprietary - standard) > 5 {
            report.verdict(.warn, "battery levels disagree: proprietary \(proprietary) % vs standard \(standard) %")
        }

        // 5. Query latency.
        var latencies: [Double] = []
        for index in 1...10 {
            if context.isCancelled { return }
            context.progress("Latency probe \(index)/10")
            if let answer = await env.ble.request(E09.Command.getBattery, payload: [E09.Param.none], timeout: 3) {
                latencies.append(answer.latency)
            }
        }
        report.set("batteryQueryLatencySeconds", Stats.summary(latencies))
        if latencies.count < 10 { report.verdict(.warn, "\(10 - latencies.count) of 10 battery queries got no answer") }
        if !report.hasVerdicts { report.verdict(.pass, "identity read, GATT layout as expected, queries answered") }
    }
}
