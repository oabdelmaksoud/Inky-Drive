import Foundation
import MetalKit
import simd

/// The body exits completely before turning, then peeks back in face first.
struct InkySwim {
    let x, y, tilt: Float
    let facingLeft: Bool

    static func pose(at time: Float, width: Float, diameter: Float) -> InkySwim {
        let t = time.truncatingRemainder(dividingBy: 16)
        func ease(_ start: Float, _ end: Float) -> Float {
            let u = min(1, max(0, (t - start) / (end - start)))
            return u*u*(3-2*u)
        }
        let hidden = width/2 + diameter*0.68
        let peek = width/2 - diameter*0.08
        let left = t >= 4 && t < 11
        let x: Float
        switch t {
        case ..<4:
            // A small windup, followed by a burst to the right.
            x = hidden*ease(1.4,3.78) - diameter*0.12*ease(0.7,1.4)*(1-ease(1.4,1.9))
        case ..<6:
            x = hidden - (hidden-peek)*(ease(4.15,4.82)-ease(5.35,5.93))
        case ..<10:
            let u = (t-6)/4
            x = hidden*cos(.pi*u)
        case ..<12.7:
            x = -hidden + (hidden-peek)*(ease(11.08,11.82)-0.33*ease(12.13,12.48))
        default:
            x = -(peek + (hidden-peek)*0.33)*(1-ease(12.7,15.3))
                + diameter*0.12*ease(14.5,15.35)*(1-ease(15.35,16))
        }
        let bob = sin(.pi*t*0.5)
        let y = diameter*(0.092*bob + 0.037*sin(.pi*t))
        return InkySwim(x:x, y:y, tilt:0.17*bob, facingLeft:left)
    }

    var orientation: simd_quatf {
        let turn = simd_quatf(angle:facingLeft ? .pi : 0,axis:SIMD3(0,1,0))
        return turn * simd_quatf(angle:tilt,axis:SIMD3(0,0,1))
    }
}

// Use the artwork's alpha as the outline of both sides of the glass. The
// rounded profile closes at the tentacle tips, even during a full rotation.
private enum GlassGeometry {
    struct Vertex {
        let position: SIMD4<Float>
        let normal: SIMD4<Float>
    }

    static func make(image:CGImage) throws -> ([Vertex],[UInt32]) {
        let size = 96
        var mask = [UInt8](repeating:0,count:size*size)
        try mask.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data:bytes.baseAddress,width:size,height:size,
                                          bitsPerComponent:8,bytesPerRow:size,space:CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo:CGImageAlphaInfo.alphaOnly.rawValue)
            else { throw CocoaError(.coderInvalidValue) }
            context.interpolationQuality = .high
            context.draw(image,in:CGRect(x:0,y:0,width:size,height:size))
        }
        // Diffuse inward from the edge to soften the bevel without introducing
        // sharp creases where the wing feathers join.
        var height = mask.map { Float($0)/255 }
        var next = [Float](repeating:0,count:mask.count)
        for _ in 0..<32 {
            for y in 1..<(size-1) {
                for x in 1..<(size-1) {
                    let i = y*size+x
                    let sum = height[i-1]+height[i+1]+height[i-size]+height[i+size]
                    next[i] = 0.25*sum*Float(mask[i])/255
                }
            }
            swap(&height,&next)
        }
        var vertices = [Vertex]()
        var indices = [UInt32]()
        let step = 1 / (0.45*Float(size))
        let depth:Float = 0.14
        for side:Float in [1,-1] {
            let base = UInt32(vertices.count)
            for i in mask.indices {
                let x = i%size, y = i/size
                let xy = (SIMD2(Float(x),Float(y)) - SIMD2(repeating:Float(size-1)/2))*step
                let p = SIMD4(xy.x,xy.y,side*depth*height[i],1)
                var slope = xy*0.28
                if x>0 && y>0 && x<size-1 && y<size-1 {
                    slope += SIMD2(height[i-1]-height[i+1],height[i-size]-height[i+size])*(depth/(2*step))
                }
                let n = normalize(SIMD3(slope.x,slope.y,side))
                vertices.append(Vertex(position:p,normal:SIMD4(n,0)))
                guard x>0, y>0, mask[i]|mask[i-1]|mask[i-size]|mask[i-size-1] != 0 else { continue }
                let d = base+UInt32(i), b = d-UInt32(size)
                indices += [b-1,b,d,b-1,d,d-1]
            }
        }
        guard !indices.isEmpty else { throw CocoaError(.coderInvalidValue) }
        return (vertices,indices)
    }
}

