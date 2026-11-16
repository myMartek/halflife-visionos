//
//  ReticleCalibration.swift
//  LambdaVision
//
//  A test build's tool for finding the reticle's depth by eye: while
//  `enabled`, the left controller's grip draws the reticle 2 % nearer, the
//  right one's 2 % farther, the factor shows beside it and is kept (and
//  written to Documents/sense-log.txt). Use then moves to the right stick's
//  click. Off in a normal build; the factor found becomes the default.
//

import Foundation

nonisolated enum ReticleCalibration {
    /// This build is the calibration build.
    static let enabled = true
    static let step: Float = 0.02
    private static let key = "avpplay.reticleDepthScale"

    /// The factor kept from a calibration, else the default.
    static var stored: Float {
        let v = UserDefaults.standard.float(forKey: key)
        return v > 0.3 && v < 2 ? v : 1
    }

    static func nudge(_ steps: Float) {
        let v = min(max(HEVHUD.reticleDepthScale + steps * step, 0.5), 1.5)
        HEVHUD.reticleDepthScale = (v * 100).rounded() / 100
        UserDefaults.standard.set(HEVHUD.reticleDepthScale, forKey: key)
        SenseLog.write(String(format: "reticle depth scale %.2f", HEVHUD.reticleDepthScale))
    }
}
