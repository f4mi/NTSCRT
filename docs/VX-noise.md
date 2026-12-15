# VX noise measurements

## What the evidence supports

The camera profiles were fitted to **spatial variation in decoded stills**. The six images contain real scene texture, optical blur, camera processing, DV compression and JPEG artifacts. They cannot isolate physical sensor noise or determine how strongly consecutive fields correlate. Neither camera's assumed electron capacity or read noise has been measured directly. These comparisons cover shadows and low midtones. They do not establish a match for all lighting conditions.

[John Beale's low-light comparison](https://bealecorner.org/trv900/lowlight3/index.html) gives exposure settings for two VX2000 frames captured through FireWire. The +6 dB frame used minimum sharpness and a different autoexposure bias. The +15 dB frame used default controls. Both use f/1.6 at 1/60 s. The script matches gain and detail and chooses a flat source level by the closest output brightness.

[Sony's camcorder comparison](https://www.sony.jp/products/Consumer/VD/VX2000/sample.html) supplies paired NTSC VX1000 and VX2000 images of a doll and a nighttime bridge. Sony identifies the cameras but does not specify exposure or gain. To compare spatial texture we use a high-gain scenario of +18 dB on VX1000 and +12 dB on VX2000 for both scenes. These are assumptions. They are not recovered camera metadata.

## Reproduce the comparison

Place the six original JPEGs in a local directory. The test accepts them as inputs. They are not bundled in this repository.

| File | Source | SHA-256 prefix |
|---|---|---|
| [VX2k-dark.jpg](https://bealecorner.org/trv900/lowlight3/VX2k-dark.jpg) | Beale, +6 dB | 9f4a765a421d1146 |
| [VX2k.jpg](https://bealecorner.org/trv900/lowlight3/VX2k.jpg) | Beale, +15 dB | be6149c592d627cd |
| [VX1000F.jpg](https://www.sony.jp/products/Consumer/VD/VX2000/Images/VX1000F.jpg) | Sony, doll | 0c6e5afca3781b16 |
| [VX2000F.jpg](https://www.sony.jp/products/Consumer/VD/VX2000/Images/VX2000F.jpg) | Sony, doll | 340ffa8b24cafff7 |
| [VX1000R.jpg](https://www.sony.jp/products/Consumer/VD/VX2000/Images/VX1000R.jpg) | Sony, bridge | f6c8378382784de5 |
| [VX2000R.jpg](https://www.sony.jp/products/Consumer/VD/VX2000/Images/VX2000R.jpg) | Sony, bridge | 9d08b552922dc371 |

With NumPy and Pillow installed, run the following from the repository root.

```sh
python3 scripts/vx-spatial.py build/NTSCRT.app/Contents/MacOS/NTSCRT /path/to/references
```

The script runs the real app on a 720×480 neutral ramp with 15 bands, input codes 0 through 14. It resizes the render to the comparison image's dimensions and applies the same JPEG quantization tables and chroma sampling. It then picks the band closest to the reference patch's mean Y, excluding step edges. It subtracts the local mean in nonoverlapping 16×16 tiles and reports the RMS residual per channel and RMS adjacent differences along both axes. All values are in 8-bit code units. The script prints coordinates, selected input, brightness and each error component. Differences in JPEG encoders and scaling kernels can affect results.

The same patches guided tuning. This is a reproducible fit check, not independent validation. To measure temporal behavior use [the paired-clip procedure](VX.md#research-and-calibration).

## M5 Max results

The table reports mean absolute errors across patches compared to commit `853cdc8`. Lower is closer. Y, Cb and Cr columns compare spatial RMS, not mean brightness. The last two columns compare adjacent-pixel differences. The second set uses the same six images but other areas, selected after tuning. Pass `--additional` to reproduce it.

| Patches | Version | Y | Cb | Cr | Horizontal | Vertical |
|---|---|---:|---:|---:|---:|---:|
| 10 tuning | Original | 1.378 | 0.612 | 0.400 | 2.106 | 1.899 |
| 10 tuning | Revised | 0.239 | 0.148 | 0.114 | 0.396 | 0.631 |
| 8 additional | Original | 1.482 | 0.468 | 0.415 | 2.294 | 1.852 |
| 8 additional | Revised | 0.319 | 0.200 | 0.143 | 0.597 | 0.424 |

For the two known-gain cases, the first +6 dB cloth patch measured 1.23 Y RMS versus a render of 1.33. The first +15 dB patch measured 3.23 versus 3.35. In the additional set the largest luma RMS error was 0.76 on the second +15 dB patch. The comparison is most sensitive to very dark areas where even a single source code step changes output brightness considerably.

The revised model attenuates the random component near black as gain rises, retains sparse defects at full gain, and introduces a spatially correlated color-difference component. Finer quantization preserves the faint texture. The temporal regression in VXTests checks repeatability and the measured output of this simulation. It does not calibrate temporal noise to a physical device. The JPEG comparison applies to the standard app presets. The separate DV25 export helper uses a different final encoder.

## Maximum-gain check

[Beale's 43-lux comparison](https://bealecorner.org/dvx100/compare/index.html) provides two additional f/2 frames with the same illumination. Use [VX2k-open+0dB.jpg](https://bealecorner.org/dvx100/compare/VX2k-open+0dB.jpg) and [VX2k-open+18dB.jpg](https://bealecorner.org/dvx100/compare/VX2k-open+18dB.jpg), SHA-256 prefixes `55a7325b4f45e444` and `16a6861da089d4a0`. Run the script with `--extremes` to check three patches in each frame. At 0 dB the synthetic ramp uses every second input code up to 28 to reach the reference brightness.

The initial +18 dB comparison exposed excess grain from the detail circuit. From +15 to +18 dB the VX2000 now progressively reduces sharpening of small differences while preserving the response to strong edges. This is a fitted model of the effect, not a claim about the internal electronics. With this adjustment, the three +18 dB reference patches had luma RMS 2.48, 2.35 and 2.83. The renders measured 2.49, 2.50 and 2.49. Across all six patches at 0 and +18 dB the mean absolute RMS error was 0.155 for Y, 0.581 for Cb and 0.421 for Cr. Color noise and vertical correlation remain less accurate than luma amplitude. These JPEGs were used in the adjustment and cannot serve as an independent test.

## Frame-to-frame measurements

The [creator's VX1000E demonstration](https://www.youtube.com/watch?v=C2RqT-Rp2KU) links to three original DV files. The measurements here use those source files, before YouTube encoding. Each is PAL 720×576 at 25 frames/s with 4:2:0 chroma. The comparison uses the native Y plane to avoid differences in chroma layout. The source clips lack gain metadata. A 0 dB NTSC VX1000 render is an assumption for comparing texture at similar brightness. It cannot establish the gain or shutter used for the originals.

| Sample | Frames | SHA-256 prefix | Accepted patches |
|---|---:|---|---:|
| [Boat](https://drive.google.com/file/d/1SRVjErAxM7EE0g1mOm3s7JYNKequ0bAP/view) | 239 | 43937f47c63bc100 | 125 |
| [Street](https://drive.google.com/file/d/1lC83ORtHvDdEWTqPCUXtxcw6qkScdA9f/view) | 153 | e962f0c73c89f588 | 6 |
| [Building](https://drive.google.com/file/d/1YrRnXq-J5TRW1LzoOBpfm9kmKqrV2Qvv/view) | 110 | d57ede66edb2776c | 0 |

Run `python3 scripts/vx-temporal.py boat.mov street.mov building.mov` with NumPy, Pillow, FFmpeg and FFprobe. The file arguments are local copies of the clips. The script also renders a 48-patch neutral chart through the DV25 export helper. Set VX_APP to the built executable to select a specific app. Use `--ramp example.dv` to reuse an existing test chart export.

The script looks for 24×24 patches in nonoverlapping 24-frame windows, excluding the outer tiles. The temporal mean image must have spatial standard deviation below 0.85 codes and the sequence of frame means must have standard deviation below 0.5 codes. This excludes most detailed and moving patches, including every candidate from Building. Surface texture and subtle motion can still affect the estimate. The synthetic patches use 48×48 centers, away from chart edges. The render uses manual 0 dB gain and disables smear so the white row cannot leak into the darker rows.

After removing each patch's mean per frame, the script computes the RMS of successive differences divided by √2. For correlations it also removes each site's time average. Lag 1 compares successive frames, horizontal compares adjacent pixels, and same field compares rows two lines apart. Each entry below is a median in a 20-code luma band. The baseline is commit `ff9c62b`. The useful midtone bands guided the VX1000 noise filter.

| Y range | Boat temporal RMS | Previous render | Revised render | Boat horizontal correlation | Revised horizontal | Boat same field | Revised same field |
|---|---:|---:|---:|---:|---:|---:|---:|
| 110–129 | 1.545 | 1.090 | 1.318 | 0.358 | 0.338 | −0.110 | −0.129 |
| 130–149 | 1.287 | 1.134 | 1.304 | 0.330 | 0.308 | −0.089 | −0.107 |
| 150–169 | 1.301 | 1.074 | 1.266 | 0.282 | 0.343 | −0.106 | −0.057 |

In the 130–149 band the frame lag correlation is −0.034 on Boat and −0.044 in the render. Estimates this close to zero are sensitive to subtracting a short window's mean. In the 70–89 band the clip measures 1.864 RMS and the render 1.208. At 210–229 the six Street samples measure 0.521, compared with 0.185 in two rendered patches, one almost clipped. The clip's mean Y is 215.4 and the rendered band centers around 220.7. Comparing those two patches literally would confound clipping and brightness with noise. The implementation now estimates highlight recovery from the clean signal so a small noise fluctuation cannot trigger the previous large jump in brightness.

These clips support partial temporal calibration of VX1000-family luma. They cannot validate the VX2000 temporal model or NTSC low-light response at known gain. Those checks need native camera sequences with fixed lighting and documented settings. The synthetic slow-shutter test separately verifies that both the exposure and its sampled noise are held until the next sensor readout.