final class SkydiveGlass {
    nonisolated static func load(device: MTLDevice, image: CGImage, samples:Int) async throws -> sending SkydiveGlass {
        try SkydiveGlass(device:device,image:image,samples:samples)
    }
    private let pipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let mesh, indices: MTLBuffer
    private let count: Int
    private let texture: MTLTexture
    let queue: MTLCommandQueue

    init(device: MTLDevice, image: CGImage, samples:Int) throws {
        let library = try device.makeLibrary(source:Self.shader,options:nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name:"rotateGlass")
        descriptor.fragmentFunction = library.makeFunction(name:"shadeGlass")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        descriptor.depthAttachmentPixelFormat = .depth32Float
        descriptor.rasterSampleCount = samples
        pipeline = try device.makeRenderPipelineState(descriptor:descriptor)
        let state = MTLDepthStencilDescriptor()
        state.isDepthWriteEnabled = true
        state.depthCompareFunction = .less
        let (v,i) = try GlassGeometry.make(image:image)
        guard let q = device.makeCommandQueue(), let ds = device.makeDepthStencilState(descriptor:state),
              let vb = device.makeBuffer(bytes:v,length:v.count*MemoryLayout<GlassGeometry.Vertex>.stride),
              let ib = device.makeBuffer(bytes:i,length:i.count*MemoryLayout<UInt32>.stride)
        else { throw CocoaError(.coderInvalidValue) }
        queue = q; depth = ds; mesh = vb; indices = ib; count = i.count
        texture = try MTKTextureLoader(device:device).newTexture(cgImage:image,options:[.SRGB:false])
    }

