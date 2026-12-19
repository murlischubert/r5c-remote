import Darwin
import Foundation
import Testing
@testable import R5CRemote

/// Memory the system charges to this process, in megabytes.
private func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return status == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
}

@MainActor
@Test func unusedModelIsReleased() async throws {
    var model: AppModel? = try AppModel(defaults: temporaryDefaults())
    weak let released = model
    model?.select(connection: .simulatedVideo)
    try await eventually("live") { model?.isLive == true }
    model = nil
    try await eventually("released") { released == nil }
}

/// R5C_ENDURANCE=60 swift test --filter endurance
@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_ENDURANCE"] != nil))
func enduranceOfSwitchingAndRecording() async throws {
    let rounds = try #require(Int(ProcessInfo.processInfo.environment["R5C_ENDURANCE"] ?? ""))
    let model = try AppModel(defaults: temporaryDefaults())
    model.showsCleanOutput = true
    var settled = 0.0
    for round in 1...rounds {
        model.select(connection: round.isMultiple(of: 2) ? .simulatedPhoto : .simulatedVideo)
        try await eventually("live") { model.info?.mode == (round.isMultiple(of: 2) ? .photo : .video) && model.isLive }
        model.toggleMacRecording()
        model.options.falseColor.toggle()
        try await Task.sleep(for: .milliseconds(250))
        model.toggleMacRecording()
        try await eventually("saved") { model.session.items.count == round }
        #expect(model.errorText == nil)
        if round == rounds / 4 { settled = footprint() }
        if round.isMultiple(of: max(1, rounds / 8)) { print("BENCH endurance round \(round): \(Int(footprint())) MB") }
    }
    #expect(footprint() - settled < 60)
}
