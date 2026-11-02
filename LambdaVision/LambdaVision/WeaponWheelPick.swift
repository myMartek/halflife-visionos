//
//  WeaponWheelPick.swift
//  LambdaVision
//
//  What a wheel pick does in the running game. Kept out of WeaponWheel.swift so
//  that file stays free of the engine and the host probe (Tools/HandsProbe) can
//  compile it on the Mac.
//

extension WeaponWheel {
    /// Does a pick: the console line, or for a spot to mark, the store (and a
    /// blip so you know it took, since the wheel is gone by then).
    nonisolated static func perform(_ action: Action) {
        if action == .markShot {
            Task { @MainActor in
                if ChapterShotStore.shared.markHere() != nil {
                    _ = "play buttons/blip2".withCString { lambda_gl_worker_cmd($0) }
                }
            }
            return
        }
        _ = command(for: action).withCString { lambda_gl_worker_cmd($0) }
    }
}
