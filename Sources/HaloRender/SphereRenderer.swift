import CoreGraphics
import Foundation
import HaloCore
import Metal
import MetalKit
import simd

// MARK: - Vehicle profiles

/// Where one camera sits on the vehicle and which way it points.
public struct VehicleCameraPose: Equatable, Sendable {
    /// Degrees. Positive turns the camera to the right (seen from above).
    public var yaw: Float
    /// Degrees the camera is tilted down from level.
    public var pitch: Float
    /// Degrees of roll about the camera's own axis.
    public var roll: Float
    /// Metres. x = right, y = up, z = forward; origin on the ground under the middle of the vehicle.
    public var position: SIMD3<Float>
    /// Offset of the lens centre from the image centre, in pixels of a 960-px-wide image.
    public var principalPoint: SIMD2<Float>
    /// This camera's own lens, when it differs from the vehicle's shared one (e.g. the R2's front
    /// camera is narrower than its side cameras). Focal in pixels of a 960-px-wide image.
    public var focalAt960: Float?
    public var cubic: Float?
    /// Hand touch-up of this camera's picture (Fine-tune): stretch across / up-down (1 = none) and
    /// skew (horizontal slant per unit of height). Shift is `principalPoint`.
    public var stretch: SIMD2<Float> = [1, 1]
    public var skew: Float = 0

    public init(yaw: Float, pitch: Float, roll: Float, position: SIMD3<Float>, principalPoint: SIMD2<Float> = .zero,
                focalAt960: Float? = nil, cubic: Float? = nil) {
        self.yaw = yaw
        self.pitch = pitch
        self.roll = roll
        self.position = position
        self.principalPoint = principalPoint
        self.focalAt960 = focalAt960
        self.cubic = cubic
    }
}

