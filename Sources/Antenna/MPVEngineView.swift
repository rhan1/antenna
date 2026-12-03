import AppKit
#if ANTENNA_MPV
import CLibMPV
import Darwin
import OpenGL.GL3
import QuartzCore

private final class MPVRenderWakeup: @unchecked Sendable {
    private let lock = NSLock()
    private var scheduled = false
    private var callbacks = 0
    private var dispatches = 0
    private var totalDelay = 0.0
    private var maxDelay = 0.0
    var timingStats: [String: Double] {
        lock.lock()
        defer { lock.unlock() }
        return ["updateCallbacks": Double(callbacks), "renderWakeups": Double(dispatches),
                "wakeupMeanMs": dispatches == 0 ? 0 : totalDelay * 1000 / Double(dispatches),
                "wakeupMaxMs": maxDelay * 1000]
    }
    weak var layer: MPVOpenGLLayer?

    init(layer: MPVOpenGLLayer) {
        self.layer = layer
    }

    func signal() {
        lock.lock()
        callbacks += 1
        let shouldDispatch = !scheduled
        scheduled = true
        lock.unlock()
        guard shouldDispatch else { return }
        let began = CACurrentMediaTime()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.scheduled = false
            let delay = CACurrentMediaTime() - began
            self.dispatches += 1
            self.totalDelay += delay
            self.maxDelay = max(self.maxDelay, delay)
            self.lock.unlock()
            self.layer?.requestDisplay()
        }
    }
}

/// Core Animation OpenGL layer backed by one stable CGLContext so reparenting
/// between the floating player and docked guide never detaches the mpv renderer,
/// and parent corner clipping + sibling overlays composite natively.
private final class MPVOpenGLLayer: CAOpenGLLayer {
    private let pixelFormat: CGLPixelFormatObj
    private let cglContext: CGLContextObj
    private var renderer: OpaquePointer?
    private var glLibrary: UnsafeMutableRawPointer?
    private var wakeup: UnsafeMutableRawPointer?
    private(set) var framesRendered = 0
    private var mainThreadDraws = 0
    private var renderThreadDraws = 0
    private var renderSeconds = 0.0
    private var renderMaxSeconds = 0.0
    private var drawSeconds = 0.0
    private var readbackSeconds = 0.0
    private var readbacks = 0
    // This renderer does not report swaps; zero counts expose that explicitly.
    var timingStats: [String: Double] {
        var stats = wakeup.map { Unmanaged<MPVRenderWakeup>.fromOpaque($0).takeUnretainedValue().timingStats } ?? [:]
        stats.merge(["mainThreadDraws": Double(mainThreadDraws), "renderThreadDraws": Double(renderThreadDraws),
                     "framesRendered": Double(framesRendered),
                     "renderMeanMs": framesRendered == 0 ? 0 : renderSeconds * 1000 / Double(framesRendered),
                     "renderMaxMs": renderMaxSeconds * 1000, "drawSeconds": drawSeconds,
                     "readbackCount": Double(readbacks), "readbackSeconds": readbackSeconds,
                     "reportSwapCount": 0, "reportSwapSeconds": 0]) { _, new in new }
        return stats
    }

