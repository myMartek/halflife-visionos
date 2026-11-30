//
//  LVRoomBoundary.swift
//  LambdaVision
//
//  The play area in the game: how near the player is to its edge, and the see-through wall shown for it.
//  Adapted from Klepton (MIT, Copyright (c) 2026 Max Thomas; license text THIRD-PARTY-LICENSES.md), fork
//  https://github.com/myMartek/Klepton branch avp-play, toolchain 973 (0530d51), visionos/Sources/KleptonBoundary.swift,
//  by way of Skyrim VR's VXRoomBoundary.swift. The same rules and the same look; what differs is where it is drawn:
//
//  - Its own Metal 4 pass after the gun, the body and the HEV holograms (Renderer.render), both eyes at once by vertex
//    amplification through the drawable's rate map, like ArmPass. No depth test: the wall lies over everything.
//  - Only the wall. Klepton's other choice, the game turning see-through so the room shows, needs a mixed space, and
//    this app's spaces are full or progressive (the portal), where a faded picture would show black: "Fade out" draws
//    the wall instead, as Klepton and Skyrim do in a full space. The progressive portal keeps the wall too, as
//    Klepton's does: the game still fills the view ahead.
//
//  - wall: a see-through grid on the edge of the area, barely there when the head comes within 35 cm of it (a hand
//    25 cm), clearer the nearer, and lit only round the part that is near; never more than about half opaque.
//
//  Only the distance across the floor counts: the area is a shape on the floor, so a hand or controller held low or
//  swung at the floor never sets it off. The room is found through this app's own world anchor for it
//  (KLRoomStore.anchors), which the start window's check (KLRoomFlow, purpose .check) has made sure exists. Until it
//  comes back nothing is shown. Stationary: a circle 1.5 m across round the head at the first frame of each start.
//

import ARKit
import CompositorServices
import Foundation
import Metal
import simd

