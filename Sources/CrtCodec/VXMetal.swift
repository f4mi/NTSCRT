import Foundation
import Metal

/// The capture pass shares memory with the CPU codec on Apple silicon.
/// Encode the complete light scatter and readout in one command buffer.
final class VXMetal {
  static let shared: VXMetal? = {
    guard ProcessInfo.processInfo.environment["VX_CPU"] != "1",
      let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
      device.supportsFamily(.apple7), let queue = device.makeCommandQueue()
    else { return nil }
    do { return try VXMetal(queue) } catch {
      NSLog("VX Metal unavailable: %@", String(describing: error))
      return nil
    }
  }()

  private let queue: MTLCommandQueue
  private let stages: [MTLComputePipelineState]
  private let lock = NSLock()
  private var buffers: [MTLBuffer] = []

  private init(_ queue: MTLCommandQueue) throws {
    self.queue = queue
    let options = MTLCompileOptions()
    if #available(macOS 15, *) { options.mathMode = .safe } else { options.fastMathEnabled = false }
    let library = try queue.device.makeLibrary(
      source: Self.source + Self.dvSource, options: options)
    stages = try [
      "extractLight", "spread", "readCCD", "meterDV", "applyDV", "filterDV", "detailDV",
      "gradientDV", "quantDV", "blockDV", "outputDV", "columnDV", "exposureDV",
    ].map { name in
      guard let kernel = library.makeFunction(name: name) else {
        throw CocoaError(.coderInvalidValue)
      }
      return try queue.device.makeComputePipelineState(function: kernel)
    }
  }

  struct Controls {
    var boost, exposure, gain, read: Float
    var amount, amp, chroma, limit: Float
    var wb, fade, mono, db: Float
    var bloom, full: Float
    var effect, guided: UInt32
  }

  func process(
    _ raw: [UInt8], _ w: Int, _ h: Int, _ frame: Int, _ depth: [Float]?,
    _ controls: Controls, dv: DigitalSettings? = nil
  ) -> [UInt8]? {
    if dv != nil && (w != 720 || h != 480) { return nil }
    let n = w * h
    guard n > 0, n <= 4096 * 2160, raw.count == n * 4, depth == nil || depth?.count == n else {
      return nil
    }
    lock.lock()
    defer { lock.unlock() }
    if buffers.first?.length ?? 0 < n * 4 {
      let sizes = [4, 4, 4, 16, 16]
      buffers = []
      let allocated = sizes.compactMap {
        queue.device.makeBuffer(length: n * $0, options: .storageModeShared)
      }
      guard allocated.count == sizes.count else { return nil }
      buffers = allocated
    }
    guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
    else { return nil }
    command.label = "VX bloom and CCD"
    raw.withUnsafeBytes {
      buffers[0].contents().copyMemory(from: $0.baseAddress!, byteCount: n * 4)
    }
    depth?.withUnsafeBytes {
      buffers[2].contents().copyMemory(from: $0.baseAddress!, byteCount: n * 4)
    }
    var dims = SIMD4<UInt32>(UInt32(w), UInt32(h), UInt32(truncatingIfNeeded: frame), 0)
    var params = controls
    for i in 0...2 { encoder.setBuffer(buffers[i], offset: 0, index: i) }
    encoder.setBytes(&params, length: MemoryLayout<Controls>.stride, index: 6)
    DigitalVideoRenderer.srgbToLinear.withUnsafeBytes {
      encoder.setBytes($0.baseAddress!, length: $0.count, index: 7)
    }
    func run(_ stage: Int, _ pass: Int) {
      dims.w = UInt32(pass)
      encoder.setBytes(&dims, length: 16, index: 5)
      encoder.setBuffer(buffers[3 + pass % 2], offset: 0, index: 3)
      encoder.setBuffer(buffers[4 - pass % 2], offset: 0, index: 4)
      encoder.setComputePipelineState(stages[stage])
      encoder.dispatchThreads(
        MTLSize(width: w, height: h, depth: 1),
        threadsPerThreadgroup: MTLSize(width: 32, height: 8, depth: 1))
    }
    if params.bloom > 0 {
      run(0, 1)
      for pass in 0..<4 { run(1, pass) }
    }
    run(2, 0)
    if let dv { Self.encodeDV(encoder, stages, dv, controls.db) }
    encoder.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    guard command.status == .completed else { return nil }
    return Array(
      UnsafeBufferPointer(
        start: buffers[1].contents().assumingMemoryBound(to: UInt8.self), count: n * 4))
  }

