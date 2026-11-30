import Foundation
import simd

/// 一份模型在 uniform 里的样子(Apple 的 `struct { float4x4 mtx; float timeScale; }`)。
public struct StageBackdropUniformModel: Equatable, Sendable {
    public var mtx: simd_float4x4
    public var timeScale: Float

    public init(mtx: simd_float4x4 = matrix_identity_float4x4, timeScale: Float = 1) {
        self.mtx = mtx
        self.timeScale = timeScale
    }
}

/// 旋转、合成两个 pass 共用的 uniform(MSL 里的 `StageUniforms`)。前半段字段与顺序照 Music.app 的 `Uniforms`
/// (viewMatrix … padding[3]、models[3]),后半段是 Lyrimuse 追加的:几何逆矩阵、扭曲相位、配色插值和几个渲染开关,
/// 换封面途中「旧」那张自己的逆矩阵(它有自己的转角,审计第 46 条),以及模糊之后网格扭曲的量和控制点(第 44 条)。
/// 布局按 MSL 规则手排(float4x4 按 16 字节对齐),`write` 逐字段按偏移写,不依赖 Swift 结构体的内存布局;
/// selftest 用一个计算着色器把每个字段读回来核对。
public struct StageBackdropUniforms: Equatable, Sendable {
    public var viewMatrix = matrix_identity_float4x4
    public var time: Float = 0
    public var textureTransitionMix: Float = 1
    public var meshWarpTimeScale: Float = 5
    public var saturation: Float = 1
    public var whiteScrimAlpha: Float = 0
    public var blackScrimAlpha: Float = 0
    public var factorForDarkMode: Float = 1
    public var factorForLightMode: Float = 1
    public var floor: Float = 0
    public var ceiling: Float = 1
    public var models = [StageBackdropUniformModel](repeating: StageBackdropUniformModel(), count: 3)
    /// NDC → 单位空间。
    public var inverseViewMatrix = matrix_identity_float4x4
    /// 单位空间 → 第 i 份副本的方块坐标。
    public var inverseModels = [simd_float4x4](repeating: matrix_identity_float4x4, count: 3)
    /// 扭曲四个分量的时间相位(`StageBackdropWarp.phases`)。
    public var meshWarpPhases = SIMD4<Float>(repeating: 0)
    /// 1 = 暗色配色,0 = 亮色。
    public var schemeMix: Float = 1
    public var meshWarpAmplitude: Float = 0
    public var meshWarpFrequency: Float = 1
    public var modelShadeStep: Float = 0
    public var ditherStrength: Float = 0
    public var gradeStrength: Float = 0
    public var edgeFeather: Float = 1
    public var reserved: Float = 0
    /// 换封面途中「旧」那张的三份副本逆变换(单位空间 → 方块坐标);不在过渡时同 `inverseModels`。
    public var fromInverseModels = [simd_float4x4](repeating: matrix_identity_float4x4, count: 3)
    /// 模糊之后的网格扭曲:这一刻的扭曲量(0 = 不扭)、取模糊面中间多大一块(1 = 整张)、控制点网格的列数 / 行数
    /// 和位移(行主序,uv 单位;见 `StageBackdropMeshWarp`)。
    public var meshWarpMix: Float = 0
    public var meshWarpTextureScale: Float = 1
    public var meshWarpColumns: UInt32 = 0
    public var meshWarpRows: UInt32 = 0
    public var meshWarpOffsets = [SIMD2<Float>](repeating: SIMD2<Float>(0, 0), count: StageBackdropMeshWarp.maxPoints)

    public init() {}

    /// 各字段的字节偏移(同 MSL `StageUniforms`)。
    public enum Offset {
        public static let viewMatrix = 0
        public static let time = 64
        public static let textureTransitionMix = 68
        public static let meshWarpTimeScale = 72
        public static let saturation = 76
        public static let whiteScrimAlpha = 80
        public static let blackScrimAlpha = 84
        public static let factorForDarkMode = 88
        public static let factorForLightMode = 92
        public static let floor = 96
        public static let ceiling = 100
        /// padding[3] 占 104…115;models 按 float4x4 的 16 字节对齐从 128 起。
        public static let models = 128
        /// 一份模型:mtx 64 字节 + timeScale 4 字节,补齐到 16 的倍数。
        public static let modelStride = 80
        public static let modelTimeScale = 64
        public static let inverseViewMatrix = 368
        public static let inverseModels = 432
        public static let meshWarpPhases = 624
        public static let schemeMix = 640
        public static let meshWarpAmplitude = 644
        public static let meshWarpFrequency = 648
        public static let modelShadeStep = 652
        public static let ditherStrength = 656
        public static let gradeStrength = 660
        public static let edgeFeather = 664
        public static let reserved = 668
        /// float4x4 按 16 字节对齐,紧接在 reserved 后面。
        public static let fromInverseModels = 672
        public static let meshWarpMix = 864
        public static let meshWarpTextureScale = 868
        public static let meshWarpColumns = 872
        public static let meshWarpRows = 876
        /// float2 数组按 8 字节对齐。
        public static let meshWarpOffsets = 880
    }