/// Camera geometry and lens model for one Rivian model.
public struct VehicleProfile: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// True when the angles were solved from real footage of this model.
    public var calibrated: Bool
    /// Fisheye lens r = f * theta * (1 + k * theta^2); f is in pixels for a 960-px-wide image.
    public var focalAt960: Float
    public var cubic: Float
    public var cameras: [CameraPosition: VehicleCameraPose]
    /// The vehicle body as a box, used to hide what the body blocks from each camera.
    public var bodyMin: SIMD3<Float>
    public var bodyMax: SIMD3<Float>

    /// Fallbacks, only if a bundled Profiles/<id>.halocal is missing. The bundled files are what ships.
    static let r1sFallback = VehicleProfile(
        id: "R1S", name: "R1S", calibrated: true,
        focalAt960: 321.953, cubic: 0.012814,
        cameras: [
            // Fitted to the ground with lanefit.py on straight stretches of two Dec 24, 2026 highway
            // drives: lane lines run straight along the truck and line up across all four cameras.
            .frontCenter: .init(yaw: 0.000, pitch: 35.91, roll: 1.28, position: [0.00, 0.59, 2.50]),   // roll balanced on both front corners
            // Rear tilt and angle from rear_line_angles.py: lane lines behind the truck run straight back.
            .rearCenter: .init(yaw: -0.49, pitch: 37.57, roll: 0.19, position: [0.00, 0.79, -2.39]),
            .sideLeft: .init(yaw: -7.22, pitch: 40.60, roll: -8.05, position: [-1.10, 1.29, 0.95]),
            .sideRight: .init(yaw: 13.76, pitch: 45.21, roll: 8.54, position: [1.10, 1.15, 0.95]),
        ],
        // Body (published): 5,100 mm long (Rivian), 2,007 mm wide without mirrors, 1,964 mm tall (Rivian).
        bodyMin: [-1.0035, 0, -2.55], bodyMax: [1.0035, 1.964, 2.55])

    /// R1T: 5,514 mm long (R1S: 5,100). Same front end and mirrors, so the R1S angles are a good start.
    static let r1tFallback: VehicleProfile = {
        var p = r1sFallback
        p.id = "R1T"; p.name = "R1T"; p.calibrated = false
        p.cameras[.frontCenter]!.position = [0, 0.68, 2.70]
        p.cameras[.rearCenter]!.position = [0, 0.95, -2.73]
        p.cameras[.sideLeft]!.position = [-1.10, 1.12, 1.15]
        p.cameras[.sideRight]!.position = [1.10, 1.12, 1.15]
        // Body (published): 5,514 mm long, 2,007 mm wide without mirrors, 1,986 mm tall.
        p.bodyMin = [-1.0035, 0, -2.757]; p.bodyMax = [1.0035, 1.986, 2.757]
        return p
    }()

    /// R2 (Rivian spec): 4,722 mm long, 2,935 mm wheelbase, 1,700 mm tall, ~1,904 mm wide without mirrors.
    /// Its front and rear cameras look nearly level (R1S: about 36° down). Angles are a first estimate:
    /// horizon in each camera, then lanefit.py and rear_line_angles.py on three Oct 3, 2026 freeway clips.
    /// Not calibrated: the front camera's lens seems to differ from the shared (R1S) lens, which driving
    /// footage couldn't pin down, so nearby objects still double at the front corners. Needs the
    /// printed-marker calibration (per-camera lens supported via VehicleCameraPose.focalAt960 / cubic).
    static let r2Fallback: VehicleProfile = {
        var p = r1sFallback
        p.id = "R2"; p.name = "R2"; p.calibrated = false
        p.cameras = [
            .frontCenter: .init(yaw: 0.00, pitch: 8.19, roll: -2.49, position: [0.00, 0.62, 2.30]),
            .rearCenter: .init(yaw: -2.15, pitch: 20.77, roll: 2.97, position: [0.00, 0.93, -2.30]),
            .sideLeft: .init(yaw: -11.99, pitch: 41.04, roll: -14.79, position: [-1.03, 1.14, 0.85]),
            .sideRight: .init(yaw: 15.53, pitch: 42.71, roll: 10.52, position: [1.03, 1.07, 0.85]),
        ]
        // Body (published): 4,722 mm long (Rivian), 1,904 mm wide without mirrors, 1,700 mm tall (Rivian).
        p.bodyMin = [-0.952, 0, -2.361]; p.bodyMax = [0.952, 1.700, 2.361]
        return p
    }()

    // Built-in profiles: plain JSON files bundled with the app (Sources/HaloRender/Profiles/*.halocal),
    // the same format users export and share, so a default is updated by replacing its file.
    public static let r1s = bundled("R1S") ?? r1sFallback
    public static let r1t = bundled("R1T") ?? r1tFallback
    public static let r2 = bundled("R2") ?? r2Fallback

    /// The code-defined profiles (for regenerating the bundled files).
    public static let fallbacks: [VehicleProfile] = [r1sFallback, r1tFallback, r2Fallback]

    static func bundled(_ id: String) -> VehicleProfile? {
        guard let url = Bundle.module.url(forResource: id, withExtension: "halocal", subdirectory: "Profiles"),
              let data = try? Data(contentsOf: url) else { return nil }
        let base = VehicleProfile(id: id, name: id, calibrated: false, focalAt960: 321.953, cubic: 0.012814,
                                  cameras: [:], bodyMin: .zero, bodyMax: .zero)
        return try? base.applying(calibrationJSON: data)
    }

    public static let all: [VehicleProfile] = [r1s, r1t, r2]
    public static func named(_ id: String) -> VehicleProfile { all.first { $0.id == id } ?? r1s }

    /// Image-right, image-down and optical-axis directions in the vehicle frame.
    /// Must match `cam_axes` in Scripts/calibrate_surround.py.
    public static func axes(for camera: CameraPosition, pose: VehicleCameraPose) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let (f0, r0): (SIMD3<Float>, SIMD3<Float>)
        switch camera {
        case .frontCenter: (f0, r0) = ([0, 0, 1], [1, 0, 0])
        case .rearCenter: (f0, r0) = ([0, 0, -1], [-1, 0, 0])
        case .sideLeft: (f0, r0) = ([-1, 0, 0], [0, 0, 1])
        case .sideRight, .gearGuard: (f0, r0) = ([1, 0, 0], [0, 0, -1])
        }
        let rad: Float = .pi / 180
        let p = pose.pitch * rad, rl = pose.roll * rad, yw = pose.yaw * rad
        let down = SIMD3<Float>(0, -1, 0)
        let z = f0 * cos(p) + down * sin(p)
        var y = down * cos(p) - f0 * sin(p)
        var x = r0
        (x, y) = (x * cos(rl) + y * sin(rl), -x * sin(rl) + y * cos(rl))
        func ry(_ v: SIMD3<Float>) -> SIMD3<Float> {
            [v.x * cos(yw) + v.z * sin(yw), v.y, -v.x * sin(yw) + v.z * cos(yw)]
        }
        return (ry(x), ry(y), ry(z))
    }
}