    init(handle: OpaquePointer) throws {
        let primaryAttributes: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
            kCGLPFAAccelerated,
            kCGLPFADoubleBuffer,
            kCGLPFAColorSize, CGLPixelFormatAttribute(24),
            kCGLPFAAlphaSize, CGLPixelFormatAttribute(8),
            kCGLPFAAllowOfflineRenderers,
            CGLPixelFormatAttribute(0),
        ]
        let fallbackAttributes: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
            kCGLPFAAccelerated,
            CGLPixelFormatAttribute(0),
        ]
        var format: CGLPixelFormatObj?
        var screenCount: GLint = 0
        if CGLChoosePixelFormat(primaryAttributes, &format, &screenCount) != kCGLNoError || format == nil {
            _ = CGLChoosePixelFormat(fallbackAttributes, &format, &screenCount)
        }
        guard let pixelFormat = format else {
            throw MPVEngineError.rendering("Could not create an OpenGL pixel format")
        }
        var context: CGLContextObj?
        let createStatus = CGLCreateContext(pixelFormat, nil, &context)
        guard createStatus == kCGLNoError, let cglContext = context else {
            CGLReleasePixelFormat(pixelFormat)
            throw MPVEngineError.rendering("Could not create an OpenGL context")
        }
        self.pixelFormat = pixelFormat
        self.cglContext = cglContext
        super.init()

        isAsynchronous = false
        isOpaque = true
        needsDisplayOnBoundsChange = true
        backgroundColor = NSColor.black.cgColor
        contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0

        let previousContext = CGLGetCurrentContext()
        CGLLockContext(cglContext)
        defer {
            CGLSetCurrentContext(previousContext)
            CGLUnlockContext(cglContext)
        }
        CGLSetCurrentContext(cglContext)

        glLibrary = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_LAZY | RTLD_LOCAL)
        guard let glLibrary else {
            throw MPVEngineError.rendering("Could not load OpenGL functions")
        }
        var gl = mpv_opengl_init_params(get_proc_address: { library, name in
            guard let library, let name else { return nil }
            return dlsym(library, name)
        }, get_proc_address_ctx: glLibrary)
        let code = "opengl".withCString { api in
            withUnsafeMutablePointer(to: &gl) { parameters in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: api)),
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: parameters),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                return mpv_render_context_create(&renderer, handle, &params)
            }
        }
        guard code >= 0, let renderer else {
            dlclose(glLibrary)
            self.glLibrary = nil
            throw MPVEngineError.operation("create renderer", code)
        }
        let token = Unmanaged.passRetained(MPVRenderWakeup(layer: self)).toOpaque()
        wakeup = token
        mpv_render_context_set_update_callback(renderer, { context in
            guard let context else { return }
            let signal = Unmanaged<MPVRenderWakeup>.fromOpaque(context).takeUnretainedValue()
            signal.signal()
        }, token)
    }

    override init(layer: Any) {
        let other = layer as! MPVOpenGLLayer
        self.pixelFormat = CGLRetainPixelFormat(other.pixelFormat)
        self.cglContext = CGLRetainContext(other.cglContext)
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { nil }

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        CGLRetainPixelFormat(pixelFormat)
    }

    override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj {
        CGLRetainContext(cglContext)
    }

    override func canDraw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                          forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) -> Bool {
        renderer != nil
    }

    func requestDisplay() {
        guard renderer != nil else { return }
        setNeedsDisplay()
        displayIfNeeded()
    }

    override func draw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                       forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) {
        guard let renderer else { return }
        let drawBegan = CACurrentMediaTime()
        defer { drawSeconds += CACurrentMediaTime() - drawBegan }
        let previousContext = CGLGetCurrentContext()
        CGLLockContext(ctx)
        defer {
            CGLSetCurrentContext(previousContext)
            CGLUnlockContext(ctx)
        }
        CGLSetCurrentContext(ctx)
        if Thread.isMainThread { mainThreadDraws += 1 } else { renderThreadDraws += 1 }
        _ = mpv_render_context_update(renderer)
        var framebuffer: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &framebuffer)
        var viewport: [GLint] = [0, 0, 0, 0]
        glGetIntegerv(GLenum(GL_VIEWPORT), &viewport)
        let width = viewport[2] > 0 ? viewport[2] : Int32((bounds.width * contentsScale).rounded())
        let height = viewport[3] > 0 ? viewport[3] : Int32((bounds.height * contentsScale).rounded())
        if width > 0, height > 0 {
            render(renderer, framebuffer: framebuffer, width: width, height: height, flipY: 1)
        }
        super.draw(inCGLContext: ctx, pixelFormat: pf, forLayerTime: t, displayTime: ts)
    }

    private func render(_ renderer: OpaquePointer, framebuffer: GLint, width: Int32, height: Int32, flipY: Int32) {
        let began = CACurrentMediaTime()
        defer {
            let elapsed = CACurrentMediaTime() - began
            renderSeconds += elapsed
            renderMaxSeconds = max(renderMaxSeconds, elapsed)
        }
        var target = mpv_opengl_fbo(fbo: framebuffer, w: width, h: height, internal_format: 0)
        var flip = flipY
        var block: Int32 = 0
        withUnsafeMutablePointer(to: &target) { fbo in
            withUnsafeMutablePointer(to: &flip) { flip in
                withUnsafeMutablePointer(to: &block) { block in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fbo),
                        mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flip),
                        mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: block),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                    ]
                    if mpv_render_context_render(renderer, &params) >= 0 { framesRendered += 1 }
                }
            }
        }
    }

    func latestFrameImage() -> CGImage? {
        guard let renderer else { return nil }
        let began = CACurrentMediaTime()
        defer { readbacks += 1; readbackSeconds += CACurrentMediaTime() - began }
        let previousContext = CGLGetCurrentContext()
        CGLLockContext(cglContext)
        defer {
            CGLSetCurrentContext(previousContext)
            CGLUnlockContext(cglContext)
        }
        CGLSetCurrentContext(cglContext)
        let width = Int((bounds.width * contentsScale).rounded())
        let height = Int((bounds.height * contentsScale).rounded())
        guard width > 0, height > 0 else { return nil }
        var previous: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &previous)
        var fbo: GLuint = 0
        var color: GLuint = 0
        glGenFramebuffers(1, &fbo)
        glGenRenderbuffers(1, &color)
        defer {
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(previous))
            glDeleteRenderbuffers(1, &color)
            glDeleteFramebuffers(1, &fbo)
        }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glBindRenderbuffer(GLenum(GL_RENDERBUFFER), color)
        glRenderbufferStorage(GLenum(GL_RENDERBUFFER), GLenum(GL_RGBA8), GLsizei(width), GLsizei(height))
        glFramebufferRenderbuffer(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_RENDERBUFFER), color)
        guard glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER)) == GLenum(GL_FRAMEBUFFER_COMPLETE) else { return nil }
        // FLIP_Y=0 puts row 0 at the top of the video so glReadPixels matches CGImage's top-down layout.
        render(renderer, framebuffer: GLint(fbo), width: Int32(width), height: Int32(height), flipY: 0)
        // libmpv leaves GL state dirty; explicitly select our read framebuffer.
        // Discard errors from its renderer before checking the readback itself.
        while glGetError() != GLenum(GL_NO_ERROR) {}
        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), fbo)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        glReadBuffer(GLenum(GL_COLOR_ATTACHMENT0))
        glPixelStorei(GLenum(GL_PACK_ALIGNMENT), 1)
        glReadPixels(0, 0, GLsizei(width), GLsizei(height), GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &bytes)
        guard glGetError() == GLenum(GL_NO_ERROR) else { return nil }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func shutdown() {
        guard let renderer else { return }
        let previousContext = CGLGetCurrentContext()
        CGLLockContext(cglContext)
        CGLSetCurrentContext(cglContext)
        mpv_render_context_set_update_callback(renderer, nil, nil)
        mpv_render_context_free(renderer)
        self.renderer = nil
        CGLSetCurrentContext(previousContext == cglContext ? nil : previousContext)
        CGLUnlockContext(cglContext)
        if let wakeup { Unmanaged<MPVRenderWakeup>.fromOpaque(wakeup).release() }
        wakeup = nil
        if let glLibrary { dlclose(glLibrary) }
        glLibrary = nil
    }

    deinit {
        shutdown()
        CGLReleaseContext(cglContext)
        CGLReleasePixelFormat(pixelFormat)
    }
}