  private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Controls {
      float boost, exposure, gain, read;
      float amount, amp, chroma, limit;
      float wb, fade, mono, db;
      float bloom, full;
      uint effect, guided;
    };
    kernel void extractLight(device const uchar4 *src [[buffer(0)]], device const float *depth [[buffer(2)]],
        device float4 *out [[buffer(4)]], constant uint4 &d [[buffer(5)]], constant Controls &p [[buffer(6)]],
        constant float *lut [[buffer(7)]], uint2 xy [[thread_position_in_grid]]) {
      uint i = xy.y*d.x+xy.x;
      uchar3 c = src[i].xyz;
      float light = max(0.f,min(2.f,lut[max(max(c.x,c.y),c.z)]*p.boost)-0.68f);
      out[i] = float4(light,light,p.guided ? light*depth[i] : 0.f,0.f);
    }
    kernel void spread(device const float4 *src [[buffer(3)]], device float4 *out [[buffer(4)]],
        constant uint4 &d [[buffer(5)]], uint2 xy [[thread_position_in_grid]]) {
      int r = max(1,int(d.x)/220);
      int axis = d.w & 1;
      int stride = axis ? int(d.x) : 1;
      int pos = xy[axis], end = int(d[axis])-1-pos;
      int i = xy.y*d.x+xy.x;
      float3 s = 0.f;
      for(int j=-3*r;j<=3*r;++j) {
        float3 v = src[i+clamp(j,-pos,end)*stride].xyz;
        if(abs(j)<=r) s.x+=v.x;
        s.yz+=v.yz;
      }
      out[i] = float4(s.x/(2*r+1),s.yz/(6*r+1),0.f);
    }

