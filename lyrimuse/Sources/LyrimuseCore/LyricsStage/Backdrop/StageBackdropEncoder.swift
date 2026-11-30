import CoreGraphics
import Foundation
import ImageIO
import Metal
import OSLog
import UniformTypeIdentifiers

private let logger = Logger(subsystem: LyrimuseIdentity.logSubsystem, category: "stage-backdrop")

public enum StageBackdropError: Error, CustomStringConvertible {
    case noDevice
    case noCommandQueue
    case missingFunction(String)
    case textureAllocation
    case commandBuffer(String)

    public var description: String {
        switch self {
        case .noDevice: return "no Metal device"
        case .noCommandQueue: return "cannot create command queue"
        case .missingFunction(let name): return "shader function missing: \(name)"
        case .textureAllocation: return "texture allocation failed"
        case .commandBuffer(let why): return "command buffer failed: \(why)"
        }
    }
}

/// 舞台背景的 GPU 部分(Music.app 里对应 `OffscreenBackdropEncoder`):编着色器、建管线、建纹理,把四个 pass
/// 编进调用方给的命令缓冲。没有状态 —— 封面、过渡、离屏面归 `StageBackdropScene`。同一块 GPU 上的所有视图共用一份
/// (`load`),着色器只编一次。只在主线程用(`load` 的编译在后台)。
public final class StageBackdropEncoder {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    /// 压红 / 蓝色表(33³ RGBA half-float 3D 纹理)。
    public let gradeTexture: MTLTexture
    public let library: MTLLibrary
    private let rotationPipeline: MTLRenderPipelineState
    private let horizontalBlurPipeline: MTLRenderPipelineState
    private let verticalBlurPipeline: MTLRenderPipelineState
    private let bakePipeline: MTLRenderPipelineState
    private var compositePipelines: [UInt: MTLRenderPipelineState] = [:]

    /// 离屏面(旋转结果、模糊中间结果)的格式:半精度浮点,带 alpha 存覆盖率。
    public static let offscreenFormat: MTLPixelFormat = .rgba16Float
    /// 封面纹理:sRGB 编码值按普通 unorm 存(不走 _srgb 格式),着色器里直接在编码值上算(同 AM)。
    public static let artworkFormat: MTLPixelFormat = .rgba8Unorm