/// Settings the viewer can change.
public struct SurroundSettings: Equatable, Sendable {
    public var profile: VehicleProfile = .r1s
    /// Metres: inside this distance the world is treated as flat ground; beyond it as a distant wall.
    /// Ground out to this distance, then a "wall" for scenery.
    public var groundRadius: Float = 14
    /// Blending between cameras: low = soft blend, high = sharp seams.
    public var seamSharpness: Float = 4
    /// Height of the virtual viewpoint, metres.
    public var eyeHeight: Float = 1.6
    /// Top-down "bird's-eye" view of the ground around the vehicle instead of looking around from inside.
    public var birdsEye = false
    /// The whole sphere in one 2:1 frame (equirectangular), for 360° video players. Overrides `birdsEye`.
    public var equirectangular = false
    /// Measured scenery distance at each corner overlap (front-left, front-right, rear-left, rear-right).
    /// nil: the same `groundRadius` all the way round.
    public var sceneryCorners: SIMD4<Float>?

    public init() {}
}

extension SphereViewState {
    /// In the bird's-eye view, the zoom (fov) sets how many metres from the centre to the top edge.
    public var birdsEyeHalfExtent: Float { 7 * fov / 95 }
}

/// Where the virtual viewer is looking.
public struct SphereViewState: Equatable, Sendable {
    /// Degrees. 0 = straight ahead, positive = turned right.
    public var yaw: Float = 0
    /// Degrees. Negative = looking down.
    public var pitch: Float = -15
    /// Vertical field of view of the virtual view, in degrees.
    public var fov: Float = 95

    public init(yaw: Float = 0, pitch: Float = -15, fov: Float = 95) {
        self.yaw = yaw
        self.pitch = pitch
        self.fov = fov
    }

    public mutating func clamp() {
        yaw = yaw.truncatingRemainder(dividingBy: 360)
        pitch = min(89, max(-89, pitch))
        fov = min(150, max(25, fov))
    }
}

// MARK: - Renderer

// Layouts shared with the shader. Every field is a float4 so Swift and Metal agree byte-for-byte.
struct SurroundUniforms {
    var viewX: SIMD4<Float>
    var viewY: SIMD4<Float>
    var viewZ: SIMD4<Float>
    var params: SIMD4<Float>   // tan(fovY/2), aspect, seam sharpness, ground radius
    var eye: SIMD4<Float>
    var bodyMin: SIMD4<Float>
    var bodyMax: SIMD4<Float>
    var mode: SIMD4<Float>     // 1 = bird's-eye / 2 = 360° frame, half extent (m), 1 = automatic distance, unused
    var corners: SIMD4<Float>  // scenery distance (m) at the front-left, front-right, rear-left, rear-right overlaps
}

struct SurroundCamParams {
    var axisX: SIMD4<Float>
    var axisY: SIMD4<Float>
    var axisZ: SIMD4<Float>
    var position: SIMD4<Float>
    var lens: SIMD4<Float>     // focal (px), cubic, max theta (rad), max radius (px)
    var extra: SIMD4<Float>    // texture width, height, enabled, skew
    var center: SIMD4<Float>   // lens centre offset from the image centre (px), stretch x, stretch y
}

/// Renders the four fisheye cameras as one surround view.
///
/// Each screen pixel is a view ray from a point above the middle of the vehicle. The ray meets a "bowl":
/// flat ground near the vehicle, a vertical wall further out. Each camera then looks at that bowl point
/// from its own position on the vehicle, so road markings near the vehicle line up between cameras.
public final class SphereRenderer {
    public static let cameraOrder: [CameraPosition] = [.frontCenter, .rearCenter, .sideLeft, .sideRight]

    public let device: MTLDevice
    public let pixelFormat: MTLPixelFormat
    private let pipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private let blank: MTLTexture

