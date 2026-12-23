To recreate that look on iOS, capture unprocessed 12-bit Bayer RAW via AVFoundation—bypassing Apple ProRAW and Deep Fusion—and develop it in a linear float pipeline using Core Image (CIRAWFilter) paired with custom Metal shaders for local tone mapping and filmic highlight roll-off.

1. Capture Single-Frame Bayer RAW

Avoid standard HEIC/JPEG outputs and Apple ProRAW, which bake in multi-frame HDR fusion and sharpening.
• Filter formats: Query AVCapturePhotoOutput.availableRawPhotoPixelFormatTypes and check AVCapturePhotoOutput.isBayerRAWPixelFormat(_:) to guarantee single-exposure sensor data.
• Capture DNG: Configure AVCapturePhotoSettings(rawPixelFormatType:) and extract the raw DNG buffer via photo.fileDataRepresentation().

2. Develop Linear Data Without Over-Processing

Load the DNG into CIRAWFilter to demosaic and apply lens/white-balance metadata while keeping Apple's automated enhancements turned down.
• Disable baked-in look: Set boostAmount and boostShadowAmount to 0.0 (or low values) so Core Image outputs flat, scene-linear color rather than an auto-contrasted HDR curve.
• Strip aggressive cleanup: Set sharpnessAmount and luminanceNoiseReductionAmount to 0.0 (or near zero) to preserve natural sensor grain and soft edges instead of watercolor denoising.
• Work in linear float: Render intermediate buffers in kCIFormatRGBAh (16-bit half-float) so highlight headroom above 1.0 isn't clipped before tone mapping.

3. Build the Local Tone Mapper & Filmic Curve

Moment's "Dynamic Range Enhancer" and filmic aesthetic come from combining local contrast recovery with a gentle S-curve. Implement this in Metal or stitchable CIKernels:
• Local tone mapping: Use Laplacian pyramid exposure fusion or an edge-aware bilateral/guided filter on luminance to lift shadows and compress bright skies without causing halo artifacts. Scaling pyramid strength gives you the equivalent of Off / Light / Medium / Strong presets.
• Filmic highlight roll-off: Follow local tone mapping with a global filmic response curve (such as John Hable's piecewise power curve or AgX/ACES) so bright highlights desaturate and compress smoothly toward white instead of clipping harshly.
• Color grading & grain: Apply a 3D LUT (CIColorCubeWithColorSpace) in the target display space (Display P3 or sRGB) and optionally add subtle luminance-weighted film grain.

4. Viewfinder vs. Capture Parity

Because live camera previews (AVCaptureVideoDataOutput) run through Apple's standard ISP rather than Bayer RAW, match your preview by applying the same filmic curve and 3D LUT to the live Metal/Core Image preview feed, and expose manual EV bias and highlight clipping zebras so users don't blow out sensor highlights.
If you let me know:
• Your target stack (pure Core Image vs. custom Metal shaders)
• Whether you need real-time viewfinder parity or post-capture processing only
I can share Swift/Metal implementation details or filter parameter setups.