import Metal

extension VXMetal {
  /// Only send independent 8×8 DV pictures through the fused codec. Damage,
  /// inter prediction and bitrate fitting require the CPU reference state.
  static func supportsDV(_ s: DigitalSettings) -> Bool {
    s.vx && s.codec == .dct && s.chroma == .quarterWide && s.blockSize == 8
      && s["chroma_upsampling"] >= 0.5 && s["keyframe_interval"] <= 0
      && s["data_loss"] == 0 && s.effective("bit_errors") == 0 && s.bitsPerPixel == 0
      && s["deblocking"] == 0 && s.generations == 0
  }

  static let tables = DigitalCodec.basis + DigitalCodec.lumaTable + DigitalCodec.chromaTable

  static func encodeDV(
    _ e: MTLComputeCommandEncoder, _ stages: [MTLComputePipelineState],
    _ s: DigitalSettings, _ db: Float
  ) {
    let curve = CCDResponse(strength: Float(s["ccd_response"]))
    let warm = Float(s["white_balance"])
    let clean: Float = s["vx_effect"] < 0.5 && s["vx_fade"] == 0 ? 1 : 0
    let coring: Float = s["vx_body"] > 1.5 ? min(1, max(0, (db - 15) / 3)) : 0
    let args: [Float] = [
      1 - 0.25 * warm, 1 - 0.15 * Float(s["tint"]), 1 + 0.25 * warm, 0.03 * curve.flare,
      Float(s["smear"]) * 1.25, curve.clipLight - 1, curve.kneeSlope, clean,
      Float(s["noise_reduction"]), Float(s["sharpening"]), Float(s["sharpening_width"]), coring,
      curve.black, curve.lumaScale, Float(s["saturation"]) * curve.chromaScale,
      DigitalCodec.tableScale(quality: s["quality"]), Float(s["fixed_bitrate"]),
    ]
    args.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 8) }
    tables.withUnsafeBytes { e.setBytes($0.baseAddress!, length: $0.count, index: 9) }
    func dispatch(_ index: Int, _ width: Int, _ height: Int, _ x: Int = 32, _ y: Int = 8) {
      e.setComputePipelineState(stages[index])
      e.dispatchThreads(
        MTLSize(width: width, height: height, depth: 1),
        threadsPerThreadgroup: MTLSize(width: x, height: y, depth: 1))
    }
    dispatch(3, 768, 30, 256, 1)
    dispatch(11, 768, 1, 256, 1)
    dispatch(12, 256, 1, 256, 1)
    dispatch(4, 720, 480)
    dispatch(5, 720, 480)
    dispatch(6, 720, 480)
    dispatch(7, 480 * 32, 1, 256, 1)
    dispatch(8, 256, 1, 256, 1)
    dispatch(9, 720 + 184 * 2, 480, 8, 8)
    dispatch(10, 720, 480)
  }

  static let dvSource = """

    // The depth buffer becomes scratch after readCCD. Each thread handles a
    // column, and each group builds its own histogram for the smear meter.
    kernel void meterDV(device const uchar4 *src [[buffer(1)]], device float *stats [[buffer(2)]],
        constant float *lut [[buffer(7)]],constant float *p [[buffer(8)]],
        uint2 pos [[thread_position_in_grid]], uint j [[thread_index_in_threadgroup]]) {
      uint x=pos.x, offset=pos.y*3072;
      threadgroup atomic_uint hist[256];
      atomic_store_explicit(hist+j,0,memory_order_relaxed);
      threadgroup_barrier(mem_flags::mem_threadgroup);
      float streak=0, light=0, weight=0;
      if(x<720) {
        float dx=(float(x)+0.5f)/720*2-1;
        for(uint y=pos.y*16;y<(pos.y+1)*16;++y) {
          uchar3 c=src[y*720+x].xyz;
          int top=max(c.x,max(c.y,c.z));
          streak+=max(0,top-234)/21.f;
          if(((x|y)&1)==0) {
            uint bin=(306*c.z+601*c.y+117*c.x)>>10;
            atomic_fetch_add_explicit(hist+bin,1,memory_order_relaxed);
            float dy=(float(y)+0.5f)/480*2-1;
            float wt=max(0.15f,1-0.6f*(dx*dx+dy*dy));
            light+=(0.2126f*lut[c.z]*p[2]+0.7152f*lut[c.y]*p[1]+0.0722f*lut[c.x]*p[0])*wt;
            weight+=wt;
          }
        }
        stats[offset+x]=streak;
        stats[offset+720+x]=light;
        stats[offset+1440+x]=weight;
      }
      threadgroup_barrier(mem_flags::mem_threadgroup);
      stats[offset+2160+x]=float(atomic_load_explicit(hist+j,memory_order_relaxed));
    }

    kernel void columnDV(device float *stats [[buffer(2)]],uint x [[thread_position_in_grid]]) {
      float4 a=0;
      for(uint k=0;k<30;k++) {
        uint b=k*3072+x;
        if(x<720) a.xyz+=float3(stats[b],stats[b+720],stats[b+1440]);
        a.w+=stats[b+2160];
      }
      if(x<720) {
        stats[93000+x]=a.x; stats[94000+x]=a.y; stats[95000+x]=a.z;
      }
      stats[96000+x]=a.w;
    }
    kernel void exposureDV(device float *stats [[buffer(2)]], constant float *lut [[buffer(7)]],
        constant float *p [[buffer(8)]],uint x [[thread_position_in_grid]]) {
      threadgroup float hist[256];
      threadgroup float2 light[256];
      float2 sum=0;
      for(uint i=x;i<720;i+=256) sum+=float2(stats[94000+i],stats[95000+i]);
      light[x]=sum;
      hist[x]=stats[96000+x]+stats[96256+x]+stats[96512+x];
      threadgroup_barrier(mem_flags::mem_threadgroup);
      for(uint step=128;step;step>>=1) {
        if(x<step) light[x]+=light[x+step];
        threadgroup_barrier(mem_flags::mem_threadgroup);
      }
      if(x==0) {
        uint k=0;
        float n=0;
        for(;k<255;k++) { n+=hist[k]; if(n>=43200) break; }
        stats[0]=p[3]*light[0].x/light[0].y;
        stats[1]=p[4]*sqrt(clamp(lut[100]/max(lut[k],0.0001f),1.f,8.f)/8);
      }
    }

    kernel void applyDV(device const uchar4 *raw [[buffer(0)]],device const uchar4 *src [[buffer(1)]],
        device const float *stats [[buffer(2)]],device float4 *out [[buffer(3)]],
        constant Controls &cam [[buffer(6)]],constant float *lut [[buffer(7)]],constant float *p [[buffer(8)]],
        uint2 xy [[thread_position_in_grid]], uint j [[thread_index_in_threadgroup]]) {
      int x=int(xy.x)+93000, i=xy.y*720+xy.x;
      float smear=(stats[max(93000,x-1)]+2*stats[x]+stats[min(x+1,93719)])/(4*480);
      float veil=stats[0]+min(1.f,sqrt(smear)*stats[1]);
      uchar3 c=src[i].xyz;
      float3 a=float3(c);
      if(p[7]>0) {
        uchar3 v=raw[i].xyz;
        float3 s=float3(lut[v.x],lut[v.y],lut[v.z])*cam.boost;
        a=min(255.f,255*select(1.055f*pow(s,float3(1.f/2.4f))-0.055f,s*12.92f,s<=0.0031308f));
      }
      float hi=max(a.x,max(a.y,a.z)),lo=min(a.x,min(a.y,a.z));
      float t=saturate((hi-234)/21),white=lo/max(1.f,hi);
      float over=hi>=235?1+p[5]*t*t*white*white:1;
      float3 s=float3(lut[c.x]*p[0],lut[c.y]*p[1],lut[c.z]*p[2])*over+veil;
      float3 rgb=255*select(1.055f*pow(s,float3(1.f/2.4f))-0.055f,s*12.92f,s<=0.0031308f);
      float knee=0.72f*255;
      rgb=clamp(min(rgb,knee+(rgb-knee)*p[6]),0.f,255.f);
      out[i]=float4(0.299f*rgb.z+0.587f*rgb.y+0.114f*rgb.x,
        128-0.168736f*rgb.z-0.331264f*rgb.y+0.5f*rgb.x,
        128+0.5f*rgb.z-0.418688f*rgb.y-0.081312f*rgb.x,0);
    }

    inline int atDV(int2 q) {return clamp(q.y,0,479)*720+clamp(q.x,0,719);}
    kernel void filterDV(device const float4 *src [[buffer(3)]],device float4 *out [[buffer(4)]],
        constant float *p [[buffer(8)]],uint2 xy [[thread_position_in_grid]]) {
      int i=xy.y*720+xy.x;
      float3 a=src[i].xyz;
      float y=0, n=0;
      float2 uv=0;
      if(p[8]>0) {
        for(int j=-2;j<=2;++j) {
          float2 row=0;
          for(int k=-2;k<=2;++k) {
            float3 b=src[atDV(int2(xy)+int2(k,j))].xyz;
            row+=b.yz;
            if(abs(k)<2 && abs(j)<2 && abs(a.x-b.x)<4+26*p[8]) { y+=b.x; n+=1; }
          }
          uv+=row/5;
        }
        a.x+=(y/n-a.x)*min(1.f,p[8]*1.2f);
        a.yz+=(uv/5-a.yz)*p[8];
      }
      out[i]=float4(a.x,128+(a.yz-128)*p[14],0);
    }
    kernel void detailDV(device float4 *out [[buffer(3)]],device const float4 *src [[buffer(4)]],
        constant float *p [[buffer(8)]],uint2 xy [[thread_position_in_grid]]) {
      int i=xy.y*720+xy.x;
      float3 a=src[i].xyz;
      if(p[9]>0) {
        float width=clamp(p[10],1.f,4.f);
        int r=int(width);
        float2 sum=0;
        for(int j=-r-1;j<=r+1;j++) {
          float2 row=0;
          for(int k=-r-1;k<=r+1;k++) {
            float b=src[atDV(int2(xy)+int2(k,j))].x;
            if(abs(j)<=r && abs(k)<=r) row.x+=b;
            row.y+=b;
          }
          sum+=row/float2(2*r+1,2*r+3);
        }
        sum/=float2(2*r+1,2*r+3);
        float detail=a.x-(sum.x+(sum.y-sum.x)*(width-r));
        float gate=1-p[11]*0.95f*saturate((22-abs(detail))/10);
        a.x=clamp(a.x+2.2f*p[9]*gate*detail,0.f,255.f);
      }
      out[i]=float4(p[12]+a.x*p[13],a.yz,0);
    }
    kernel void gradientDV(device const float4 *src [[buffer(3)]],device float *stats [[buffer(2)]],
        uint tid [[thread_position_in_grid]]) {
      uint y=tid/32, lane=tid%32;
      float s=0;
      for(uint x=lane;x<719;x+=32) {
        uint i=y*720+x;
        s+=abs(src[i+1].x-src[i].x)+abs(src[min(y+1,479u)*720+x].x-src[i].x);
      }
      float total=simd_sum(s);
      if(lane==0) stats[y]=total;
    }
    kernel void quantDV(device float *stats [[buffer(2)]],constant float *p [[buffer(8)]],
        uint x [[thread_position_in_grid]]) {
      threadgroup float sum[256];
      sum[x]=stats[x]+(x<224?stats[x+256]:0.f);
      threadgroup_barrier(mem_flags::mem_threadgroup);
      for(uint step=128;step;step>>=1) {
        if(x<step) sum[x]+=sum[x+step];
        threadgroup_barrier(mem_flags::mem_threadgroup);
      }
      if(x==0) stats[0]=p[15]*clamp(pow(max(0.05f,sum[0]/(720*480)/14),p[16]),0.5f,6.f);
    }

    // One 8x8 threadgroup transforms, quantizes and reconstructs one block.
    // Chroma uses 180 valid samples per row, padded to 184 for the last block.
    kernel void blockDV(device const float *stats [[buffer(2)]],device const float4 *src [[buffer(3)]],
        device uchar *coded [[buffer(4)]],constant float *table [[buffer(9)]],
        uint2 pos [[thread_position_in_grid]],uint2 t [[thread_position_in_threadgroup]]) {
      threadgroup float a[64], b[64];
      uint x=t.x,y=t.y,j=y*8+x,i=pos.y*720+pos.x;
      float v=0;
      if(pos.x<720) v=src[i].x;
      else {
        uint c=pos.x<904?1:2;
        uint left=((pos.x-720)%184)*4;
        for(uint k=0;k<4;k++) v+=src[pos.y*720+min(719u,left+k)][c];
        v/=4;
      }
      a[j]=v-128;
      threadgroup_barrier(mem_flags::mem_threadgroup);
      float s=0;
      for(uint k=0;k<8;k++) s+=table[x*8+k]*a[y*8+k];
      b[j]=s;
      threadgroup_barrier(mem_flags::mem_threadgroup);
      s=0;
      for(uint k=0;k<8;k++) s+=table[y*8+k]*b[k*8+x];
      float step=max(1.f,round(table[(pos.x<720?64:128)+j]*stats[0]));
      a[j]=round(s/step)*step;
      threadgroup_barrier(mem_flags::mem_threadgroup);
      s=0;
      for(uint k=0;k<8;k++) s+=table[k*8+y]*a[k*8+x];
      b[j]=s;
      threadgroup_barrier(mem_flags::mem_threadgroup);
      s=0;
      for(uint k=0;k<8;k++) s+=table[k*8+x]*b[y*8+k];
      coded[pos.y*1088+pos.x]=uchar(clamp(round(s+128),0.f,255.f));
    }
    kernel void outputDV(device uchar4 *out [[buffer(1)]],device const uchar *coded [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]]) {
      uint row=pos.y*1088;
      float y=coded[row+pos.x], u=float(coded[row+720+pos.x/4])-128,v=float(coded[row+904+pos.x/4])-128;
      out[pos.y*720+pos.x]=uchar4(uchar3(clamp(round(float3(y+1.772f*u,y-0.344136f*u-0.714136f*v,y+1.402f*v)),0.f,255.f)),255);
    }
    """
}
