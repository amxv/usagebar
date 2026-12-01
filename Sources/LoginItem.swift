import ServiceManagement

// Start at Login through SMAppService: the system keeps the setting (System
// Settings > General > Login Items), for this app bundle wherever it lives.
enum StartAtLogin {
    enum State: Equatable { case on, off, needsApproval }

    static func state(_ status: SMAppService.Status) -> State {
        switch status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }

    static var current: State { state(SMAppService.mainApp.status) }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }
}
