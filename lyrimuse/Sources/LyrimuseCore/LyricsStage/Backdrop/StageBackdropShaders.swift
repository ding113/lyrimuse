import Foundation

/// 舞台背景的 Metal 着色器源码,运行时用 `device.makeLibrary(source:options:)` 编(`StageBackdropEncoder`,后台编、
/// 每块 GPU 编一次):构建不依赖离线的 `metal` 编译器,只装 Command Line Tools 的机器上也编得出 App。
/// 函数名照 Music.app `default.metallib` 里背景那几个:`rotation_vertex` / `rotation_fragment`、`blur_vertex` /
/// `gaussianHorizontalBlur` / `gaussianVerticalBlur`,外加 Lyrimuse 自己的 `composite_fragment`(满分辨率调色合成)
/// 和 `bake_fragment`(把过渡中的混合结果存成一张封面)。
///
/// 四个 pass:
/// 1. `rotation_fragment`,离屏低分辨率面:(可选的、默认关的)模糊前正弦位移之后,按 aspect-fill 底图 + 三份旋转副本
///    (逆矩阵解析求每层的方块坐标、按纹素羽化边缘,后叠的盖住先叠的)取色。换封面途中新旧两张各按各的转角叠
///    (`inverseModels` / `fromInverseModels`,每首歌有自己的起转角度),再按 `textureTransitionMix` 混 —— 换封面的
///    过渡在模糊之前完成。两张转角一样时跟「同一个 uv 上混两张」逐像素相同。
/// 2. `gaussianHorizontalBlur`:横向可分离高斯,零边界采样,alpha 里累积覆盖率。
/// 3. `gaussianVerticalBlur`:纵向,同上。
/// 4. `composite_fragment`,满分辨率:先过模糊之后的网格扭曲(控制点网格的双三次 B 样条位移,反着取样,再只取中间
///    `meshWarpTextureScale` 那一块,见 `StageBackdropMeshWarp`),除以覆盖率反预乘(边缘不发暗),再走调色链
///    (`StageBackdropColor`)和抖动。
///
/// 第 2–4 步的结构(成对双线性采样的可分离高斯、零边界加覆盖率归一、模糊前在同一 uv 上做纹理溶解、抖动后夹输出、
/// 旋转层下垫一张 aspect-fill 底图)参考 Lyricify-Backgrounds 的 `AppleMusicIosBackground.hlsl`
/// (https://github.com/WXRIW/Lyricify-Backgrounds,Apache License 2.0),按 MSL 重写并改动:σ 与采样表按 CPU 现算、
/// 旋转改为单 pass 解析求逆、加了网格扭曲和羽化、调色链换成 macOS 拟合的那一套、抖动改为三角分布。网格控制点数据没有用。
public enum StageBackdropShaders {
    /// `StageUniforms` / `StageBlurUniforms` 的声明(selftest 的布局探针拼在它后面编)。
    public static let declarations = """
    #include <metal_stdlib>
    using namespace metal;

    struct StageModel {
        float4x4 mtx;
        float timeScale;
    };

    struct StageUniforms {
        float4x4 viewMatrix;
        float time;
        float textureTransitionMix;
        float meshWarpTimeScale;
        float saturation;
        float whiteScrimAlpha;
        float blackScrimAlpha;
        float factorForDarkMode;
        float factorForLightMode;
        float floor;
        float ceiling;
        float padding[3];
        StageModel models[3];
        float4x4 inverseViewMatrix;
        float4x4 inverseModels[3];
        float4 meshWarpPhases;
        float schemeMix;
        float meshWarpAmplitude;
        float meshWarpFrequency;
        float modelShadeStep;
        float ditherStrength;
        float gradeStrength;
        float edgeFeather;
        float reserved;
        float4x4 fromInverseModels[3];
        float meshWarpMix;
        float meshWarpTextureScale;
        uint meshWarpColumns;
        uint meshWarpRows;
        float2 meshWarpOffsets[\(StageBackdropMeshWarp.maxPoints)];
    };

    struct StageBlurUniforms {
        uint tapCount;
        float centerWeight;
        float2 taps[\(StageBackdropKernel.maxTaps)];
    };

    """

    private static func literal(_ v: Double) -> String { String(format: "%.6f", v) }

    private static func wave(_ m: StageBackdropWarp.Mode, phase: String) -> String {
        "\(literal(m.weight)) * sin(f * (\(literal(m.kx)) * u.x + \(literal(m.ky)) * u.y) + \(phase))"
    }

