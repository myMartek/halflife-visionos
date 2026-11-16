//
//  ReticleCalibration.swift
//  LambdaVision
//
//  A test build's tool for finding the reticle's depth by eye: while
//  `enabled`, the left controller's grip draws the reticle 5 cm nearer, the
//  right one's 5 cm farther, the offset shows beside it and is kept (and
//  written to Documents/sense-log.txt with the distance it was set at). Use
//  then moves to the right stick's click. Off in a normal build; the offset
//  found becomes the default. (A factor first: it fitted one distance only.)
//

import Foundation

nonisolated enum ReticleCalibration {
    /// This build is the calibration build.
    static let enabled = false
    static let step: Float = 0.05
    private static let key = "avpplay.reticleDepthOffset"

    /// The offset kept from a calibration, else the default.
    static var stored: Float { 0 }   // this test build: no offset, the eye switch instead

    /// Left grip: the app's layers from the engine's eyes or the true ones.
    static func toggleEyes() {
        Renderer.overlaysUseEngineEyes.toggle()
        SenseLog.write("overlay eyes: \(Renderer.overlaysUseEngineEyes ? "engine" : "true") at \(String(format: "%.2f", HEVHUD.lastReticleRange)) m")
    }

    static func nudge(_ steps: Float) {
        let v = min(max(HEVHUD.reticleDepthOffset + steps * step, -1.5), 1.5)
        HEVHUD.reticleDepthOffset = (v * 100).rounded() / 100
        UserDefaults.standard.set(HEVHUD.reticleDepthOffset, forKey: key)
        SenseLog.write(String(format: "reticle depth offset %+.2f m at %.2f m", HEVHUD.reticleDepthOffset,
                              HEVHUD.lastReticleRange))
    }
}