nonisolated final class LVRoomBoundary: @unchecked Sendable {
    private let lock = NSLock()
    fileprivate struct Active {
        let room: KLRoomRecord
        var rawFromRoom: simd_float4x4
        let sdf: [Float]
        let wallVerts: MTLBuffer?
        let wallCount: Int
    }
    private var active: Active?
    private let device: MTLDevice
    private let rooms: [KLRoomRecord]
    private let anchorRoom: [UUID: UUID]
    private let mode: KLRoomGuard.Mode
    let stationary: Bool
    private var placed: [UUID: (room: KLRoomRecord, rawFromRoom: simd_float4x4)] = [:]
    private var sdfOf: [UUID: [Float]] = [:]
    private var lastHead: SIMD3<Float>?
    private var nextRoomCheck = 0
    private var watching = false
    private var said = Set<String>()
    private var lastNear: Float = 0
    private var centred = false

    // GPU: the pipeline (RoomBoundaryShaders.metal in the default library), an argument table, and one uniform
    // block per frame in flight.
    private let pipeline: MTLRenderPipelineState
    private let table: MTL4ArgumentTable
    private let uniforms: MTLBuffer
    private static let uniformStride = 256
    private let slots: Int
    private let layered: Bool

    private struct Uniforms {
        var mvp: (simd_float4x4, simd_float4x4)
        var near: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var color: SIMD4<Float>
        var limits: SIMD4<Float>
    }

    /// nil where there is nothing to show: the play area is off, its edge set to show nothing, no room is measured,
    /// or the pass could not be made.
    static func make(device: MTLDevice, layerRenderer: LayerRenderer, slots: Int) -> LVRoomBoundary? {
        guard KLRoomGuard.enabled else { roomLog("[room] play area: off in this game"); return nil }
        let mode = KLRoomGuard.mode
        guard mode != .off else { roomLog("[room] play area: shown as nothing (the setting)"); return nil }
        let stationary = KLRoomGuard.style == .stationary
        let rooms = stationary ? [] : KLRoomStore.load()
        guard stationary || !rooms.isEmpty else { roomLog("[room] play area: no room measured — nothing to show"); return nil }
        guard let library = device.makeDefaultLibrary(),
              let v = library.makeFunction(name: "roomWallVertex"), let f = library.makeFunction(name: "roomWallFragment") else {
            roomLog("[room] play area: the wall's shaders are missing — nothing shown")
            return nil
        }
        let d = MTLRenderPipelineDescriptor()
        d.label = "Play area wall"
        d.vertexFunction = v
        d.fragmentFunction = f
        d.rasterSampleCount = 1
        d.maxVertexAmplificationCount = layerRenderer.properties.viewCount
        let c = d.colorAttachments[0]!
        c.pixelFormat = layerRenderer.configuration.colorFormat
        c.isBlendingEnabled = true
        c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
        c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
        c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        let td = MTL4ArgumentTableDescriptor()
        td.maxBufferBindCount = 2
        guard let pipe = try? device.makeRenderPipelineState(descriptor: d),
              let table = try? device.makeArgumentTable(descriptor: td),
              let buf = device.makeBuffer(length: uniformStride * max(slots, 1), options: .storageModeShared) else {
            roomLog("[room] play area: the wall's pipeline failed to build — nothing shown")
            return nil
        }
        buf.label = "Play area uniforms"
        return LVRoomBoundary(device: device, mode: mode, rooms: rooms, stationary: stationary, pipeline: pipe, table: table,
                              uniforms: buf, slots: max(slots, 1), layered: layerRenderer.configuration.layout == .layered)
    }

    private init(device: MTLDevice, mode: KLRoomGuard.Mode, rooms: [KLRoomRecord], stationary: Bool,
                 pipeline: MTLRenderPipelineState, table: MTL4ArgumentTable, uniforms: MTLBuffer, slots: Int, layered: Bool) {
        self.device = device
        self.mode = mode
        self.rooms = rooms
        self.stationary = stationary
        self.pipeline = pipeline
        self.table = table
        self.uniforms = uniforms
        self.slots = slots
        self.layered = layered
        var map: [UUID: UUID] = [:]
        for (room, anchor) in KLRoomStore.anchors { map[anchor] = room }
        anchorRoom = map
        if stationary {
            roomLog("[room] play area: stationary, a circle of %.2f m round the player, shown as %@", KLRoomGuard.stationaryRadius, mode.rawValue)
        } else {
            roomLog("[room] play area: shown as %@, %d measured room(s), this app knows %d of them", mode.rawValue, rooms.count, map.count)
        }
        if mode == .room { roomLog("[room] play area: this game's spaces show no room — the wall is drawn instead of the fade") }
    }

    /// The anchors visionOS hands back: one of ours means we are in that room.
    func watch(_ world: WorldTrackingProvider) {
        guard !watching, !stationary else { return }
        watching = true
        Task.detached { [weak self] in
            for await u in world.anchorUpdates {
                guard let self else { return }
                self.anchorUpdate(u.anchor, removed: u.event == .removed)
            }
        }
    }

    private func anchorUpdate(_ a: WorldAnchor, removed: Bool) {
        guard let roomID = anchorRoom[a.id], let room = rooms.first(where: { $0.id == roomID }) else { return }
        lock.lock(); let current = active; lock.unlock()
        if removed || !a.isTracked {
            if current?.room.id == roomID { roomLog("[room] play area: the room's anchor is not tracked now — the edge holds where it was") }
            return
        }
        // on this space's floor (its origin is on it): the anchor's own height was 2 m off once in Klepton (2026-10-17)
        var m = a.originFromAnchorTransform
        if abs(m.columns.3.y) > 0.05 { roomLog("[room] play area: the room's anchor is %.2f m above this space's floor — put on the floor", m.columns.3.y) }
        m.columns.3.y = 0
        lock.lock(); placed[roomID] = (room, m); let head = lastHead; lock.unlock()
        if let cur = current, cur.room.id == roomID {
            lock.lock(); if active?.room.id == roomID { active?.rawFromRoom = m }; lock.unlock()
            return
        }
        // another measured room: only when the head is in it and not in the current one (Klepton: Spatial Zombies, 2026-10-28)
        if let cur = current {
            guard let head, contains(room, m, head), !contains(cur.room, cur.rawFromRoom, head) else { return }
        }
        activate(room, m)
    }

    private func contains(_ room: KLRoomRecord, _ rawFromRoom: simd_float4x4, _ head: SIMD3<Float>) -> Bool {
        lock.lock(); var sdf = sdfOf[room.id]; lock.unlock()
        if sdf == nil {
            let mask = room.playMask()
            var f = [Float](repeating: 0, count: mask.count)
            mask.withUnsafeBufferPointer { m in f.withUnsafeMutableBufferPointer { o in kl_room_sdf(room.grid, m.baseAddress, o.baseAddress) } }
            lock.lock(); sdfOf[room.id] = f; lock.unlock()
            sdf = f
        }
        let r = rawFromRoom.inverse * SIMD4<Float>(head, 1)
        return sdf!.withUnsafeBufferPointer { kl_room_sdf_at(room.grid, $0.baseAddress, r.x, r.z) } > 0
    }

    private func activate(_ room: KLRoomRecord, _ m: simd_float4x4) {
        let mask = room.playMask()
        var sdf = [Float](repeating: 0, count: mask.count)
        mask.withUnsafeBufferPointer { p in sdf.withUnsafeMutableBufferPointer { s in kl_room_sdf(room.grid, p.baseAddress, s.baseAddress) } }
        let (buf, count) = makeWalls(room, mask: mask)
        lock.lock()
        active = Active(room: room, rawFromRoom: m, sdf: sdf, wallVerts: buf, wallCount: count)
        sdfOf[room.id] = sdf
        lock.unlock()
        roomLog("[room] play area: in room %@ (%.1f m², %d wall vertices)", room.id.uuidString, room.areaM2, count)
    }

    private func roomCheck(_ head: SIMD3<Float>, _ a: Active) {
        lock.lock()
        lastHead = head
        nextRoomCheck -= 1
        let due = nextRoomCheck <= 0
        if due { nextRoomCheck = 45 }
        let others = placed.values.filter { $0.room.id != a.room.id }
        lock.unlock()
        guard due, !stationary, !others.isEmpty, !contains(a.room, a.rawFromRoom, head) else { return }
        if let o = others.first(where: { contains($0.room, $0.rawFromRoom, head) }) {
            roomLog("[room] play area: the head is in room %@, not in %@ — switching", o.room.id.uuidString, a.room.id.uuidString)
            activate(o.room, o.rawFromRoom)
        }
    }

    /// The edge of the area as walls 2.6 m high, in the room's frame: x, y, z and the distance along the edge (for the grid).
    private func makeWalls(_ room: KLRoomRecord, mask: [UInt8]) -> (MTLBuffer?, Int) {
        var pts = [Float](repeating: 0, count: 2 * 40000)
        var lens = [Int32](repeating: 0, count: 256)
        let g = room.grid
        let loops = mask.withUnsafeBufferPointer { m in
            pts.withUnsafeMutableBufferPointer { p in
                lens.withUnsafeMutableBufferPointer { l in kl_room_contours(g, m.baseAddress, p.baseAddress, 40000, l.baseAddress, 256) }
            }
        }
        guard loops > 0 else { return (nil, 0) }
        var v: [SIMD4<Float>] = []
        var start = 0
        for k in 0..<Int(loops) {
            let n = Int(lens[k])
            var loop: [SIMD2<Float>] = []
            for i in 0..<n {
                let p = SIMD2<Float>(pts[2 * (start + i)], pts[2 * (start + i) + 1])
                if let last = loop.last, simd_distance(last, p) < 0.08 { continue }
                loop.append(p)
            }
            start += n
            guard loop.count >= 3 else { continue }
            var s: Float = 0
            for i in 0..<loop.count {
                let a = loop[i], b = loop[(i + 1) % loop.count]
                let l = simd_distance(a, b)
                let a0 = SIMD4<Float>(a.x, 0, a.y, s), a1 = SIMD4<Float>(a.x, 2.6, a.y, s)
                let b0 = SIMD4<Float>(b.x, 0, b.y, s + l), b1 = SIMD4<Float>(b.x, 2.6, b.y, s + l)
                v += [a0, b0, b1, a0, b1, a1]
                s += l
            }
        }
        guard !v.isEmpty else { return (nil, 0) }
        let buf = device.makeBuffer(bytes: v, length: v.count * MemoryLayout<SIMD4<Float>>.stride, options: .storageModeShared)
        buf?.label = "Play area wall"
        return (buf, v.count)
    }

    /// Stationary: a circle round the head (ARKit's frame), on the floor below it, put there at the first frame with a head.
    private func centre(at head: SIMD3<Float>) {
        let r = KLRoomGuard.stationaryRadius
        let g = kl_room_grid_make(0, 0, r + 0.6, 0.05)
        var mask = [UInt8](repeating: 0, count: Int(kl_room_cells(g)))
        var ring: [Float] = []
        for k in 0..<96 { let a = Float(k) / 96 * 2 * .pi; ring += [r * cos(a), r * sin(a)] }
        mask.withUnsafeMutableBufferPointer { m in ring.withUnsafeMutableBufferPointer { p in kl_room_fill_polygon(g, m.baseAddress, p.baseAddress, 96, 1) } }
        let room = KLRoomRecord(id: UUID(), created: Date(), updated: Date(), cell: g.cell, x0: g.x0, z0: g.z0,
                                w: g.w, h: g.h, play: KLRoomRecord.pack(mask, bit: 1), obstacles: Data(), walls: [])
        var sdf = [Float](repeating: 0, count: mask.count)
        mask.withUnsafeBufferPointer { m in sdf.withUnsafeMutableBufferPointer { s in kl_room_sdf(g, m.baseAddress, s.baseAddress) } }
        let (buf, count) = makeWalls(room, mask: mask)
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4<Float>(head.x, 0, head.z, 1)
        lock.lock(); active = Active(room: room, rawFromRoom: m, sdf: sdf, wallVerts: buf, wallCount: count); lock.unlock()
        roomLog("[room] play area: stationary circle centred at (%.2f, %.2f)", head.x, head.z)
    }

    private func sayOnce(_ key: String, _ s: String) { if said.insert(key).inserted { roomLog("[room] play area: %@", s) } }

    /// What this frame shows, worked out once for both eyes: nil when nothing. `head` and `hands` in ARKit's frame
    /// (the immersive space's origin, which is where the drawable's views are placed too).
    struct FrameState { fileprivate let a: Active; fileprivate let near: [SIMD4<Float>]; fileprivate let walls: MTLBuffer }
    func prepare(head: SIMD3<Float>, hands: [SIMD3<Float>]) -> FrameState? {
        if stationary, !centred { centred = true; centre(at: head) }
        lock.lock(); let a = active; lock.unlock()
        guard let a, let walls = a.wallVerts, a.wallCount > 0 else { return nil }
        roomCheck(head, a)
        let roomFromRaw = a.rawFromRoom.inverse
        var near: [SIMD4<Float>] = []
        var most: Float = 0
        for (k, p) in ([head] + hands.prefix(2)).enumerated() {
            let r = roomFromRaw * SIMD4<Float>(p, 1)
            let d = a.sdf.withUnsafeBufferPointer { s in kl_room_sdf_at(a.room.grid, s.baseAddress, r.x, r.z) }
            let start: Float = k == 0 ? 0.35 : 0.25
            var t = max(0, min(1, (start - d) / start))
            t = t * t * (3 - 2 * t)
            most = max(most, t)
            near.append(SIMD4<Float>(r.x, r.y, r.z, t))
        }
        while near.count < 3 { near.append(.zero) }
        if most > 0.6 && lastNear <= 0.6 { roomLog("[room] play area: near the edge (%.2f)", most) }
        lastNear = most
        guard most > 0.002 else { return nil }
        sayOnce("wall", "a wall at the edge")
        return FrameState(a: a, near: near, walls: walls)
    }

    /// What the pass reads, for this frame's residency set (Metal 4 tracks nothing by itself).
    func residentResources(_ s: FrameState) -> [MTLResource] { [s.walls, uniforms] }

    /// Both eyes in one pass over the finished drawable: `viewProjections` as the eyes were drawn with (world → clip).
    func encode(_ s: FrameState, commandBuffer: MTL4CommandBuffer, drawable: LayerRenderer.Drawable,
                viewProjections: [simd_float4x4], slot: Int) {
        guard !viewProjections.isEmpty else { return }
        let vp0 = viewProjections[0], vp1 = viewProjections[min(1, viewProjections.count - 1)]
        var u = Uniforms(mvp: (vp0 * s.a.rawFromRoom, vp1 * s.a.rawFromRoom),
                         near: (s.near[0], s.near[1], s.near[2]),
                         color: SIMD4<Float>(0.45, 0.72, 1.0, 1), limits: SIMD4<Float>(0.55, 0, 0, 0))
        let offset = Self.uniformStride * (slot % slots)
        memcpy(uniforms.contents() + offset, &u, MemoryLayout<Uniforms>.size)

        let rpd = MTL4RenderPassDescriptor()
        rpd.colorAttachments[0].texture = drawable.colorTextures[0]
        rpd.colorAttachments[0].loadAction = .load
        rpd.colorAttachments[0].storeAction = .store
        rpd.rasterizationRateMap = drawable.rasterizationRateMaps.first
        if layered { rpd.renderTargetArrayLength = drawable.views.count }
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return }
        enc.label = "Play area"
        // after the earlier passes' colour writes on the same queue (MTL4 = no hazard tracking)
        enc.barrier(afterQueueStages: .all, beforeStages: .fragment, visibilityOptions: .device)
        enc.setViewports(drawable.views.map { $0.textureMap.viewport })
        if drawable.views.count > 1 {
            enc.setVertexAmplificationCount((0..<drawable.views.count).map {
                MTLVertexAmplificationViewMapping(viewportArrayIndexOffset: UInt32($0), renderTargetArrayIndexOffset: UInt32($0))
            })
        }
        enc.setRenderPipelineState(pipeline)
        enc.setCullMode(.none)
        enc.setArgumentTable(table, stages: [.vertex, .fragment])
        table.setAddress(s.walls.gpuAddress, index: 0)
        table.setAddress(uniforms.gpuAddress + UInt64(offset), index: 1)
        enc.drawPrimitives(primitiveType: .triangle, vertexStart: 0, vertexCount: s.a.wallCount)
        enc.endEncoding()
    }
}
