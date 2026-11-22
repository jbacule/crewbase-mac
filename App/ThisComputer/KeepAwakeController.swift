import AppKit
import CrewbaseCore
import IOKit.ps
import IOKit.pwr_mgt
import Observation

/// Keep This Computer Awake (PRD 7.16): holds a "prevent user idle system sleep" assertion while on power
/// (or on battery with Also on Battery) whenever a run is active or a routine is due within 24 hours.
/// The display can still sleep. Re-checked when runs, routines, settings or the power source change, and
/// every minute (the 24-hour window moves).
@MainActor
final class KeepAwakeController {
    static let assertionName = "Crewbase: keeping routines and agent runs on time"

    private unowned let model: AppModel
    private var assertionID: IOPMAssertionID = 0
    private(set) var held = false
    private var powerSource: CFRunLoopSource?
    private var timer: Timer?

    init(model: AppModel) {
        self.model = model
    }

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let controller = Unmanaged<KeepAwakeController>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { controller.evaluate() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        track()
    }

    private func track() {
        withObservationTracking {
            _ = model.busyThreads.isEmpty
            _ = model.upcomingRoutine
            _ = model.appBehavior
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.evaluate()
                self?.track()
            }
        }
        evaluate()
    }

    static func currentPowerSource() -> PowerSource {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return .unknown }
        switch type {
        case kIOPSACPowerValue: return .ac
        case kIOPSBatteryPowerValue: return .battery
        default: return .unknown
        }
    }

    func evaluate() {
        let settings = model.appBehavior
        let input = KeepAwakePolicy.Input(enabled: settings.keepAwake, alsoOnBattery: settings.keepAwakeOnBattery,
                                          power: Self.currentPowerSource(), nextRoutineAt: model.upcomingRoutine?.nextRun,
                                          runActive: model.runsActive)
        let reason = KeepAwakePolicy.reason(input)
        if model.keepAwakeReason != reason { model.keepAwakeReason = reason }
        if reason != nil, !held {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                     IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     Self.assertionName as CFString, &id)
            if result == kIOReturnSuccess {
                assertionID = id
                held = true
                log.info("Keep awake: assertion held (\(reason?.rawValue ?? "-", privacy: .public), power \(input.power.rawValue, privacy: .public))")
            } else {
                log.error("Keep awake: assertion failed \(result)")
            }
        } else if reason == nil, held {
            IOPMAssertionRelease(assertionID)
            held = false
            assertionID = 0
            log.info("Keep awake: assertion released")
        }
    }

    func stop() {
        if held { IOPMAssertionRelease(assertionID) }
        held = false
        timer?.invalidate()
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .defaultMode) }
    }
}
