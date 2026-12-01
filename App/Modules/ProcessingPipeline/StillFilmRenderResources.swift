import CoreImage
import Metal
import Foundation

/// One render owns its GPU resources; no shared mutable Video renderer state.
final class StillFilmRenderResources {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let context: CIContext
    let effects: StillFilmEffectsStage
    let config: FilmStockConfig
    var gauge: PrintGauge { config.effectivePrintGauge }
    let seed: UInt32
    private let stillPresenceGain: Float?
    private let space: CGColorSpace
    private let lutPipeline: MTLComputePipelineState
    private let bundle: Bundle

    /// Explicit still-only calibration override; nil retains the shipping gain.
    /// Keep this fixed with stock/gauge/seed when comparing candidate renders.
    init(stockID: String, gauge: PrintGauge, seed: UInt32, bundle: Bundle = .main,
         pushPull: PushPullExposure = .neutral,
         diffusion: DiffusionSettings?? = nil,
         stillPresenceGain: Float? = nil) throws {
        if let stillPresenceGain, !stillPresenceGain.isFinite || stillPresenceGain < 0 {
            throw DevelopmentPhotoRenderer.RenderError.decode("Invalid still grain presence gain")
        }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeDefaultLibrary(bundle: bundle),
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let catalog = bundle.url(forResource: "stocks", withExtension: "json"),
              let grain = bundle.url(forResource: "grain3d", withExtension: "raw", subdirectory: "Grain")
                ?? bundle.url(forResource: "grain3d", withExtension: "raw") else {
            throw DevelopmentPhotoRenderer.RenderError.decode("Still GPU resources are unavailable")
        }
        struct Catalog: Decodable { let stocks: [FilmStockConfig] }
        let stocks = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalog)).stocks
        guard let template = stocks.first(where: { $0.stockId == stockID }) else {
            throw DevelopmentPhotoRenderer.RenderError.unsupportedStock(stockID)
        }
        // One resolved recipe drives both GPU parameters and delivered metadata.
        // `diffusion` is double-optional on purpose: `nil` keeps the gauge's own
        // setting, `.some(.disabled)` (or `.some(nil)`) renders the same stock and
        // gauge with the node off, for A/B. Note that a plain `nil` INSIDE the
        // override would mean "no override" to `effectiveDiffusion`, so it is
        // resolved to `.disabled` here instead of silently falling back.
        var config = template.overridingGauge(gauge).overridingPushPull(pushPull)
        if let diffusion {
            config = config.overridingDiffusion(diffusion ?? .disabled)
        }
        try config.validate()
        let bytes = try Data(contentsOf: grain)
        let n = 128
        guard bytes.count == n * n * n * MemoryLayout<Float>.size else { throw RenderError.invalidGrainData }
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .r32Float
        descriptor.width = n; descriptor.height = n; descriptor.depth = n
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let volume = device.makeTexture(descriptor: descriptor) else { throw RenderError.textureCreationFailed }
        bytes.withUnsafeBytes { pointer in
            volume.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0,
                           withBytes: pointer.baseAddress!, bytesPerRow: n * 4, bytesPerImage: n * n * 4)
        }
        self.device = device; self.queue = queue; self.space = space
        self.context = CIContext(mtlDevice: device, options: [.workingColorSpace: space, .cacheIntermediates: false])
        self.effects = try StillFilmEffectsStage(device: device, library: library, grainVolume: volume)
        guard let lutFunction = library.makeFunction(name: "pass1_lut_halation_glow") else {
            throw RenderError.missingFunction("pass1_lut_halation_glow")
        }
        self.lutPipeline = try device.makeComputePipelineState(function: lutFunction)
        self.bundle = bundle
        self.config = config; self.seed = seed
        self.stillPresenceGain = stillPresenceGain
    }

    /// The still stage's own admission rule, shared with the import gate and the
    /// decoder.
    ///
    /// It used to be `PhotoCapturePolicy.maximumPixelCount` — the camera's
    /// capture ceiling — while the decoder admitted 80 MP, so a 24 MP import
    /// previewed and then threw `Invalid still extent` here. This is the same
    /// rule the gate and the decoder now apply, exposed so a regression test can
    /// point the production rule at the sizes that used to slip through.
    static func acceptsExtent(_ extent: CGRect) -> Bool {
        PhotoRenderBudget.accepts(extent: extent.size)
    }

    private func texture(_ image: CIImage) throws -> MTLTexture {
        let extent = image.extent
        guard Self.acceptsExtent(extent) else {
            // A non-finite extent cannot be named in pixels; an oversized one can
            // and gets the same reason the import gate would have given.
            guard extent.width.isFinite, extent.height.isFinite,
                  extent.width > 0, extent.height > 0 else {
                throw DevelopmentPhotoRenderer.RenderError.decode("Invalid still extent")
            }
            throw DevelopmentPhotoRenderer.RenderError.decode(
                PhotoRenderBudget.refusalMessage(width: Int(extent.width.rounded()),
                                                 height: Int(extent.height.rounded())))
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
            width: Int(extent.width), height: Int(extent.height), mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor), let command = queue.makeCommandBuffer() else {
            throw RenderError.textureCreationFailed
        }
        let normalized = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        context.render(normalized, to: texture, commandBuffer: command,
                       bounds: CGRect(x: 0, y: 0, width: texture.width, height: texture.height), colorSpace: space)
        command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw RenderError.stageFailed("photo-ci", "Still texture rendering failed") }
        return texture
    }

    private func image(_ texture: MTLTexture) throws -> CIImage {
        // These channels carry encoded intermediate values, not display RGB.
        // Tag with the working space so Core Image preserves those channel values.
        guard let image = CIImage(mtlTexture: texture, options: [.colorSpace: space]) else {
            throw RenderError.textureCreationFailed
        }
        return image
    }

    /// Exact Video LUT sampling, texel-center interpolation, and contrast ABI.
    func grade(_ source: CIImage, resourcesURL: URL? = nil) throws -> CIImage {
        let name = (config.lutName as NSString).deletingPathExtension
        guard let url = resourcesURL?.appendingPathComponent(config.lutName)
            ?? bundle.url(forResource: name, withExtension: "cube", subdirectory: "LUTs")
            ?? bundle.url(forResource: name, withExtension: "cube") else {
            throw RenderError.missingResource(config.lutName)
        }
        let (size, values) = try PhotoCubeLUT.parse(String(contentsOf: url, encoding: .utf8))
        let input = try texture(source)
        let outputDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
            width: input.width, height: input.height, mipmapped: false)
        outputDescriptor.usage = [.shaderRead, .shaderWrite]
        guard let lut = FilterableLUTTexture.make(device: device, size: size, rgba: values),
              let output = device.makeTexture(descriptor: outputDescriptor),
              let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw RenderError.textureCreationFailed
        }
        var zero: Float = 0
        var contrast = config.outputContrast
        // The development push/pull runs in FRONT of halation now — it is a
        // scene-light curve, not a grading move — so the LUT pass stays neutral
        // and applies the stock's look only. See `StillFilmEffectsStage`.
        encoder.setComputePipelineState(lutPipeline)
        encoder.setTexture(input, index: 0); encoder.setTexture(output, index: 1); encoder.setTexture(lut, index: 2)
        encoder.setBytes(&zero, length: MemoryLayout<Float>.size, index: 0)
        encoder.setBytes(&zero, length: MemoryLayout<Float>.size, index: 1)
        encoder.setBytes(&contrast, length: MemoryLayout<Float>.size, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: (input.width + 15) / 16, height: (input.height + 15) / 16, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        guard command.status == .completed else { throw RenderError.stageFailed("photo-lut", "Still LUT failed") }
        return try image(output)
    }

    func halation(_ source: CIImage, sceneLiftStops: Float = 0,
                  halationHeadroom: Float? = nil,
                  developmentLiftStops: Float = SystemExposureScheme.developLiftStops) throws -> CIImage {
        let input = try texture(source)
        guard let result = effects.applyHalation(source: input, commandQueue: queue, config: config,
                                                 sceneLiftStops: sceneLiftStops,
                                                 halationHeadroom: halationHeadroom,
                                                 developmentLiftStops: developmentLiftStops) else {
            throw RenderError.stageFailed("photo-halation", "Still halation failed")
        }
        return try image(result)
    }

    func glowAndGrain(_ graded: CIImage) throws -> CIImage {
        let input = try texture(graded)
        guard let glowed = effects.applyGlow(graded: input, commandQueue: queue, strength: config.glowStrength),
              let grained = effects.applyGrain(graded: glowed, commandQueue: queue,
                                              config: config, gauge: gauge, seed: seed,
                                              stillPresenceGain: stillPresenceGain) else {
            throw RenderError.stageFailed("photo-grain", "Still glow or grain failed")
        }
        return try image(grained)
    }
}