    /// 完整源码。扭曲的四组常数从 `StageBackdropWarp` 填进来,CPU 镜像和着色器只有一份数。
    public static let source: String = declarations + """

    struct StageVertexOut {
        float4 position [[position]];
        float2 ndc;
        float2 uv;
    };

    // 盖满视口的大三角形:顶点 (-1,-1)、(3,-1)、(-1,3)。uv 行 0 在上。
    static StageVertexOut stage_fullscreen(uint vid) {
        float2 p = float2(float((vid << 1) & 2u), float(vid & 2u)) * 2.0 - 1.0;
        StageVertexOut out;
        out.position = float4(p, 0.0, 1.0);
        out.ndc = p;
        out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
        return out;
    }

    vertex StageVertexOut rotation_vertex(uint vid [[vertex_id]]) { return stage_fullscreen(vid); }
    vertex StageVertexOut blur_vertex(uint vid [[vertex_id]]) { return stage_fullscreen(vid); }

    // ---- pass 1:扭曲 + 底图 + 三份旋转副本,新旧封面在这里混 ----

    constexpr sampler stageArtworkSampler(coord::normalized, filter::linear, mip_filter::linear, address::clamp_to_edge);

    static float2 stage_warp(float2 u, constant StageUniforms& U) {
        float f = U.meshWarpFrequency;
        float4 ph = U.meshWarpPhases;
        float dx = \(wave(StageBackdropWarp.modesX[0], phase: "ph.x")) + \(wave(StageBackdropWarp.modesX[1], phase: "ph.y"));
        float dy = \(wave(StageBackdropWarp.modesY[0], phase: "ph.z")) + \(wave(StageBackdropWarp.modesY[1], phase: "ph.w"));
        return U.meshWarpAmplitude * float2(dx, dy);
    }

    // 一张封面按一套转角叠出来:底图(半边长 1 的方块,长边铺满,不转,补副本转动时露出的角)+ 三份副本。
    // fromSide:换封面途中「旧」那张,用它自己的那套逆矩阵(`fromInverseModels`)。
    static float3 stage_layers(texture2d<float> tex, float2 u, bool fromSide, constant StageUniforms& U) {
        float3 color = tex.sample(stageArtworkSampler, float2(u.x * 0.5 + 0.5, 0.5 - u.y * 0.5)).rgb;
        for (int i = 0; i < 3; i++) {
            float4x4 inverse = U.inverseModels[i];
            if (fromSide) { inverse = U.fromInverseModels[i]; }
            float2 q = (inverse * float4(u, 0.0, 1.0)).xy;
            float2 uv = float2(q.x * 0.5 + 0.5, 0.5 - q.y * 0.5);
            float3 c = tex.sample(stageArtworkSampler, uv).rgb * (1.0 - float(i) * U.modelShadeStep);
            float2 w = max(fwidth(q) * U.edgeFeather, float2(1e-5));
            float2 inside = saturate((1.0 - abs(q)) / w + 0.5);
            color = mix(color, c, inside.x * inside.y);
        }
        return color;
    }

    fragment float4 rotation_fragment(StageVertexOut in [[stage_in]],
                                      constant StageUniforms& U [[buffer(0)]],
                                      texture2d<float> fromTexture [[texture(0)]],
                                      texture2d<float> toTexture [[texture(1)]]) {
        float2 u = (U.inverseViewMatrix * float4(in.ndc, 0.0, 1.0)).xy;
        u += stage_warp(u, U);
        float3 color = stage_layers(toTexture, u, false, U);
        // 换封面途中:「旧」那张按它自己的转角另叠一遍再混(这个条件对整帧一样,分支里的 fwidth 照样有效)。
        if (U.textureTransitionMix < 1.0) {
            float3 old = stage_layers(fromTexture, u, true, U);
            color = mix(old, color, U.textureTransitionMix);
        }
        return float4(color, 1.0);
    }

    // ---- pass 2、3:可分离高斯,零边界采样,alpha 里攒覆盖率 ----

    constexpr sampler stageBlurSampler(coord::normalized, filter::linear, address::clamp_to_zero);

    static float4 stage_blur(texture2d<float> source, float2 uv, float2 stepUV, constant StageBlurUniforms& B) {
        float4 sum = source.sample(stageBlurSampler, uv) * B.centerWeight;
        for (uint i = 0; i < B.tapCount; i++) {
            float2 o = stepUV * B.taps[i].x;
            sum += (source.sample(stageBlurSampler, uv + o) + source.sample(stageBlurSampler, uv - o)) * B.taps[i].y;
        }
        return sum;
    }

    fragment float4 gaussianHorizontalBlur(StageVertexOut in [[stage_in]],
                                           constant StageBlurUniforms& B [[buffer(0)]],
                                           texture2d<float> source [[texture(0)]]) {
        return stage_blur(source, in.uv, float2(1.0 / float(source.get_width()), 0.0), B);
    }

    fragment float4 gaussianVerticalBlur(StageVertexOut in [[stage_in]],
                                         constant StageBlurUniforms& B [[buffer(0)]],
                                         texture2d<float> source [[texture(0)]]) {
        return stage_blur(source, in.uv, float2(0.0, 1.0 / float(source.get_height())), B);
    }

    // ---- pass 4:满分辨率调色合成 ----

    constexpr sampler stageCompositeSampler(coord::normalized, filter::linear, address::clamp_to_edge);
    constexpr sampler stageGradeSampler(coord::normalized, filter::linear, address::clamp_to_edge);

    static uint stage_hash(uint x) {
        x ^= x >> 16;
        x *= 0x7feb352du;
        x ^= x >> 15;
        x *= 0x846ca68bu;
        x ^= x >> 16;
        return x;
    }

    // 三角分布抖动,范围 (-1, 1),按像素固定。
    static float stage_dither(uint2 p) {
        uint h = stage_hash(p.x + stage_hash(p.y + 0x9e3779b9u));
        float a = float(h & 0xffffu) / 65535.0;
        float b = float(h >> 16) / 65535.0;
        return a + b - 1.0;
    }

    // 均匀三次 B 样条的四个基函数(和为 1)。
    static float4 stage_bspline(float t) {
        float t2 = t * t;
        float t3 = t2 * t;
        float u = 1.0 - t;
        return float4(u * u * u, 3.0 * t3 - 6.0 * t2 + 4.0, -3.0 * t3 + 3.0 * t2 + 3.0 * t + 1.0, t3) / 6.0;
    }

    // 控制点网格在 uv 处的位移(双三次 B 样条,出了边按最外一圈外延),同 `StageBackdropMeshWarp.displacement`。
    static float2 stage_mesh_offset(float2 uv, constant StageUniforms& U) {
        int columns = int(U.meshWarpColumns);
        int rows = int(U.meshWarpRows);
        if (columns < 2 || rows < 2 || columns * rows > \(StageBackdropMeshWarp.maxPoints)) { return float2(0.0); }
        float x = clamp(uv.x, 0.0, 1.0) * float(columns - 1);
        float y = clamp(uv.y, 0.0, 1.0) * float(rows - 1);
        int i0 = min(int(floor(x)), columns - 2);
        int j0 = min(int(floor(y)), rows - 2);
        float4 bx = stage_bspline(x - float(i0));
        float4 by = stage_bspline(y - float(j0));
        float2 sum = float2(0.0);
        for (int b = 0; b < 4; b++) {
            int j = clamp(j0 - 1 + b, 0, rows - 1);
            float2 row = float2(0.0);
            for (int a = 0; a < 4; a++) {
                int i = clamp(i0 - 1 + a, 0, columns - 1);
                row += bx[a] * U.meshWarpOffsets[j * columns + i];
            }
            sum += by[b] * row;
        }
        return sum;
    }

    fragment float4 composite_fragment(StageVertexOut in [[stage_in]],
                                       constant StageUniforms& U [[buffer(0)]],
                                       texture2d<float> blurred [[texture(0)]],
                                       texture3d<float> grade [[texture(1)]]) {
        // 模糊之后的网格扭曲:采样点按位移往回挪,再只取中间那一块(同 `StageBackdropMeshWarp.textureCoordinate`)。
        float2 warped = in.uv - U.meshWarpMix * stage_mesh_offset(in.uv, U);
        float2 t = warped * U.meshWarpTextureScale + (1.0 - U.meshWarpTextureScale) * 0.5;
        float4 s = blurred.sample(stageCompositeSampler, t);
        float3 c = s.rgb / max(s.a, 1.0 / 65535.0);
        float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
        c = luma + (c - luma) * U.saturation;
        float factor = mix(U.factorForLightMode, U.factorForDarkMode, U.schemeMix);
        c *= 1.0 - saturate(U.blackScrimAlpha * factor);
        c = mix(c, float3(1.0), U.whiteScrimAlpha);
        c = saturate(c);
        float n = float(grade.get_width());
        float3 g = grade.sample(stageGradeSampler, c * ((n - 1.0) / n) + 0.5 / n).rgb;
        c = mix(c, g, U.gradeStrength);
        c += stage_dither(uint2(in.position.xy)) * (U.ditherStrength / 255.0);
        c = clamp(c, float3(U.floor), float3(U.ceiling));
        return float4(c, 1.0);
    }

    // ---- 过渡途中换封面:把屏上的混合结果按纹素存成新的「旧」那张 ----

    fragment float4 bake_fragment(StageVertexOut in [[stage_in]],
                                  constant float& mixValue [[buffer(0)]],
                                  texture2d<float> fromTexture [[texture(0)]],
                                  texture2d<float> toTexture [[texture(1)]]) {
        constexpr sampler texel(coord::normalized, filter::nearest, address::clamp_to_edge);
        float3 a = fromTexture.sample(texel, in.uv, level(0.0)).rgb;
        float3 b = toTexture.sample(texel, in.uv, level(0.0)).rgb;
        return float4(mix(a, b, mixValue), 1.0);
    }
    """
}