    func draw(_ encoder: MTLRenderCommandEncoder, time:Float, listening:Float,
              orientation:simd_quatf, offset:SIMD2<Float>, voice:Float = 0, playTime:Float = -1,
              swim:InkySwim? = nil, canvas:SIMD2<Float> = SIMD2(1,1)) {
        var settings = SIMD4(time,listening,offset.x,offset.y)
        // Ease in a short greeting between blinks. A tap takes priority.
        let idle = time.truncatingRemainder(dividingBy: 8.4) - 3.45
        func pulse(_ time: Float, _ center: Float, _ radius: Float) -> Float {
            let x = max(0, 1 - abs(time - center) / radius)
            return x*x*(3-2*x)
        }
        let hello = pulse(idle, 0.9, 0.9) * (1 - 0.75 * listening)
        let grin = max(hello, pulse(playTime, 1.12, 0.48))
        let wink = max(pulse(idle, 0.9, 0.32), pulse(playTime, 1.12, 0.29))
        var action = SIMD4(voice, playTime, grin, min(1, wink*2))
        var rotation = simd_float3x3(orientation * (swim?.orientation ?? simd_quatf(real:1,imag:.zero)))
        var lane = SIMD4(canvas.y/canvas.x, 2*(swim?.x ?? 0)/canvas.x, -2*(swim?.y ?? 0)/canvas.y, 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setVertexBuffer(mesh,offset:0,index:0)
        encoder.setVertexBytes(&settings,length:MemoryLayout.size(ofValue:settings),index:1)
        encoder.setVertexBytes(&rotation,length:MemoryLayout.size(ofValue:rotation),index:2)
        encoder.setVertexBytes(&action,length:MemoryLayout.size(ofValue:action),index:3)
        encoder.setVertexBytes(&lane,length:MemoryLayout.size(ofValue:lane),index:4)
        encoder.setFragmentTexture(texture,index:0)
        encoder.setFragmentBytes(&settings,length:8,index:0)
        encoder.setFragmentBytes(&action,length:MemoryLayout.size(ofValue:action),index:1)
        encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,indexBuffer:indices,indexBufferOffset:0)
        encoder.endEncoding()
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 point, normal; };
    struct Surface { float4 pos [[position]]; float3 n; float3 p; float2 uv; };
    vertex Surface rotateGlass(uint id [[vertex_id]], device const Vertex *mesh [[buffer(0)]],
                               constant float4 &params [[buffer(1)]],
                               constant float3x3 &gesture [[buffer(2)]],
                               constant float4 &action [[buffer(3)]],
                               constant float4 &lane [[buffer(4)]]) {
        Vertex v = mesh[id];
        float t = params.x;
        float2 uv = v.point.xy*0.45 + 0.5;
        // B3's mantle contracts first. The stroke travels down the three
        // trailing arms, with their bases anchored at the lower rim.
        float beat = t * 3.15;
        float effort = 0.62 + 0.18*params.y + 0.55*action.x;
        float3 local = v.point.xyz;
        float arm = smoothstep(0.60,0.74,uv.y);
        float reach = arm * saturate(0.68 - uv.x + 1.45*(uv.y-0.60));
        float curl = beat - 5.0*reach + 8.0*(uv.y-0.70);
        float squeeze = effort*0.049*sin(beat);
        local.x -= (local.x-0.18)*squeeze;
        local.y += (local.y-0.18)*squeeze*0.72;
        local.z *= 1.0+squeeze;
        local += effort*reach*float3(0.065*cos(curl),0.115*sin(curl),0.14*cos(curl));
        local.xy += float2(0.039, -0.055)*effort*sin(beat-0.5);
        // Lift the outer arm, then flick its tip twice while smiling.
        float rim = 0.713 - 0.15*max(uv.x-0.25,0.0);
        float armMask = (1.0-smoothstep(rim-0.008,rim+0.008,uv.y))
                      * (1.0-smoothstep(0.28,0.48,uv.x)) * smoothstep(0.565,0.608,uv.y);
        float wave = action.z * armMask;
        float bend = wave*(0.30 + 0.15*sin(t*14.0));
        float2 pivot = float2(-0.06,0.23);
        local.xy = pivot + float2x2(float2(cos(bend),sin(bend)),
                                   float2(-sin(bend),cos(bend)))*(local.xy-pivot);
        local.z += wave*0.12;
        // Wind up, roll around the viewing axis, then spring back upright.
        float tap = action.y;
        float wind = smoothstep(0.0,0.14,tap)*(1.0-smoothstep(0.14,0.32,tap));
        float roll = smoothstep(0.14,0.86,tap);
        float flight = sin(roll*3.141593);
        float land = smoothstep(0.68,0.86,tap)*(1.0-smoothstep(0.86,1.14,tap));
        float squash = 0.13*(wind+land);
        local.xy *= float2(1.0+0.45*squash,1.0-squash);
        float tilt = 6.283185*roll - 0.19*wind + 0.16*land - 0.19*action.z;
        float3x3 rz(float3(cos(tilt),sin(tilt),0),float3(-sin(tilt),cos(tilt),0),float3(0,0,1));
        float pitch = 0.20*sin(t*0.83+0.3);
        float yaw = 0.30*sin(t*0.67-0.28);
        float3x3 rx(float3(1,0,0),float3(0,cos(pitch),sin(pitch)),float3(0,-sin(pitch),cos(pitch)));
        float3x3 ry(float3(cos(yaw),0,-sin(yaw)),float3(0,1,0),float3(sin(yaw),0,cos(yaw)));
        float3x3 rotation = gesture*rz*ry*rx;
        float3 p = rotation*local;
        float zoom = 0.86 + 0.014*sin(t*1.2) + params.y*(0.019+0.014*sin(t*3.1));
        zoom *= 1.0 - 0.23*sqrt(max(0.0,flight)) - 0.09*action.z - 0.06*(wind+land);
        float w = 1.0 - p.z*0.135;
        Surface s;
        s.pos = float4(p.x*zoom,-p.y*zoom+0.034*sin(t*1.2),0.5-0.4*p.z,w);
        // Reserve room for the full stroke and pan at peak voice level.
        s.pos.xy *= 1.13 / 1.2;
        s.pos.y += 0.13*flight - 0.052*(wind+land) + 0.045*action.z;
        s.pos.xy += float2(params.z,-params.w)*w;
        s.pos.x *= lane.x;
        s.pos.xy += lane.yz*w;
        s.uv = uv;
        s.n = rotation*v.normal.xyz;
        s.p = p;
        return s;
    }
    float softbox(float3 r,float3 dir,float2 size) {
        float3 u = normalize(cross(float3(0,1,0),dir));
        float3 v = cross(dir,u);
        float2 d = abs(float2(dot(r,u),dot(r,v))) / size;
        return smoothstep(0.25,0.7,dot(r,dir))*(1.0-smoothstep(0.54,1.18,length(d)));
    }
    // Reconstruct the skin behind each eyelid from the two adjacent strips
    // of the same material. The dark lid follows a shallow arc when closed.
    float3 blinkEye(texture2d<float> art, sampler tex, float2 uv, float3 color, float blink) {
        float2 center = float2(uv.x < 0.71 ? 0.621 : 0.795, 0.456);
        float2 d = (uv-center)/float2(0.041,0.064);
        if (abs(d.x)>1.2 || abs(d.y)>1.2) return color;
        float3 skin = mix(art.sample(tex,float2(center.x-0.052,uv.y)).rgb,
                          art.sample(tex,float2(center.x+0.052,uv.y)).rgb,0.5+d.x*0.39);
        float y = (d.y - blink*(0.18*d.x*d.x-0.03))/max(0.12,1.0-blink);
        float3 iris = art.sample(tex,float2(uv.x,center.y+0.064*y)).rgb;
        float mask = 1.0-smoothstep(0.87,1.03,length(float2(d.x,y)));
        float3 lid = mix(iris,float3(0.01,0.07,0.26),smoothstep(0.6,0.93,blink));
        return mix(color,mix(skin,lid,mask),smoothstep(0.0,0.15,blink));
    }
    fragment float4 shadeGlass(Surface s [[stage_in]],texture2d<float> art [[texture(0)]],
                               constant float2 &params [[buffer(0)]],
                               constant float4 &action [[buffer(1)]]) {
        constexpr sampler sampleArt(filter::linear,address::clamp_to_edge);
        float3 n = normalize(s.n);
        float3 eye = normalize(float3(0,0,7.4)-s.p);
        float3 r = reflect(-eye,n);
        float t = params.x;
        float edge = pow(1.0-saturate(dot(n,eye)),2.1);
        float3 key = normalize(float3(-0.62+0.35*sin(t*0.68),-0.86,0.72));
        float3 fill = normalize(float3(0.97,0.30*cos(t*0.69),0.39));
        float glint = softbox(r,key,float2(0.49,0.115));
        float ribbon = softbox(r,fill,float2(0.105,0.68));
        float diffuse = dot(n,key);
        float4 pixel = art.sample(sampleArt,s.uv);
        if (pixel.a < 0.01) discard_fragment();
        float clock = fmod(t,8.4);
        float distanceToBlink = min(abs(clock-2.4),abs(clock-6.95));
        float blink = (1.0-smoothstep(0.024,0.145,distanceToBlink))*(1.0-action.w);
        if (s.uv.x > 0.71) blink = max(blink,action.w);
        if (blink > 0.0) {
            pixel.rgb = blinkEye(art,sampleArt,s.uv,pixel.rgb,blink);
        }
        if (action.z > 0.0) {
            float2 mouth = s.uv - float2(0.708,0.504);
            float x = clamp(mouth.x,-0.032,0.032);
            float arc = 0.019*(1.0-x*x/0.001024);
            float smile = 1.0-smoothstep(0.006,0.011,length(mouth-float2(x,arc)));
            pixel.rgb = mix(pixel.rgb,float3(0.01,0.07,0.26),smile*saturate(action.z*2.0));
        }
        float3 col = pixel.rgb*(0.91+0.09*diffuse);
        float3 shine = float3(0.08,0.15,0.19)*pow(saturate(dot(r,key)),5.0);
        shine += float3(0.29,0.58,0.8)*ribbon*0.45 + float3(0.88,0.99,1.0)*glint*0.38;
        shine += float3(0.27,0.73,1.0)*edge*0.35;
        return float4(min(col+shine*pixel.a,float3(pixel.a)),pixel.a);
    }
    """
}

// MARK: - Original SkyMuse glass bloom

// Rings follow the two cubic contours of SkydiveMark.svg, in source artwork units.
// Each profile gives the radius and depth of a section of the glass.
private enum OriginalGlassGeometry {
    typealias Point = SIMD2<Float>
    struct Vertex {
        let position: SIMD4<Float>
        let normal: SIMD4<Float>
    }
    static let flower: [Point] = [
        Point(603.735,168.269),
        Point(672.363,149.957),
        Point(748.612,167.718),
        Point(802.444,221.551),
        Point(856.279,275.387),
        Point(874.038,351.640),
        Point(855.726,420.262),
        Point(855.726,420.270),
        Point(905.904,470.543),
        Point(928.643,545.455),
        Point(908.939,618.997),
        Point(889.237,692.535),
        Point(832.083,746.043),
        Point(763.494,764.497),
        Point(763.494,764.497),
        Point(745.042,833.084),
        Point(691.538,890.238),
        Point(617.996,909.940),
        Point(544.460,929.644),
        Point(469.542,906.897),
        Point(419.266,856.729),
        Point(419.266,856.729),
        Point(350.638,875.041),
        Point(274.389,857.280),
        Point(220.555,803.449),
        Point(166.722,749.613),
        Point(148.959,673.358),
        Point(167.272,604.736),
        Point(167.272,604.736),
        Point(117.097,554.459),
        Point(94.357,479.549),
        Point(114.060,406.007),
        Point(133.763,332.469),
        Point(190.920,278.961),
        Point(259.506,260.507),
        Point(259.506,260.507),
        Point(277.959,191.922),
        Point(331.461,134.765),
        Point(405.005,115.062),
        Point(478.547,95.355),
        Point(553.457,118.099),
        Point(603.735,168.269),
        Point(603.735,168.269)
    ]
    static let flowerSegments = "CCLCCLCCLCCLCCLCCL"
    static let pointer: [Point] = [
        Point(429.577,379.585),
        Point(401.749,369.985),
        Point(375.337,397.632),
        Point(384.503,426.757),
        Point(458.524,661.585),
        Point(468.710,693.866),
        Point(511.460,696.284),
        Point(524.914,665.344),
        Point(566.362,569.922),
        Point(657.522,526.547),
        Point(687.093,512.471),
        Point(684.797,467.726),
        Point(653.950,457.064),
        Point(429.577,379.585)
    ]
    static let pointerSegments = "CLCLLCL"
    static func make() -> ([Vertex],[UInt32]) {
        var vertices = [Vertex]()
        var indices = [UInt32]()
        func shell(_ path:[Point], _ segments:String, profile:[Point], raised:Bool) {
            var contour = [Point]()
            var i = 0
            for op in segments {
                let a = path[i]
                let end = path[i+(op == "C" ? 3 : 1)]
                let steps = op == "C" ? 32 : 10
                if distance(a,end) > 0.1 {
                    for k in 0..<steps {
                        let f = Float(k)/Float(steps), g = 1-f
                        var point = a*g + end*f
                        if op == "C" {
                            let left = a*(g*g*g) + path[i+1]*(3*f*g*g)
                            let right = path[i+2]*(3*f*f*g) + end*(f*f*f)
                            point = left + right
                        }
                        contour.append((point - Point(511.5,512.5))/404.5)
                    }
                }
                i += op == "C" ? 3 : 1
            }
            let count = contour.count
            let offset = vertices.count
            let center = raised ? Point(0,0.01) : .zero
            func pos(_ row:Int,_ column:Int) -> SIMD3<Float> {
                let p = center + (contour[(column+count)%count]-center)*profile[row].x
                return SIMD3(p.x,p.y,profile[row].y)
            }
            for row in profile.indices {
                for j in contour.indices {
                    let here = pos(row,j)
                    let tangent = pos(row,j+1)-pos(row,j-1)
                    let slope = pos(min(row+1,profile.count-1),j)-pos(max(row-1,0),j)
                    let normal = profile[row].x == 0 ? SIMD3<Float>(0,0,row == 0 ? 1 : -1) : normalize(cross(slope,tangent)) * (raised ? -1 : 1)
                    vertices.append(Vertex(position:SIMD4(here,raised ? 1 : 0),normal:SIMD4(normal,profile[row].x)))
                    if row > 0 {
                        let a = UInt32(offset+(row-1)*count+j)
                        let b = UInt32(offset+(row-1)*count+(j+1)%count)
                        let c = a+UInt32(count), d = b+UInt32(count)
                        indices += [a,c,d,a,d,b]
                    }
                }
            }
        }
        shell(flower,flowerSegments,profile:[
            Point(0,0.238),Point(0.32,0.23),Point(0.62,0.206),Point(0.76,0.183),
            Point(0.83,0.164),Point(0.88,0.144),Point(0.92,0.122),Point(0.95,0.099),
            Point(0.974,0.073),Point(0.99,0.043),Point(0.998,0.018),Point(1,0),
            Point(0.997,-0.053),Point(0.979,-0.098),Point(0.94,-0.132),Point(0.86,-0.154),
            Point(0.62,-0.19),Point(0.32,-0.21),Point(0,-0.22)
        ],raised:false)
        shell(pointer,pointerSegments,profile:[
            Point(0,0.307),Point(0.6,0.301),Point(0.89,0.292),Point(0.95,0.285),
            Point(0.983,0.276),Point(1,0.262),Point(1,0.210)
        ],raised:true)
        return (vertices,indices)
    }
}

final class OriginalSkyMuseGlass {
    nonisolated static func load(device: MTLDevice, image: CGImage, samples:Int) async throws -> sending OriginalSkyMuseGlass {
        try OriginalSkyMuseGlass(device:device,image:image,samples:samples)
    }
    private let pipeline: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let mesh, indices: MTLBuffer
    private let count: Int
    private let texture: MTLTexture
    let queue: MTLCommandQueue

    init(device: MTLDevice, image: CGImage, samples:Int) throws {
        let library = try device.makeLibrary(source:Self.shader,options:nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name:"rotateGlass")
        descriptor.fragmentFunction = library.makeFunction(name:"shadeGlass")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        descriptor.rasterSampleCount = samples
        pipeline = try device.makeRenderPipelineState(descriptor:descriptor)
        let state = MTLDepthStencilDescriptor()
        state.isDepthWriteEnabled = true
        state.depthCompareFunction = .less
        let (v,i) = OriginalGlassGeometry.make()
        guard let q = device.makeCommandQueue(), let ds = device.makeDepthStencilState(descriptor:state),
              let vb = device.makeBuffer(bytes:v,length:v.count*MemoryLayout<OriginalGlassGeometry.Vertex>.stride),
              let ib = device.makeBuffer(bytes:i,length:i.count*MemoryLayout<UInt32>.stride)
        else { throw CocoaError(.coderInvalidValue) }
        queue = q; depth = ds; mesh = vb; indices = ib; count = i.count
        texture = try MTKTextureLoader(device:device).newTexture(cgImage:image,options:[.SRGB:false])
    }

    func draw(_ encoder: MTLRenderCommandEncoder, time:Float, listening:Float,
              orientation:simd_quatf, offset:SIMD2<Float>) {
        var settings = SIMD4(time,listening,offset.x,offset.y)
        var rotation = simd_float3x3(orientation)
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        encoder.setVertexBuffer(mesh,offset:0,index:0)
        encoder.setVertexBytes(&settings,length:MemoryLayout.size(ofValue:settings),index:1)
        encoder.setVertexBytes(&rotation,length:MemoryLayout.size(ofValue:rotation),index:2)
        encoder.setFragmentTexture(texture,index:0)
        encoder.setFragmentBytes(&settings,length:8,index:0)
        encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,indexBuffer:indices,indexBufferOffset:0)
        encoder.endEncoding()
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 point, normal; };
    struct Surface { float4 pos [[position]]; float3 n; float3 p; float2 uv; float raised; float radius; };
    vertex Surface rotateGlass(uint id [[vertex_id]], device const Vertex *mesh [[buffer(0)]],
                               constant float4 &params [[buffer(1)]],
                               constant float3x3 &gesture [[buffer(2)]]) {
        Vertex v = mesh[id];
        float t = params.x;
        float pitch = 0.20*sin(t*0.83+0.3);
        float yaw = 0.30*sin(t*0.67-0.28);
        float3x3 rx(float3(1,0,0),float3(0,cos(pitch),sin(pitch)),float3(0,-sin(pitch),cos(pitch)));
        float3x3 ry(float3(cos(yaw),0,-sin(yaw)),float3(0,1,0),float3(sin(yaw),0,cos(yaw)));
        float3x3 rotation = gesture*ry*rx;
        float3 p = rotation*v.point.xyz;
        float zoom = 0.899 + 0.014*sin(t*1.2) + params.y*(0.019+0.014*sin(t*3.1));
        float w = 1.0 - p.z*0.135;
        Surface s;
        s.pos = float4(p.x*zoom,-p.y*zoom+0.034*sin(t*1.2),0.5-0.4*p.z,w);
        // Keep the original 1.13x artwork scale inside the 1.2x canvas during a fling.
        s.pos.xy *= 1.13 / 1.2;
        s.pos.xy += float2(params.z,-params.w)*w;
        s.uv = v.point.xy*0.402 + 0.499;
        float3 normal = v.normal.xyz;
        if (v.point.w < 0.5) {
            float3 dome = normalize(float3(v.point.xy*0.33,v.point.z < 0 ? -1.0 : 1.0));
            normal = normalize(mix(dome,normal,smoothstep(0.64,0.985,v.normal.w)));
        }
        s.n = rotation*normal;
        s.p = p;
        s.raised = v.point.w;
        s.radius = v.normal.w;
        return s;
    }
    float softbox(float3 r,float3 dir,float2 size) {
        float3 u = normalize(cross(float3(0,1,0),dir));
        float3 v = cross(dir,u);
        float2 d = abs(float2(dot(r,u),dot(r,v))) / size;
        return smoothstep(0.25,0.7,dot(r,dir))*(1.0-smoothstep(0.54,1.18,length(d)));
    }
    fragment float4 shadeGlass(Surface s [[stage_in]],texture2d<float> art [[texture(0)]],
                               constant float2 &params [[buffer(0)]]) {
        constexpr sampler sampleArt(filter::linear,address::clamp_to_edge);
        float3 n = normalize(s.n);
        float3 eye = normalize(float3(0,0,7.4)-s.p);
        float3 r = reflect(-eye,n);
        float t = params.x;
        float edge = pow(1.0-saturate(dot(n,eye)),2.1);
        float3 key = normalize(float3(-0.62+0.35*sin(t*0.68),-0.86,0.72));
        float3 fill = normalize(float3(0.97,0.30*cos(t*0.69),0.39));
        float glint = softbox(r,key,float2(0.49,0.115));
        float ribbon = softbox(r,fill,float2(0.105,0.68));
        float diffuse = dot(n,key);
        float3 col = art.sample(sampleArt,s.uv).rgb;
        if (s.raised > 0.5) {
            col = mix(float3(0.015,0.24,0.40),float3(0.014,0.019,0.28),smoothstep(0.33,0.64,s.uv.y));
            col += float3(0.02,0.05,0.095)*diffuse;
            col *= 1.0-0.48*smoothstep(0.95,1.0,s.radius);
            col += float3(0.29,0.72,1.0)*(glint*0.83+ribbon*0.44+edge*0.32);
        } else {
            col *= 0.86+0.14*diffuse;
            col += float3(0.08,0.15,0.19)*pow(saturate(dot(r,key)),5.0);
            col += float3(0.29,0.58,0.8)*ribbon*0.63 + float3(0.88,0.99,1.0)*glint*0.50;
            col = mix(col,float3(0.12,0.41,0.85),edge*0.62);
            col += float3(0.27,0.73,1.0)*edge*0.28;
            col += float3(0.12,0.27,0.34)*pow(saturate(dot(r,normalize(float3(-0.1,0.91,-0.4)))),16.0);
        }
        return float4(saturate(col),1);
    }
    """
}

