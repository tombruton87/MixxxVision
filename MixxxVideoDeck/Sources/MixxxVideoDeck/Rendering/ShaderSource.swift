import Foundation

/// Runtime-compiled Metal Shading Language (MSL) source for MixxxVision.
/// Implements 26 real-time GPU transitions, 11 per-deck live Metal Video FX,
/// Mixxx 3-band EQ reactivity, Ambient VJ Loops, Live Camera PiP, and Graphics Overlays at 60/120fps.
public enum ShaderSource {
    public static let msl = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    // Exact 144-byte layout (36 x 4 bytes) matching Swift CompositorUniforms.
    struct CompositorUniforms {
        float crossfader;        // -1.0 (Deck 1) .. +1.0 (Deck 2)
        float deck1Gain;         // 0.0 .. 1.0
        float deck2Gain;         // 0.0 .. 1.0
        int   transitionType;    // 0 .. 25

        float transitionParam;   // 0.0 .. 1.0
        int   viewMode;          // 0 = Master, 1 = Deck 1 Only, 2 = Deck 2 Only
        float timeSeconds;
        float outputAspect;      // viewport width / height

        float deck1Aspect;       // texture1 width / height
        float deck2Aspect;       // texture2 width / height
        int   deck1HasVideo;     // 0 or 1
        int   deck2HasVideo;     // 0 or 1

        int   linkChannelFaders; // 0 = Crossfader only, 1 = Channel faders linked
        int   linkFilterToFX;    // 0 = Manual FX Amount only, 1 = Mixxx Filter modulates FX
        int   eqReactiveEnabled; // 0 = Off, 1 = Mixxx Low/Mid/High EQ drives deck visuals
        int   deck1FXMode;       // 0 .. 11

        float deck1FXAmount;     // 0.0 .. 1.0
        float deck1FXParam;      // 0.0 .. 1.0
        int   deck2FXMode;       // 0 .. 11
        float deck2FXAmount;     // 0.0 .. 1.0

        float deck2FXParam;      // 0.0 .. 1.0
        float deck1Filter;       // 0.0 .. 1.0 (0.5 = neutral)
        float deck2Filter;       // 0.0 .. 1.0 (0.5 = neutral)
        float deck1BeatDecay;    // 0.0 .. 1.0

        float deck2BeatDecay;    // 0.0 .. 1.0
        float deck1EQLow;        // 0.0 .. 1.0 (0.5 = neutral)
        float deck1EQMid;        // 0.0 .. 1.0 (0.5 = neutral)
        float deck1EQHigh;       // 0.0 .. 1.0 (0.5 = neutral)

        float deck2EQLow;        // 0.0 .. 1.0 (0.5 = neutral)
        float deck2EQMid;        // 0.0 .. 1.0 (0.5 = neutral)
        float deck2EQHigh;       // 0.0 .. 1.0 (0.5 = neutral)
        int   beatSyncFXEnabled; // 0 = Free Hz, 1 = BPM-locked to Mixxx beats

        float masterBeatPhase;   // Continuous fractional beats elapsed
        float deck1Zoom;         // 1.0 .. 1.6 (kills baked-in black bars)
        float deck2Zoom;         // 1.0 .. 1.6
        int   pad0;
    };

    // Exact 144-byte layout (36 x 4 bytes) at buffer(1) matching Swift OverlayUniforms.
    struct OverlayUniforms {
        int   borderFillEnabled; // 0 or 1
        int   logoEnabled;       // 0 or 1
        int   logoChannel;       // 0 = Master, 1 = Deck 1, 2 = Deck 2
        float logoOpacity;       // 0.0 .. 1.0

        float logoScale;         // 0.05 .. 1.0 (fraction of viewport height)
        float logoPosX;          // 0.0 .. 1.0
        float logoPosY;          // 0.0 .. 1.0
        float logoAspect;        // logo width / height

        int   logoBeatBounce;    // 0 or 1
        int   textEnabled;       // 0 or 1
        float textOpacity;       // 0.0 .. 1.0
        float textScale;         // 0.04 .. 0.35 (fraction of viewport height)

        float textPosX;          // 0.0 .. 1.0
        float textPosY;          // 0.0 .. 1.0
        float textScrollSpeed;   // 0.0 = static, >0 = marquee scroll speed
        float textAspect;        // text texture width / height

        int   visualizerMode;    // 0 = Off, 1 = Aurora, 2 = Club Rings, 3 = Cyber Grid
        int   deck1VisActive;    // 1 when Deck 1 has audio/playing without video
        int   deck2VisActive;    // 1 when Deck 2 has audio/playing without video
        float blackoutFactor;    // 0.0 = live, 1.0 = full blackout

        int   cameraEnabled;     // 0 or 1
        int   cameraFullScreen;  // 1 = full screen, 0 = PiP corner
        float cameraOpacity;     // 0.0 .. 1.0
        float cameraScale;       // PiP height fraction

        float cameraPosX;        // PiP center X (0..1)
        float cameraPosY;        // PiP center Y (0..1)
        float cameraAspect;      // camera width / height
        int   vjLoopHasVideo;    // 0 or 1

        int   vjLoopMode;        // 0 = Off, 1 = Audio Fallback, 2 = Override Mix
        float vjLoopAspect;      // VJ loop width / height
        float vjLoopOpacity;     // 0.0 .. 1.0
        float deck1Brightness;   // -0.4 .. +0.4

        float deck2Brightness;   // -0.4 .. +0.4
        float deck1Contrast;     // 0.6 .. 1.6
        float deck2Contrast;     // 0.6 .. 1.6
        int   pad1;
    };

    vertex VertexOut fullscreenVertex(uint vertexID [[vertex_id]]) {
        constexpr float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        constexpr float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };

