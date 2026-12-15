# NTSCRT VX for macOS

Open a clip with ⌘O. Expand **Digital video** and click **VX1000** or **VX2000**. The highlighted button shows the active camera. The buttons, **MiniDV camera → Camera** dropdown and toolbar **Camera only** presets all load the full profile, reset camera controls, select Smooth sampling at 720 pixels and turn off comparison and analog effects. Saved looks keep their original effects. Choose a 4:3 crop to fill a standard NTSC screen. Start with a progressive 59.94 fps source for motion. A lower-rate source cannot recover missing moments.

* **Viewfinder** defaults to Clean, like a tape transfer. REC, STBY and Playback burn text into the render. Zebra also prints if selected. The counter uses clip time. Battery and tape are simulated. The audio readout does not change the sound.
* **Power zoom** starts at Fixed. Choose Push in, set Zoom position to 35%, then vary pressure and start time. The motor accelerates and brakes on a logarithmic zoom path. Choose **VX1000E take** to replay a measured move with only the start time adjustable. Cropping a source cannot recover lens detail beyond the source resolution.
* **Capture → Fields** offers progressive, line doubling, weave, blend, bob or motion-adaptive reconstruction. Use DV bob or DV adaptive on already interlaced frames. These work at frame rate, retain the even rows and interpolate alternate rows. DV adaptive tests for combed edges. Simulated adaptive compares consecutive frames. Avoid resizing interlaced input before processing.
* **Gain** is automatic by default. For comparisons lock it to a known value. Sensor noise at 50% is the nominal model and Low-light noise at 100% applies the full profile-specific gain response to noise. Turn off Noise reduction when comparing grain before filtering.
* **Transition** controls the Fade slider. Overlap, Wipe, Dot, Still and Lumi. key use the clip's first frame as memory. Trail uses up to eight previous images. The shared controls allow combinations the physical machines would lock out.

## Playback performance

Camera presets disable NTSC, Glitch, VCR and CRT. You can enable those stages again after choosing the camera. Use a capture width of 720 for NTSC MiniDV. Larger capture sizes increase processing cost and change the sensor sampling.

On supported Apple silicon, both presets run bloom, CCD readout, grain, smear, tone mapping, denoising, sharpening, 4:1:1 sampling and the 8×8 transform codec in one Metal command buffer. The CPU handles optics, fields and viewfinder composition. Keyframing camera controls keeps the Metal codec active when data loss stays at zero throughout the timeline. The codec falls back to the CPU for electronic enlargement, nonstandard rasters, other block and chroma formats, bitrate fitting, predicted frames, damage, deblocking and extra generations. Setting `VX_CPU=1` also forces CPU capture for diagnostics. Core ML remains independently selectable.

Playback and movie export read directly from the decoder on Apple silicon. With 720-wide Smooth downscaling, the movie exporter samples the 720×480 capture directly in Metal. It applies the original source pixel grid and area weights without writing a full-size intermediate. At higher source rates, a camera-only export can submit a held capture at multiple source timestamps. The sensor still reads intervening fields for the next exposure. The exporter renders every output separately when CRT, Glitch, NTSC or timeline animation is active.

Cached clean MiniDV frames skip the camera and codec during playback. The depth cache has a 256 MiB cost target and a 96-entry limit. It checks dimensions and every input byte before reusing a prediction. Distinct inputs still run the model.

To check camera switching on a detailed still or video, run the following with a visible desktop. It saves four viewport captures and verifies that both profiles differ from each other and from the clean image, then reproduces the first VX1000 frame exactly.

```sh
CRT_SOURCE="/path/to/clip.mov" CRT_VX_SWITCH_CHECK="$(mktemp -d)" build/NTSCRT.app/Contents/MacOS/NTSCRT
```

### Measuring the camera

Run `scripts/vx-bench.sh input.mov 4fef65e` and `scripts/vx-bench.sh input.mov` from the repository to compare the previous Metal CCD build and the current code. The script uses Swift and FFmpeg. Set `VX_DEPTH_MODEL` to the compiled research model for the additional depth timings. The benchmark takes up to 144 frames at 30 fps, predecodes to 720×480 BGRA, warms up for 12 frames, and times the complete digital stage. This isolates the camera and DV codec from media I/O, scaling to display resolution and display refresh. The repeat case feeds one image through the camera with changing readout noise.

The M5 Max measured the following means across 132 timed frames from the same 144-frame input. Timings depend on processor clocks and load. The depth video test allows identical inputs to use the cache. New scenes still require inference.

| Camera and input | Previous ms/frame | Current ms/frame | Speedup |
|---|---:|---:|---:|
| VX1000, optical video | 6.465 | 0.843 | 7.7× |
| VX2000, optical video | 6.087 | 0.662 | 9.2× |
| VX1000, depth video | 12.896 | 5.713 | 2.3× |
| VX2000, depth video | 12.455 | 5.123 | 2.4× |
| VX1000, repeated depth input | 12.905 | 1.619 | 8.0× |
| VX2000, repeated depth input | 12.689 | 1.192 | 10.6× |