#if os(iOS)
import SwiftUI

struct OriginalGlassView: UIViewRepresentable {
    let animated: Bool
    let listening: Bool
    @Binding var fallback: Bool

    func makeCoordinator() -> Driver { Driver() }

    func makeUIView(context:Context) -> MTKView {
        let view = MTKView(frame:.zero,device:MTLCreateSystemDefaultDevice())
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColorMake(0,0,0,0)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 30
        view.isPaused = true
        guard let device = view.device, let image = UIImage(named:"SkyMuseGlassTexture")?.cgImage else {
            Task { @MainActor in fallback = true }
            return view
        }
        view.sampleCount = device.supportsTextureSampleCount(4) ? 4 : 1
        let driver = context.coordinator
        view.delegate = driver
        let pan = UIPanGestureRecognizer(target:driver,action:#selector(Driver.pan(_:)))
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)
        driver.setup = Task {
            do {
                let glass = try await OriginalSkyMuseGlass.load(device:device,image:image,samples:view.sampleCount)
                guard !Task.isCancelled else { return }
                driver.glass = glass
                view.isPaused = !driver.animated
                view.draw()
            } catch {
                if !Task.isCancelled { fallback = true }
            }
        }
        return view
    }

    func updateUIView(_ view:MTKView,context:Context) {
        let driver = context.coordinator
        if !animated && driver.animated {
            driver.resetMotion()
            view.preferredFramesPerSecond = 30
        }
        driver.animated = animated
        driver.listening = listening
        view.isPaused = !animated || driver.glass == nil
        if view.isPaused && driver.glass != nil { view.setNeedsDisplay() }
    }