        VertexOut out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        out.uv = uvs[vertexID];
        return out;
    }

    static float2 aspectFitUV(float2 uv, float texAspect, float viewAspect) {
        float2 centered = uv - 0.5;
        if (viewAspect > texAspect) {
            centered.x *= (viewAspect / max(texAspect, 0.001));
        } else {
            centered.y *= (texAspect / max(viewAspect, 0.001));
        }
        return centered + 0.5;
    }

    static float2 aspectFillUV(float2 uv, float texAspect, float viewAspect) {
        float2 centered = uv - 0.5;
        if (viewAspect > texAspect) {
            centered.y *= (texAspect / max(viewAspect, 0.001));
        } else {
            centered.x *= (viewAspect / max(texAspect, 0.001));
        }
        return centered + 0.5;
    }

    static float3 sampleBorderFill(texture2d<float> tex, sampler s, float2 uv, float texAspect, float viewAspect) {
        float2 fillUV = aspectFillUV(uv, texAspect, viewAspect);
        float r = 0.022;
        float3 acc = tex.sample(s, clamp(fillUV, 0.0, 1.0)).rgb * 0.28;
        acc += tex.sample(s, clamp(fillUV + float2( r,  r), 0.0, 1.0)).rgb * 0.18;
        acc += tex.sample(s, clamp(fillUV + float2(-r,  r), 0.0, 1.0)).rgb * 0.18;
        acc += tex.sample(s, clamp(fillUV + float2( r, -r), 0.0, 1.0)).rgb * 0.18;
        acc += tex.sample(s, clamp(fillUV + float2(-r, -r), 0.0, 1.0)).rgb * 0.18;
        return acc * 0.42;
    }

    static float3 compositeLogo(
        float3 baseColor,
        texture2d<float> logoTex,
        sampler s,
        float2 uv,
        float outputAspect,
        float beatDecay,
        constant OverlayUniforms& ov
    ) {
        if (ov.logoEnabled == 0 || ov.logoOpacity <= 0.001) {
            return baseColor;
        }
        float bounce = (ov.logoBeatBounce != 0) ? (1.0 + beatDecay * 0.08) : 1.0;
        float h = max(0.02, ov.logoScale * bounce);
        float w = h * (ov.logoAspect / max(0.001, outputAspect));
        float2 localUV = (uv - float2(ov.logoPosX, ov.logoPosY)) / float2(w, h) + 0.5;
        if (localUV.x < 0.0 || localUV.x > 1.0 || localUV.y < 0.0 || localUV.y > 1.0) {
            return baseColor;
        }
        float4 sample = logoTex.sample(s, localUV);
        float op = clamp(ov.logoOpacity, 0.0, 1.0);
        // Premultiplied alpha composite for clean halo-free PNG logos
        return baseColor * (1.0 - sample.a * op) + sample.rgb * op;
    }

    static float3 compositeText(
        float3 baseColor,
        texture2d<float> textTex,
        sampler s,
        float2 uv,
        float outputAspect,
        float timeSeconds,
        constant OverlayUniforms& ov
    ) {
        if (ov.textEnabled == 0 || ov.textOpacity <= 0.001) {
            return baseColor;
        }
        float h = max(0.02, ov.textScale);
        float w = h * (ov.textAspect / max(0.001, outputAspect));
        float localY = (uv.y - ov.textPosY) / h + 0.5;
        if (localY < 0.0 || localY > 1.0) {
            return baseColor;
        }

        float localX;
        if (ov.textScrollSpeed > 0.005) {
            // Seamless full-width marquee ticker scroll
            localX = fract((uv.x / max(0.05, w)) + timeSeconds * ov.textScrollSpeed);
        } else {
            // Static positioned banner / lower-third (clamped nicely if wide)
            float clampedW = min(0.94, w);
            localX = (uv.x - ov.textPosX) / max(0.05, clampedW) + 0.5;
            if (localX < 0.0 || localX > 1.0) {
                return baseColor;
            }
        }

        float4 sample = textTex.sample(s, float2(localX, localY));
        float op = clamp(ov.textOpacity, 0.0, 1.0);
        return baseColor * (1.0 - sample.a * op) + sample.rgb * op;
    }

    static float3 hueToRGB(float h) {
        float3 k = float3(1.0, 2.0 / 3.0, 1.0 / 3.0);
        float3 p = abs(fract(float3(h) + k) * 6.0 - 3.0);
        return clamp(p - 1.0, 0.0, 1.0);
    }

    static float3 applyEQReactivity(
        float3 col,
        float eqLow,
        float eqMid,
        float eqHigh,
        float beatDecay
    ) {
        float lowDelta  = (eqLow  - 0.5) * 2.0; // -1..+1
        float midDelta  = (eqMid  - 0.5) * 2.0; // -1..+1
        float highDelta = (eqHigh - 0.5) * 2.0; // -1..+1

        // Mid EQ drives color saturation (kill = moody monochrome, boost = vivid)
        float luma = dot(col, float3(0.299, 0.587, 0.114));
        float sat = clamp(1.0 + midDelta * 0.85, 0.05, 1.85);
        col = mix(float3(luma), col, sat);

        // Low EQ drives warm sub glow & bass kill coolness
        if (lowDelta > 0.01) {
            float bassPunch = lowDelta * (0.14 + beatDecay * 0.22);
            col += col * float3(0.32, 0.08, 0.02) * bassPunch + float3(0.06, 0.015, 0.0) * bassPunch;
        } else if (lowDelta < -0.01) {
            float cut = -lowDelta;
            col = mix(col, col * float3(0.76, 0.90, 1.08), cut * 0.55);
        }

        // High EQ drives highlight sparkle / crisp contrast (kill = dark muffled haze)
        if (highDelta > 0.01) {
            float hi = highDelta;
            col = (col - 0.5) * (1.0 + hi * 0.35) + 0.5 + float3(0.05, 0.06, 0.08) * hi;
        } else if (highDelta < -0.01) {
            float cut = -highDelta;
            col *= (1.0 - cut * 0.32);
        }

        return clamp(col, 0.0, 1.0);
    }

    static float3 sampleFallbackVisualizer(
        int mode,
        float2 uv,
        float viewAspect,
        float beatDecay,
        float filterKnob,
        float timeSeconds,
        float deckHueOffset
    ) {
        float2 p = uv - 0.5;
        p.x *= viewAspect;
        float t = timeSeconds * 0.75;
        float beatBoost = 1.0 + beatDecay * 0.65;

        if (mode == 1) { // Aurora Waves
            float w1 = sin(p.x * 3.2 + t * 1.4 + sin(p.y * 2.5 - t)) * 0.5 + 0.5;
            float w2 = cos(p.y * 3.8 - t * 1.1 + cos(p.x * 2.8 + t * 0.8)) * 0.5 + 0.5;
            float w3 = sin((p.x + p.y) * 4.5 + t * 1.9) * 0.5 + 0.5;
            float band = pow(w1 * w2, 1.35) + 0.35 * w3;
            float3 colA = hueToRGB(fract(0.52 + deckHueOffset + filterKnob * 0.25));
            float3 colB = hueToRGB(fract(0.84 + deckHueOffset + sin(t * 0.3) * 0.1));
            float3 col = mix(colA, colB, w2) * (0.18 + band * 0.85) * beatBoost;
            float vig = 1.0 - smoothstep(0.25, 1.15, length(p)) * 0.45;
            return clamp(col * vig, 0.0, 1.0);
        }

        if (mode == 2) { // Club Rings Tunnel
            float r = length(p);
            float a = atan2(p.y, p.x);
            float rings = sin(r * 26.0 - timeSeconds * 5.2 - beatDecay * 2.2);
            float rays = 0.5 + 0.5 * sin(a * 8.0 + timeSeconds * 1.3);
            float ringGlow = pow(max(0.0, rings), 3.0) * (0.55 + 0.45 * rays);
            float centerGlow = exp(-r * 3.5) * (0.5 + beatDecay * 0.8);
            float3 baseHue = hueToRGB(fract(0.56 + deckHueOffset + r * 0.35 + timeSeconds * 0.04));
            float3 accentHue = hueToRGB(fract(0.08 + deckHueOffset));
            float3 col = baseHue * ringGlow * beatBoost + accentHue * centerGlow;
            return clamp(col, 0.0, 1.0);
        }

        // Mode 3: Cyber Horizon Grid
        float horizon = 0.46;
        if (uv.y < horizon) {
            float skyT = uv.y / horizon;
            float3 skyTop = float3(0.03, 0.02, 0.09);
            float3 skyLow = hueToRGB(fract(0.78 + deckHueOffset)) * (0.28 + beatDecay * 0.25);
            float sunDist = length(float2((uv.x - 0.5) * viewAspect, (uv.y - (horizon - 0.14))));
            float sun = smoothstep(0.18, 0.14, sunDist) * step(0.18, fract(uv.y * 28.0));
            float3 sunCol = mix(float3(1.0, 0.42, 0.05), float3(1.0, 0.15, 0.65), uv.y * 2.4);
            return clamp(mix(skyTop, skyLow, skyT * skyT) + sunCol * sun * beatBoost, 0.0, 1.0);
        } else {
            float depth = max(0.02, (uv.y - horizon) / (1.0 - horizon));
            float gx = (uv.x - 0.5) * viewAspect / depth;
            float gz = (0.38 / depth) + timeSeconds * 1.8;
            float lineX = smoothstep(0.92, 0.99, abs(cos(gx * 3.14159)));
            float lineZ = smoothstep(0.90, 0.99, abs(cos(gz * 3.14159)));
            float grid = max(lineX, lineZ) * smoothstep(0.0, 0.18, depth);
            float3 gridCol = hueToRGB(fract(0.53 + deckHueOffset + filterKnob * 0.2));
            return clamp(float3(0.02, 0.01, 0.05) + gridCol * grid * beatBoost, 0.0, 1.0);
        }
    }

    static float3 compositeCamera(
        float3 baseColor,
        texture2d<float> camTex,
        sampler s,
        float2 uv,
        float outputAspect,
        constant OverlayUniforms& ov
    ) {
        if (ov.cameraEnabled == 0 || ov.cameraOpacity <= 0.001) {
            return baseColor;
        }
        float op = clamp(ov.cameraOpacity, 0.0, 1.0);
        if (ov.cameraFullScreen != 0) {
            float2 fillUV = aspectFillUV(uv, ov.cameraAspect, outputAspect);
            fillUV.x = 1.0 - fillUV.x;
            float3 camCol = camTex.sample(s, clamp(fillUV, 0.0, 1.0)).rgb;
            return mix(baseColor, camCol, op);
        }

        // Rounded Picture-in-Picture corner window
        float h = max(0.08, ov.cameraScale);
        float w = h * (ov.cameraAspect / max(0.001, outputAspect));
        float2 localUV = (uv - float2(ov.cameraPosX, ov.cameraPosY)) / float2(w, h) + 0.5;
        if (localUV.x < 0.0 || localUV.x > 1.0 || localUV.y < 0.0 || localUV.y > 1.0) {
            return baseColor;
        }

        float2 q = abs(localUV - 0.5) - float2(0.46, 0.44);
        float sdf = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
        if (sdf > 0.04) {
            return baseColor;
        }
        float border = smoothstep(0.026, 0.038, sdf);
        float2 sampleUV = float2(1.0 - localUV.x, localUV.y);
        float3 camCol = camTex.sample(s, clamp(sampleUV, 0.0, 1.0)).rgb;
        float3 framed = mix(camCol, float3(0.0, 0.9, 1.0), border * 0.65);
        return mix(baseColor, framed, op);
    }

    static float3 applyDeckFXToTexture(
        texture2d<float> tex,
        sampler s,
        float2 mappedUV,
        float texAspect,
        int fxMode,
        float fxAmount,
        float fxParam,
        int linkFilterToFX,
        float filterKnob,
        float beatDecay,
        int beatSyncFXEnabled,
        float masterBeatPhase,
        float timeSeconds
    ) {
        if (fxMode == 0) {
            return tex.sample(s, mappedUV).rgb;
        }

        float filterDev = (filterKnob - 0.5) * 2.0; // -1..+1
        float wet = (linkFilterToFX != 0)
            ? clamp(fxAmount + abs(filterDev) * (1.0 - fxAmount), 0.0, 1.0)
            : clamp(fxAmount, 0.0, 1.0);
        float fp = clamp(fxParam, 0.0, 1.0);

        if (wet <= 0.001) {
            return tex.sample(s, mappedUV).rgb;
        }

        float3 dry = tex.sample(s, mappedUV).rgb;

        switch (fxMode) {
        case 1: { // Filter Color (Warm LP / Cool Cyan HP + subtle beat glow)
            float bias = (linkFilterToFX != 0 && abs(filterDev) > 0.05) ? filterDev : (fp * 2.0 - 1.0);
            float3 tinted = dry;
            if (bias < 0.0) {
                float a = min(1.0, -bias);
                float luma = dot(dry, float3(0.299, 0.587, 0.114));
                tinted = mix(dry, float3(luma * 1.15, luma * 0.85, luma * 0.55), a * 0.85);
            } else {
                float a = min(1.0, bias);
                tinted = mix(dry, dry * float3(0.75, 1.08, 1.32) + float3(0.0, 0.04, 0.09) * a, a * 0.88);
            }
            tinted += tinted * beatDecay * 0.15;
            return mix(dry, clamp(tinted, 0.0, 1.0), wet);
        }
        case 2: { // RGB Split
            float angle = fp * 3.14159265;
            float dist = (0.005 + wet * 0.038) + (beatDecay * 0.008 * wet);
            float2 off = float2(cos(angle), sin(angle)) * dist;
            float r = tex.sample(s, clamp(mappedUV + off, 0.0, 1.0)).r;
            float g = dry.g;
            float b = tex.sample(s, clamp(mappedUV - off, 0.0, 1.0)).b;
            return float3(r, g, b);
        }
        case 3: { // Beat Pulse Zoom (BPM-locked when beatSyncFXEnabled == 1)
            float breathe = (beatSyncFXEnabled != 0)
                ? (0.5 + 0.5 * cos(masterBeatPhase * 6.2831853 * (fp > 0.5 ? 2.0 : 1.0)))
                : (0.5 + 0.5 * sin(timeSeconds * (2.0 + fp * 8.0)));
            float zoomAmt = (beatDecay * 0.16 + breathe * 0.07 * fp) * wet;
            float2 zUV = (mappedUV - 0.5) / (1.0 + zoomAmt) + 0.5;
            return tex.sample(s, clamp(zUV, 0.0, 1.0)).rgb;
        }
        case 4: { // Kaleidoscope (3..12 mirror folds, BPM-locked rotation when enabled)
            float folds = floor(3.0 + fp * 9.0);
            float2 c = mappedUV - 0.5;
            float r = length(c);
            float spin = (beatSyncFXEnabled != 0) ? (masterBeatPhase * 0.392699) : (timeSeconds * 0.25);
            float a = atan2(c.y, c.x) + spin;
            float seg = 6.2831853 / folds;
            a = fmod(abs(a), seg);
            if (a > seg * 0.5) a = seg - a;
            float2 kUV = float2(cos(a), sin(a)) * r + 0.5;
            float3 kCol = tex.sample(s, clamp(kUV, 0.0, 1.0)).rgb;
            return mix(dry, kCol, wet);
        }
        case 5: { // Mirror
            float2 mUV = mappedUV;
            mUV.x = abs(mUV.x - 0.5) + 0.5;
            if (fp >= 0.5) {
                mUV.y = abs(mUV.y - 0.5) + 0.5;
            }
            float3 mCol = tex.sample(s, clamp(mUV, 0.0, 1.0)).rgb;
            return mix(dry, mCol, wet);
        }
        case 6: { // Strobe Flash (BPM-locked 1/2, 1, 2, 4 per beat when enabled)
            float pulse;
            if (beatSyncFXEnabled != 0) {
                float div = (fp < 0.25) ? 0.5 : ((fp < 0.5) ? 1.0 : ((fp < 0.75) ? 2.0 : 4.0));
                pulse = step(0.5, fract(masterBeatPhase * div));
            } else {
                float hz = 2.0 + fp * 18.0;
                pulse = step(0.5, fract(timeSeconds * hz));
            }
            float3 strobed = mix(dry * 0.12, min(float3(1.0), dry * 1.45 + 0.15), pulse);
            return mix(dry, strobed, wet);
        }
        case 7: { // Pixelate / 8-Bit Mosaic + Posterize
            float cells = mix(180.0, 14.0, wet);
            float2 grid = float2(cells * texAspect, cells);
            float2 pUV = (floor(mappedUV * grid) + 0.5) / grid;
            float3 col = tex.sample(s, clamp(pUV, 0.0, 1.0)).rgb;
            if (fp > 0.08) {
                float levels = mix(16.0, 3.0, fp);
                col = floor(col * levels + 0.5) / levels;
            }
            return col;
        }
        case 8: { // VHS / Glitch Tear + Scanlines
            float band = floor(mappedUV.y * (18.0 + fp * 30.0));
            float tick = floor(timeSeconds * (6.0 + fp * 14.0));
            float rnd = fract(sin(band * 127.1 + tick * 311.7) * 43758.5453);
            float tear = (rnd > (0.86 - wet * 0.25)) ? ((rnd - 0.5) * 0.12 * wet) : 0.0;
            float2 gUV = float2(fract(mappedUV.x + tear), mappedUV.y);
            float shift = 0.008 * wet;
            float r = tex.sample(s, clamp(gUV + float2(shift, 0.0), 0.0, 1.0)).r;
            float g = tex.sample(s, clamp(gUV, 0.0, 1.0)).g;
            float b = tex.sample(s, clamp(gUV - float2(shift, 0.0), 0.0, 1.0)).b;
            float scan = 1.0 - (0.22 * wet * (0.5 + 0.5 * sin(mappedUV.y * 420.0 + timeSeconds * 20.0)));
            return float3(r, g, b) * scan;
        }
        case 9: { // Neon Edges
            float2 px = float2(0.0022, 0.0022 * texAspect);
            float3 cL = tex.sample(s, clamp(mappedUV - float2(px.x, 0.0), 0.0, 1.0)).rgb;
            float3 cR = tex.sample(s, clamp(mappedUV + float2(px.x, 0.0), 0.0, 1.0)).rgb;
            float3 cU = tex.sample(s, clamp(mappedUV - float2(0.0, px.y), 0.0, 1.0)).rgb;
            float3 cD = tex.sample(s, clamp(mappedUV + float2(0.0, px.y), 0.0, 1.0)).rgb;
            float edge = length(cR - cL) + length(cD - cU);
            float3 neonTint = hueToRGB(fract(fp + timeSeconds * 0.05));
            float3 neonCol = dry * 0.22 + neonTint * min(1.0, edge * 2.6);
            return mix(dry, clamp(neonCol, 0.0, 1.0), wet);
        }
        case 10: { // Color Invert / Solarize
            float3 inv = 1.0 - dry;
            float3 sol = abs(dry - fp) * 2.0;
            float3 fxCol = mix(inv, clamp(sol, 0.0, 1.0), fp * 0.75);
            return mix(dry, fxCol, wet);
        }
        case 11: { // Vignette + Radial Dream Blur
            float2 centered = mappedUV - 0.5;
            float dist = length(centered);
            float rad = 0.014 * wet * (0.4 + dist);
            float3 acc = dry * 0.28;
            acc += tex.sample(s, clamp(mappedUV + float2( rad, 0.0), 0.0, 1.0)).rgb * 0.18;
            acc += tex.sample(s, clamp(mappedUV - float2( rad, 0.0), 0.0, 1.0)).rgb * 0.18;
            acc += tex.sample(s, clamp(mappedUV + float2(0.0,  rad), 0.0, 1.0)).rgb * 0.18;
            acc += tex.sample(s, clamp(mappedUV - float2(0.0,  rad), 0.0, 1.0)).rgb * 0.18;
            float vigEdge = mix(0.85, 0.35, fp);
            float vig = 1.0 - smoothstep(vigEdge * 0.5, vigEdge + 0.35, dist) * (0.85 * wet);
            return acc * vig;
        }
        default:
            return dry;
        }
    }

    static float3 sampleDeckWithFX(
        texture2d<float> tex,
        texture2d<float> vjLoopTex,
        sampler s,
        float2 uv,
        float texAspect,
        float viewAspect,
        int hasVideo,
        int fxMode,
        float fxAmount,
        float fxParam,
        int linkFilterToFX,
        int eqReactiveEnabled,
        int beatSyncFXEnabled,
        float masterBeatPhase,
        float filterKnob,
        float beatDecay,
        float eqLow,
        float eqMid,
        float eqHigh,
        float deckZoom,
        float deckBrightness,
        float deckContrast,
        float timeSeconds,
        constant OverlayUniforms& ov,
        int visActive,
        float deckHueOffset
    ) {
        // Per-deck Crop/Zoom (kills baked-in black letterbox bars) + optional Bass EQ punch zoom
        float2 workUV = uv;
        float totalZoom = max(1.0, deckZoom);
        if (eqReactiveEnabled != 0 && eqLow > 0.52) {
            float bassBoost = (eqLow - 0.5) * 2.0;
            totalZoom *= (1.0 + bassBoost * 0.075 * (0.35 + beatDecay * 0.65));
        }
        if (totalZoom > 1.001) {
            workUV = (uv - 0.5) / totalZoom + 0.5;
        }

        if (hasVideo == 0) {
            if (visActive != 0) {
                // Priority 1: Ambient VJ Loop in Audio Fallback mode
                if (ov.vjLoopMode == 1 && ov.vjLoopHasVideo != 0 && ov.vjLoopOpacity > 0.001) {
                    float2 fillUV = clamp(aspectFillUV(workUV, ov.vjLoopAspect, viewAspect), 0.0, 1.0);
                    float3 vjCol = applyDeckFXToTexture(
                        vjLoopTex, s, fillUV, ov.vjLoopAspect,
                        fxMode, fxAmount, fxParam, linkFilterToFX,
                        filterKnob, beatDecay, beatSyncFXEnabled, masterBeatPhase, timeSeconds
                    );
                    if (eqReactiveEnabled != 0) {
                        vjCol = applyEQReactivity(vjCol, eqLow, eqMid, eqHigh, beatDecay);
                    }
                    vjCol = clamp((vjCol - 0.5) * deckContrast + 0.5 + deckBrightness, 0.0, 1.0);
                    return vjCol * clamp(ov.vjLoopOpacity, 0.0, 1.0);
                }
                // Priority 2: Built-in GPU Fallback Visualizer
                if (ov.visualizerMode != 0) {
                    float3 visCol = sampleFallbackVisualizer(ov.visualizerMode, workUV, viewAspect, beatDecay, filterKnob, timeSeconds, deckHueOffset);
                    if (eqReactiveEnabled != 0) {
                        visCol = applyEQReactivity(visCol, eqLow, eqMid, eqHigh, beatDecay);
                    }
                    return clamp((visCol - 0.5) * deckContrast + 0.5 + deckBrightness, 0.0, 1.0);
                }
            }
            return float3(0.0);
        }

        float2 mappedUV = aspectFitUV(workUV, texAspect, viewAspect);
        if (mappedUV.x < 0.0 || mappedUV.x > 1.0 || mappedUV.y < 0.0 || mappedUV.y > 1.0) {
            if (ov.borderFillEnabled != 0) {
                return sampleBorderFill(tex, s, workUV, texAspect, viewAspect);
            }
            return float3(0.0);
        }

        float3 col = applyDeckFXToTexture(
            tex, s, mappedUV, texAspect,
            fxMode, fxAmount, fxParam, linkFilterToFX,
            filterKnob, beatDecay, beatSyncFXEnabled, masterBeatPhase, timeSeconds
        );

        if (eqReactiveEnabled != 0) {
            col = applyEQReactivity(col, eqLow, eqMid, eqHigh, beatDecay);
        }
        // Per-deck Brightness & Contrast trim
        col = clamp((col - 0.5) * deckContrast + 0.5 + deckBrightness, 0.0, 1.0);
        return col;
    }

    static float3 sampleD1(
        texture2d<float> tex,
        texture2d<float> logoTex,
        texture2d<float> vjLoopTex,
        sampler s,
        float2 uv,
        constant CompositorUniforms& u,
        constant OverlayUniforms& ov
    ) {
        float3 col = sampleDeckWithFX(
            tex, vjLoopTex, s, uv, u.deck1Aspect, u.outputAspect, u.deck1HasVideo,
            u.deck1FXMode, u.deck1FXAmount, u.deck1FXParam, u.linkFilterToFX, u.eqReactiveEnabled,
            u.beatSyncFXEnabled, u.masterBeatPhase,
            u.deck1Filter, u.deck1BeatDecay, u.deck1EQLow, u.deck1EQMid, u.deck1EQHigh,
            u.deck1Zoom, ov.deck1Brightness, ov.deck1Contrast,
            u.timeSeconds, ov, ov.deck1VisActive, 0.0
        );
        if (ov.logoChannel == 1) {
            col = compositeLogo(col, logoTex, s, uv, u.outputAspect, u.deck1BeatDecay, ov);
        }
        return col;
    }

    static float3 sampleD2(
        texture2d<float> tex,
        texture2d<float> logoTex,
        texture2d<float> vjLoopTex,
        sampler s,
        float2 uv,
        constant CompositorUniforms& u,
        constant OverlayUniforms& ov
    ) {
        float3 col = sampleDeckWithFX(
            tex, vjLoopTex, s, uv, u.deck2Aspect, u.outputAspect, u.deck2HasVideo,
            u.deck2FXMode, u.deck2FXAmount, u.deck2FXParam, u.linkFilterToFX, u.eqReactiveEnabled,
            u.beatSyncFXEnabled, u.masterBeatPhase,
            u.deck2Filter, u.deck2BeatDecay, u.deck2EQLow, u.deck2EQMid, u.deck2EQHigh,
            u.deck2Zoom, ov.deck2Brightness, ov.deck2Contrast,
            u.timeSeconds, ov, ov.deck2VisActive, 0.35
        );
        if (ov.logoChannel == 2) {
            col = compositeLogo(col, logoTex, s, uv, u.outputAspect, u.deck2BeatDecay, ov);
        }
        return col;
    }

    static float3 blurSampleD1(
        texture2d<float> tex,
        texture2d<float> logoTex,
        texture2d<float> vjLoopTex,
        sampler s,
        float2 uv,
        float radius,
        constant CompositorUniforms& u,
        constant OverlayUniforms& ov
    ) {
        if (radius <= 0.0005) return sampleD1(tex, logoTex, vjLoopTex, s, uv, u, ov);
        float3 acc = sampleD1(tex, logoTex, vjLoopTex, s, uv, u, ov) * 0.24;
        acc += sampleD1(tex, logoTex, vjLoopTex, s, uv + float2( radius, 0.0), u, ov) * 0.12;
        acc += sampleD1(tex, logoTex, vjLoopTex, s, uv + float2(-radius, 0.0), u, ov) * 0.12;
        acc += sampleD1(tex, logoTex, vjLoopTex, s, uv + float2(0.0,  radius), u, ov) * 0.12;
        acc += sampleD1(tex, logoTex, vjLoopTex, s, uv + float2(0.0, -radius), u, ov) * 0.12;
        float d = radius * 0.707;
        acc += sampleD1(tex, logoTex, vjLoopTex, s, uv + float2( d,  d), u, ov) * 0.07;
        acc += sampleD1(tex, logoTex, vjLoopTex, s, uv + float2(-d,  d), u, ov) * 0.07;
        acc += sampleD1(tex, logoTex, vjLoopTex, s, uv + float2( d, -d), u, ov) * 0.07;
        acc += sampleD1(tex, logoTex, vjLoopTex, s, uv + float2(-d, -d), u, ov) * 0.07;
        return acc;
    }

    static float3 blurSampleD2(
        texture2d<float> tex,
        texture2d<float> logoTex,
        texture2d<float> vjLoopTex,
        sampler s,
        float2 uv,
        float radius,
        constant CompositorUniforms& u,
        constant OverlayUniforms& ov
    ) {
        if (radius <= 0.0005) return sampleD2(tex, logoTex, vjLoopTex, s, uv, u, ov);
        float3 acc = sampleD2(tex, logoTex, vjLoopTex, s, uv, u, ov) * 0.24;
        acc += sampleD2(tex, logoTex, vjLoopTex, s, uv + float2( radius, 0.0), u, ov) * 0.12;
        acc += sampleD2(tex, logoTex, vjLoopTex, s, uv + float2(-radius, 0.0), u, ov) * 0.12;
        acc += sampleD2(tex, logoTex, vjLoopTex, s, uv + float2(0.0,  radius), u, ov) * 0.12;
        acc += sampleD2(tex, logoTex, vjLoopTex, s, uv + float2(0.0, -radius), u, ov) * 0.12;
        float d = radius * 0.707;
        acc += sampleD2(tex, logoTex, vjLoopTex, s, uv + float2( d,  d), u, ov) * 0.07;
        acc += sampleD2(tex, logoTex, vjLoopTex, s, uv + float2(-d,  d), u, ov) * 0.07;
        acc += sampleD2(tex, logoTex, vjLoopTex, s, uv + float2( d, -d), u, ov) * 0.07;
        acc += sampleD2(tex, logoTex, vjLoopTex, s, uv + float2(-d, -d), u, ov) * 0.07;
        return acc;
    }

    static float2 projectCubeFace(float2 uv, float startX, float endX, float zStart, float zEnd, float persp) {
        float w = max(0.0001, endX - startX);
        float uLocal = (uv.x - startX) / w;
        float z = mix(zStart, zEnd, uLocal);
        float yScale = 1.0 + z * persp;
        float vLocal = (uv.y - 0.5) * yScale + 0.5;
        return float2(uLocal, vLocal);
    }

    fragment float4 compositorFragment(
        VertexOut in [[stage_in]],
        texture2d<float> deck1Tex [[texture(0)]],
        texture2d<float> deck2Tex [[texture(1)]],
        texture2d<float> logoTex [[texture(2)]],
        texture2d<float> textTex [[texture(3)]],
        texture2d<float> cameraTex [[texture(4)]],
        texture2d<float> vjLoopTex [[texture(5)]],
        constant CompositorUniforms& u [[buffer(0)]],
        constant OverlayUniforms& ov [[buffer(1)]]
    ) {
        constexpr sampler linearSampler(
            coord::normalized,
            address::clamp_to_edge,
            filter::linear
        );

        // Single-deck preview monitors
        if (u.viewMode == 1) {
            return float4(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), 1.0);
        }

        if (u.viewMode == 2) {
            return float4(sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), 1.0);
        }

        float xfT = clamp((u.crossfader + 1.0) * 0.5, 0.0, 1.0);
        float p = clamp(u.transitionParam, 0.0, 1.0);

        float t = xfT;
        float masterDim = 1.0;

        if (u.linkChannelFaders != 0) {
            float v1 = clamp(u.deck1Gain, 0.0, 1.0);
            float v2 = clamp(u.deck2Gain, 0.0, 1.0);
            float w1 = (1.0 - xfT) * v1;
            float w2 = xfT * v2;
            float wSum = w1 + w2;
            t = (wSum > 0.0005) ? (w2 / wSum) : xfT;
            float eff1 = v1 * clamp(2.0 * (1.0 - xfT), 0.0, 1.0);
            float eff2 = v2 * clamp(2.0 * xfT, 0.0, 1.0);
            masterDim = clamp(max(eff1, eff2), 0.0, 1.0);
        }

        float masterBeat = max(u.deck1BeatDecay, u.deck2BeatDecay);
        float3 outColor = float3(0.0);

        if (masterDim > 0.0005) {
            if (t <= 0.0005) {
                outColor = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov) * masterDim;
            } else if (t >= 0.9995) {
                outColor = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov) * masterDim;
            } else {
                float midPeak = sin(t * 3.14159265);

                switch (u.transitionType) {
                case 25: { // Hard Cut
                    float cutPoint = mix(0.08, 0.92, p);
                    outColor = (t < cutPoint)
                        ? sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov)
                        : sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    break;
                }
                case 0: { // Dissolve
                    float s = smoothstep(0.0, 1.0, t);
                    float blend = mix(t, smoothstep(0.0, 1.0, s), p);
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), blend);
                    break;
                }
                case 1: { // Additive
                    float boost = 1.0 + p * 1.2;
                    float w1 = clamp((1.0 - t) * boost, 0.0, 1.0);
                    float w2 = clamp(t * boost, 0.0, 1.0);
                    outColor = clamp(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov) * w1 + sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov) * w2, 0.0, 1.0);
                    break;
                }
                case 2: { // Fade To Black
                    float hold = 0.02 + p * 0.18;
                    if (t < 0.5) {
                        float a = clamp(1.0 - t / max(0.01, 0.5 - hold), 0.0, 1.0);
                        outColor = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov) * a;
                    } else {
                        float a = clamp((t - (0.5 + hold)) / max(0.01, 0.5 - hold), 0.0, 1.0);
                        outColor = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov) * a;
                    }
                    break;
                }
                case 3: { // Fade To White
                    float hold = 0.02 + p * 0.16;
                    if (t < 0.5) {
                        float a = clamp(t / max(0.01, 0.5 - hold), 0.0, 1.0);
                        outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), float3(1.0), a);
                    } else {
                        float a = clamp((t - (0.5 + hold)) / max(0.01, 0.5 - hold), 0.0, 1.0);
                        outColor = mix(float3(1.0), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), a);
                    }
                    break;
                }
                case 4: { // Difference
                    float3 c1 = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 c2 = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 diff = abs(c1 - c2);
                    outColor = mix(mix(c1, c2, t), diff, midPeak * (0.45 + 0.55 * p));
                    break;
                }
                case 5: { // Multiply
                    float3 c1 = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 c2 = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 mult = c1 * c2;
                    outColor = mix(mix(c1, c2, t), mult, midPeak * (0.4 + 0.6 * p));
                    break;
                }
                case 6: { // Maximum (Lighten)
                    float3 c1 = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 c2 = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 mx = max(c1, c2);
                    outColor = mix(mix(c1, c2, t), mx, midPeak * (0.5 + 0.5 * p));
                    break;
                }
                case 7: { // Minimum (Darken)
                    float3 c1 = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 c2 = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 mn = min(c1, c2);
                    outColor = mix(mix(c1, c2, t), mn, midPeak * (0.5 + 0.5 * p));
                    break;
                }
                case 8: { // Luma Wipe
                    float3 c1 = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float3 c2 = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    float luma = dot(c2, float3(0.299, 0.587, 0.114));
                    float soft = 0.02 + p * 0.25;
                    float thresh = mix(1.0 + soft, -soft, t);
                    float mask = smoothstep(thresh - soft, thresh + soft, luma);
                    outColor = mix(c1, c2, mask);
                    break;
                }
                case 9: { // Horizontal Wipe
                    float feather = 0.002 + p * 0.12;
                    float edge = mix(1.0 + feather, -feather, t);
                    float mask = smoothstep(edge - feather, edge + feather, in.uv.x);
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), mask);
                    break;
                }
                case 10: { // Vertical Wipe
                    float feather = 0.002 + p * 0.12;
                    float edge = mix(1.0 + feather, -feather, t);
                    float mask = smoothstep(edge - feather, edge + feather, in.uv.y);
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), mask);
                    break;
                }
                case 11: { // Diagonal Wipe
                    float feather = 0.005 + p * 0.14;
                    float diag = (in.uv.x + in.uv.y) * 0.5;
                    float edge = mix(1.0 + feather, -feather, t);
                    float mask = smoothstep(edge - feather, edge + feather, diag);
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), mask);
                    break;
                }
                case 12: { // Iris Circle
                    float2 centered = in.uv - 0.5;
                    centered.x *= u.outputAspect;
                    float maxR = length(float2(0.5 * u.outputAspect, 0.5));
                    float dist = length(centered) / maxR;
                    float feather = 0.005 + p * 0.14;
                    float radius = mix(-feather, 1.0 + feather, t);
                    float mask = 1.0 - smoothstep(radius - feather, radius + feather, dist);
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), mask);
                    break;
                }
                case 13: { // Barn Doors Split
                    float feather = 0.003 + p * 0.08;
                    float distFromCenter = abs(in.uv.x - 0.5) * 2.0;
                    float edge = mix(-feather, 1.0 + feather, t);
                    float mask = 1.0 - smoothstep(edge - feather, edge + feather, distFromCenter);
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), mask);
                    break;
                }
                case 14: { // Push Slide
                    float eased = mix(t, smoothstep(0.0, 1.0, t), p);
                    float split = 1.0 - eased;
                    if (in.uv.x < split) {
                        float2 uv1 = float2(in.uv.x + eased, in.uv.y);
                        outColor = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, uv1, u, ov);
                    } else {
                        float2 uv2 = float2(in.uv.x - split, in.uv.y);
                        outColor = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, uv2, u, ov);
                    }
                    break;
                }
                case 15: { // Tile Grid Wipe
                    float cols = floor(3.0 + p * 10.0);
                    float rows = max(2.0, floor(cols / max(0.5, u.outputAspect)));
                    float2 cell = floor(in.uv * float2(cols, rows));
                    float2 f = fract(in.uv * float2(cols, rows));
                    float stagger = (cell.x / cols + cell.y / rows) * 0.5;
                    float localT = clamp((t * 1.65) - stagger * 0.65, 0.0, 1.0);
                    float2 d = abs(f - 0.5) * 2.0;
                    float tileDist = max(d.x, d.y);
                    float mask = step(tileDist, localT);
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), mask);
                    break;
                }
                case 16: { // Venetian Blinds
                    float slats = floor(4.0 + p * 16.0);
                    float slatCoord = fract(in.uv.x * slats);
                    float feather = 0.02;
                    float edge = mix(1.0 + feather, -feather, t);
                    float mask = smoothstep(edge - feather, edge + feather, slatCoord);
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), mask);
                    break;
                }
                case 17: { // 3D Cube Rotation
                    float angle = t * 1.5707963;
                    float persp = 0.16 + p * 0.44;
                    float splitX = cos(angle) / max(0.001, cos(angle) + sin(angle));
                    if (in.uv.x < splitX) {
                        float2 uv1 = projectCubeFace(in.uv, 0.0, splitX, sin(angle) * 0.6, 0.0, persp);
                        if (uv1.y >= 0.0 && uv1.y <= 1.0) {
                            float shade = mix(1.0, 0.55, t * (1.0 - uv1.x));
                            outColor = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, uv1, u, ov) * shade;
                        }
                    } else {
                        float2 uv2 = projectCubeFace(in.uv, splitX, 1.0, 0.0, cos(angle) * 0.6, persp);
                        if (uv2.y >= 0.0 && uv2.y <= 1.0) {
                            float shade = mix(0.55, 1.0, t + (1.0 - t) * (1.0 - uv2.x));
                            outColor = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, uv2, u, ov) * shade;
                        }
                    }
                    break;
                }
                case 18: { // 3D Horizontal Flip
                    float angle = t * 3.14159265;
                    float c = cos(angle);
                    float widthScale = max(0.002, abs(c));
                    float persp = 0.12 + p * 0.35;
                    float centeredX = (in.uv.x - 0.5) / widthScale;
                    if (abs(centeredX) <= 0.5) {
                        float zTilt = centeredX * sin(angle) * persp;
                        float mappedY = (in.uv.y - 0.5) * (1.0 + zTilt) + 0.5;
                        if (mappedY >= 0.0 && mappedY <= 1.0) {
                            float shade = 0.45 + 0.55 * widthScale;
                            if (t < 0.5) {
                                outColor = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, float2(centeredX + 0.5, mappedY), u, ov) * shade;
                            } else {
                                outColor = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, float2(0.5 - centeredX, mappedY), u, ov) * shade;
                            }
                        }
                    }
                    break;
                }
                case 19: { // Zoom Punch Dissolve
                    float strength = 0.35 + p * 1.4;
                    float z1 = 1.0 + t * strength;
                    float z2 = 1.0 + (1.0 - t) * (strength * 0.55);
                    float2 uv1 = (in.uv - 0.5) / z1 + 0.5;
                    float2 uv2 = (in.uv - 0.5) * z2 + 0.5;
                    float3 c1 = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, uv1, u, ov);
                    float3 c2 = (uv2.x >= 0.0 && uv2.x <= 1.0 && uv2.y >= 0.0 && uv2.y <= 1.0)
                        ? sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, uv2, u, ov) : float3(0.0);
                    outColor = mix(c1, c2, smoothstep(0.0, 1.0, t));
                    break;
                }
                case 20: { // Swirl Vortex
                    float2 centered = in.uv - 0.5;
                    float dist = length(centered);
                    float maxTwist = (2.0 + p * 8.0) * midPeak;
                    float theta = maxTwist * max(0.0, 1.0 - dist * 1.4);
                    float s = sin(theta);
                    float c = cos(theta);
                    float2 rotUV = float2(centered.x * c - centered.y * s, centered.x * s + centered.y * c) + 0.5;
                    float3 c1 = sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, rotUV, u, ov);
                    float3 c2 = sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, rotUV, u, ov);
                    outColor = mix(c1, c2, smoothstep(0.0, 1.0, t));
                    break;
                }
                case 21: { // RGB Channel Split
                    float shift = (0.015 + p * 0.085) * midPeak;
                    float2 offR = float2( shift, 0.0);
                    float2 offB = float2(-shift, 0.0);
                    float blend = smoothstep(0.0, 1.0, t);
                    float r = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv + offR, u, ov).r, sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv - offR, u, ov).r, blend);
                    float g = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov).g, sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov).g, blend);
                    float b = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv + offB, u, ov).b, sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv - offB, u, ov).b, blend);
                    outColor = float3(r, g, b);
                    break;
                }
                case 22: { // Pixelate / Mosaic
                    float maxCells = mix(42.0, 10.0, p);
                    float blockScale = mix(240.0, maxCells, midPeak);
                    float2 grid = float2(blockScale * u.outputAspect, blockScale);
                    float2 pixUV = (floor(in.uv * grid) + 0.5) / grid;
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, pixUV, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, pixUV, u, ov), smoothstep(0.0, 1.0, t));
                    break;
                }
                case 23: { // Strobe Cut (BPM-locked when beatSyncFXEnabled == 1)
                    float phase;
                    if (u.beatSyncFXEnabled != 0) {
                        float div = (p < 0.25) ? 1.0 : ((p < 0.5) ? 2.0 : ((p < 0.75) ? 4.0 : 8.0));
                        phase = fract(u.masterBeatPhase * div);
                    } else {
                        float hz = 4.0 + p * 20.0;
                        phase = fract(u.timeSeconds * hz);
                    }
                    float show2 = phase < t ? 1.0 : 0.0;
                    outColor = show2 > 0.5
                        ? sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov)
                        : sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov);
                    break;
                }
                case 24: { // Blur Dissolve
                    float radius = (0.008 + p * 0.045) * midPeak;
                    float3 c1 = blurSampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, radius, u, ov);
                    float3 c2 = blurSampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, radius, u, ov);
                    outColor = mix(c1, c2, smoothstep(0.0, 1.0, t));
                    break;
                }
                default: {
                    outColor = mix(sampleD1(deck1Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), sampleD2(deck2Tex, logoTex, vjLoopTex, linearSampler, in.uv, u, ov), smoothstep(0.0, 1.0, t));
                    break;
                }
                }
                outColor *= masterDim;
            }
        }

        // Ambient VJ Loop in Override Mix mode (blends smoothly over Master beneath Camera/Logo/Text)
        if (ov.vjLoopMode == 2 && ov.vjLoopHasVideo != 0 && ov.vjLoopOpacity > 0.001) {
            float2 vjUV = clamp(aspectFillUV(in.uv, ov.vjLoopAspect, u.outputAspect), 0.0, 1.0);
            float3 vjCol = vjLoopTex.sample(linearSampler, vjUV).rgb;
            outColor = mix(outColor, vjCol, clamp(ov.vjLoopOpacity, 0.0, 1.0));
        }

        // Live Camera / Crowd Cam Overlay (Full Screen or Rounded PiP)
        outColor = compositeCamera(outColor, cameraTex, linearSampler, in.uv, u.outputAspect, ov);

        // Master Channel Overlays (stay crisp over transitions, VJ loops, and camera)
        if (ov.logoChannel == 0) {
            outColor = compositeLogo(outColor, logoTex, linearSampler, in.uv, u.outputAspect, masterBeat, ov);
        }
        outColor = compositeText(outColor, textTex, linearSampler, in.uv, u.outputAspect, u.timeSeconds, ov);

        // Smooth Master Blackout fade envelope (Cmd+B / MIDI pad)
        outColor *= (1.0 - clamp(ov.blackoutFactor, 0.0, 1.0));

        return float4(outColor, 1.0);
    }
    """
}