    /// 同步编译着色器、建管线。要几十到上百毫秒,别在主线程调(用 `load`)。
    public init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw StageBackdropError.noCommandQueue }
        queue.label = "StageBackdrop"
        commandQueue = queue
        let library = try device.makeLibrary(source: StageBackdropShaders.source, options: MTLCompileOptions())
        self.library = library
        func pipeline(_ label: String, vertex: String, fragment: String, format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            guard let v = library.makeFunction(name: vertex) else { throw StageBackdropError.missingFunction(vertex) }
            guard let f = library.makeFunction(name: fragment) else { throw StageBackdropError.missingFunction(fragment) }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = label
            descriptor.vertexFunction = v
            descriptor.fragmentFunction = f
            descriptor.colorAttachments[0].pixelFormat = format
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        rotationPipeline = try pipeline("rotatingArtworkPipelineState", vertex: "rotation_vertex",
                                        fragment: "rotation_fragment", format: Self.offscreenFormat)
        horizontalBlurPipeline = try pipeline("horizontalBlurPipelineState", vertex: "blur_vertex",
                                              fragment: "gaussianHorizontalBlur", format: Self.offscreenFormat)
        verticalBlurPipeline = try pipeline("verticalBlurPipelineState", vertex: "blur_vertex",
                                            fragment: "gaussianVerticalBlur", format: Self.offscreenFormat)
        bakePipeline = try pipeline("bakePipelineState", vertex: "blur_vertex", fragment: "bake_fragment",
                                    format: Self.artworkFormat)
        gradeTexture = try Self.makeGradeTexture(device: device, table: .amBackdrop())
        _ = try compositePipeline(for: .bgra8Unorm)
    }

    // MARK: - 共用实例

    nonisolated(unsafe) private static var shared: [UInt64: StageBackdropEncoder] = [:]
    nonisolated(unsafe) private static var waiting: [UInt64: [(Result<StageBackdropEncoder, Error>) -> Void]] = [:]

    /// 这块 GPU 上的共用实例:第一次在后台编着色器,编好回主线程交给 `completion`;之后直接给。只在主线程调。
    public static func load(device: MTLDevice, completion: @escaping (Result<StageBackdropEncoder, Error>) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        let key = device.registryID
        if let ready = shared[key] {
            completion(.success(ready))
            return
        }
        if waiting[key] != nil {
            waiting[key]?.append(completion)
            return
        }
        waiting[key] = [completion]
        let box = UncheckedSendable(device)
        DispatchQueue.global(qos: .userInitiated).async {
            let started = Date()
            let result = Result { try StageBackdropEncoder(device: box.value) }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            let delivered = UncheckedSendable(result)
            DispatchQueue.main.async {
                switch delivered.value {
                case .success(let encoder):
                    shared[key] = encoder
                    logger.info("stage-backdrop: pipelines ready device=\(box.value.name, privacy: .public) ms=\(elapsed)")
                case .failure(let error):
                    logger.error("stage-backdrop: pipeline build failed error=\(String(describing: error), privacy: .public)")
                }
                let callbacks = waiting.removeValue(forKey: key) ?? []
                for callback in callbacks { callback(delivered.value) }
            }
        }
    }

    /// 设备被拔掉之后丢掉它的共用实例。
    public static func forget(device: MTLDevice) {
        dispatchPrecondition(condition: .onQueue(.main))
        shared.removeValue(forKey: device.registryID)
    }

    // MARK: - 纹理

    /// 最终合成的管线,按目标的像素格式各建一条(8 位 SDR、浮点 HDR、离屏截图)。
    public func compositePipeline(for format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        if let ready = compositePipelines[format.rawValue] { return ready }
        guard let v = library.makeFunction(name: "blur_vertex") else { throw StageBackdropError.missingFunction("blur_vertex") }
        guard let f = library.makeFunction(name: "composite_fragment") else {
            throw StageBackdropError.missingFunction("composite_fragment")
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "compositePipelineState"
        descriptor.vertexFunction = v
        descriptor.fragmentFunction = f
        descriptor.colorAttachments[0].pixelFormat = format
        let state = try device.makeRenderPipelineState(descriptor: descriptor)
        compositePipelines[format.rawValue] = state
        return state
    }

    private var cpuWritableStorage: MTLStorageMode { device.hasUnifiedMemory ? .shared : .managed }

    static func makeGradeTexture(device: MTLDevice, table: StageBackdropGradeTable) throws -> MTLTexture {
        let n = table.dimension
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = n
        descriptor.height = n
        descriptor.depth = n
        descriptor.usage = .shaderRead
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw StageBackdropError.textureAllocation }
        texture.label = "StageBackdrop.grade"
        table.halfRGBA.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: n * 8, bytesPerImage: n * n * 8)
        }
        return texture
    }

    private func artworkDescriptor(side: Int, renderTarget: Bool) -> MTLTextureDescriptor {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.artworkFormat, width: side, height: side,
                                                                  mipmapped: true)
        descriptor.usage = renderTarget ? [.shaderRead, .renderTarget] : [.shaderRead]
        descriptor.storageMode = renderTarget ? .private : cpuWritableStorage
        return descriptor
    }

    /// 上传一张封面(只写第 0 级;各级 mipmap 由 `encodeMipmaps` 在下一帧的命令缓冲里生成)。
    public func makeArtworkTexture(_ artwork: StageBackdropArtwork) throws -> MTLTexture {
        guard artwork.side > 0, artwork.rgba.count == artwork.side * artwork.side * 4,
              let texture = device.makeTexture(descriptor: artworkDescriptor(side: artwork.side, renderTarget: false)) else {
            throw StageBackdropError.textureAllocation
        }
        texture.label = "StageBackdrop.artwork"
        artwork.rgba.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, artwork.side, artwork.side), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: artwork.side * 4)
        }
        return texture
    }

    /// 过渡途中换封面时,存混合结果的那张(GPU 私有,能当渲染目标)。
    public func makeBakeTarget(side: Int) throws -> MTLTexture {
        guard let texture = device.makeTexture(descriptor: artworkDescriptor(side: side, renderTarget: true)) else {
            throw StageBackdropError.textureAllocation
        }
        texture.label = "StageBackdrop.bake"
        return texture
    }

    /// 离屏面:旋转结果 / 纵向模糊结果用 `primary`,横向模糊的中间结果用 `intermediateBlurredTexture`(同 Music.app 的命名)。
    public final class Offscreen {
        public let primary: MTLTexture
        public let intermediateBlurredTexture: MTLTexture
        public var width: Int { primary.width }
        public var height: Int { primary.height }

        init(primary: MTLTexture, intermediate: MTLTexture) {
            self.primary = primary
            intermediateBlurredTexture = intermediate
        }
    }

    public func makeOffscreen(width: Int, height: Int) throws -> Offscreen {
        func make(_ label: String) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.offscreenFormat, width: width,
                                                                      height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw StageBackdropError.textureAllocation }
            texture.label = label
            return texture
        }
        return Offscreen(primary: try make("StageBackdrop.offscreen"),
                         intermediate: try make("StageBackdrop.intermediateBlurredTexture"))
    }

    // MARK: - 编码

    public func encodeMipmaps(_ commandBuffer: MTLCommandBuffer, textures: [MTLTexture]) {
        let targets = textures.filter { $0.mipmapLevelCount > 1 }
        guard !targets.isEmpty, let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.label = "StageBackdrop.mipmaps"
        for texture in targets { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
    }

    /// 把 from、to 按 `mix` 混成一张存进 `target`(第 0 级,逐纹素)。
    public func encodeBake(_ commandBuffer: MTLCommandBuffer, from: MTLTexture, to: MTLTexture, mix: Double,
                           into target: MTLTexture) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "StageBackdrop.bake"
        encoder.setRenderPipelineState(bakePipeline)
        var value = Float(min(1, max(0, mix)))
        encoder.setFragmentBytes(&value, length: MemoryLayout<Float>.size, index: 0)
        encoder.setFragmentTexture(from, index: 0)
        encoder.setFragmentTexture(to, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// 编一帧的旋转 pass(只画到离屏面,selftest 读回来核几何)。
    public func encodeRotation(_ commandBuffer: MTLCommandBuffer, into target: MTLTexture, uniforms: [UInt8],
                               from: MTLTexture, to: MTLTexture) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "StageBackdrop.rotation"
        encoder.setRenderPipelineState(rotationPipeline)
        uniforms.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.setFragmentTexture(from, index: 0)
        encoder.setFragmentTexture(to, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func encodeBlur(_ commandBuffer: MTLCommandBuffer, pipeline: MTLRenderPipelineState, label: String,
                            source: MTLTexture, target: MTLTexture, kernel: [UInt8]) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = label
        encoder.setRenderPipelineState(pipeline)
        kernel.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// 编完整一帧:旋转 → 横向模糊 → 纵向模糊 → 满分辨率调色合成到 `target`。
    public func encodeFrame(_ commandBuffer: MTLCommandBuffer, target: MTLTexture, offscreen: Offscreen,
                            uniforms: StageBackdropUniforms, kernel: StageBackdropKernel,
                            from: MTLTexture, to: MTLTexture) throws {
        let uniformBytes = uniforms.bytes
        let kernelBytes = StageBackdropBlurUniforms.bytes(for: kernel)
        encodeRotation(commandBuffer, into: offscreen.primary, uniforms: uniformBytes, from: from, to: to)
        encodeBlur(commandBuffer, pipeline: horizontalBlurPipeline, label: "StageBackdrop.horizontalBlur",
                   source: offscreen.primary, target: offscreen.intermediateBlurredTexture, kernel: kernelBytes)
        encodeBlur(commandBuffer, pipeline: verticalBlurPipeline, label: "StageBackdrop.verticalBlur",
                   source: offscreen.intermediateBlurredTexture, target: offscreen.primary, kernel: kernelBytes)
        let composite = try compositePipeline(for: target.pixelFormat)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "StageBackdrop.composite"
        encoder.setRenderPipelineState(composite)
        uniformBytes.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.setFragmentTexture(offscreen.primary, index: 0)
        encoder.setFragmentTexture(gradeTexture, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    // MARK: - 读回(selftest、截图)

    /// 把一张 2D 纹理第 0 级的原始字节读回 CPU(经共享缓冲中转,私有纹理也能读)。同步等 GPU。
    public func readBytes(_ texture: MTLTexture, bytesPerPixel: Int) throws -> [UInt8] {
        let bytesPerRow = texture.width * bytesPerPixel
        let length = bytesPerRow * texture.height
        guard let buffer = device.makeBuffer(length: length, options: .storageModeShared),
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder() else { throw StageBackdropError.textureAllocation }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: buffer,
                  destinationOffset: 0, destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: length)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { throw StageBackdropError.commandBuffer(String(describing: error)) }
        return Array(UnsafeRawBufferPointer(start: buffer.contents(), count: length))
    }
}

/// 把不是 Sendable 的值交给另一个线程:只在两头各碰一次,不并发访问。
struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

/// 舞台背景的状态:当前显示的封面(过渡中是新旧两张)、过渡进度、待做的 GPU 杂活(生成 mipmap、烘混合结果)、
/// 离屏面。视图每帧调 `encodeFrame`;截图和 selftest 用同一个类。只在主线程用。
///
/// 每张封面带自己的转角偏移(`phaseOffset`,秒):三份副本按「动画时钟 + 偏移」转。换歌时视图按原版给新封面一个
/// 起转时刻(`StageBackdropPhase`,审计第 46 条),过渡途中新旧两张各按各的转角叠。
public final class StageBackdropScene {
    public let encoder: StageBackdropEncoder
    public var parameters: StageBackdropParameters {
        didSet {
            crossfade.duration = parameters.textureTransitionDuration
            crossfade.easesInOut = parameters.textureTransitionEasesInOut
        }
    }
    public private(set) var crossfade: StageBackdropCrossfade
    /// 目标那张的转角偏移(秒):它的三份副本按 `time + phaseOffset` 转。
    public private(set) var phaseOffset: Double = 0
    /// 过渡里「旧」那张的转角偏移;不在过渡时没有意义。
    public private(set) var fromPhaseOffset: Double = 0
    /// 过渡里的「旧」那张;不在过渡时 nil。
    private var fromTexture: MTLTexture?
    /// 目标(过渡走完后只剩它)。
    private var toTexture: MTLTexture
    /// 目标的内容散列(中性渐变也有一个),同一张图重设不重来。
    public private(set) var targetHash: UInt64
    private var pending: [Pending] = []
    private var offscreen: StageBackdropEncoder.Offscreen?
    /// 按哪个 σ(纹素)算的核;σ 变了才重算。
    private var kernel: (sigma: Double, kernel: StageBackdropKernel)?

    private enum Pending {
        case mipmaps(MTLTexture)
        case bake(from: MTLTexture, to: MTLTexture, mix: Double, into: MTLTexture)
    }

    public init(encoder: StageBackdropEncoder, parameters: StageBackdropParameters = .macOS) throws {
        self.encoder = encoder
        let p = parameters.sanitized()
        self.parameters = p
        crossfade = StageBackdropCrossfade(duration: p.textureTransitionDuration, easesInOut: p.textureTransitionEasesInOut)
        let neutral = Self.neutralArtwork(p)
        toTexture = try encoder.makeArtworkTexture(neutral)
        targetHash = neutral.contentHash
        pending = [.mipmaps(toTexture)]
    }

    static func neutralArtwork(_ p: StageBackdropParameters) -> StageBackdropArtwork {
        StageBackdropArtwork.neutral(side: p.artworkSide, top: p.neutralTop, bottom: p.neutralBottom)
    }

    /// 还在过渡。
    public var isTransitioning: Bool { crossfade.isTransitioning }

    /// 换封面(nil = 中性渐变)。`phaseOffset` 是新封面的转角偏移(nil = 跟当前目标一样,接着转)。内容和转角都跟
    /// 当前目标一样时什么都不做,返回 false;内容一样、转角不一样(同一张专辑封面换了一首歌)照样过渡过去。
    /// `animated` = false 时直接换上。
    @discardableResult
    public func setArtwork(_ artwork: StageBackdropArtwork?, at now: Double, animated: Bool, phaseOffset offset: Double? = nil) -> Bool {
        let target = artwork ?? Self.neutralArtwork(parameters)
        let phase = offset.flatMap { $0.isFinite ? $0 : nil } ?? phaseOffset
        guard target.contentHash != targetHash || phase != phaseOffset else { return false }
        let texture: MTLTexture
        do {
            texture = try encoder.makeArtworkTexture(target)
        } catch {
            logger.error("stage-backdrop: artwork upload failed side=\(target.side)")
            return false
        }
        pending.append(.mipmaps(texture))
        if animated, crossfade.isTransitioning, fromTexture != nil, fromPhaseOffset != phaseOffset {
            // 过渡途中、新旧两张转角不同:混合结果烘不成一张封面(两张的几何不一样)。
            if phase == phaseOffset {
                // 同一首歌又来一张(比如高清版到了):目标原地换掉,过渡接着走。
                toTexture = texture
                targetHash = target.contentHash
                return true
            }
            // 又换了一首:屏上占多数的那张留下当「旧」那张,从它过渡到新的(另一张那一小部分直接撤掉)。
            if (crossfade.displayedMix ?? 0) >= 0.5 {
                fromTexture = toTexture
                fromPhaseOffset = phaseOffset
            }
            if case .drop = crossfade.retarget(at: now, animated: true) { fromTexture = nil }
            toTexture = texture
            targetHash = target.contentHash
            phaseOffset = phase
            return true
        }
        switch crossfade.retarget(at: now, animated: animated) {
        case .drop:
            fromTexture = nil
        case .promote:
            fromTexture = toTexture
            fromPhaseOffset = phaseOffset
        case .keep:
            if fromTexture == nil {
                fromTexture = toTexture
                fromPhaseOffset = phaseOffset
            }
        case .bake(let mix):
            // 走到这里时新旧两张转角一样(不一样的上面处理了),烘出来的那张也是这个转角。
            if let from = fromTexture, let into = try? encoder.makeBakeTarget(side: max(from.width, toTexture.width)) {
                pending.append(.bake(from: from, to: toTexture, mix: mix, into: into))
                pending.append(.mipmaps(into))
                fromTexture = into
            } else {
                fromTexture = toTexture
            }
            fromPhaseOffset = phaseOffset
        }
        toTexture = texture
        targetHash = target.contentHash
        phaseOffset = phase
        return true
    }

    /// 编一帧到 `target`(drawable 或离屏纹理)。`time` 是动画时钟(决定转角和扭曲;转角再加上每张封面自己的
    /// `phaseOffset`),`now` 是过渡用的墙钟;
    /// `pulseScale` / `pulseLevel` 是低频脉冲(见 `StageBackdropUniforms.make`)。
    public func encodeFrame(_ commandBuffer: MTLCommandBuffer, target: MTLTexture, viewSize: CGSize, backingScale: Double,
                            time: Double, now: Double, schemeMix: Double, pulseScale: Double = 1,
                            pulseLevel: Double = 0) throws {
        if !pending.isEmpty {
            var mipmaps: [MTLTexture] = []
            for work in pending {
                switch work {
                case .mipmaps(let texture):
                    mipmaps.append(texture)
                case .bake(let from, let to, let mix, let into):
                    encoder.encodeMipmaps(commandBuffer, textures: mipmaps)
                    mipmaps.removeAll()
                    encoder.encodeBake(commandBuffer, from: from, to: to, mix: mix, into: into)
                }
            }
            encoder.encodeMipmaps(commandBuffer, textures: mipmaps)
            pending.removeAll()
        }
        if crossfade.settle(at: now) { fromTexture = nil }
        let mix = fromTexture == nil ? 1 : crossfade.mix(at: now)
        let layout = StageBackdropLayout.make(viewSize: viewSize, backingScale: backingScale, parameters: parameters)
        if offscreen?.width != layout.offscreenWidth || offscreen?.height != layout.offscreenHeight {
            offscreen = try encoder.makeOffscreen(width: layout.offscreenWidth, height: layout.offscreenHeight)
        }
        if kernel?.sigma != layout.sigmaTexels {
            kernel = (layout.sigmaTexels, StageBackdropKernel.gaussian(sigma: layout.sigmaTexels))
        }
        // 浮点输出(HDR)没有 8 位量化的色带,不抖。
        let isFloat = target.pixelFormat == .rgba16Float || target.pixelFormat == .rgba32Float
        let uniforms = StageBackdropUniforms.make(layout: layout, parameters: parameters, time: time, transitionMix: mix,
                                                  schemeMix: schemeMix, ditherScale: isFloat ? 0 : 1,
                                                  pulseScale: pulseScale, pulseLevel: pulseLevel, modelTimeOffset: phaseOffset,
                                                  fromModelTimeOffset: fromTexture == nil ? nil : fromPhaseOffset)
        guard let offscreen, let kernel else { return }
        try encoder.encodeFrame(commandBuffer, target: target, offscreen: offscreen, uniforms: uniforms,
                                kernel: kernel.kernel, from: fromTexture ?? toTexture, to: toTexture)
        crossfade.markDisplayed(mix: mix)
    }
}

/// 离屏渲染一帧读回 CPU:selftest 对照 CPU 镜像、调参时出对比截图都走这里。
public enum StageBackdropSnapshot {
    /// 一帧画面:RGBA8,sRGB 编码值,行 0 在上。
    public struct Image: Sendable {
        public let width: Int
        public let height: Int
        public let rgba: [UInt8]

        public init(width: Int, height: Int, rgba: [UInt8]) {
            self.width = width
            self.height = height
            self.rgba = rgba
        }

        public func pixel(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let o = (y * width + x) * 4
            return SIMD3(Double(rgba[o]), Double(rgba[o + 1]), Double(rgba[o + 2])) / 255
        }

        public func cgImage() -> CGImage? {
            guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    /// 画一帧:`from` → `to` 按 `transitionMix` 混(from 为 nil 时只画 to;to 为 nil 是中性渐变)。
    public static func render(encoder: StageBackdropEncoder, from: StageBackdropArtwork? = nil, to: StageBackdropArtwork?,
                              transitionMix: Double = 1, viewSize: CGSize, backingScale: Double = 2, time: Double,
                              colorScheme: StageBackdropColorScheme = .dark,
                              parameters: StageBackdropParameters = .macOS) throws -> Image {
        let scene = try StageBackdropScene(encoder: encoder, parameters: parameters)
        var now = 0.0
        if let from {
            scene.setArtwork(from, at: 0, animated: false)
            scene.setArtwork(to, at: 0, animated: true)
            // 按过渡曲线反解出线性进度,让这一帧的混合值正好是 transitionMix。
            now = min(scene.crossfade.progress(forMix: transitionMix), 0.999_999) * scene.parameters.textureTransitionDuration
        } else {
            scene.setArtwork(to, at: 0, animated: false)
        }
        return try render(scene: scene, viewSize: viewSize, backingScale: backingScale, time: time, now: now,
                          schemeMix: colorScheme.mixValue)
    }

    /// 按 `scene` 当前的状态画一帧(会推进它的过渡状态,同上屏的一帧)。
    public static func render(scene: StageBackdropScene, viewSize: CGSize, backingScale: Double, time: Double, now: Double,
                              schemeMix: Double, pulseScale: Double = 1, pulseLevel: Double = 0) throws -> Image {
        let encoder = scene.encoder
        let layout = StageBackdropLayout.make(viewSize: viewSize, backingScale: backingScale, parameters: scene.parameters)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: layout.drawableWidth,
                                                                  height: layout.drawableHeight, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let target = encoder.device.makeTexture(descriptor: descriptor),
              let commandBuffer = encoder.commandQueue.makeCommandBuffer() else { throw StageBackdropError.textureAllocation }
        try scene.encodeFrame(commandBuffer, target: target, viewSize: viewSize, backingScale: backingScale, time: time,
                              now: now, schemeMix: schemeMix, pulseScale: pulseScale, pulseLevel: pulseLevel)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { throw StageBackdropError.commandBuffer(String(describing: error)) }
        let bytes = try encoder.readBytes(target, bytesPerPixel: 4)
        return Image(width: target.width, height: target.height, rgba: bytes)
    }

    /// 存成 PNG(经 `FileIO` 写盘)。
    @discardableResult
    public static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        return FileIO.write(data as Data, to: url)
    }
}