### Playback and export

The one-pass camera-only movie path on unified memory reads an unrotated crop directly from the decoder. A producer renders up to four MiniDV pictures ahead while Metal scales the current picture into the writer’s pixel buffer. Each source presentation timestamp is preserved, including repeated exposures. For standard 60-to-30 woven fields the VX1000 prism pass samples just the rows used by each field. Slow shutters and temporal effects retain full field history.

For H.264, the local app wrapper builds an optional x264 bridge when the x264 headers and dynamic library are installed at `/opt/homebrew/opt/x264`. Set `X264_PREFIX` to use another installation. The library remains external. If the library is missing or incompatible, AVFoundation handles compression. Set `VX_ENCODER=apple` to force that path. The bridge uses x264’s ultrafast preset with a bitrate target and quality-dependent quantization limits. Metal performs enlargement and Rec. 709 NV12 conversion. The MP4 writer still handles audio.

The accelerated route requires a single pass, 720-wide Smooth capture, a clean intra-only VX camera and no analog, CRT or feedback stages. For eligible 8-bit HEVC clips without frame reordering, the unzoomed VX1000 can also split independent IDR groups across CPU and hardware decode sessions. Other inputs use the sequential reader. Set `VX_DECODE=serial` to disable parallel decoding. `CRT_PERF_LOG=1` reports the active paths. Run `bash scripts/test-vx264.sh` after wrapping to test the optional backend with an audio track and exact source timestamps.

To time complete exports from two local app bundles, use Python 3 and FFmpeg. The command alternates the builds, includes process startup and writer finalization, and checks decoded audio, video and timestamps on the final pair. Allow disk space for two temporary output movies. The default test uses optical bloom, 720-wide VX1000 capture and 1920-long-edge H.264. Use `--body vx2000` for the other camera. Use `--compare-encoders` for different lossy encoders to report structural similarity and compare decoded frame timing and audio. Omit it to require matching decoded frame hashes.

```sh
python3 scripts/vx-export-bench.py clip.mov "/path/to/previous.app" "build/NTSCRT.app" --runs 7 --compare-encoders
```

On an M5 Max, seven alternating full exports of a 288-frame 3840×2160 59.94 fps 8-bit HEVC test clip with independent IDR groups and no frame reordering gave a **6.08× median speedup** over a6e02d1. The VX1000 used optical bloom, Smooth capture, analog effects off and 1920×1440 H.264 output.

| Build | Export times in seconds | Median |
|---|---|---:|
| a6e02d1 | 2.292, 2.310, 2.248, 2.305, 2.243, 2.410, 2.271 | 2.292 s |
| Metal, parallel decode and x264 | 0.370, 0.380, 0.367, 0.386, 0.377, 0.419, 0.375 | 0.377 s |

The new output preserved all 288 source timestamps. Decoded frame pairs matched by index scored 0.9894 SSIM against the previous export. The lossy encoders produce different pixels. Other clips, settings and encoder availability can change the speedup.

On the M5 Max, ten-second playback tests used a 3840×2160 HEVC source at 59.94 fps with the VX2000 profile, REC overlay, 15% zoom position, analog stages off and the playback frame cache disabled. The rotated test uses the same clip with a 90° track transform. The sequential decoder now handles standard quarter turns and crops in display coordinates. Other transforms retain the image-generator playback path.

| Source | Bloom | Previous fps | Updated fps |
|---|---|---:|---:|
| Landscape | Optical | 56.1 | 56.1 |
| Landscape | Depth | 56.0 | 56.6 |
| Rotated | Optical | 30.7 | 55.0 |
| Rotated | Depth | 28.3 | 55.8 |

These direct launches include startup and macOS display scheduling. The player counts source ticks presented to the preview. The camera captures 29.97 distinct pictures per second on this timeline. When a tick holds the previous capture, the clean preview can reuse its drawable while advancing the playhead and audio. Effects and comparison views that can change between ticks continue to draw. The app can display fewer frames with other effects active. An earlier test with Glitch and VCR still enabled ran at about 45–49 fps.

A 144-frame 1440×1080 H.264 source at 30 fps rendered to 720-wide ProRes with VX1000 in 0.5 seconds with optical bloom and 1.4 seconds with depth, down from 1.5 and 2.5 seconds. These are single runs reported by the app to tenths of a second. Against the old exports, FFmpeg measured 86.1 and 86.8 dB average PSNR. GPU reductions, convolution and codec rounding can change individual pixels.

To measure your own clip from a release build, save a clean VX look, then run this in the repository with the display awake. The saved look is important because the digital override alone retains the startup VCR and Glitch effects. Change `vx_depth` to 1 for research use with the model installed.

