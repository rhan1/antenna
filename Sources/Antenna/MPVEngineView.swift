import AppKit
#if ANTENNA_MPV
import AVFoundation
import CLibMPV
import CoreImage
import OpenGL
import OpenGL.GL3
import QuartzCore

/// The render API and GL context stay on one serial queue. The libmpv
/// callback only schedules work. Neither the player core nor AppKit drives GL.
private final class MPVRenderWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "antenna.mpv.render", qos: .userInteractive)
    private let lock = NSLock()
    private let output: AVSampleBufferVideoRenderer
    private let context: CGLContextObj
    private var renderer: OpaquePointer?
    private var glLibrary: UnsafeMutableRawPointer?
    private var framebuffer: GLuint = 0
    private var texture: GLuint = 0
    private var pending = false
    private var target = CGSize.zero
    private var forceDraw = false
    private var stats: [String: Double] = [
        "updateCallbacks": 0, "renderWakeups": 0, "renderUpdateCount": 0, "newFrameUpdates": 0,
        "framesRendered": 0, "submittedFrames": 0, "mainThreadDraws": 0, "renderThreadDraws": 0,
        "wakeupMeanMs": 0, "wakeupMaxMs": 0, "renderMeanMs": 0, "renderMaxMs": 0,
        "fboWidth": 0, "fboHeight": 0, "readbackCount": 0, "reportSwapCount": 0,
        "canDrawCalls": 0, "asynchronousLayer": 0, "outputDrops": 0,
    ]
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private var format: CMVideoFormatDescription?

    var timingStats: [String: Double] { lock.withLock { stats } }

    func samplePresentationMetrics() {
        output.loadVideoPerformanceMetrics { [weak self] metrics in
            guard let self, let metrics else { return }
            self.lock.withLock {
                self.stats["presentedFrames"] = Double(metrics.totalNumberOfFrames - metrics.numberOfDroppedFrames)
                self.stats["displayDroppedFrames"] = Double(metrics.numberOfDroppedFrames)
            }
        }
    }

    init(handle: OpaquePointer, output: AVSampleBufferVideoRenderer) throws {
        self.output = output
        let attributes = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
            kCGLPFAAccelerated, CGLPixelFormatAttribute(0),
        ]
        var pixelFormat: CGLPixelFormatObj?
        var count: GLint = 0
        guard CGLChoosePixelFormat(attributes, &pixelFormat, &count) == kCGLNoError, let pixelFormat else {
            throw MPVEngineError.rendering("Could not create an OpenGL pixel format")
        }
        defer { CGLReleasePixelFormat(pixelFormat) }
        var context: CGLContextObj?
        guard CGLCreateContext(pixelFormat, nil, &context) == kCGLNoError, let context else {
            throw MPVEngineError.rendering("Could not create an OpenGL context")
        }
        self.context = context
        try queue.sync {
            try withContext {
                guard let library = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL",
                                           RTLD_LAZY | RTLD_LOCAL) else {
                    throw MPVEngineError.rendering("Could not load OpenGL functions")
                }
                var gl = mpv_opengl_init_params(get_proc_address: { library, name in
                    guard let library, let name else { return nil }
                    return dlsym(library, name)
                }, get_proc_address_ctx: library)
                let code = "opengl".withCString { api in
                    withUnsafeMutablePointer(to: &gl) { gl in
                        var params = [
                            mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE,
                                             data: UnsafeMutableRawPointer(mutating: api)),
                            mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: gl),
                            mpv_render_param(),
                        ]
                        return mpv_render_context_create(&renderer, handle, &params)
                    }
                }
                guard code >= 0, let renderer else {
                    dlclose(library)
                    throw MPVEngineError.operation("create renderer", code)
                }
                glLibrary = library
                glGenFramebuffers(1, &framebuffer)
                glGenTextures(1, &texture)
                mpv_render_context_set_update_callback(renderer, { userData in
                    guard let userData else { return }
                    Unmanaged<MPVRenderWorker>.fromOpaque(userData).takeUnretainedValue().signal()
                }, Unmanaged.passUnretained(self).toOpaque())
            }
        }
    }

    private func withContext<T>(_ body: () throws -> T) rethrows -> T {
        let previous = CGLGetCurrentContext()
        CGLSetCurrentContext(context)
        defer { CGLSetCurrentContext(previous) }
        return try body()
    }

    func resize(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let changed = lock.withLock {
            guard target != size else { return false }
            target = size
            forceDraw = true
            return true
        }
        if changed { signal(fromMPV: false) }
    }

    private func signal(fromMPV: Bool = true) {
        let began = CACurrentMediaTime()
        let schedule = lock.withLock {
            if fromMPV { stats["updateCallbacks", default: 0] += 1 }
            guard !pending else { return false }
            pending = true
            return true
        }
        if schedule {
            queue.async { [weak self] in self?.serviceUpdate(scheduledAt: began) }
        }
    }

    private func serviceUpdate(scheduledAt: CFTimeInterval) {
        let (size, redraw) = lock.withLock {
            pending = false
            let redraw = forceDraw
            forceDraw = false
            let delay = (CACurrentMediaTime() - scheduledAt) * 1000
            let count = stats["renderWakeups", default: 0] + 1
            stats["renderWakeups"] = count
            stats["wakeupMeanMs", default: 0] += (delay - stats["wakeupMeanMs", default: 0]) / count
            stats["wakeupMaxMs"] = max(delay, stats["wakeupMaxMs", default: 0])
            return (target, redraw)
        }
        guard let renderer else { return }
        withContext {
            let flags = mpv_render_context_update(renderer)
            let ready = flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0
            lock.withLock {
                stats["renderUpdateCount", default: 0] += 1
                if ready { stats["newFrameUpdates", default: 0] += 1 }
            }
            guard ready || redraw else { return }
            var info = mpv_render_frame_info()
            withUnsafeMutablePointer(to: &info) {
                _ = mpv_render_context_get_info(renderer,
                    mpv_render_param(type: MPV_RENDER_PARAM_NEXT_FRAME_INFO, data: $0))
            }
            let isNew = info.flags & UInt64(MPV_RENDER_FRAME_INFO_PRESENT.rawValue) != 0
                && info.flags & UInt64(MPV_RENDER_FRAME_INFO_REDRAW.rawValue | MPV_RENDER_FRAME_INFO_REPEAT.rawValue) == 0
            // The pool's allocation threshold bounds in-flight buffers. The
            // renderer's readiness flag is tuned for buffered media and can
            // reject frames even when immediate display has capacity.
            let buffer = makeBuffer(size: size)
            let begin = CACurrentMediaTime()
            let rendered = render(renderer, size: size, skip: buffer == nil)
            let renderMs = (CACurrentMediaTime() - begin) * 1000
            let submitted = rendered && buffer.map { enqueue($0) } == true
            lock.withLock {
                let threadKey = Thread.isMainThread ? "mainThreadDraws" : "renderThreadDraws"
                stats[threadKey, default: 0] += 1
                let count = stats["mainThreadDraws", default: 0] + stats["renderThreadDraws", default: 0]
                stats["renderMeanMs", default: 0] += (renderMs - stats["renderMeanMs", default: 0]) / count
                stats["renderMaxMs"] = max(renderMs, stats["renderMaxMs", default: 0])
                if submitted {
                    stats["fboWidth"] = size.width
                    stats["fboHeight"] = size.height
                    stats["framesRendered", default: 0] += 1
                }
                if isNew { stats[submitted ? "submittedFrames" : "outputDrops", default: 0] += 1 }
            }
        }
    }

    private func makeBuffer(size: CGSize) -> CVPixelBuffer? {
        guard size.width > 0, size.height > 0 else { return nil }
        if size != poolSize || pool == nil {
            pool = nil
            format = nil
            let attributes: [CFString: Any] = [
                kCVPixelBufferWidthKey: Int(size.width), kCVPixelBufferHeightKey: Int(size.height),
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:],
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else {
                return nil
            }
            poolSize = size
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        let limits = [kCVPixelBufferPoolAllocationThresholdKey: 12] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limits, &buffer) == kCVReturnSuccess,
              let buffer, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return nil }
        let target = GLenum(GL_TEXTURE_RECTANGLE)
        glBindTexture(target, texture)
        guard CGLTexImageIOSurface2D(context, target, GLenum(GL_RGBA8), GLsizei(size.width), GLsizei(size.height),
                                     GLenum(GL_BGRA), GLenum(GL_UNSIGNED_INT_8_8_8_8_REV), surface, 0) == kCGLNoError
        else { return nil }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), target, texture, 0)
        guard glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER)) == GLenum(GL_FRAMEBUFFER_COMPLETE) else { return nil }
        if format == nil {
            _ = CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer,
                                                            formatDescriptionOut: &format)
        }
        return buffer
    }

    private func render(_ renderer: OpaquePointer, size: CGSize, skip: Bool) -> Bool {
        var fbo = mpv_opengl_fbo(fbo: GLint(framebuffer), w: Int32(size.width), h: Int32(size.height),
                                 internal_format: GLint(GL_RGBA8))
        var skipped: Int32 = skip ? 1 : 0
        return withUnsafeMutablePointer(to: &fbo) { fbo in
            withUnsafeMutablePointer(to: &skipped) { skipped in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fbo),
                    mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: skipped),
                    mpv_render_param(),
                ]
                return mpv_render_context_render(renderer, &params) >= 0
            }
        }
    }

    private func enqueue(_ buffer: CVPixelBuffer) -> Bool {
        guard let format else { return false }
        // Complete GL writes before the display renderer reads the shared IOSurface.
        glFinish()
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClock.hostTimeClock.time,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer,
                    formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
              let sample, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)
        else { return false }
        let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue!).toOpaque())
        if output.requiresFlushToResumeDecoding { output.flush() }
        output.enqueue(sample)
        return true
    }

    func shutdown() {
        queue.sync { dispose() }
    }

    private func dispose() {
        guard let renderer else { return }
        withContext {
            mpv_render_context_set_update_callback(renderer, nil, nil)
            mpv_render_context_free(renderer)
            self.renderer = nil
            glDeleteFramebuffers(1, &framebuffer)
            glDeleteTextures(1, &texture)
            if let glLibrary { dlclose(glLibrary) }
            glLibrary = nil
        }
        output.flush()
    }

    deinit {
        dispose()
        CGLReleaseContext(context)
    }
}