    // Random access into the same SplitMix64 streams as the CPU rows.
    float randAt(ulong seed, uint index) {
      ulong z=seed+0x9E3779B97F4A7C15ul*(ulong(index)+1ul);
      z=(z^(z>>30))*0xBF58476D1CE4E5B9ul;
      z=(z^(z>>27))*0x94D049BB133111EBul;
      return float((z^(z>>31))>>32)*0x1p-32f;
    }
    float innovation(ulong seed, uint k) {
      return (randAt(seed,k)+randAt(seed,k+1)+randAt(seed,k+2)-1.5f)*2;
    }
    float3 residual(ulong seed,uint k,float floorValue,bool old) {
      float b=(randAt(seed,k)+randAt(seed,k+1)-1)*2.449f*floorValue*(old?1.f:0.64f);
      float r=(randAt(seed,k+2)+randAt(seed,k+3)-1)*2.449f*floorValue*(old?0.94f:1.4f);
      return float3(1.772f*b,-0.344136f*b-0.714136f*r,1.402f*r);
    }
    kernel void readCCD(device const uchar4 *src [[buffer(0)]], device uchar4 *dst [[buffer(1)]],
        device const float *depth [[buffer(2)]], device const float4 *blur [[buffer(3)]],
        constant uint4 &d [[buffer(5)]], constant Controls &p [[buffer(6)]], constant float *lut [[buffer(7)]],
        uint2 xy [[thread_position_in_grid]]) {
      uint x=xy.x,y=xy.y,i=y*d.x+x;
      float halo=0;
      if(p.bloom>0) {
        float3 b=blur[i].xyz;
        float spill=1;
        if(p.guided && b.y>0.00001f) {
          float a=b.z/b.y;
          spill=1/(1+12*abs(a-depth[i])/max(0.01f,a+depth[i]));
        }
        halo=p.bloom*(b.x*(0.3f+0.3f*spill)+b.y*spill*0.65f);
      }
      bool old=p.full<20000;
      ulong fixedSeed=ulong(y)*0xDAC4EB31ul ^ ulong(p.full);
      ulong time=ulong(d.z)*0x39ACD9A5ul;
      ulong row=ulong(y)*0xAB813965ul ^ time;
      ulong prior=(ulong(y)-2ul)*0xAB813965ul ^ time;
      float line=(randAt(row,0)-0.5f)*p.read*0.45f;
      float3 rgb;
      uchar4 raw=src[i];
      for(uint c=0;c<3;c++) {
        float well=p.full*float3(0.68f,1.f,0.84f)[c];
        float input=lut[raw[c]];
        float signal=input*p.boost+halo;
        if(p.amount>0) {
          uint j=9*x+3*c;
          float prnu=(randAt(fixedSeed,j)-0.5f)*0.018f;
          float bias=(randAt(fixedSeed,j+1)-0.5f)*p.read*0.6f;
          float hot=randAt(fixedSeed,j+2)<0.000018f?260.f:0.f;
          float stripe=(randAt(ulong(x)*0xEF13A521ul,c)-0.5f)*p.read*0.38f;
          float electrons=max(0.f,input*p.exposure*well);
          float z=innovation(row,j+1);
          float noise;
          if(electrons<12) {
            ulong seed=ulong(i*3+c)*0x6B40A483ul ^ ulong(d.z)*0xAF9616BBul;
            float product=randAt(seed,0), limit=exp(-electrons);
            uint k=0;
            while(product>limit) product*=randAt(seed,++k);
            noise=float(k)-electrons+p.read*z;
          } else {
            float v=z;
            if(old) {
              float lag=x?innovation(row,j-8):0.f;
              float bright=saturate((signal-0.68f)*4);
              float shaped=z+lag*(0.39f+0.23f*bright)-innovation(prior,j+1)*(0.31f-0.26f*bright);
              v+=saturate((signal-0.035f)*12)*max(0.f,1-p.db/12)*(shaped*(1.095f+0.14f*bright)-z);
            }
            noise=sqrt(electrons+p.read*p.read)*v;
          }
          float toe=max(0.f,1-signal*(old?48.f:100.f));
          float delta=noise*(1-(old?0.49f:0.5f)*p.limit*toe)+bias+line+stripe+electrons*prnu;
          signal+=(delta*p.amp+hot*p.amount*p.gain)/well;
        }
        float v=max(0.f,signal*float3(1+p.wb,1,1-p.wb)[c]);
        rgb[c]=255*(v<=0.0031308f?v*12.92f:1.055f*pow(v,1.f/2.4f)-0.055f);
      }
      float l=dot(rgb,float3(0.114f,0.587f,0.299f));
      ulong colors=ulong(y/3)*0xBC74104Bul ^ ulong(d.z)*0x72394585ul ^ 0xA192ul;
      uint k=x/6*4;
      rgb+=mix(residual(colors,k,p.chroma,old),residual(colors,k+4,p.chroma,old),float(x%6)/6)
        *max(0.f,1-l/160)*min(1.f,0.4f+l/12);
      switch(p.effect) {
        case 1: case 7: rgb=l*float3(0.73f,0.96f,1.12f); break;
        case 2: rgb=float3(l); break;
        case 3: rgb=255-rgb; break;
        case 4: rgb=select(rgb,255-rgb,rgb>128.f); break;
      }
      if(p.effect==7 && (y<d.y/5 || y>=d.y-d.y/5)) rgb=0.f;
      rgb=mix(rgb,float3(l),p.mono);
      dst[i]=uchar4(uchar3(clamp(rgb*p.fade+0.5f,0.f,255.f)),raw.w);
    }
    """
}