    public init?(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        self.device = device
        self.pixelFormat = pixelFormat
        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library.makeFunction(name: "surroundVertex")
            desc.fragmentFunction = library.makeFunction(name: "surroundFragment")
            desc.colorAttachments[0].pixelFormat = pixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            FileHandle.standardError.write(Data("SphereRenderer: \(error)\n".utf8))
            return nil
        }
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let s = device.makeSamplerState(descriptor: sd) else { return nil }
        sampler = s
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        guard let b = device.makeTexture(descriptor: td) else { return nil }
        blank = b
    }

    /// Draws one frame. `textures` holds whichever cameras are available; missing ones are skipped.
    public func encode(into encoder: MTLRenderCommandEncoder,
                       textures: [CameraPosition: MTLTexture],
                       view: SphereViewState,
                       settings: SurroundSettings,
                       aspect: Float) {
        var uniforms = Self.uniforms(view: view, settings: settings, aspect: aspect)
        var cams = Self.cameraOrder.map { Self.camParams($0, texture: textures[$0], profile: settings.profile) }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SurroundUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&cams, length: MemoryLayout<SurroundCamParams>.stride * cams.count, index: 1)
        for (i, cam) in Self.cameraOrder.enumerated() {
            encoder.setFragmentTexture(textures[cam] ?? blank, index: i)
        }
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    static func uniforms(view: SphereViewState, settings: SurroundSettings, aspect: Float) -> SurroundUniforms {
        let yaw = view.yaw * .pi / 180
        let pitch = view.pitch * .pi / 180
        let forward = SIMD3<Float>(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let up = simd_cross(forward, right)
        let p = settings.profile
        return SurroundUniforms(
            viewX: SIMD4(right, 0), viewY: SIMD4(up, 0), viewZ: SIMD4(forward, 0),
            params: SIMD4(tan(view.fov * .pi / 360), aspect, settings.seamSharpness, settings.groundRadius),
            eye: SIMD4(0, settings.eyeHeight, 0, 0),
            bodyMin: SIMD4(p.bodyMin, 0), bodyMax: SIMD4(p.bodyMax, 0),
            mode: SIMD4(settings.equirectangular ? 2 : (settings.birdsEye ? 1 : 0), view.birdsEyeHalfExtent,
                        settings.sceneryCorners == nil ? 0 : 1, 0),
            corners: settings.sceneryCorners ?? SIMD4(repeating: settings.groundRadius))
    }

    static func camParams(_ cam: CameraPosition, texture: MTLTexture?, profile: VehicleProfile) -> SurroundCamParams {
        let pose = profile.cameras[cam] ?? VehicleCameraPose(yaw: 0, pitch: 0, roll: 0, position: .zero)
        let (x, y, z) = VehicleProfile.axes(for: cam, pose: pose)
        let w = Float(texture?.width ?? 1), h = Float(texture?.height ?? 1)
        let scale = w / 960
        let enabled: Float = (texture != nil && profile.cameras[cam] != nil) ? 1 : 0
        return SurroundCamParams(
            axisX: SIMD4(x, 0), axisY: SIMD4(y, 0), axisZ: SIMD4(z, 0),
            position: SIMD4(pose.position, 1),
            lens: SIMD4((pose.focalAt960 ?? profile.focalAt960) * scale, pose.cubic ?? profile.cubic, 100 * .pi / 180, w / 2 * 0.97),
            extra: SIMD4(w, h, enabled, pose.skew),
            center: SIMD4(pose.principalPoint.x * scale, pose.principalPoint.y * scale,
                          max(pose.stretch.x, 0.2), max(pose.stretch.y, 0.2)))
    }

    static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VOut { float4 position [[position]]; float2 ndc; };

    vertex VOut surroundVertex(uint vid [[vertex_id]]) {
        // One triangle that covers the whole screen.
        float2 p = float2((vid << 1) & 2, vid & 2);
        VOut o;
        o.ndc = p * 2.0 - 1.0;
        o.position = float4(o.ndc, 0.0, 1.0);
        return o;
    }

    struct Uniforms { float4 viewX; float4 viewY; float4 viewZ; float4 params; float4 eye; float4 bodyMin; float4 bodyMax; float4 mode; float4 corners; };
    struct Cam { float4 axisX; float4 axisY; float4 axisZ; float4 position; float4 lens; float4 extra; float4 center; };

    // Where a view ray meets the bowl: flat ground inside radius R, a vertical wall at R beyond that.
    static float3 bowlPoint(float3 eye, float3 d, float R) {
        if (d.y < -1e-5) {
            float3 g = eye + (eye.y / -d.y) * d;
            if (length(g.xz) <= R) return g;
        }
        float dxz = max(length(d.xz), 1e-4);
        return eye + (R / dxz) * d;
    }

    // Scenery distance for a view direction: the measured corner values, blended around the circle
    // (in log space, so 20 m to 500 m changes evenly), or one value for every direction.
    static float sceneryR(float3 d, constant Uniforms& u) {
        if (u.mode.z < 0.5) return u.params.w;
        float a = atan2(d.x, d.z) * 57.29578;          // -180..180, 0 = ahead, + = right
        if (a < -130.0) a += 360.0;                     // -130..230
        float4 c = log(max(u.corners, float4(1.0)));    // FL, FR, RL, RR
        float l;
        if (a < -50.0)      l = mix(c.z, c.x, (a + 130.0) / 80.0);   // rear-left -> front-left
        else if (a < 50.0)  l = mix(c.x, c.y, (a + 50.0) / 100.0);   // front-left -> front-right
        else if (a < 130.0) l = mix(c.y, c.w, (a - 50.0) / 80.0);    // front-right -> rear-right
        else                l = mix(c.w, c.z, (a - 130.0) / 100.0);  // rear-right -> rear-left
        return exp(l);
    }

    static bool blockedByBody(float3 cam, float3 p, float3 bmin, float3 bmax) {
        // A camera recessed slightly inside the body box (the rear camera sits a little ahead of the
        // bumper) would see everything as blocked: test from just outside the nearest face instead.
        if (all(cam > bmin) && all(cam < bmax)) {
            float3 lo = cam - bmin, hi = bmax - cam;
            float m = min(min(min(lo.x, hi.x), min(lo.y, hi.y)), min(lo.z, hi.z));
            if (m == lo.z) cam.z = bmin.z - 0.02;
            else if (m == hi.z) cam.z = bmax.z + 0.02;
            else if (m == lo.x) cam.x = bmin.x - 0.02;
            else if (m == hi.x) cam.x = bmax.x + 0.02;
            else if (m == hi.y) cam.y = bmax.y + 0.02;
        }
        const float fr[4] = {0.08, 0.2, 0.4, 0.7};
        for (int i = 0; i < 4; i++) {
            float3 q = cam + fr[i] * (p - cam);
            if (all(q > bmin) && all(q < bmax)) return true;
        }
        return false;
    }

    static void addCamera(constant Cam& c, texture2d<float> t, sampler s, float3 p, constant Uniforms& u,
                          thread float3& acc, thread float& wsum, thread float& cover) {
        if (c.extra.z < 0.5) return;
        if (blockedByBody(c.position.xyz, p, u.bodyMin.xyz, u.bodyMax.xyz)) return;
        float3 d = normalize(p - c.position.xyz);
        float cx = dot(d, c.axisX.xyz);
        float cy = dot(d, c.axisY.xyz);
        float cz = dot(d, c.axisZ.xyz);
        float theta = acos(clamp(cz, -1.0, 1.0));
        float maxTheta = c.lens.z;
        if (theta >= maxTheta) return;
        float r = c.lens.x * theta * (1.0 + c.lens.y * theta * theta);
        if (r >= c.lens.w) return;
        float2 dir = float2(cx, cy);
        float len = length(dir);
        dir = len > 1e-6 ? dir / len : float2(0.0);
        // Hand touch-up: the picture appears stretched by center.zw and slanted by extra.w.
        float2 o = dir * r;
        float oy = o.y / c.center.w;
        o = float2((o.x - c.extra.w * oy) / c.center.z, oy);
        float2 uv = (c.extra.xy * 0.5 + c.center.xy + o) / c.extra.xy;
        if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) return;
        float edge = smoothstep(0.0, 0.03, min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y)))
                   * smoothstep(0.0, 0.05, 1.0 - r / c.lens.w);
        float w = pow(1.0 - theta / maxTheta, u.params.z) * edge;
        acc += t.sample(s, uv).rgb * w;
        wsum += w;
        cover = max(cover, edge);
    }

    fragment float4 surroundFragment(VOut in [[stage_in]],
                                     constant Uniforms& u [[buffer(0)]],
                                     constant Cam* cams [[buffer(1)]],
                                     texture2d<float> t0 [[texture(0)]],
                                     texture2d<float> t1 [[texture(1)]],
                                     texture2d<float> t2 [[texture(2)]],
                                     texture2d<float> t3 [[texture(3)]],
                                     sampler s [[sampler(0)]]) {
        float tanHalf = u.params.x;
        float3 d;
        float3 p;
        if (u.mode.x > 1.5) {
            // Equirectangular: x = longitude (-180..180, 0 = straight ahead), y = latitude (-90..90).
            float lon = in.ndc.x * M_PI_F;
            float lat = in.ndc.y * M_PI_F * 0.5;
            d = float3(sin(lon) * cos(lat), sin(lat), cos(lon) * cos(lat));
            p = bowlPoint(u.eye.xyz, d, sceneryR(d, u));
        } else if (u.mode.x > 0.5) {
            // Bird's-eye: each pixel is a spot on the ground seen from straight above, front at the top.
            float ext = u.mode.y;
            float2 g = float2(in.ndc.x * ext * u.params.y, in.ndc.y * ext);
            float2 right = u.viewX.xz;                 // (cos yaw, -sin yaw)
            float2 fwd = float2(-right.y, right.x);    // (sin yaw, cos yaw)
            float2 xz = right * g.x + fwd * g.y;
            p = float3(xz.x, 0.0, xz.y);
            d = float3(0.0, -1.0, 0.0);
            // The vehicle itself: nobody films its roof. Leave its footprint plain; the app draws the
            // vehicle illustration on top (VehicleTopView).
            float2 bmin = u.bodyMin.xz, bmax = u.bodyMax.xz;
            if (all(xz > bmin) && all(xz < bmax)) {
                return float4(0.035, 0.043, 0.058, 1.0);
            }
        } else {
            float3 v = normalize(float3(in.ndc.x * tanHalf * u.params.y, in.ndc.y * tanHalf, 1.0));
            d = normalize(u.viewX.xyz * v.x + u.viewY.xyz * v.y + u.viewZ.xyz * v.z);
            p = bowlPoint(u.eye.xyz, d, sceneryR(d, u));
        }

        float3 acc = float3(0.0);
        float wsum = 0.0;
        float cover = 0.0;
        addCamera(cams[0], t0, s, p, u, acc, wsum, cover);
        addCamera(cams[1], t1, s, p, u, acc, wsum, cover);
        addCamera(cams[2], t2, s, p, u, acc, wsum, cover);
        addCamera(cams[3], t3, s, p, u, acc, wsum, cover);

        // Under the vehicle, and the sky nobody films: a quiet gradient.
        float3 bg = mix(float3(0.035, 0.043, 0.058), float3(0.10, 0.12, 0.155), saturate(d.y * 0.5 + 0.5));
        if (wsum < 1e-12) return float4(bg, 1.0);
        return float4(mix(bg, acc / wsum, cover), 1.0);
    }
    """
}

// MARK: - Loading a calibration file

extension VehicleProfile {
    /// Applies a calibration.json written by Scripts/calibrate_surround.py or refine_surround.py
    /// (lens, camera angles and positions) on top of this profile.
    public func applying(calibrationJSON data: Data) throws -> VehicleProfile {
        struct Cam: Decodable {
            var yaw: Float; var pitch: Float; var roll: Float; var position: [Float]
            var principalPoint: [Float]?
            var focalPixels: Float?   // this camera's own lens, if it differs
            var cubic: Float?
            var stretch: [Float]?     // hand touch-up
            var skew: Float?
        }
        struct File: Decodable {
            var focalPixels: Float
            var cubic: Float
            var cameras: [String: Cam]
            var imageWidth: Float?
            var bodyMin: [Float]?
            var bodyMax: [Float]?
            var calibrated: Bool?       // false for an estimate (e.g. a model not yet calibrated)
            var formatVersion: Int?
        }
        let file = try JSONDecoder().decode(File.self, from: data)
        if let v = file.formatVersion, v > VehicleProfile.formatVersion {
            throw NSError(domain: "Halo", code: 1, userInfo: [NSLocalizedDescriptionKey: "This calibration was made by a newer version of Halo. Update Halo to open it."])
        }
        let to960 = 960 / (file.imageWidth ?? 960)
        var p = self
        p.focalAt960 = file.focalPixels * to960
        p.cubic = file.cubic
        for (name, cam) in file.cameras {
            guard let position = CameraPosition(fileToken: name), cam.position.count == 3 else { continue }
            let pp = cam.principalPoint.flatMap { $0.count == 2 ? SIMD2($0[0], $0[1]) * to960 : nil } ?? .zero
            var pose = VehicleCameraPose(yaw: cam.yaw, pitch: cam.pitch, roll: cam.roll,
                                                    position: SIMD3(cam.position[0], cam.position[1], cam.position[2]),
                                                    principalPoint: pp,
                                                    focalAt960: cam.focalPixels.map { $0 * to960 }, cubic: cam.cubic)
            if let st = cam.stretch, st.count == 2 { pose.stretch = SIMD2(st[0], st[1]) }
            pose.skew = cam.skew ?? 0
            p.cameras[position] = pose
        }
        if let b = file.bodyMin, b.count == 3 { p.bodyMin = SIMD3(b[0], b[1], b[2]) }
        if let b = file.bodyMax, b.count == 3 { p.bodyMax = SIMD3(b[0], b[1], b[2]) }
        p.calibrated = file.calibrated ?? true
        return p
    }

    /// Version of the .halocal / calibration.json format this Halo writes. Older files (no version) read
    /// fine; a newer major version is refused with a message.
    public static let formatVersion = 1

    /// Writes this profile in the same calibration.json format the marker kit produces,
    /// so it can be exported, shared and loaded again with `applying(calibrationJSON:)`.
    public func calibrationJSON(name: String? = nil, method: String = "edited in Halo") throws -> Data {
        struct Cam: Encodable {
            var yaw: Float; var pitch: Float; var roll: Float; var position: [Float]; var principalPoint: [Float]
            var focalPixels: Float?; var cubic: Float?
            var stretch: [Float]?; var skew: Float?
        }
        struct File: Encodable {
            var format = "halo-calibration"
            var formatVersion = VehicleProfile.formatVersion
            var imageWidth: Float = 960
            var imageHeight: Float = 768
            var focalPixels: Float
            var cubic: Float
            var cameras: [String: Cam]
            var bodyMin: [Float]
            var bodyMax: [Float]
            var profile: String
            var name: String?
            var method: String
            var calibrated: Bool
        }
        var cams: [String: Cam] = [:]
        for (position, pose) in cameras {
            cams[position.rawValue] = Cam(yaw: pose.yaw, pitch: pose.pitch, roll: pose.roll,
                                          position: [pose.position.x, pose.position.y, pose.position.z],
                                          principalPoint: [pose.principalPoint.x, pose.principalPoint.y],
                                          focalPixels: pose.focalAt960, cubic: pose.cubic,
                                          stretch: pose.stretch == [1, 1] ? nil : [pose.stretch.x, pose.stretch.y],
                                          skew: pose.skew == 0 ? nil : pose.skew)
        }
        let file = File(focalPixels: focalAt960, cubic: cubic, cameras: cams,
                        bodyMin: [bodyMin.x, bodyMin.y, bodyMin.z], bodyMax: [bodyMax.x, bodyMax.y, bodyMax.z],
                        profile: id, name: name, method: method, calibrated: calibrated)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(file)
    }
}

// MARK: - Still images


extension SphereRenderer {
    /// Renders one still 360° image from camera stills (for previews such as the calibration window).
    public func image(from frames: [CameraPosition: CGImage], view: SphereViewState, settings: SurroundSettings,
                      width: Int = 1280, height: Int = 720) -> CGImage? {
        let loader = MTKTextureLoader(device: device)
        var textures: [CameraPosition: MTLTexture] = [:]
        for (cam, img) in frames {
            textures[cam] = try? loader.newTexture(cgImage: img, options: [.SRGB: false])
        }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        guard let target = device.makeTexture(descriptor: td), let queue = device.makeCommandQueue(),
              let cb = queue.makeCommandBuffer() else { return nil }
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return nil }
        encode(into: enc, textures: textures, view: view, settings: settings, aspect: Float(width) / Float(height))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return bytes.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
        }
    }
}