```sh
CRT_LOOK="/absolute/path/to/clean.json" CRT_SOURCE="/absolute/path/to/clip.mov" \
CRT_DIGITAL="vx2000,vx_osd=1,vx_zoom=0.15,vx_depth=0" \
CRT_NTSC_OFF=1 CRT_FRAME_CACHE_OFF=1 CRT_PLAY_BENCH=10 CRT_PERF_LOG=1 \
build/NTSCRT.app/Contents/MacOS/NTSCRT
```

## Research and calibration

The emulation uses camera specifications, operator instructions and [spatial noise measurements from six camera stills](VX-noise.md). No firmware was extracted. The image model assumes an already exposed sRGB source and estimates light by inverting its transfer curve. Dark scenes are ambiguous. A black wall in sunlight can look like a night scene to the gain meter.

In linear light, a separate effective well per color receives exposure-scaled photons. Counts below 12 electrons use Poisson sampling. Above that the model approximates shot and read noise with matching variance. It adds fixed pixel response, dark offsets, sparse hot sites, a column term and changing line bias. Gain precedes gamma, picture processing, quarter-width chroma and intraframe coding. The VX1000 and VX2000 use estimated effective wells of 17,500 and 29,000 electrons and read floors of 8.5 and 6.4 electrons respectively. These are tuning assumptions. The comparative low-light behavior follows the 4 lx and 2 lx ratings and [David Ruether's camera comparison](https://www.dvinfo.net/sony/reports/vx2k-dr1.php). Those ratings cannot determine a sensor's noise distribution.

For a measured match, capture static, uniformly lit neutral patches and a covered lens at 0, +6, +12 and +18 dB, fixed shutter, iris, white balance and ND. Transfer DV directly. Compare a matching render at the same decoded luma and resolution. Run `scripts/vx-noise.py original.dv --render simulated.dv --crop 288 192 128 96`. The tool reports temporal RMS from adjacent differences, drift, column RMS and residual static variation per Y, Cb and Cr plane. Positive dB means the render is noisier. Avoid moving scenes, gradients, auto exposure changes, frame duplication and web recompression. Static variation includes texture. The [VX1000E temporal comparison](VX-noise.md#frame-to-frame-measurements) covers PAL luma. NTSC recordings with documented gain are still needed for both bodies.

## Zoom calibration

The optical stage samples a centered fractional crop before sensor readout. The digital stage enlarges the sensor image, including grain and hot pixels, up to 20× total on VX1000 and 24× or 48× on VX2000. Enabling digital zoom adds a divider to the viewfinder scale. During electronic enlargement of woven pictures each field is sampled separately.

**VX1000E take** follows the [Boat recording](VX-noise.md#frame-to-frame-measurements). It eases out to the widest view at 2.48 s, pushes in to 2.99× at 5.24 s, then pulls back to 1.83× at 9.52 s and holds. Scale is relative to the widest frame in this shot. Camera motion can affect it. The shot does not establish absolute focal length or maximum rocker speed. The other rocker modes use adjustable, estimated curves.

To check the path, use a detailed 4:3 still with features across the center third. Run the following with NumPy and OpenCV installed.

```sh
build/NTSCRT.app/Contents/MacOS/NTSCRT render still.jpg -o take.mov --format prores --fps 25 --duration 9.56 --long-edge 720 --digital vx1000 --digital-set vx_servo=4,fields=0 --ntsc off --glitch off --vcr off --crt off
python3 scripts/vx-zoom.py boat.mov take.mov
```

The checker tracks up to 350 corners on every other scanline with Lucas–Kanade optical flow. It fits a similarity transform between consecutive frames using RANSAC, accumulates scale, and normalizes each clip to its minimum. The measured curve uses selected samples of this same recording. This test measures replay fidelity on a different scene. On a 239-frame still render both clips reached their extrema on frames 62 and 131 (zero based). Peak scale measured 2.9921× versus 2.9914× on Boat. Absolute relative scale error was 0.17% at the median, 0.92% at the 95th percentile and 1.24% at worst.

## Depth Pro 2

Optical bloom runs without external files. For **noncommercial scientific research only**, see [Apple's model terms](https://github.com/apple-aiml-research/ml-depth-pro-2/blob/main/LICENSE_MODEL) and [Core ML interface](https://github.com/apple-aiml-research/ml-depth-pro-2/tree/main/demo). This repository contains no weights. On Apple silicon with macOS 15+, Xcode and uv, run `scripts/vx-depth.sh --research` to export locally. Put the resulting Research folder beside the app or point VX_DEPTH_MODEL at the compiled .mlmodelc directory. Restart and select **Bloom source → Depth Pro 2**.

Core ML uses CPU and GPU on the M5 Max. The Small model takes 512×384 RGB in float16. The one-frame window makes seeks repeatable. It does not use temporal attention. A two-scale highlight pass estimates emitter inverse depth by dividing blurred depth-weighted energy by blurred energy. Spill falls across depth discontinuities. This is a creative approximation of scattering. Missing or failing models fall back to optical bloom. First inference may pause for compilation.

## Export

The graphical app retains source cadence and display aspect. A 720-wide VX capture uses a 720×480 internal raster. A normal 4:3 PNG export at 720 wide has 540 square-pixel lines. Woven video in a normal export may carry progressive metadata.

For an actual bottom-field-first NTSC DV25 file use FFmpeg with the bundled helper. It center crops progressive input to 4:3, normalizes to 59.94 ticks, keeps the app at the native raster and encodes 29.97 fps 4:1:1 DV. The first frame duplicates one instant. Audio, if present, becomes stereo 48 kHz PCM. Allow temporary space for two ProRes files. The app stage still applies its own DCT approximation at maximum quality before the final DV encode.

```sh
scripts/vx-dv.sh vx1000 input.mov output.dv 'vx_osd=REC,vx_servo=1,vx_zoom=0.35'
scripts/vx-dv.sh vx2000 input.mov clean.dv
ffmpeg -i output.dv -vf idet -f null -
```

For a 59.94p viewing copy use `ffmpeg -i output.dv -vf bwdif=mode=send_field:parity=bff -c:v libx264 -crf 15 -c:a aac viewing.mp4`.

## Camera detail checklist

The [VX1000 operating instructions](https://upload.cyfrowe.pl/cyfrowe/instrukcje/kamery/sony/instrukcja_sony_vx1000_eng.pdf) cover recording, menu and manual settings on pages 10–12, 20–24 and 32–52, specifications on 71 and the viewfinder on 80. The [VX2000 operating instructions](https://www.sony.com/electronics/support/res/manuals/W000/W0003137M.pdf) cover recording on pages 20–22, effects and exposure on 36–57, specifications on 161 and indicators on 169. The controls below combine new modeling with the upstream color, detail and codec stages. Effects share a palette across both bodies.

| # | Behavior | Implementation |
|---|---|---|
| 1 | Prism color separation | Three full RGB samples at each sensor site |
| 2 | CCD vertical smear | Bright columns leak along readout |
| 3 | Channel saturation | Independent clipping and highlight knee |
| 4 | Optical flare | Scene-dependent veil |
| 5 | Iris | Open through f/11 |
| 6 | Aperture ramp | f/1.6 to f/2.1 or f/2.4 at telephoto |
| 7 | VX1000 ND | One-tenth transmission |
| 8 | VX2000 dual ND | Quarter or one thirty-second transmission |
| 9 | Manual gain | 3 dB steps through +18 dB |
| 10 | Gain shift | VX1000 −3 dB |
| 11 | AGC limit | VX2000 +6 or +12 dB ceilings |
| 12 | AE shift | Exposure compensation |
| 13 | Back light | Positive exposure bias |
| 14 | Spotlight | Negative exposure bias |
| 15 | Fast shutter | Exposure attenuation through 1/10000, without undoing recorded blur |
| 16 | Slow shutter | Integrate and hold at 1/4, 1/8, 1/15 or 1/30 |
| 17 | Indoor WB | Tungsten correction |
| 18 | Outdoor WB | Daylight trim |
| 19 | WB shift | Adjustable red and blue balance |
| 20 | Color level | Custom saturation |
| 21 | Sharpness | Adjustable detail halos |
| 22 | DV color | Horizontal 4:1:1 subsampling |
| 23 | Intraframe coding | Independent DCT frames |
| 24 | Fader | Keyframed black fade |
| 25 | Monotone fader | Gradual desaturation |
| 26 | Overlap | First-frame dissolve |
| 27 | Wipe | Horizontal reveal |
| 28 | Dot | Tile reveal |
| 29 | Negative art | Reversed channels |
| 30 | Sepia | Warm monochrome |
| 31 | B&W | Luma-only effect |
| 32 | Solarize | Fold bright values |
| 33 | Slim | Vertical expansion |
| 34 | Stretch | Horizontal expansion |
| 35 | Still | Memory frame overlay |
| 36 | Flash motion | Adjustable sample and hold |
| 37 | Lumi. key | Brightness-based memory key |
| 38 | Trail | Decaying prior frames |
| 39 | Old movie | Sepia and cinema bars |
| 40 | Zebra | Diagonal 70 or 100 level guides |

The display uses [SonyCam Original by Xane Myers](https://fontstruct.com/fontstructions/show/1646448), supplied under [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/). The original font, readme and license are in Assets/SonyCam. Layout and indicators are reconstructed from the manuals. Timing, glyph placement, exposure curves, motor response and optical parameters remain approximations.