    /// 880 + 81 × 8 = 1528,整个结构按 float4x4 的 16 字节对齐补齐。
    public static let byteCount = 1536

    /// 按偏移写进 `pointer` 起的 `byteCount` 字节(先清零,padding 为 0)。
    public func write(to pointer: UnsafeMutableRawPointer) {
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: Self.byteCount)
        pointer.storeBytes(of: viewMatrix, toByteOffset: Offset.viewMatrix, as: simd_float4x4.self)
        let scalars: [(Int, Float)] = [
            (Offset.time, time), (Offset.textureTransitionMix, textureTransitionMix),
            (Offset.meshWarpTimeScale, meshWarpTimeScale), (Offset.saturation, saturation),
            (Offset.whiteScrimAlpha, whiteScrimAlpha), (Offset.blackScrimAlpha, blackScrimAlpha),
            (Offset.factorForDarkMode, factorForDarkMode), (Offset.factorForLightMode, factorForLightMode),
            (Offset.floor, floor), (Offset.ceiling, ceiling),
            (Offset.schemeMix, schemeMix), (Offset.meshWarpAmplitude, meshWarpAmplitude),
            (Offset.meshWarpFrequency, meshWarpFrequency), (Offset.modelShadeStep, modelShadeStep),
            (Offset.ditherStrength, ditherStrength), (Offset.gradeStrength, gradeStrength),
            (Offset.edgeFeather, edgeFeather), (Offset.reserved, reserved),
            (Offset.meshWarpMix, meshWarpMix), (Offset.meshWarpTextureScale, meshWarpTextureScale),
        ]
        for (offset, value) in scalars { pointer.storeBytes(of: value, toByteOffset: offset, as: Float.self) }
        for i in 0..<3 {
            let model = i < models.count ? models[i] : StageBackdropUniformModel()
            let base = Offset.models + i * Offset.modelStride
            pointer.storeBytes(of: model.mtx, toByteOffset: base, as: simd_float4x4.self)
            pointer.storeBytes(of: model.timeScale, toByteOffset: base + Offset.modelTimeScale, as: Float.self)
            let inverse = i < inverseModels.count ? inverseModels[i] : matrix_identity_float4x4
            pointer.storeBytes(of: inverse, toByteOffset: Offset.inverseModels + i * 64, as: simd_float4x4.self)
            let fromInverse = i < fromInverseModels.count ? fromInverseModels[i] : matrix_identity_float4x4
            pointer.storeBytes(of: fromInverse, toByteOffset: Offset.fromInverseModels + i * 64, as: simd_float4x4.self)
        }
        pointer.storeBytes(of: meshWarpColumns, toByteOffset: Offset.meshWarpColumns, as: UInt32.self)
        pointer.storeBytes(of: meshWarpRows, toByteOffset: Offset.meshWarpRows, as: UInt32.self)
        for k in 0..<StageBackdropMeshWarp.maxPoints {
            let v = k < meshWarpOffsets.count ? meshWarpOffsets[k] : SIMD2<Float>(0, 0)
            pointer.storeBytes(of: v, toByteOffset: Offset.meshWarpOffsets + k * 8, as: SIMD2<Float>.self)
        }
        pointer.storeBytes(of: inverseViewMatrix, toByteOffset: Offset.inverseViewMatrix, as: simd_float4x4.self)
        pointer.storeBytes(of: meshWarpPhases, toByteOffset: Offset.meshWarpPhases, as: SIMD4<Float>.self)
    }

    public var bytes: [UInt8] {
        var out = [UInt8](repeating: 0, count: Self.byteCount)
        out.withUnsafeMutableBytes { write(to: $0.baseAddress!) }
        return out
    }

    /// 一帧的 uniform:几何(视图比例、三份副本此刻的变换与逆变换)、扭曲相位、调色参数。
    /// `ditherScale` = 0 给浮点输出用(不抖)。`pulseScale` 是低频脉冲的整体缩放(`StageBackdropGeometry.pulse`,乘进三份
    /// 模型矩阵),`pulseLevel` 是那一刻的脉冲值 0…1(`bassPulseBrightness` 按它减轻压黑);不跳时 1 / 0。
    /// `time` 是动画时钟(扭曲、`time` 字段按它);三份副本的转角按 `time + modelTimeOffset`,换封面途中「旧」那张按
    /// `time + fromModelTimeOffset`(nil = 跟新的一样),每首歌的起转时刻就是这两个偏移(审计第 46 条)。
    /// 饱和度、扭曲取多大一块按 `layout.viewSize` 的宽窄分档(第 43、44 条)。
    public static func make(layout: StageBackdropLayout, parameters p: StageBackdropParameters, time: Double,
                            transitionMix: Double, schemeMix: Double, ditherScale: Double = 1,
                            pulseScale: Double = 1, pulseLevel: Double = 0,
                            modelTimeOffset: Double = 0, fromModelTimeOffset: Double? = nil) -> StageBackdropUniforms {
        var u = StageBackdropUniforms()
        let view = StageBackdropGeometry.viewTransform(viewSize: layout.viewSize)
        u.viewMatrix = view.matrix
        u.inverseViewMatrix = (view.inverse ?? .identity).matrix
        u.time = Float(time.truncatingRemainder(dividingBy: 86_400))
        u.textureTransitionMix = Float(min(1, max(0, transitionMix)))
        u.meshWarpTimeScale = Float(p.meshWarpTimeScale)
        u.saturation = Float(p.tieredSaturation(viewSize: layout.viewSize))
        u.whiteScrimAlpha = Float(p.whiteScrimAlpha)
        let level = pulseLevel.isFinite ? min(1, max(0, pulseLevel)) : 0
        u.blackScrimAlpha = Float(p.blackScrimAlpha * (1 - p.bassPulseBrightness * level))
        u.factorForDarkMode = Float(p.factorForDarkMode)
        u.factorForLightMode = Float(p.factorForLightMode)
        u.floor = Float(p.floor)
        u.ceiling = Float(p.ceiling)
        let modelTime = time + (modelTimeOffset.isFinite ? modelTimeOffset : 0)
        let fromOffset = fromModelTimeOffset.flatMap { $0.isFinite ? $0 : nil } ?? modelTimeOffset
        let fromTime = time + (fromOffset.isFinite ? fromOffset : 0)
        for i in 0..<StageBackdropParameters.modelCount {
            let m = StageBackdropGeometry.modelTransform(model: i, time: modelTime, parameters: p, pulseScale: pulseScale)
            u.models[i] = StageBackdropUniformModel(mtx: m.matrix, timeScale: Float(p.models[i].timeScale))
            u.inverseModels[i] = (m.inverse ?? .identity).matrix
            let f = StageBackdropGeometry.modelTransform(model: i, time: fromTime, parameters: p, pulseScale: pulseScale)
            u.fromInverseModels[i] = (f.inverse ?? .identity).matrix
        }
        let columns = min(StageBackdropMeshWarp.maxSide, max(2, p.meshWarpColumns))
        let rows = min(StageBackdropMeshWarp.maxSide, max(2, p.meshWarpRows))
        let grid = StageBackdropMeshWarp.offsets(columns: columns, rows: rows, amplitude: p.meshWarpDisplacement,
                                                 edgePush: p.meshWarpEdgePush)
        u.meshWarpMix = Float(StageBackdropMeshWarp.mix(time: time, parameters: p))
        u.meshWarpTextureScale = Float(p.meshWarpTextureScale(viewSize: layout.viewSize))
        u.meshWarpColumns = UInt32(columns)
        u.meshWarpRows = UInt32(rows)
        for (k, v) in grid.enumerated() where k < StageBackdropMeshWarp.maxPoints {
            u.meshWarpOffsets[k] = SIMD2<Float>(Float(v.x), Float(v.y))
        }
        let phases = StageBackdropWarp.phases(time: time, parameters: p)
        u.meshWarpPhases = SIMD4<Float>(Float(phases.x), Float(phases.y), Float(phases.z), Float(phases.w))
        u.schemeMix = Float(min(1, max(0, schemeMix)))
        u.meshWarpAmplitude = Float(p.meshWarpAmplitude)
        u.meshWarpFrequency = Float(p.meshWarpFrequency)
        u.modelShadeStep = Float(p.modelShadeStep)
        u.ditherStrength = Float(p.ditherStrength * ditherScale)
        u.gradeStrength = Float(p.gradeStrength)
        u.edgeFeather = Float(p.edgeFeatherTexels)
        return u
    }
}

/// 模糊 pass 的 uniform(MSL 里的 `StageBlurUniforms`):每边几次采样、中心权重、(偏移, 权重) 表。
public enum StageBackdropBlurUniforms {
    public static let tapsOffset = 8
    public static let byteCount = tapsOffset + StageBackdropKernel.maxTaps * 8

    public static func bytes(for kernel: StageBackdropKernel) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: byteCount)
        out.withUnsafeMutableBytes { raw in
            let p = raw.baseAddress!
            let taps = kernel.taps.prefix(StageBackdropKernel.maxTaps)
            p.storeBytes(of: UInt32(taps.count), toByteOffset: 0, as: UInt32.self)
            p.storeBytes(of: Float(kernel.centerWeight), toByteOffset: 4, as: Float.self)
            for (i, tap) in taps.enumerated() {
                p.storeBytes(of: SIMD2<Float>(Float(tap.offset), Float(tap.weight)),
                             toByteOffset: tapsOffset + i * 8, as: SIMD2<Float>.self)
            }
        }
        return out
    }
}
