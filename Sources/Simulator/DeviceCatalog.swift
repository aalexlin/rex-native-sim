import Foundation

struct SimulatorChoice: Encodable {
    let id: UUID
    let name: String
    let runtime: String
    let state: String
    let lastBootedAt: String?
    let lastUsed: Bool

    enum CodingKeys: String, CodingKey { case id, name, runtime, state, lastUsed }

    static var lastSelection: UUID? {
        get { UserDefaults(suiteName: "rex-sim")?.string(forKey: "lastSelectedDevice").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults(suiteName: "rex-sim")?.set(newValue?.uuidString, forKey: "lastSelectedDevice") }
    }

    static func choices(from json: Data, last: UUID?) throws -> [Self] {
        struct Entry: Decodable {
            let udid: UUID
            let name, state, deviceTypeIdentifier: String
            let lastBootedAt: String?
            let isAvailable: Bool
        }
        struct Catalog: Decodable { let devices: [String: [Entry]] }
        let catalog = try JSONDecoder().decode(Catalog.self, from: json)
        var choices: [Self] = []
        for (key, devices) in catalog.devices {
            let prefix = "com.apple.CoreSimulator.SimRuntime."
            guard key.hasPrefix(prefix) else { continue }
            let parts = key.dropFirst(prefix.count).split(separator: "-")
            guard parts.count >= 2, parts[0] == "iOS" || parts[0] == "watchOS" else { continue }
            let label = "\(parts[0]) \(parts.dropFirst().joined(separator: "."))"
            for device in devices where device.isAvailable {
                let type = device.deviceTypeIdentifier.components(separatedBy: ".").last ?? ""
                guard ["iPhone", "iPad", "Apple-Watch"].contains(where: type.hasPrefix) else { continue }
                choices.append(Self(id: device.udid, name: device.name, runtime: label, state: device.state,
                                    lastBootedAt: device.lastBootedAt, lastUsed: device.udid == last))
            }
        }
        return choices.sorted {
            if ($0.state == "Booted") != ($1.state == "Booted") { return $0.state == "Booted" }
            if $0.lastUsed != $1.lastUsed { return $0.lastUsed }
            let names = $0.name.localizedStandardCompare($1.name)
            if names != .orderedSame { return names == .orderedAscending }
            let versions = $0.runtime.localizedStandardCompare($1.runtime)
            if versions != .orderedSame { return versions == .orderedDescending }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    static func list() throws -> [Self] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "list", "devices", "available", "--json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ViewerError("Cannot list simulator devices.") }
        return try choices(from: data, last: lastSelection)
    }

    static func selected(_ id: UUID) throws -> Self {
        guard let choice = try list().first(where: { $0.id == id }) else {
            throw ViewerError("The selected simulator is no longer available.")
        }
        return choice
    }

    private static func startCommand(_ args: [String], output: FileHandle) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl"] + args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()
        return process
    }

    static func startBoot(_ id: UUID, output: FileHandle, startIfNeeded: Bool = true) throws -> Process {
        try startCommand(["bootstatus", id.uuidString] + (startIfNeeded ? ["-b"] : []), output: output)
    }

    static func command(_ args: [String], output: FileHandle) throws -> Int32 {
        let process = try startCommand(args, output: output)
        process.waitUntilExit()
        return process.terminationStatus
    }

    func boot() throws {
        let process = try Self.startBoot(id, output: .standardError)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ViewerError("Could not start \(name).") }
    }
}