/// Layer-hosting view for libmpv's OpenGL output, kept alive across floating/docked
/// handoffs. The parent picture view retains ownership of all input, clipping and overlays.
@MainActor
final class MPVEngineView: NSView {
    private let glLayer: MPVOpenGLLayer

    var framesRendered: Int { glLayer.framesRendered }
    var timingStats: [String: Double] { glLayer.timingStats }

    init(handle: OpaquePointer) throws {
        glLayer = try MPVOpenGLLayer(handle: handle)
        super.init(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        wantsLayer = true
        layer = glLayer
        layerContentsRedrawPolicy = .duringViewResize
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glLayer.frame = bounds
        CATransaction.commit()
        glLayer.setNeedsDisplay()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateBackingScale()
        glLayer.setNeedsDisplay()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBackingScale()
        glLayer.setNeedsDisplay()
    }

    private func updateBackingScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        if glLayer.contentsScale != scale {
            glLayer.contentsScale = scale
        }
    }

    /// Only invoked by the existing screenshot hook, never on the frame loop.
    func latestFrameImage() -> CGImage? {
        glLayer.latestFrameImage()
    }

    func shutdown() {
        glLayer.shutdown()
    }
}
#else
@MainActor
final class MPVEngineView: NSView {
    var framesRendered: Int { 0 }
    var timingStats: [String: Double] { [:] }
    func latestFrameImage() -> CGImage? { nil }
    func shutdown() {}
}
#endif
