import Metal
import InfinityCore

/// 한 번 합성된 장갑의 색과 윤곽을 그대로 사용한다. 본문이나 화면을 읽지 않는다.
final class GauntletAsh {
    private let pipeline: MTLRenderPipelineState
    private var surface: MTLTexture?

    init(device: MTLDevice) throws {
        let shader = try device.makeLibrary(source: Self.source, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = shader.makeFunction(name: "liftAsh")
        descriptor.fragmentFunction = shader.makeFunction(name: "erodeHand")
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm_srgb
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    func draw(_ effect: GauntletDissolve, over target: MTLTexture, command: MTLCommandBuffer) -> Bool {
        if surface?.width != target.width || surface?.height != target.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: target.pixelFormat,
                width: target.width, height: target.height, mipmapped: false)
            d.storageMode = .private
            d.usage = .shaderRead
            surface = target.device.makeTexture(descriptor: d)
        }
        guard let surface, let copy = command.makeBlitCommandEncoder() else { return false }
        copy.copy(from: target, to: surface)
        copy.endEncoding()
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        var progress = Float(effect.progress)
        encoder.setVertexBytes(&progress, length: MemoryLayout<Float>.size, index: 0)
        encoder.setVertexTexture(surface, index: 0)
        encoder.setFragmentTexture(surface, index: 0)
        // 첫 삼각형은 표면, 나머지는 각자 출발 시점과 바람이 다른 조각이다.
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3 * (1 + effect.particleLimit))
        encoder.endEncoding()
        return true
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Varying {
        float4 pos [[position]];
        float2 uv;
        float4 tint;
        float progress;
    };
    float seed(float2 a) {
        float3 p = fract(a.xyx * float3(.1031, .1030, .0973));
        p += dot(p, p.yzx + 33.33);
        return fract((p.x+p.y)*p.z);
    }
    float field(float2 p) {
        float2 cell = floor(p), f = fract(p);
        f = f*f*(3.0-2.0*f);
        return mix(mix(seed(cell), seed(cell+float2(1,0)), f.x),
                   mix(seed(cell+float2(0,1)), seed(cell+1.0), f.x), f.y);
    }
    float releaseAt(float2 uv) {
        float cloud = field(uv*9.0)*.17 + field(uv*34.0)*.105 + field(uv*108.0)*.065;
        float grit = seed(floor(uv*390.0))*.045;
        return clamp(.68*uv.y - .12*(uv.x-.5) + cloud + grit - .136, .015, .79);
    }
    vertex Varying liftAsh(uint id [[vertex_id]], constant float &p [[buffer(0)]],
                            texture2d<float> hand [[texture(0)]]) {
        uint corner = id%3;
        float2 uv = float2(corner==1 ? 2.0 : 0.0, corner==2 ? 2.0 : 0.0);
        float4 tint = float4(0);
        if (id >= 3) {
            uint i = id/3-1;
            float2 grid = float2(i%96, i/96);
            float a = seed(grid+17.1), b = seed(grid+4.7), c = seed(grid+32.3);
            uv = float2(.18,0) + (grid+float2(a,b))*float2(.64/96.0,1.0/160.0);
            float t = (p-releaseAt(uv)) / (.19+.15*c);
            if (t <= 0 || t >= 1)
                return {float4(-2,-2,0,1),float2(0),float4(0),-1};
            constexpr sampler s(coord::normalized, filter::nearest, address::clamp_to_zero);
            float4 source = hand.sample(s, uv, level(0));
            if (source.a < .24)
                return {float4(-2,-2,0,1),float2(0),float4(0),-1};
            float age = saturate(t);
            float gust = sin(uv.y*32.0 + 5.0*age + 3.0*uv.x);
            float2 drift = float2(.15+.28*b+.13*gust,-.10-.18*a+.06*gust);
            uv += age*drift + float2(a-.5,b-.5)*(.085*sqrt(age));
            float radius = (.0013+.0052*c*c)*(1.0-.77*age);
            float theta = 6.28318*(float(corner)/3.0+a)+age*(b-.5)*13.0;
            uv += radius*float2(cos(theta), sin(theta)*(.45+.55*b));
            float opacity = (1.0-smoothstep(.32,1.0,age))*(1.0-smoothstep(.84,1.0,p));
            float3 dust = mix(source.rgb*1.35, float3(.13,.095,.07)*source.a, .68*age);
            tint = float4(dust,source.a)*opacity;
        }
        return {float4(uv*float2(2,-2)+float2(-1,1),0,1),uv,tint,id<3 ? p : -1.0};
    }
    fragment float4 erodeHand(Varying v [[stage_in]], texture2d<float> hand [[texture(0)]]) {
        if (v.progress < 0) return v.tint;
        constexpr sampler s(coord::normalized, filter::nearest, address::clamp_to_zero);
        float4 color = hand.sample(s,v.uv);
        if (color.a == 0) return color;
        float delta = releaseAt(v.uv)-v.progress;
        color.rgb *= .60+.40*smoothstep(.0,.044,delta);
        return color*smoothstep(-.008,.008,delta);
    }
    """
}