    static func dismantleUIView(_ view:MTKView, coordinator:Driver) {
        view.isPaused = true
        view.delegate = nil
        coordinator.setup?.cancel()
        coordinator.glass = nil
    }

    @MainActor final class Driver: NSObject, MTKViewDelegate {
        var animated = false
        var listening = false
        var glass: OriginalSkyMuseGlass?
        var setup: Task<Void,Never>?
        private var last: CFTimeInterval?
        private var time: Float = 0
        private var strength: Float = 0
        private static let identity = simd_quatf(real:1,imag:.zero)
        private var orientation = Driver.identity
        private var spin = SIMD2<Float>.zero
        private var pull = SIMD2<Float>.zero
        private var previous = SIMD2<Float>.zero
        private var dragging = false
        private var released: Float?

        func resetMotion() {
            orientation = Self.identity
            spin = .zero
            pull = .zero
            dragging = false
            released = nil
            last = nil
        }

        // The mesh uses artwork coordinates, with positive Y pointing down.
        private func rotate(_ delta: SIMD2<Float>) {
            let angle = length(delta)
            guard angle > 0 else { return }
            let axis = SIMD3(-delta.y, delta.x, 0) / angle
            orientation = simd_normalize(simd_quatf(angle:angle,axis:axis) * orientation)
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            guard animated, let view = gesture.view as? MTKView, view.bounds.width > 0 else { return }
            let width = Float(view.bounds.width)
            let translation = gesture.translation(in:view)
            let travel = SIMD2(Float(translation.x),Float(translation.y)) / width
            if gesture.state == .began {
                view.preferredFramesPerSecond = 60
                released = nil
                dragging = true
                previous = .zero
                spin = .zero
            }
            guard dragging else { return }
            rotate((travel - previous) * .pi)
            previous = travel
            // Clip-space displacement tops out at 2% of the view width.
            pull = travel * (0.04 / (0.18 + length(travel)))
            if gesture.state == .ended {
                let v = gesture.velocity(in:view)
                let rate = SIMD2(Float(v.x),Float(v.y)) * (.pi / width)
                spin = rate * (24 / max(24,length(rate)))
            }
            if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                dragging = false
                released = 0
            }
        }