/// The same picture view and display layer move between the player and guide.
@MainActor
final class MPVEngineView: NSView {
    private let worker: MPVRenderWorker
    private let displayLayer: AVSampleBufferDisplayLayer
    private var readbacks = 0

    var timingStats: [String: Double] {
        var stats = worker.timingStats
        stats["readbackCount"] = Double(readbacks)
        return stats
    }

    init(handle: OpaquePointer) throws {
        let display = AVSampleBufferDisplayLayer()
        display.videoGravity = .resizeAspect
        display.backgroundColor = NSColor.black.cgColor
        displayLayer = display
        worker = try MPVRenderWorker(handle: handle, output: display.sampleBufferRenderer)
        super.init(frame: .zero)
        wantsLayer = true
        layer = display
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        updateTarget()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateTarget()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTarget()
    }

    private func updateTarget() {
        guard window != nil else { return }
        let backing = convertToBacking(bounds)
        worker.resize(to: CGSize(width: backing.width.rounded(), height: backing.height.rounded()))
    }

    /// The only image extraction is for the existing screenshot hook.
    func latestFrameImage() -> CGImage? {
        guard let buffer = displayLayer.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
        readbacks += 1
        let image = CIImage(cvPixelBuffer: buffer)
        return CIContext().createCGImage(image, from: image.extent)
    }

    func shutdown() { worker.shutdown() }
    func samplePresentationMetrics() { worker.samplePresentationMetrics() }
}
#else
@MainActor
final class MPVEngineView: NSView {
    var timingStats: [String: Double] { [:] }
    func latestFrameImage() -> CGImage? { nil }
    func shutdown() {}
}
#endif
