import Foundation
import Darwin

extension Delegate {
    /// Used only by scripts/measure.py on an isolated, pre-seeded MOCK runtime.
    func measureMock() {
        guard ProcessInfo.processInfo.environment["INOTCH_BRAIN"] != nil,
              ProcessInfo.processInfo.environment["INOTCH_SUPPORT"] != nil else { exit(64) }
        afterStorage(timeout: 120) { [self] in
            guard model.cards.count == 1, let card = model.current, card.id == "codex:MOCK_benchmark",
                  card.session.hasMockEvents, card.session.unsnappedCount == 1000 else { exit(1) }
            model.snap()
            afterStorage(timeout: 120) { [self] in
                guard model.current?.session.unsnappedCount == 0,
                      model.current?.states[.soul] == .synced else { exit(1) }
                let tailStart = ProcessInfo.processInfo.systemUptime
                let tailCPU = clock()
                func waitForIdle() {
                    let now = ProcessInfo.processInfo.systemUptime
                    if actionWindow != nil {
                        guard now-tailStart < 15 else { exit(1) }
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.05) { waitForIdle() }
                        return
                    }
                    let tail = now-tailStart
                    let percent = 100*Double(clock()-tailCPU)/Double(CLOCKS_PER_SEC)/max(tail,0.001)
                    print("action_tail_seconds=\(tail)\naction_tail_cpu_percent_one_core=\(percent)")
                    sampleIdle()
                }
                waitForIdle()
            }
        }
    }

    private func sampleIdle() {
        let cpuStart = clock()
        let timeStart = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now()+5) { [self] in
            guard actionWindow == nil else { exit(1) }
            let seconds = ProcessInfo.processInfo.systemUptime-timeStart
            let cpuPercent = 100*Double(clock()-cpuStart)/Double(CLOCKS_PER_SEC)/seconds
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
                }
            }
            guard status == KERN_SUCCESS else { exit(1) }
            print("idle_seconds=\(seconds)\nidle_cpu_percent_one_core=\(cpuPercent)\nresident_bytes=\(info.resident_size)")
            exit(0)
        }
    }
}