        private func advance(_ dt: Float, in view: MTKView) {
            guard let elapsed = released else { return }
            released = elapsed + dt
            if length(spin) > 0.65 {
                let decay = exp(-2.4 * dt)
                rotate(spin * ((1 - decay) / 2.4))
                spin *= decay
            } else if elapsed > 0.25 {
                orientation = simd_slerp(orientation,Self.identity,1 - exp(-4 * dt))
                if length(orientation.imag) < 0.001 {
                    orientation = Self.identity
                    pull = .zero
                    released = nil
                    view.preferredFramesPerSecond = 30
                }
            }
        }

        func mtkView(_ view:MTKView, drawableSizeWillChange size:CGSize) {
            if view.isPaused && glass != nil { view.draw() }
        }

        func draw(in view:MTKView) {
            guard let glass, let pass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable, let buffer = glass.queue.makeCommandBuffer(),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return }
            let now = CACurrentMediaTime()
            let dt = Float(min(0.05,now-(last ?? now)))
            last = now
            if animated {
                advance(dt,in:view)
                strength += ((listening ? 1 : 0) - strength)*dt*4
                time += dt*(1+strength*0.32)
            }
            let t = released ?? 0
            let spring = exp(-10 * t) * (cos(15 * t) + (10.0/15) * sin(15 * t))
            glass.draw(encoder,time:time,listening:strength,orientation:orientation,offset:pull * spring)
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
#endif
