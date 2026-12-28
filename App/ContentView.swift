import SwiftUI

/// Single camera screen with stock/queue sheets and a settings gear.
/// Toggle "Frame Mode" in Settings to show a viewfinder-style preview.
/// Never destroys the CameraView — orientation and frame mode use the same view.
struct ContentView: View {
    @State var cameraViewModel: CameraViewModel
    let library: FilmStockLibrary
    let renderQueueViewModel: RenderQueueViewModel
    let purchaseViewModel: PurchaseViewModel
    /// App-owned, so the launch counter and cue state live once per process.
    let stockSelectorHint: StockSelectorHintModel

    /// The sheet's identity IS its requested surface, so the first hold cannot
    /// present a stale compact entry from a separate Boolean presentation.
    @State private var stockEntry: CameraStockEntry?
    private var showStockSheet: Bool { stockEntry != nil }
    private var stockSheetPresented: Binding<Bool> {
        Binding(get: { stockEntry != nil }, set: { shown in
            if !shown { stockEntry = nil }
        })
    }
    @State private var showQueueSheet = false
    @State private var cameraMode = CameraModeSelection()
    /// A mode refusal the row's own gate cannot express (an unavailable shared idle
    /// camera, a failed profile switch). Shown with the row and cleared shortly after.
    @State private var modeRefusalNotice: String?
    @State private var modeRefusalTask: Task<Void, Never>?
    /// Photo is available on the registered production and development
    /// identities in every configuration. The policy reads the bundle identity,
    /// not `#if DEBUG`, so the TestFlight build offers the same mode.
    private var photoModeAvailable: Bool {
        DevelopmentPhotoFeature.isAvailableForCurrentBundle()
    }
    @State private var developModel: DevelopVideoModel
    @State private var showSettings = false
    @State private var openPricing = false
    /// Whether the corner notice is showing its full message. Reset whenever a
    /// new notice replaces the old one.
    @State private var noticeExpanded = false
    @State private var showDaylightRescue = false
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("showFramedPreview") private var showFramedPreview = false
    /// The same persisted key the Settings row writes; read here so the live
    /// preview can show the crop that a render will apply.
    @AppStorage(DeliveryFraming.preferenceKey) private var deliveryFramingRaw = DeliveryFraming.defaultValue.rawValue
    @AppStorage(RecordingIndicatorStyle.preferenceKey) private var recordingIndicatorStyle = RecordingIndicatorStyle.red.rawValue
    @AppStorage(CameraControlAdjustment.preferenceKey) private var cameraControlAdjustment = CameraControlAdjustment.defaultValue.rawValue
    /// The persisted Camera Tips switch, shared with the Settings row. ON by
    /// default, so an install that never opens Settings behaves as before.
    @AppStorage(CameraHintPreferences.showsAdvisoryTipsKey)
    private var showsAdvisoryTips = CameraHintPreferences.defaultShowsAdvisoryTips
    @AppStorage(CameraRulerContrastPreference.preferenceKey)
    private var highContrastRulers = CameraRulerContrastPreference.defaultValue
    @AppStorage(CameraUIStyle.preferenceKey)
    private var cameraUIStyleRaw = CameraUIStyle.defaultValue.rawValue
    @AppStorage(CameraControlColorPreference.preferenceKey)
    private var controlColorRaw = CameraControlColorPreference.followStock.rawValue
    @AppStorage(CameraLensControlPosition.preferenceKey)
    private var lensControlPositionRaw = CameraLensControlPosition.defaultValue.rawValue
    @AppStorage(CameraLensControlPosition.belowPreviewMigrationKey)
    private var hasAppliedBelowPreviewLensPlacement = false
    @State private var controlBounds: [String: CGRect] = [:]
    @State private var currentSourceURL: URL?
    /// The durable awaiting-stock entry created for the current take, if any.
    @State private var awaitingStockJobId: UUID?
    /// Shown briefly when a take never started.
    @State private var showsRecordingFailure = false
    @State private var failureFlashGeneration = 0
    @State private var failureDetail: String?
    /// Latched on the first time the stock selector is shown this launch, so the
    /// discovery cue is skipped for the rest of the launch.
    @State private var stockSelectorOpenedThisLaunch = false

    /// Persisted stock selection — survives across recordings.
    @State private var selectedStock: FilmStockConfig?
    @State private var currentISO: Float = 400

    init(cameraViewModel: CameraViewModel, library: FilmStockLibrary,
         renderQueueViewModel: RenderQueueViewModel, purchaseViewModel: PurchaseViewModel,
         stockSelectorHint: StockSelectorHintModel) {
        self.cameraViewModel = cameraViewModel
        self.library = library
        self.renderQueueViewModel = renderQueueViewModel
        _developModel = State(initialValue: DevelopVideoModel(queue: renderQueueViewModel))
        self.purchaseViewModel = purchaseViewModel
        self.stockSelectorHint = stockSelectorHint
        let stock = library.lastSelectedStockId.flatMap { id in
            library.stocks.contains(where: { $0.stockId == id })
                ? library.preferredVisibleStock(for: id)
                    .map { $0.overridingISO(library.lastISO(for: $0.stockId)) } : nil
        }
        _selectedStock = State(initialValue: stock)
        _currentISO = State(initialValue: stock?.defaultISO ?? 400)
        _selectedLens = State(initialValue: cameraViewModel.activeLens)
    }

    /// Camera controls state
    @State private var selectedLens: CameraLens
    @State private var availableLenses: [CameraLens] = []
    @State private var lensSelectionFeedbackTrigger = 0

    /// Pinch-zoom baseline (ISO/EV controls live in `CameraControlBar`).
    @State private var pinchIsActive = false
    @State private var pinchFocalLength = 24.0
    /// Develop's own gauge and push/pull. The panel presents those controls and
    /// the render reads exactly this state, so what is on screen is what is
    /// applied. Seeded from the stock's remembered preference when Develop opens.
    @State private var developGauge: PrintGauge = .neutral
    @State private var developPushPullAutomatic = true
    @State private var developPushPullStops: PushPullStops = .none
    @State private var developWhiteBalance: DevelopWhiteBalance = .neutral

    /// Physical orientation source for the `.cameraUpright()` chrome modifier.
    /// Every icon/text glyph in the camera UI rotates to stay readable in
    /// landscape while its layout position is unchanged.
    @State private var orientation = CameraOrientationObserver.shared

    /// Manual zoom/focus pop-over with a live exposure readout.
    @State private var showManualControls = false
    @AppStorage("camera.manualControlsExpanded") private var manualControlsExpanded = false
    @State private var manualFocusPosition: Double = 0.5
    @State private var isManualFocus = false
    @State private var focusReadGeneration: UInt64 = 0
    /// Live manual-focus stops surfaced on the in-frame ruler. Session-local:
    /// never persisted across a launch, and owned by the focus gesture code.
    @State private var focusStops: [ManualFocusStop] = []
    /// Session-local Settings switches; both default off and never persist
    /// across a launch. Zoom Controls keeps the focal-length ruler and its
    /// hold arrows on screen; Manual Focus shares `isManualFocus` with the
    /// panel's AF/MF key.
    @State private var zoomControlsEnabled = false
    /// The master switch for the new in-frame manual controls: the toolbar's
    /// manual key toggles every in-frame control (both rails and the inline
    /// button stack) together. Off by default and session-local. Hiding them
    /// stops a live zoom ramp but never resets the hardware manual focus,
    /// aperture or stabilization, nor the session focus stops.
    @State private var showInlineManualControls = false

#if DEBUG
    /// User-owned debug switch that reopens the legacy manual-controls pop-up
    /// panel instead of the in-frame master controls. Mirrored in Settings so
    /// the discovery path is never stranded, and always resolved off in a
    /// Release build.
    @AppStorage(CameraManualControlsFeatureFlags.legacyManualControlsKey)
    private var legacyManualControlsStored = CameraManualControlsFeatureFlags.legacyManualControlsDefault
#endif

#if DEBUG
    /// Frozen frame + live tuning sheet (DEBUG builds only).
    @State private var debugFrameViewModel: DebugFrameViewModel?
    /// Set by the debug sheet's "Preview stock outline" button; the sheet's
    /// onDismiss fires the one-shot outline once the sheet is fully gone, so the
    /// outline is never painted behind the sheet.
    private enum DebugTest { case stockOutline, fault }
    @State private var pendingDebugTest: DebugTest?
    /// Hint decision snapshot frozen when the debug sheet opened, shown there.
    @State private var debugHintDiagnostics: StockSelectorHintDiagnostics?
    /// Whether the debug affordances are on the screen. Mirrored in the debug
    /// sheet and in Settings, so hiding the DEBUG button cannot strand the menu
    /// that turns it back on.
    @AppStorage(DebugControlPreferences.showsDebugButtonKey) private var showsDebugButton = true
    @AppStorage(DebugControlPreferences.showsFaultButtonKey) private var showsFaultButton = true
#endif

    var body: some View {
        #if DEBUG
        debugEnabledBody
            .environment(\.cameraDeviceOrientation, orientation.deviceOrientation)
            .environment(\.cameraControlAccent, controlAccent)
            .environment(\.cameraUIStyle, cameraUIStyle)
            .environment(\.cameraRulerHighContrast, highContrastRulers)
        #else
        shippingBody
            .environment(\.cameraDeviceOrientation, orientation.deviceOrientation)
            .environment(\.cameraControlAccent, controlAccent)
            .environment(\.cameraUIStyle, cameraUIStyle)
            .environment(\.cameraRulerHighContrast, highContrastRulers)
        #endif
    }

    /// The shipping camera screen. Kept as its own property so the DEBUG build
    /// can wrap it with the debug single-frame sheet without duplicating it.
    private var shippingBody: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()

                cameraLayer(in: previewRect(in: geometry))
                    .opacity(isDevelopMode ? 0 : 1)
                    .allowsHitTesting(!isDevelopMode)

                if isDevelopMode {
                    let top: CGFloat = 8
                    let bottomControls = cameraViewModel.usesDevelopOnly ? nil : controlBounds["bottom"]
                    let modeStrip = bottomControls.flatMap {
                        CameraModeStripGeometry.frame(controls: $0, canvasWidth: geometry.size.width,
                            horizontalInset: controlBarHorizontalInset(in: geometry))
                    }
                    let bottom = (modeStrip?.minY ?? bottomControls?.minY ?? geometry.size.height) - 8
                    developPanel
                        .frame(width: geometry.size.width, height: max(0, bottom - top))
                        .clipped()
                        .position(x: geometry.size.width / 2, y: top + max(0, bottom - top) / 2)
                        // Entering Develop lands on the stock's remembered gauge
                        // and push/pull, exactly like the stock sheet does.
                        .onAppear { restoreDevelopControls() }
                        .onChange(of: selectedStock?.stockId) { _, _ in restoreDevelopControls() }
                }

                VStack(spacing: 0) {
                    topBar
                        .disabled(isDevelopMode)
                        .opacity(isDevelopMode ? 0 : 1)
                        .accessibilityHidden(isDevelopMode)
                        .background(controlMeasurement("top"))

                    Spacer()

                    controlBar(horizontalInset: controlBarHorizontalInset(in: geometry))
                        // Preserve its measurement for the mode strip, but Lab
                        // owns the only visible recipe controls and Develop action.
                        .opacity(isDevelopMode ? 0 : 1)
                        .allowsHitTesting(!isDevelopMode)
                        .accessibilityHidden(isDevelopMode)
                        .padding(.bottom, 8)
                        .background(controlMeasurement("bottom"))
                }

                if !isDevelopMode, lensControlPosition == .aboveShutter,
                   let row = lensRowRect(in: geometry) {
                    CameraLensRow(availableLenses: availableLenses, selectedLens: selectedLens,
                                  currentFocalLengthMM: cameraViewModel.currentFocalLengthMM,
                                  onSelectLens: selectLens)
                        .disabled(!canSelectCameraLens)
                        .opacity(canSelectCameraLens ? 1 : 0.4)
                        .frame(width: row.width, height: row.height)
                        .position(x: row.midX, y: row.midY)
                }

                if !isDevelopMode, let meter = exposureMeterRect(in: geometry) {
                    ExposureIndicatorView(meteredEV: cameraViewModel.liveExposureTargetOffset,
                                          targetEV: cameraViewModel.liveExposureBias,
                                          isManual: cameraViewModel.isManualExposure,
                                          isAvailable: cameraViewModel.hasExposureMeter,
                                          renderMarker: ExposureRenderMarker(
                                              pushPull: shootingPushPull,
                                              meteredEV: cameraViewModel.liveExposureTargetOffset),
                                          renderTint: shootingPushPull?.stops.processingTint ?? .white)
                        .frame(width: meter.width, height: meter.height)
                        .position(x: meter.midX, y: meter.midY)
                }

                if !cameraViewModel.usesDevelopOnly, let bottom = controlBounds["bottom"],
                   let slot = CameraModeStripGeometry.frame(
                    controls: bottom, canvasWidth: geometry.size.width,
                    horizontalInset: controlBarHorizontalInset(in: geometry)) {
                    CameraModeCarousel(selected: cameraMode.selected,
                                       enabled: canSelectCameraMode(.develop) || canSelectCameraMode(.video),
                                       rotationDegrees: statusRotationDegrees, onSelect: selectCameraMode,
                                       photoAvailable: photoModeAvailable,
                                       onBlockedSelect: explainBlockedModeTap,
                                       canSelect: canSelectCameraMode)
                        .frame(width: slot.width, height: slot.height)
                        .position(x: slot.midX, y: slot.midY)
                        // The letters are dimmed rather than disabled, so a tap
                        // can still explain itself — for a moment, where the
                        // operator is looking. It is not a standing label: a take
                        // dims this row for its whole length, and a permanent
                        // "stop the take to change modes" banner over a running
                        // take is noise the recording status face already covers.
                        //
                        // The capsule sits BELOW the row, not above it: at -30 it
                        // landed under the sensor housing and was clipped
                        // mid-sentence. It only ever answers a tap, so it cannot
                        // become a standing label over a take.
                        .overlay(alignment: .top) {
                            if let notice = modeRefusalNotice {
                                modeStatusCapsule(notice)
                                    .offset(y: 44)
                            }
                        }
                        .accessibilityValue(modeRefusalNotice ?? "")
                }

                if !isDevelopMode, let top = controlBounds["top"], let bottom = controlBounds["bottom"] {
                    RecordingStatusOverlay(viewport: geometry.size, toolbarBottom: top.maxY, controlsTop: bottom.minY,
                                           rotationDegrees: statusRotationDegrees,
                                           isInteractive: canManageDaylightMode && !isPhotoMode) {
                        if isPhotoMode { EmptyView() } else { recordingStatus }
                    }
                }

                // Below the threshold the rescue trigger is gone, but an armed
                // session must still have a visible way back to 24 fps. This is
                // the same status face in its idle-armed form: no dot, no timer,
                // and a non-sizing sibling so it reserves no toolbar slot, never
                // hides the lens key and cannot resize the preview.
                if !isDevelopMode, !isPhotoMode, !shouldOfferDaylightRescue, recordPresentation == .idle,
                   cameraViewModel.sessionFrameRate == .daylight60,
                   let top = controlBounds["top"], let bottom = controlBounds["bottom"],
                   let badge = DaylightIdleBadgeGeometry.rect(
                    viewport: geometry.size, toolbarBottom: top.maxY, controlsTop: bottom.minY,
                    rotationDegrees: statusRotationDegrees) {
                    statusFace(text: "")
                        .position(x: badge.midX, y: badge.midY)
                }

                // In-frame rulers, bounded by the live preview intersected with
                // the space between the toolbar and the shooting bar. They read
                // no measured size of their own, so they cannot resize the
                // preview while they appear and disappear. Drawn before the
                // manual panel, so an open panel sits above the focus ruler.
                if let bounds = frameRulerBounds(in: geometry) {
                    if isPhotoMode, showsPhotoShutterRail,
                       let exposure = cameraViewModel.photoExposureSnapshot {
                        let rect = FrameRulerPlacementGeometry.photoShutterRect(
                            inFrame: bounds, orientationDegrees: statusRotationDegrees,
                            excluding: controlBounds["diagnostic"])
                        if !rect.isNull {
                            PhotoShutterControl(snapshot: exposure,
                                setDuration: cameraViewModel.setPhotoShutterDuration,
                                setLocked: cameraViewModel.setPhotoShutterLocked, width: rect.width)
                                .id(cameraViewModel.activeLens)
                                .disabled(cameraViewModel.isPhotoCaptureBusy || cameraViewModel.isChangingFrameRate)
                                .frame(width: rect.width, height: rect.height)
                                .clipped()
                                .position(x: rect.midX, y: rect.midY)
                        }
                    }
                    if legacyManualControlsEnabled {
                        // Legacy fallback (debug flag on): the committed
                        // in-frame rulers, each shown by its own Settings
                        // switch, are preserved unchanged.
                        if isManualFocus {
                            let rect = FrameRulerPlacementGeometry.rect(
                                inFrame: bounds, edge: .right,
                                thickness: FrameRulerPlacementGeometry.focusThickness,
                                orientationDegrees: statusRotationDegrees)
                            if !rect.isNull {
                                FrameRulerSlot(rect: rect, rotationDegrees: statusRotationDegrees) {
                                    ManualFocusRuler(lensPosition: $manualFocusPosition,
                                                     enabled: canUseManualFocusRuler,
                                                     stops: $focusStops)
                                }
                            }
                        }
                        if zoomControlsEnabled {
                            let rect = FrameRulerPlacementGeometry.rect(
                                inFrame: bounds, edge: .left,
                                thickness: FrameRulerPlacementGeometry.zoomThickness,
                                orientationDegrees: statusRotationDegrees)
                            if !rect.isNull {
                                FrameRulerSlot(rect: rect, rotationDegrees: statusRotationDegrees) {
                                    FrameZoomRuler(
                                        millimeters: pinchIsActive ? pinchFocalLength
                                                                   : cameraViewModel.currentFocalLengthMM,
                                        enabled: canUseZoomControls,
                                        revision: cameraViewModel.zoomSnapshot?.cameraRevision ?? 0,
                                        begin: { cameraViewModel.beginSlowZoom($0) },
                                        end: cameraViewModel.endSlowZoom(revision:),
                                        step: cameraViewModel.stepDisplayZoom,
                                        availableFocalRange: cameraViewModel.focalLengthRulerRange)
                                }
                            }
                        }
                    } else if showInlineManualControls {
                        // Default layout: zoom rail on the physical left, the
                        // manual-focus rail with its button stack on the
                        // physical right, revealed together by the master key.
                        inlineFrameRulers(in: bounds)
                    }
                }

                if showManualControls, legacyManualControlsEnabled, !isDevelopMode,
                   let top = controlBounds["top"], let bottom = controlBounds["bottom"] {
                    ManualControlsOverlay(viewport: geometry.size, toolbarBottom: top.maxY, controlsTop: bottom.minY,
                                          excluding: RecordingStatusOverlayGeometry.rect(
                                            viewport: geometry.size, toolbarBottom: top.maxY, controlsTop: bottom.minY,
                                            rotationDegrees: statusRotationDegrees),
                                          expanded: manualControlsExpanded,
                                          rotationDegrees: statusRotationDegrees) {
                        ManualControlsPanel(
                            cameraViewModel: cameraViewModel,
                            manualFocusPosition: $manualFocusPosition,
                            isManualFocus: manualFocusBinding,
                            expanded: $manualControlsExpanded,
                            landscape: abs(statusRotationDegrees) == 90,
                            zoomControlsEnabled: $zoomControlsEnabled,
                            onDismiss: {
                                cameraViewModel.endSlowZoom()
                                withAnimation(.easeInOut(duration: 0.2)) { showManualControls = false }
                            }
                        )
                    }
                    .transition(.opacity)
                }

                // A canvas sibling, not a child painted beyond the shooting bar:
                // visibility never resizes the preview and the whole button is hittable.
                // Photo and Develop keep the rescue hidden: neither has a scene the
                // daylight control can act on, so it must not take their space.
                if !isDevelopMode, !isPhotoMode, !daylightRescueSuppressedByHighRate,
                   shouldOfferDaylightRescue, let exposure = controlBounds["exposure"],
                   let rect = DaylightExposureRescueGeometry.buttonRect(
                    above: exposure, in: geometry.size, rotationDegrees: statusRotationDegrees,
                    excluding: daylightRescueExclusion(in: geometry)) {
                    // Tappable even while the 60 fps row is refused: the pull
                    // and aperture rows are independent of frame rate.
                    ExposureRescueButton(armed: cameraViewModel.sessionFrameRate == .daylight60,
                                         enabled: true,
                                         action: { showDaylightRescue = true })
                        .frame(width: 92, height: 44)
                        .rotationEffect(.degrees(statusRotationDegrees))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }

                // Preserved pinch behaviour: with Zoom Controls off the ruler
                // still appears only while a pinch is live, in its original
                // stationary slot above the shooting bar.
                if pinchIsActive, !zoomControlsEnabled, let slot = pinchRulerRect(in: geometry) {
                    FocalLengthRuler(millimeters: pinchFocalLength)
                        .frame(width: slot.width, height: slot.height)
                        .position(x: slot.midX, y: slot.midY)
                }

                if !showFramedPreview, let top = controlBounds["top"] {
                    RecordingTallyLight(isRecording: recordPresentation.showsLiveChrome)
                        .position(x: geometry.size.width - 24, y: top.maxY + 20)
                }

                debugControlsOverlay(in: geometry)
                    .disabled(isDevelopMode)
                    .opacity(isDevelopMode ? 0 : 1)
                    .accessibilityHidden(isDevelopMode)

                cameraNoticeOverlay(in: geometry)

                if !isDevelopMode, let message = cameraViewModel.cameraUnavailableMessage,
                   let bounds = boundedPreviewRect(in: geometry) {
                    // Rotate layout and hit targets together, not just the glyphs.
                    FrameRulerSlot(rect: bounds, rotationDegrees: statusRotationDegrees) {
                        cameraUnavailablePanel(message)
                            .frame(maxWidth: 360)
                    }
                }

                errorOverlays
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .coordinateSpace(name: "cameraCanvas")
            .onPreferenceChange(CameraControlBoundsPreference.self) { controlBounds = $0 }
        }
        // An in-camera overlay, not a sheet: the preview, toolbar and shooting bar
        // keep their exact geometry and the scene stays visible behind the dim.
        .overlay {
            if showDaylightRescue, !daylightRescueSuppressedByHighRate {
                let armed = cameraViewModel.sessionFrameRate == .daylight60
                let apertureStop = daylightRescueApertureStop
                DaylightExposureRescueOverlay(
                    armed: armed,
                    sixty: DaylightRescuePresentation.sixty(
                        armed: armed,
                        available: cameraViewModel.supportsDaylight60,
                        canChange: cameraViewModel.canChangeSessionFrameRate),
                    pull: DaylightRescuePresentation.pull(
                        stockSelected: selectedStock != nil,
                        currentStops: daylightRescueCurrentPullStops,
                        floor: PushPullStops.pullThree.rawValue,
                        busy: daylightRescueBusy),
                    aperture: DaylightRescuePresentation.aperture(
                        nextStop: apertureStop,
                        enabled: !daylightRescueBusy && cameraViewModel.canSelectAperture),
                    onSixty: { enabled in
                        cameraViewModel.setDaylight60Enabled(enabled)
                        dismissDaylightRescue()
                    },
                    onPull: {
                        // The stock's own persisted preference is the single owner:
                        // choosing the rescue pull turns auto off for this stock
                        // exactly as the stock sheet does, and the render resolves it
                        // through `lastPushPull(...).resolved(...)`. The destination is
                        // recomputed from the same policy the row displayed, so the
                        // written rung is the one the operator read. The busy gate is
                        // re-checked here, because the card can be tapped a frame
                        // after a take starts and the row's own gate is only a render.
                        guard !daylightRescueBusy,
                              let stock = selectedStock,
                              let current = daylightRescueCurrentPullStops,
                              let next = DaylightRescuePullPolicy.nextStops(
                                after: current, floor: PushPullStops.pullThree.rawValue) else { return }
                        library.setPushPull(PushPullPreference(isAutomatic: false,
                                                               manualStops: PushPullStops.nearest(to: next)),
                                            for: stock.stockId)
                        dismissDaylightRescue()
                    },
                    onAperture: {
                        // `setLensAperture` takes an optional where nil means Auto,
                        // so a vanished destination (lens changed while the card was
                        // up) must not be forwarded as "go back to Auto". The busy
                        // gate is re-checked at submission, not just at render.
                        guard !daylightRescueBusy, let apertureStop else { return }
                        cameraViewModel.setLensAperture(apertureStop)
                        dismissDaylightRescue()
                    },
                    onCancel: dismissDaylightRescue
                )
            }
        }
        .sensoryFeedback(.selection, trigger: lensSelectionFeedbackTrigger)
        .sheet(item: $stockEntry) { entry in stockSheet(entry: entry) }
        .sheet(isPresented: $showQueueSheet) { queueSheet }
        .sheet(isPresented: $showSettings, onDismiss: {
            openPricing = false
            cameraViewModel.applyCaptureFormatPreference()
            reconcileStockVisibility()
        }) {
            PurchaseView(viewModel: purchaseViewModel, showFramedPreview: $showFramedPreview,
                         manualFocusEnabled: manualFocusBinding,
                         zoomControlsEnabled: zoomControlsSetting,
                         legacyManualControlsEnabled: legacyManualControlsSetting,
                         cameraControlSupported: cameraViewModel.supportsCameraControl,
                         availableCaptureFormats: cameraViewModel.availableCaptureFormats,
                         stockLibrary: library,
                         openPricing: openPricing,
                         canChangeCameraUIStyle: {
                             CameraUIStyle.canChange(captureBusy: captureBusy,
                                                     photoCaptureBusy: cameraViewModel.isPhotoCaptureBusy)
                         })
        }
        .onChange(of: cameraViewModel.lastRecordedURL) { _, newURL in
            guard let url = newURL else { return }
            currentSourceURL = url

            // Auto-render: skip stock sheet if already selected
            if let stock = selectedStock {
                enqueueRender(sourceURL: url, stock: stock)
            } else {
                // Durably queue the take before the sheet is shown, so leaving the
                // sheet (Done/swipe), a second take, or a relaunch cannot strand it.
                awaitingStockJobId = renderQueueViewModel.enqueueAwaitingStock(
                    sourceURL: url, capturePolicy: cameraViewModel.capturePolicy(for: url))
                // A take with no stock yet needs the full sheet: the compact
                // picker never made the choice for the operator.
                stockEntry = CameraStockEntry.resolved(.full, style: cameraUIStyle)
            }
        }
        .onChange(of: cameraViewModel.retainedOriginal) { _, newValue in
            // A take that failed validation is never rendered. It is durably
            // queued original-only, and the handoff is only cleared once that
            // entry is recorded — otherwise a failed Photos save or a relaunch
            // would lose the take.
            guard let newValue else { return }
            if renderQueueViewModel.enqueueOriginalOnly(sourceURL: newValue.url, reason: newValue.reason) {
                cameraViewModel.clearRetainedOriginal()
            }
        }
        .onChange(of: cameraViewModel.recordingFailureToken) { _, token in
            guard token > 0 else { return }
            failureDetail = cameraViewModel.recordingFailureDetail
            flashRecordingFailure()
        }
        .onAppear {
            if !hasAppliedBelowPreviewLensPlacement {
                // Adopt the requested placement once on existing installs, while
                // retaining the Settings choice for subsequent user changes.
                lensControlPositionRaw = CameraLensControlPosition.aboveShutter.rawValue
                hasAppliedBelowPreviewLensPlacement = true
            }
            cameraViewModel.onPhotoCaptured = { source, stock, gauge, seed, crop in
                renderQueueViewModel.enqueuePhoto(sourceURL: source, stockId: stock,
                    iso: cameraViewModel.photoExposureSnapshot?.iso ?? cameraViewModel.liveISO,
                    gauge: gauge, cropZoom: crop, seed: seed)
            }
            availableLenses = cameraViewModel.session.availableLenses
            if !availableLenses.contains(selectedLens) {
                selectedLens = availableLenses.first ?? .wide
            }
            if let selectedStock {
                cameraViewModel.developmentPhotoStockID = selectedStock.stockId
                applyStockWhiteBalance(selectedStock)
            }
            stockSelectorHint.update(stockHintInputs)
        }
        .onChange(of: selectedStock) { _, newStock in
            // A new reference moves what the estimate is compared with.
            stockSelectorHint.resetMismatch()
            if let stock = newStock {
                cameraViewModel.developmentPhotoStockID = stock.stockId
                applyStockWhiteBalance(stock)
            }
        }
        .onChange(of: stockHintInputs) { _, inputs in
            stockSelectorHint.update(inputs)
        }
        .onChange(of: showStockSheet) { _, shown in
            // Opening the selector once skips the discovery cue for the launch.
            if shown { stockSelectorOpenedThisLaunch = true }
        }
        .onChange(of: showManualControls) { _, shown in
            if !shown { cameraViewModel.endSlowZoom() }
        }
        .onChange(of: manualFocusPosition) { _, value in
            // The single hardware write for a focus change: the panel track and
            // the in-frame ruler both mutate `manualFocusPosition`, and only a
            // live manual focus reaches the lens.
            guard isManualFocus else { return }
            cameraViewModel.session.setManualFocusPosition(Float(value))
        }
        .onChange(of: zoomControlsEnabled) { _, enabled in
            // Turning the overlay off cancels any live ramp it started.
            if !enabled { cameraViewModel.endSlowZoom() }
        }
        .onChange(of: captureBusy) { _, busy in
            // A take or a frame-rate/lens transition owns the device: stop the
            // arrows' ramp rather than let it race the reconfigure.
            if busy { cameraViewModel.endSlowZoom() }
        }
        .onChange(of: cameraViewModel.canChangeShootingMode) { _, allowed in
            if allowed { reconcileStockVisibility() }
        }
        .onChange(of: showsAdvisoryTips) { _, enabled in
            // Turning advisory tips off clears whatever cue is on screen and any
            // half-accrued sustained condition. It never resets the persisted
            // launch tracker, so the cue can appear again once tips are back on.
            if !enabled { showDaylightRescue = false }
            stockSelectorHint.update(stockHintInputs)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reconcileStockVisibility() }
            if phase != .active {
                focusReadGeneration &+= 1
                showDaylightRescue = false
                cameraViewModel.endSlowZoom()
            }
        }
        .onChange(of: showSettings || showQueueSheet || showStockSheet || showDaylightRescue) { _, shown in
            if shown { cameraViewModel.endSlowZoom() }
        }
        .onChange(of: renderQueueViewModel.isRenderPausedForAccess) { _, paused in
            // A capture held for access is explained once, in the camera's own
            // notice, and then only flagged: the take is safe and the next one
            // still captures.
            guard paused else { return }
            cameraViewModel.showNotice(
                "Film rendering is paused. Your capture is kept and will develop once rendering is available.",
                severity: .warning, kind: .accessRequired)
        }
        .onChange(of: renderQueueViewModel.rendererErrorMessage) { _, message in
            // Every render warning goes through the camera notice; only a
            // blocked queue keeps its own banner (see `errorOverlays`).
            guard let message, !renderQueueViewModel.isPersistenceBlocked else { return }
            cameraViewModel.showNotice(message, severity: .error, kind: .renderFailed)
        }
        .onChange(of: cameraViewModel.errorMessage) { _, message in
            // Startup failure has a standing panel in the viewfinder instead.
            guard let message, message != cameraViewModel.cameraUnavailableMessage else { return }
            cameraViewModel.showNotice(
                message, severity: .error,
                kind: message.contains("space") ? .storage : .operationFailed)
        }
        .onChange(of: cameraViewModel.activeLens) { _, lens in
            // A lens change invalidates any sustained estimate and any ramp.
            cameraViewModel.endSlowZoom()
            stockSelectorHint.resetMismatch()
            selectedLens = lens
            focusReadGeneration &+= 1
            let focusRequest = focusReadGeneration
            cameraViewModel.session.readManualFocusSnapshot { snapshot in
                guard focusRequest == focusReadGeneration else { return }
                if !snapshot.isSupported {
                    isManualFocus = false
                } else if isManualFocus, let position = snapshot.lensPosition {
                    manualFocusPosition = Double(position)
                }
            }
        }
    }

#if DEBUG
    /// Shipping screen plus the debug single-frame sheet, presented only when the
    /// DEBUG button captures a frame.
    private var debugEnabledBody: some View {
        shippingBody.sheet(item: $debugFrameViewModel, onDismiss: firePendingDebugTest) { viewModel in
            DebugFrameSheet(
                viewModel: viewModel,
                onPreviewStockOutline: { pendingDebugTest = .stockOutline },
                onPreviewFault: { pendingDebugTest = .fault },
                hintDiagnostics: debugHintDiagnostics)
        }
    }

    /// Fire the requested one-shot preview only after the sheet has fully
    /// dismissed, so the whole-well outline is never painted behind the sheet.
    private func firePendingDebugTest() {
        guard let test = pendingDebugTest else { return }
        pendingDebugTest = nil
        guard scenePhase == .active else { return }
        switch test {
        case .stockOutline:
            stockSelectorHint.update(stockHintInputs)
            stockSelectorHint.beginDebugPreview()
        case .fault:
            showDebugFault()
        }
    }

    private func showDebugFault() {
        guard recordPresentation == .idle else { return }
        failureDetail = "Debug preview — no recording was attempted."
        flashRecordingFailure()
    }

    /// Frozen hint snapshot for the debug sheet, captured live at the same moment
    /// the sheet opens. It never mutates the hint's rules, launch count, white
    /// balance, exposure or selected stock.
    private func stockHintDiagnosticsSnapshot() -> StockSelectorHintDiagnostics {
        stockSelectorHint.debugDiagnostics(
            estimatedKelvin: cameraViewModel.neutralSceneKelvin,
            estimateCapturedAt: cameraViewModel.neutralSceneCapturedAt,
            referenceKelvin: selectedStock?.colorTemperature)
    }

    /// Capture one frame from the live camera and open the debug sheet on it.
    private func openDebugFrame() {
        guard let stock = selectedStock else {
            cameraViewModel.errorMessage = "Select a film stock before opening the debug frame."
            return
        }
        let gauge = library.lastGauge(for: stock.stockId) ?? .neutral
        let debugConfig = stock.overridingGauge(gauge)
        cameraViewModel.captureDebugFrame { buffer in
            guard let buffer else {
                cameraViewModel.errorMessage = "Debug frame capture failed — is the camera running?"
                return
            }
            debugHintDiagnostics = stockHintDiagnosticsSnapshot()
            debugFrameViewModel = DebugFrameViewModel(frame: buffer, config: debugConfig,
                                                      stocks: library.videoStocks())
        }
    }
#endif

    // MARK: - Helpers

    /// Settings may change picker availability, never an in-flight capture or queued job.
    private func reconcileStockVisibility() {
        guard !showSettings, scenePhase == .active, cameraViewModel.canChangeShootingMode,
              !captureBusy, !cameraViewModel.isPhotoCaptureBusy,
              let current = selectedStock, !library.isStockVisible(current.stockId),
              let fallback = library.preferredVisibleStock(for: current.stockId) else { return }
        selectedStock = fallback.overridingISO(library.lastISO(for: fallback.stockId))
        currentISO = library.lastISO(for: fallback.stockId)
        library.setSelectedStock(fallback.stockId)
        restoreDevelopControls()
    }

    private func enqueueRender(sourceURL: URL, stock: FilmStockConfig) {
        renderQueueViewModel.enqueue(
            sourceURL: sourceURL,
            stockId: stock.stockId,
            iso: currentISO,
            gauge: library.lastGauge(for: stock.stockId),
            // This path renders straight off the camera without passing through
            // the stock sheet, so it has to resolve the push/pull itself. It used
            // to omit the argument entirely, which defaulted every clip to
            // neutral and made push/pull look broken on video while photos — which
            // do pass a resolved value — worked.
            pushPull: library.lastPushPull(for: stock.stockId)
                .resolved(meteredOffsetEV: cameraViewModel.hasExposureMeter
                    ? cameraViewModel.liveExposureTargetOffset : nil),
            capturePolicy: cameraViewModel.capturePolicy(for: sourceURL)
        )
    }

    /// The push/pull this take will be developed with, shown on the exposure
    /// column. Resolved exactly the way the stock sheet and the direct-render path
    /// resolve it: the stock's remembered choice, with an automatic rule read off
    /// the live meter.
    private var shootingPushPull: PushPullExposure? {
        guard let stock = selectedStock else { return nil }
        return library.lastPushPull(for: stock.stockId)
            .resolved(meteredOffsetEV: cameraViewModel.hasExposureMeter
                ? cameraViewModel.liveExposureTargetOffset : nil)
    }

    /// Lock the camera's white balance to the selected stock's color
    /// temperature (daylight 5600K / tungsten 3200K) so the Apple Log → LUT
    /// transform sees a consistent per-stock white point.
    private func applyStockWhiteBalance(_ stock: FilmStockConfig) {
        cameraViewModel.session.setWhiteBalance(temperatureKelvin: stock.colorTemperature)
    }

    // MARK: - Camera Layer

    private func controlMeasurement(_ name: String) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: CameraControlBoundsPreference.self,
                                   value: [name: geometry.frame(in: .named("cameraCanvas"))])
        }
    }

    /// The stored delivery framing, resolved so an absent or unreadable value
    /// behaves exactly as 16:9.
    private var deliveryFraming: DeliveryFraming {
        DeliveryFraming.resolved(deliveryFramingRaw)
    }

    /// True while the session is recording the native 4:3 open-gate readout.
    /// Clamped to the hardware: a default of open gate on a phone without the
    /// format records UHD, and the guide must agree with the session.
    private var isOpenGateCapture: Bool {
        CaptureFormat.resolvedForDevice(
            UserDefaults.standard.string(forKey: CaptureFormat.preferenceKey),
            openGateSupported: CaptureFormatAvailability.supports(.openGate2K)).isOpenGate
    }

    private func previewRect(in geometry: GeometryProxy) -> CGRect {
        if showFramedPreview {
            // Keep the camera alive but hidden until both control bounds exist;
            // a persisted framed launch must not flash behind the controls.
            guard let top = controlBounds["top"], let bottom = controlBounds["bottom"] else {
                return .zero
            }
            return FramedPreviewLayout.previewRect(
                in: CGRect(origin: .zero, size: geometry.size),
                topControlsBottom: CameraTopPanelGeometry.framingBottom(toolbarBottom: top.maxY,
                                                                         rotationDegrees: statusRotationDegrees),
                bottomControlsTop: bottom.minY
            )
        }
        // Match the immersive preview's old ignored-safe-area extent without
        // letting an ignoresSafeArea modifier enlarge the framed preview too.
        let insets = geometry.safeAreaInsets
        return CGRect(x: -insets.leading, y: -insets.top,
                      width: geometry.size.width + insets.leading + insets.trailing,
                      height: geometry.size.height + insets.top + insets.bottom)
    }

    // MARK: - Manual Focus & Zoom Rulers

    /// Whether the legacy manual-controls pop-up panel may be mounted. The flag
    /// is debug-only: a Release build resolves it false even if a device still
    /// carries the preference from a debug install.
    private var legacyManualControlsEnabled: Bool {
        // Photo uses the current manual surface so its Shutter Control toggle
        // remains reachable even when the legacy Video fallback was selected.
        if isPhotoMode { return false }
        #if DEBUG
        return CameraManualControlsFeatureFlags.resolvedLegacyManualControls(
            stored: legacyManualControlsStored, isDebugBuild: true)
        #else
        return false
        #endif
    }

    /// Whether the Photo shutter rail is mounted.
    ///
    /// The rail is not only a manual-panel control: pinning the ISO pins the
    /// shutter with it (the film standard, 1/48s), and the shutter is then the
    /// operator's only exposure control — so it sticks on its own even when the
    /// manual panel is collapsed. The other manual controls keep their own
    /// toggles.
    private var showsPhotoShutterRail: Bool {
        guard isPhotoMode else { return false }
        if showInlineManualControls { return true }
        return cameraViewModel.photoExposureSnapshot?.isoLocked == true
    }

    /// The toolbar's manual key reads as active while either presentation is
    /// showing: the legacy pop-up under the debug flag, otherwise the in-frame
    /// master block.
    private var manualControlsActive: Bool {
        legacyManualControlsEnabled ? showManualControls : showInlineManualControls
    }

    /// The Settings Zoom Controls row. In the default presentation it drives the
    /// same visible state as the toolbar key — enabling it reveals the whole
    /// in-frame block and disabling it hides the block — while under the debug
    /// flag it keeps its committed, independent switch.
    private var zoomControlsSetting: Binding<Bool> {
        Binding(
            get: { legacyManualControlsEnabled ? zoomControlsEnabled : showInlineManualControls },
            set: { newValue in
                if legacyManualControlsEnabled {
                    zoomControlsEnabled = newValue
                } else {
                    setInlineManualControlsShown(newValue)
                }
            }
        )
    }

    /// The debug-only Settings switch that reopens the legacy panel. It writes
    /// the user-owned flag the resolver reads; Release builds see a constant.
    private var legacyManualControlsSetting: Binding<Bool> {
        #if DEBUG
        $legacyManualControlsStored
        #else
        .constant(false)
        #endif
    }

    /// Show or hide the in-frame master controls. Turning them on also lights
    /// the Settings Zoom Controls switch so the discovery row never disagrees
    /// with the screen; turning them off stops a live zoom ramp but leaves the
    /// hardware manual focus, aperture, stabilization and the session focus
    /// stops exactly as they were chosen.
    private func setInlineManualControlsShown(_ shown: Bool) {
        guard shown != showInlineManualControls else { return }
        showInlineManualControls = shown
        zoomControlsEnabled = shown
        if !shown { cameraViewModel.endSlowZoom() }
    }

    /// The aperture the in-frame control prints: the operator's choice when there
    /// is one, otherwise the measured iris. Video's choice never reaches the idle
    /// device, so printing the hardware value alone made a working control look
    /// dead — the take did shoot at the chosen stop.
    private var apertureReadout: String {
        CameraAperturePolicy.displayAperture(selected: cameraViewModel.selectedLensAperture,
                                             measured: cameraViewModel.liveAperture)
            .map { String(format: "f/%.1f", $0) } ?? "N/A"
    }

    /// Aperture can change only on a variable-aperture lens and only while the
    /// active format is settled, matching the view model's own guard.
    private var canChangeAperture: Bool {
        cameraViewModel.canSelectAperture && !cameraViewModel.isChangingFrameRate
    }

    /// The default in-frame block: the zoom rail on the physical left with the
    /// actual frame-rate key docked beneath it, and the manual-focus rail with
    /// the inline button stack on the physical right.
    ///
    /// Both rails draw at 80% of their 44pt slot, inset flush to the preview
    /// edge, while the slot keeps the full 44pt tap footprint. Each slot owns a
    /// single outer rotation, so the docked key keeps its place at the physical
    /// bottom of the left column in both landscape holds without any extra
    /// geometry. The right stack keeps its three 44pt controls reserved even in
    /// autofocus, where the rail renders grey and disabled instead of forcing
    /// the lens into manual focus.
    @ViewBuilder
    private func inlineFrameRulers(in bounds: CGRect) -> some View {
        let zoomRect = FrameRulerPlacementGeometry.rect(
            inFrame: bounds, edge: .left,
            thickness: FrameRulerPlacementGeometry.zoomThickness,
            orientationDegrees: statusRotationDegrees)
        if !zoomRect.isNull {
            let slotRun = authoredRulerRun(zoomRect)
            let docksRateKey = InlineFrameRateKeyPlacement.docksKey(
                isVideoMode: !isPhotoMode && !isDevelopMode, slotRun: slotRun)
            FrameRulerSlot(rect: zoomRect, rotationDegrees: statusRotationDegrees) {
                VStack(spacing: InlineFrameRateKeyPlacement.spacing) {
                    FrameZoomRuler(
                        millimeters: pinchIsActive ? pinchFocalLength
                                                   : cameraViewModel.currentFocalLengthMM,
                        enabled: canUseZoomControls,
                        revision: cameraViewModel.zoomSnapshot?.cameraRevision ?? 0,
                        begin: { cameraViewModel.beginSlowZoom($0) },
                        end: cameraViewModel.endSlowZoom(revision:),
                        step: cameraViewModel.stepDisplayZoom,
                        availableFocalRange: cameraViewModel.focalLengthRulerRange,
                        visualWidth: FrameRulerPlacementGeometry.rulerVisualThickness)
                        .frame(height: InlineFrameRateKeyPlacement.railHeight(
                            slotRun: slotRun, docksKey: docksRateKey))
                    if docksRateKey {
                        // The existing key, moved not rebuilt: one selector, one
                        // write path, docked at the bottom of the zoom column.
                        CameraFrameRateControl(availableFPS: availableInlineFrameRates,
                                               currentFPS: cameraViewModel.sessionFrameRate.rawValue,
                                               canChange: cameraViewModel.canChangeSessionFrameRate,
                                               highFrameRateEnabled: cameraViewModel.isHighFrameRateEnabled,
                                               select: selectInlineFrameRate)
                            .frame(height: InlineFrameRateKeyPlacement.keyHeight)
                    }
                }
                .frame(width: FrameRulerPlacementGeometry.zoomThickness)
            }
        }
        let focusRect = FrameRulerPlacementGeometry.rect(
            inFrame: bounds, edge: .right,
            thickness: FrameRulerPlacementGeometry.focusThickness,
            orientationDegrees: statusRotationDegrees)
        if !focusRect.isNull {
            FrameRulerSlot(rect: focusRect, rotationDegrees: statusRotationDegrees) {
                VStack(spacing: 4) {
                    ManualFocusRuler(lensPosition: $manualFocusPosition,
                                     enabled: canUseManualFocusRuler && isManualFocus,
                                     stops: $focusStops,
                                     visualWidth: FrameRulerPlacementGeometry.rulerVisualThickness)
                        .frame(maxHeight: .infinity)
                    InlineManualControls(
                        manualFocus: manualFocusBinding,
                        apertureReadout: apertureReadout,
                        apertureStops: cameraViewModel.apertureStops,
                        selectedAperture: cameraViewModel.selectedLensAperture,
                        canChangeAperture: canChangeAperture,
                        setAperture: { cameraViewModel.setLensAperture($0) },
                        stabilization: cameraViewModel.recordingStabilization,
                        canChangeStabilization: cameraViewModel.canSetRecordingStabilization,
                        selectStabilization: { cameraViewModel.setRecordingStabilization($0) })
                        // The right stack is the three manual keys at their 44pt
                        // face in both modes; the frame-rate key is not here.
                        .frame(width: 44, height: InlineManualControlPresentation.stackHeight)
                        .background(controlMeasurement("inlineManual"))
                }
            }
        }
    }

    /// The run a ruler slot offers along its rail, read in the upright authoring
    /// axis. A ±90° hold swaps the slot's canvas width and height, so the column's
    /// usable length comes from the edge that is vertical on screen. The test is
    /// the same `abs == 90` `FrameRulerSlot` applies to its own rotation.
    private func authoredRulerRun(_ rect: CGRect) -> CGFloat {
        abs(statusRotationDegrees) == 90 ? rect.width : rect.height
    }

    /// The rates the session reports, as plain numbers for the in-frame key.
    /// Nothing is inferred here: a rate the engine does not list stays disabled.
    private var availableInlineFrameRates: [Int] {
        cameraViewModel.availableSessionFrameRates.map(\.rawValue)
    }

    /// One write path: the frame-rate key only offers rates the session listed,
    /// and the view model's own setter re-checks the recording/transition lock.
    private func selectInlineFrameRate(_ fps: Int) {
        guard let mode = CameraFrameRate.from(fps: fps) else { return }
        cameraViewModel.setSessionFrameRate(mode)
    }

    /// A manual 120 is not the daylight rescue's 60 fps mode: the too-bright
    /// rescue must never offer a 60 fps return flow that would silently replace
    /// the rate the operator chose, so it stays out of the way entirely.
    private var daylightRescueSuppressedByHighRate: Bool {
        cameraViewModel.sessionFrameRate == .high120
    }

    /// Reserve the visible manual surface, not the full camera canvas, so the
    /// contextual rescue button can stay clear without resizing either surface.
    private func daylightRescueExclusion(in geometry: GeometryProxy) -> CGRect? {
        let reserved = [exposureMeterRect(in: geometry), lensRowRect(in: geometry),
                        pinchIsActive && !zoomControlsEnabled ? pinchRulerRect(in: geometry) : nil]
            .compactMap { $0 }.reduce(CGRect.null) { $0.union($1) }
        let manual = manualControlsExclusion(in: geometry)
        let combined = manual.map { reserved.union($0) } ?? reserved
        return combined.isNull ? nil : combined
    }

    private func manualControlsExclusion(in geometry: GeometryProxy) -> CGRect? {
        if legacyManualControlsEnabled {
            guard showManualControls,
                  let top = controlBounds["top"], let bottom = controlBounds["bottom"] else { return nil }
            return ManualControlsOverlayGeometry.rect(
                viewport: geometry.size, toolbarBottom: top.maxY, controlsTop: bottom.minY,
                excluding: RecordingStatusOverlayGeometry.rect(
                    viewport: geometry.size, toolbarBottom: top.maxY, controlsTop: bottom.minY,
                    rotationDegrees: statusRotationDegrees),
                expanded: manualControlsExpanded, rotationDegrees: statusRotationDegrees)
        }
        guard showInlineManualControls else { return nil }
        return controlBounds["inlineManual"]
    }

    /// The panel's AF/MF key and the Settings switch share one state, and every
    /// change runs through the same flow so the hardware lock and the readback
    /// can never disagree.
    private var manualFocusBinding: Binding<Bool> {
        Binding(get: { isManualFocus }, set: { setManualFocusEnabled($0) })
    }

    /// Enable or disable manual focus. Enabling first reads the lens's current
    /// position on the session queue and only locks it when the device supports
    /// custom lens positions; the lens never jumps to a stored default. An
    /// unsupported lens stays on autofocus, honestly reported.
    private func setManualFocusEnabled(_ enabled: Bool) {
        focusReadGeneration &+= 1
        guard enabled != isManualFocus else { return }
        guard enabled else {
            isManualFocus = false
            cameraViewModel.session.resetAutoFocus()
            return
        }
        // Enabling manual focus is also a discovery path for the in-frame
        // block: reveal the master so the newly locked focus has a rail. It
        // never forces aperture or stabilization on.
        if !legacyManualControlsEnabled { setInlineManualControlsShown(true) }
        guard scenePhase == .active, !cameraViewModel.isSwitchingCameraLens else { return }
        let request = focusReadGeneration
        cameraViewModel.session.readManualFocusSnapshot(includeCurrentPosition: true) { snapshot in
            guard request == focusReadGeneration, scenePhase == .active,
                  !cameraViewModel.isSwitchingCameraLens else { return }
            guard snapshot.isSupported, let position = snapshot.lensPosition else { return }
            // Set the position before the flag: the position observer only
            // writes while manual focus is on, so the explicit lock below is
            // the single hardware write for this enable.
            manualFocusPosition = Double(position)
            isManualFocus = true
            cameraViewModel.session.setManualFocusPosition(position, expectedRevision: snapshot.cameraRevision)
        }
    }

    private var captureBusy: Bool {
        cameraViewModel.isStartingRecording || cameraViewModel.isRecording
            || cameraViewModel.isStoppingRecording || cameraViewModel.isChangingFrameRate
            || cameraViewModel.isSwitchingCameraLens
    }

    private var canUseManualFocusRuler: Bool {
        scenePhase == .active
    }

    /// Controlled zoom arrows remain usable during recording. Lifecycle,
    /// transitions, unavailable snapshots and covering sheets still block them;
    /// pinch zoom retains the stricter captureBusy gate.
    private var canUseZoomControls: Bool {
        scenePhase == .active && !cameraViewModel.isPhotoCaptureBusy && !cameraViewModel.isStartingRecording
            && !cameraViewModel.isStoppingRecording && !cameraViewModel.isChangingFrameRate
            && !cameraViewModel.isSwitchingCameraLens && cameraViewModel.zoomSnapshot != nil
            && !showSettings && !showQueueSheet && !showStockSheet && !showDaylightRescue
    }

    /// The bounded region a ruler may occupy: the live preview rectangle clipped
    /// to the space between the toolbar and the shooting bar. Pure geometry
    /// from the measured control bounds, never the ruler's own size, so a ruler
    /// cannot feed back into the preview frame.
    private func frameRulerBounds(in geometry: GeometryProxy) -> CGRect? {
        guard !isDevelopMode else { return nil }
        return boundedPreviewRect(in: geometry)
    }

    private func lensRowRect(in geometry: GeometryProxy) -> CGRect? {
        guard !isDevelopMode, lensControlPosition == .aboveShutter,
              let bottom = controlBounds["bottom"] else { return nil }
        return CameraMinimalLayout.lensRow(in: bottom, canvasWidth: geometry.size.width,
                                          lensCount: availableLenses.count, style: cameraUIStyle,
                                          previewBottom: showFramedPreview ? previewRect(in: geometry).maxY : nil)
    }

    private func exposureMeterRect(in geometry: GeometryProxy) -> CGRect? {
        guard !isDevelopMode,
              let preview = frameRulerBounds(in: geometry) else { return nil }
        return CameraMinimalLayout.exposureMeter(in: preview, above: lensRowRect(in: geometry))
    }

    private func pinchRulerRect(in geometry: GeometryProxy) -> CGRect? {
        guard let preview = frameRulerBounds(in: geometry) else { return nil }
        return CameraMinimalLayout.pinchRuler(in: preview,
            avoiding: [exposureMeterRect(in: geometry), lensRowRect(in: geometry)].compactMap { $0 })
    }

    /// Shared content area clear of the toolbar and shooting controls. Develop's
    /// import buttons must not inherit the immersive camera's full-bleed extent.
    private func boundedPreviewRect(in geometry: GeometryProxy) -> CGRect? {
        guard let top = controlBounds["top"], let bottom = controlBounds["bottom"] else { return nil }
        let preview = previewRect(in: geometry)
        guard preview.width > 0, preview.height > 0 else { return nil }
        let safe = CGRect(x: 0, y: top.maxY, width: geometry.size.width,
                          height: max(0, bottom.minY - top.maxY))
        let bounds = preview.intersection(safe)
        return bounds.isNull || bounds.isEmpty ? nil : bounds
    }

    private func cameraLayer(in rect: CGRect) -> some View {
        // One structural identity in both modes: no camera lifecycle transition.
        CameraView(viewModel: cameraViewModel,
                   videoGravity: .resizeAspectFill,
                   selectedStockLUTName: isPhotoMode ? nil : selectedStock?.lutName,
                   previewEnabled: !isDevelopMode,
                   developmentPhotoPreview: isPhotoMode)
            .frame(width: rect.width, height: rect.height)
            .clipShape(RoundedRectangle(cornerRadius: showFramedPreview ? 16 : 0))
            .overlay {
                // Framing guide for a cropped delivery. It is a non-interactive
                // overlay drawn inside the existing preview rect: it never
                // resizes, moves or re-clips the surface, so the framed-preview
                // layout and the tap-to-focus point mapping keep the same rect
                // they had without it. Photo delivery is a still, not a crop of
                // the recording, so the guide is Video/Develop only.
                // Open gate already records 4:3, so there is no crop to guide:
                // a scrim here would dim pixels the render never discards.
                if !isPhotoMode, deliveryFraming == .fourThree, !isOpenGateCapture {
                    GeometryReader { geometry in
                        DeliveryFramingScrim(
                            cropRect: DeliveryFramingGuide.deliveredRect(
                                in: CGRect(origin: .zero, size: geometry.size),
                                framing: .fourThree)
                        )
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .overlay {
                if showFramedPreview {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(.white.opacity(0.25), lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if showFramedPreview {
                    RecordingTallyLight(isRecording: recordPresentation.showsLiveChrome)
                        .padding(12)
                }
            }
            .contentShape(Rectangle())
            .modifier(FocalPinchZoom(camera: cameraViewModel, isActive: $pinchIsActive, millimeters: $pinchFocalLength))
            .position(x: rect.midX, y: rect.midY)
    }

    // MARK: - Top Bar

    /// Active stock lives in the control bar's selector row; the top toolbar
    /// owns app settings, manual controls and the active lens menu.
    private var topBar: some View {
        CameraTopPanel(statusInToolbar: abs(statusRotationDegrees) != 90) {
            settingsButton
        } manual: {
            manualButton
        } flash: {
            LampControl(photoMode: cameraMode.selected == .photo,
                        appliedShutterSeconds: cameraViewModel.photoExposureSnapshot?.durationSeconds ?? 0)
        } lens: {
            // The lens keeps the rightmost first-row slot except while a take is
            // live: the timer then owns that row in portrait — but centered on
            // the toolbar, not right-aligned into the lens slot — and in
            // landscape the slot stays hidden while the timer floats on the
            // physical edge. Either way the toolbar height never changes.
            lensMenu
                .opacity(lensControlPosition == .topRight ? 1 : 0)
                .accessibilityHidden(lensControlPosition != .topRight)
                .disabled(lensControlPosition != .topRight)
                .opacity(recordPresentation.showsLiveChrome ? 0 : 1)
                .allowsHitTesting(!recordPresentation.showsLiveChrome)
                .accessibilityHidden(recordPresentation.showsLiveChrome)
        } status: {
            recordingStatus
        } diagnostics: {
            // The DEBUG/FAULT rail does not belong to the measured top bar: its
            // height used to reserve toolbar space and shrink the framed preview.
            // It renders in a non-sizing sibling overlay instead (see
            // `debugControlsOverlay`), while this fifth slot stays concrete.
            EmptyView()
        }
    }

    /// The notice flag sits below the toolbar and to the right of the DEBUG/FAULT
    /// rail: out of the way of the viewfinder, reachable with the thumb, and
    /// never part of the top bar's measured height.
    @ViewBuilder private func cameraNoticeOverlay(in geometry: GeometryProxy) -> some View {
        if let notice = cameraViewModel.notice, let top = controlBounds["top"] {
            CameraNoticeFlag(notice: notice,
                             isExpanded: $noticeExpanded,
                             onDismiss: { cameraViewModel.dismissNotice() })
                .frame(width: 280, alignment: .leading)
                .padding(.leading, 68)
                .padding(.top, top.maxY + 8)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .onAppear { noticeExpanded = notice.emphasis == .prominent }
                .onChange(of: notice.id) { _, _ in
                    noticeExpanded = notice.emphasis == .prominent
                }
                .transition(.opacity)
        }
    }

    /// DEBUG/FAULT render in a non-sizing sibling overlay on the full camera
    /// canvas, outside the measured top bar. They keep their real round 44pt
    /// buttons and their actions, so they stay tappable, yet they never reserve
    /// a toolbar height or shrink the framed preview. The rail sits at its
    /// historic spot: just below the stationary key row, inset 16pt from the
    /// leading edge of the canvas.
    @ViewBuilder private func debugControlsOverlay(in geometry: GeometryProxy) -> some View {
        if let top = controlBounds["top"] {
            VStack(alignment: .leading, spacing: 4) { diagnosticButtons }
                .background(controlMeasurement("diagnostic"))
                .padding(.leading, 16)
                .padding(.top, top.maxY)
                .frame(width: geometry.size.width, height: geometry.size.height,
                       alignment: .topLeading)
        }
    }

    private func openSettings() {
        // Both Camera and Develop use the same Settings sheet.
        guard !captureBusy, !cameraViewModel.isPhotoCaptureBusy else { return }
        showSettings = true
    }

    private var settingsButton: some View {
        Button(action: openSettings) {
            Image(systemName: "gearshape.fill")
                .font(NitrateTypography.font(.title3))
                .foregroundStyle(.white)
                .cameraUpright()
                .frame(width: 44, height: 44)
        }
        .buttonStyle(CameraRoundButtonStyle())
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("camera.settings")
    }

    private var manualButton: some View {
        Button {
            if legacyManualControlsEnabled {
                // Legacy debug path: the manual key reopens the old pop-up.
                withAnimation(.easeInOut(duration: 0.2)) { showManualControls.toggle() }
            } else {
                // Default path: the manual key toggles every in-frame control
                // — both rulers and the inline button stack — together.
                withAnimation(.easeInOut(duration: 0.2)) {
                    setInlineManualControlsShown(!showInlineManualControls)
                }
            }
        } label: {
            Image(systemName: "slider.vertical.3")
                .font(NitrateTypography.font(.title3))
                .foregroundStyle(manualControlsActive ? .black : .white)
                .cameraUpright()
                .frame(width: 44, height: 44)
        }
        .buttonStyle(CameraRoundButtonStyle(faceColor: manualControlsActive ? controlAccent : nil))
        .accessibilityLabel("Manual controls")
        .accessibilityValue(manualControlsActive ? "Expanded" : "Collapsed")

    }

    @ViewBuilder private var diagnosticButtons: some View {
#if DEBUG
        // Debug single-frame tuning (grain / halation / glow). Debug
        // builds only; opens a sheet over a frozen live frame.
        if showsDebugButton {
            Button {
                openDebugFrame()
            } label: {
                Text("DEBUG")
                    .font(NitrateTypography.font(size: 10))
                    .foregroundStyle(.black)
                    .fixedSize()
                    .cameraUpright()
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(CameraRoundButtonStyle(faceColor: .yellow))
        }

        // Preview the "recording never started" treatment without provoking a
        // real failure. It lives here rather than inside the debug sheet
        // because the overlay renders on the camera screen, which a presented
        // sheet would cover.
        if showsFaultButton {
            Button {
                showDebugFault()
            } label: {
                Text("FAULT")
                    .font(NitrateTypography.font(size: 10))
                    .foregroundStyle(.white)
                    .fixedSize()
                    .cameraUpright()
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(CameraRoundButtonStyle(faceColor: .red))
        }
#endif
    }

    private var recordPresentation: RecordButtonPresentation {
        RecordButtonPresentationPolicy.presentation(
            isRecording: cameraViewModel.isRecording,
            isStarting: cameraViewModel.isStartingRecording,
            isStopping: cameraViewModel.isStoppingRecording
        )
    }

    /// The timer and tally acknowledge the accepted tap, before capture confirms.
    /// Idle and finalizing render nothing; cancellation and failure return to idle.
    @ViewBuilder private var recordingStatus: some View {
        if recordPresentation.showsLiveChrome {
            if let origin = cameraViewModel.recordingTimerOrigin {
                if let stoppedAt = cameraViewModel.recordingStoppedAt {
                    statusFace(text: RecordingDurationText.format(seconds: stoppedAt.timeIntervalSince(origin)))
                } else {
                    TimelineView(.animation) { context in
                        statusFace(text: RecordingDurationText.format(seconds: context.date.timeIntervalSince(origin)))
                    }
                }
            } else {
                statusFace(text: "00:00.00")
            }
        }
    }

    private var statusRotationDegrees: Double {
        CameraGlyphRotation.degrees(for: orientation.deviceOrientation)
    }

    /// Tips are on. Every unsolicited advisory cue consults this.
    /// Errors, faults, recording failures, storage warnings and the live
    /// frame-rate badge never read it.
    private var isAdvisoryCueAllowed: Bool {
        CameraHintPreferences.allowsAdvisoryCue(showsAdvisoryTips: showsAdvisoryTips)
    }

    /// The stock-selector nudge additionally needs a usable, idle camera, so it
    /// can never paint over a take, a transition, a sheet or a fault.
    private var isStockHintCueAllowed: Bool {
        CameraHintPreferences.allowsAdvisoryCue(showsAdvisoryTips: showsAdvisoryTips,
                                                isCameraReady: isStockHintActive)
    }

    /// Meter readings use neutral scene EV in native AE and custom exposure alike.
    /// Compare against the requested compensation regardless of which leg is held.
    ///
    /// This trigger is advisory only: turning tips off hides the button, which
    /// leaves the idle armed-session badge below as the way back to 24 fps.
    private var shouldOfferDaylightRescue: Bool {
        guard isAdvisoryCueAllowed else { return false }
        return DaylightExposureRescuePolicy.shouldOffer(
            meteredEV: cameraViewModel.liveExposureTargetOffset,
            targetEV: cameraViewModel.liveExposureBias,
            isAvailable: cameraViewModel.hasExposureMeter)
    }

    /// The strongest supported aperture stop the rescue card stops down to in one
    /// tap, or nil. Reads the canonical capability gate and the lens' own
    /// reported ladder, so the destination is always hardware-reported: f/4 only
    /// where f/4 is on the ladder. A tele/front fixed lens — or a lens already at
    /// its own maximum f-number — offers nothing.
    private var daylightRescueApertureStop: Float? {
        guard cameraViewModel.canSelectAperture, !cameraViewModel.isChangingFrameRate else { return nil }
        return DaylightRescueAperturePolicy.strongestStop(
            after: CameraAperturePolicy.displayAperture(selected: cameraViewModel.selectedLensAperture,
                                                        measured: cameraViewModel.liveAperture),
            stops: cameraViewModel.apertureStops)
    }

    /// The rung this take would develop with, exactly as the exposure column and
    /// the direct-render path resolve it. Nil without a selected stock.
    private var daylightRescueCurrentPullStops: Int? {
        guard selectedStock != nil else { return nil }
        return shootingPushPull?.stops.stops ?? PushPullStops.none.rawValue
    }

    private var daylightRescueBusy: Bool {
        captureBusy || cameraViewModel.isPhotoCaptureBusy
    }

    private func dismissDaylightRescue() {
        withAnimation(.easeOut(duration: 0.18)) { showDaylightRescue = false }
    }

    private var canManageDaylightMode: Bool {
        cameraViewModel.sessionFrameRate == .daylight60 && cameraViewModel.canChangeSessionFrameRate
    }

    private func statusFace(text: String) -> some View {
        RecordingStatusFace(presentation: recordPresentation, text: text,
                            style: RecordingIndicatorStyle.resolved(recordingIndicatorStyle),
                            rotationDegrees: CameraGlyphRotation.degrees(for: orientation.deviceOrientation),
                            daylight60Active: cameraViewModel.sessionFrameRate == .daylight60,
                            frameRateFPS: cameraViewModel.sessionFrameRate == .standard24
                                ? nil : cameraViewModel.sessionFrameRate.rawValue,
                            onManageDaylight: canManageDaylightMode ? { showDaylightRescue = true } : nil)
    }

    private var cameraUIStyle: CameraUIStyle { CameraUIStyle.resolved(cameraUIStyleRaw) }

    private var controlAccent: Color {
        CameraControlColorPreference.resolved(controlColorRaw).color(lightType: selectedStock?.lightType)
    }

    private var lensControlPosition: CameraLensControlPosition {
        CameraLensControlPosition.resolved(lensControlPositionRaw)
    }

    private var canSelectCameraLens: Bool {
        !captureBusy && !cameraViewModel.isPhotoCaptureBusy
            && !cameraViewModel.isSwitchingCameraLens && !cameraViewModel.isChangingFrameRate
    }

    private var lensMenu: some View {
        CameraLensSelector(
            availableLenses: availableLenses,
            selectedLens: selectedLens,
            currentFocalLengthMM: cameraViewModel.currentFocalLengthMM,
            onSelectLens: selectLens
        )
        .disabled(!canSelectCameraLens)
    }

    private func selectLens(_ lens: CameraLens) {
        guard canSelectCameraLens else { return }
        guard lens != selectedLens || lens == .wide else { return }
        // Both lens-button surfaces acknowledge the tap immediately, including
        // the wide camera's crop toggle. Meter/zoom polling never fires this.
        CameraHaptics.prepareForCaptureFeedback()
        lensSelectionFeedbackTrigger &+= 1
        if lens == selectedLens {
            // Only the wide lens has a second stop, and activating its already
            // selected key toggles 24 ↔ 50 mm on the physical wide camera that
            // is already installed. It reuses the absolute focal-length path a
            // pinch uses, so there is no second zoom owner, no device
            // re-selection and no focus reset. Every other selected key stays
            // inert, exactly as before.
            guard lens == .wide else { return }
            cameraViewModel.setFocalLengthZoom(
                CameraFocalZoomPolicy.wideLensToggleTargetMM(
                    currentMM: cameraViewModel.currentFocalLengthMM))
            return
        }
        focusReadGeneration &+= 1
        let focusRequest = focusReadGeneration
        cameraViewModel.selectLens(lens) { error in
            // The view model follows committed session changes, including a
            // successful earlier switch followed by a later request failure.
            selectedLens = cameraViewModel.activeLens
            if let error {
                cameraViewModel.errorMessage = "Camera switch failed: \(error.localizedDescription)"
            }
            cameraViewModel.session.readManualFocusSnapshot { snapshot in
                guard focusRequest == focusReadGeneration, !cameraViewModel.isSwitchingCameraLens else { return }
                if !snapshot.isSupported {
                    isManualFocus = false
                } else if isManualFocus, let position = snapshot.lensPosition {
                    manualFocusPosition = Double(position)
                }
            }
        }
    }

    // MARK: - Control Bar

    /// The screen's live inputs to the hint. The estimate fields are published
    /// only while the hint can still fire, so once the cue is done (or the launch
    /// is ineligible) the outline stops recomputing.
    private var stockHintInputs: StockSelectorHintInputs {
        let armed = stockSelectorHint.isArmed
        return StockSelectorHintInputs(
            // The shared advisory gate: tips off ends the cue and its sustained
            // clock without spending the once-per-launch hint, so turning tips
            // back on can still show it later in the same launch.
            isActive: isStockHintCueAllowed,
            isSelectorOpened: stockSelectorOpenedThisLaunch,
            tick: armed ? cameraViewModel.hintTick : 0,
            estimateKelvin: armed ? cameraViewModel.neutralSceneKelvin : nil,
            estimateCapturedAt: armed ? cameraViewModel.neutralSceneCapturedAt : nil,
            referenceKelvin: armed ? selectedStock?.colorTemperature : nil)
    }

    /// True only while the camera is usable and idle and nothing is covering it.
    /// Any modal, sheet, fault, warning or in-flight take/transition pauses the
    /// hint's active clock and clears its sustained condition.
    private var isStockHintActive: Bool {
        guard !isDevelopMode else { return false }
        guard scenePhase == .active else { return false }
        guard !cameraViewModel.isStartingRecording,
              !cameraViewModel.isRecording,
              !cameraViewModel.isStoppingRecording,
              !cameraViewModel.isChangingFrameRate,
              !cameraViewModel.isSwitchingCameraLens else { return false }
        guard cameraViewModel.hasExposureMeter else { return false }
        guard !showStockSheet, !showQueueSheet, !showSettings,
              !showDaylightRescue, !showManualControls, !showsRecordingFailure else { return false }
        guard cameraViewModel.errorMessage == nil, cameraViewModel.recordingWarning == nil else { return false }
        #if DEBUG
        if debugFrameViewModel != nil { return false }
        #endif
        return true
    }

    /// Two-row bottom stack (selector row + action row). Lives in its own file
    /// (`CameraControlBar.swift`) so this screen stays inside the file limit.
    ///
    /// `horizontalInset` lines the bar's outer LCD/stock and exposure edges up
    /// with the framed viewfinder's side edges; the immersive preview keeps its
    /// established 16pt margin.
    private func controlBar(horizontalInset: CGFloat) -> some View {
        CameraControlBar(
            cameraViewModel: cameraViewModel,
            renderQueueViewModel: renderQueueViewModel,
            selectedStock: selectedStock,
            currentISO: currentISO,
            selectedGauge: isDevelopMode ? developGauge
                : selectedStock.flatMap { library.lastGauge(for: $0.stockId) } ?? .neutral,
            pushPull: isDevelopMode ? (selectedStock == nil ? nil : developPushPull) : shootingPushPull,
            onShowQueueSheet: { showQueueSheet = true },
            onShowStockSheet: { entry in
                // Opened directly (not from a fresh take): nothing to resume.
                awaitingStockJobId = nil
                stockEntry = entry
            },
            showsStockHint: stockSelectorHint.isCueVisible,
            horizontalInset: horizontalInset,
            isDevelopMode: isDevelopMode,
            developCanRender: developModel.canDevelop(stock: selectedStock),
            developIsBusy: developIsBusy,
            onDevelopRender: {
                guard let stock = selectedStock else { return }
                // The panel's controls ARE the render settings: no second read of
                // the library at render time, so what is on screen is applied.
                _ = developModel.develop(stock: stock, iso: stock.defaultISO, gauge: developGauge,
                                         pushPull: developPushPull, whiteBalance: developWhiteBalance)
            },
            isPhotoMode: isPhotoMode,
            isQueuePresented: showQueueSheet,

            photoStatus: photoDeliveryStatus,
            onPhotoCapture: {
                let gauge = selectedStock.flatMap { library.lastGauge(for: $0.stockId) } ?? .neutral
                cameraViewModel.takeDevelopmentPhoto(gauge: gauge)
            },
            photoExposure: cameraViewModel.photoExposureSnapshot,
            onPhotoISO: { cameraViewModel.setManualISO($0) },
            onPhotoISOLock: { cameraViewModel.toggleISOLock(currentISO: cameraViewModel.liveISO) },
            onPhotoDuration: cameraViewModel.setPhotoShutterDuration,
            hardwareCaptureEnabled: hardwareCaptureEnabled,
            onPhotoShutterLock: cameraViewModel.togglePhotoShutterLock
        )
        .onChange(of: cameraHardwareControlsVisible, initial: true) { _, _ in updateCameraHardwareControls() }
        .onChange(of: cameraControlAdjustment) { _, _ in updateCameraHardwareControls() }
        .onDisappear {
            cameraViewModel.updateCameraHardwareControls(
                adjustment: CameraControlAdjustment(persistedValue: cameraControlAdjustment), enabled: false)
        }
    }

    /// Hardware must not consume capture events behind a sheet or in Develop.
    private var cameraHardwareControlsVisible: Bool {
        guard cameraViewModel.supportsCameraControl, scenePhase == .active, !isDevelopMode,
              !showSettings, !showQueueSheet, !showStockSheet,
              !showDaylightRescue, !showManualControls else { return false }
#if DEBUG
        if debugFrameViewModel != nil || pendingDebugTest != nil { return false }
#endif
        return true
    }

    private var hardwareCaptureEnabled: Bool {
        guard cameraHardwareControlsVisible else { return false }
        // A second full press must still stop a take or cancel its startup.
        if cameraViewModel.isRecording || cameraViewModel.isStartingRecording { return true }
        // A fault or a full disk is not a capture transition: it still disarms.
        guard !showsRecordingFailure, cameraViewModel.errorMessage == nil,
              !cameraViewModel.isSpaceCritical else { return false }
        // Keep the platform interaction armed while handling a Photo full press.
        // The live model still refuses a second still through its busy gate.
        if cameraViewModel.isPhotoCaptureBusy { return true }
        return cameraViewModel.canChangeShootingMode
    }

    private func updateCameraHardwareControls() {
#if DEBUG
        if CommandLine.arguments.contains("--trace-camera-control") {
            CameraControlDiagnostics.record("visibility visible=\(cameraHardwareControlsVisible) "
                + "captureEnabled=\(hardwareCaptureEnabled) scene=\(scenePhase) "
                + "runtimeEnabled=\(cameraViewModel.canAcceptHardwareCapture) "
                + "profileChanging=\(cameraViewModel.isChangingCaptureProfile)")
        }
#endif
        cameraViewModel.updateCameraHardwareControls(
            adjustment: CameraControlAdjustment(persistedValue: cameraControlAdjustment),
            enabled: cameraHardwareControlsVisible)
    }

    private func cameraModeRefusal(_ mode: CameraMode) -> String? {
        if cameraViewModel.usesDevelopOnly, mode != .develop {
            return "Capture isn’t supported on this device"
        }
        // Video → Develop is UI-only. So is returning to the unavailable
        // viewfinder to reach Settings. Photo transitions still need a graph.
        let involvesPhoto = cameraMode.selected == .photo || mode == .photo
        let requiresCameraReady = involvesPhoto || (mode == .video && cameraViewModel.cameraUnavailableMessage == nil)
        if let reason = cameraViewModel.shootingModeGate.reason(requiresCameraReady: requiresCameraReady) {
            return reason
        }
        guard scenePhase == .active, !showStockSheet, !showQueueSheet,
              !showSettings, !showDaylightRescue else {
            return "Finish the current action to change modes"
        }
        return nil
    }

    private func canSelectCameraMode(_ mode: CameraMode) -> Bool {
        cameraModeRefusal(mode) == nil
    }

    private var photoDeliveryStatus: String? {
        if cameraViewModel.isPhotoCaptureBusy { return cameraViewModel.photoCaptureStatus }
        guard let id = cameraViewModel.photoRenderJobID,
              let job = renderQueueViewModel.jobs.first(where: { $0.id == id }) else {
            return cameraViewModel.photoCaptureStatus
        }
        switch job.status {
        case .pending: return "Photo queued for development"
        case .processing:
            return renderQueueViewModel.progress(for: id)?.phase == .saving ? "Saving photo to Photos…" : "Developing photo…"
        case .completed: return job.outputSavedToPhotos == true ? "Photo saved to Photos" : "Photo developed"
        case .failed: return "Original kept locally · photo development failed"
        case .awaitingStock: return "Choose a photo stock"
        }
    }

    private var isPhotoMode: Bool { cameraMode.selected == .photo }
    private var isDevelopMode: Bool {
        cameraViewModel.usesDevelopOnly || cameraMode.selected == .develop
    }

    /// The exposure the pill shows for a developed import. There is no meter on a
    /// file, so an automatic choice resolves neutral; a manual rung still applies.
    private var developPushPull: PushPullExposure {
        PushPullPreference(isAutomatic: developPushPullAutomatic,
                           manualStops: developPushPullStops)
            .resolved(meteredOffsetEV: nil)
    }

    /// The Develop panel, built in its own property.
    ///
    /// It carries three closures and four bindings; left inline, the type checker
    /// gave up on the surrounding ZStack ("unable to type-check in reasonable
    /// time").
    private var developPanel: some View {
        DevelopPreview(
            model: developModel,
            queue: renderQueueViewModel,
            stock: selectedStock,
            stockOptions: library.videoStocks(),
            onSelectStock: { stock in selectedStock = stock },
            onOpenResults: { showQueueSheet = true },
            onReturnToVideo: { selectCameraMode(.video) },
            canReturnToVideo: !cameraViewModel.usesDevelopOnly,
            onOpenSettings: openSettings,
            gauge: $developGauge,
            pushPullAutomatic: $developPushPullAutomatic,
            pushPullStops: $developPushPullStops,
            whiteBalance: $developWhiteBalance,
            onControlsChanged: persistDevelopControls
        )
    }

    /// Return a finished develop to step one: same file, back in the panel with
    /// the gauge and push/pull controls, so the next render can be a new look.
    private func redevelop(_ job: RenderJob) {
        reviewDevelops([job])
    }

    /// A queue selection is only loaded here. Rendering still requires review
    /// and an explicit Develop action, identically for photos and videos.
    private func reviewDevelops(_ jobs: [RenderJob]) {
        guard let first = jobs.first else { return }
        guard !developModel.hasActiveRenders else {
            showModeRefusal("Finish the current develop before choosing another original.")
            return
        }
        showQueueSheet = false
        Task { @MainActor in
            // The sheet is dismissing on this runloop, and the mode switch is
            // refused while the camera is busy — so give it a tick, try once more,
            // and SAY SO instead of returning silently if it still cannot switch.
            await Task.yield()
            if !isDevelopMode { selectCameraMode(.develop) }
            if !isDevelopMode {
                try? await Task.sleep(for: .milliseconds(250))
                selectCameraMode(.develop)
            }
            guard isDevelopMode else {
                showModeRefusal("Close the queue and finish the current capture before re-developing.")
                return
            }
            // The original job stays untouched; normal pickers only receive enabled stocks.
            guard !captureBusy, !cameraViewModel.isPhotoCaptureBusy else { return }
            if let stock = library.preferredVisibleStock(for: first.stockId) {
                selectedStock = stock.overridingISO(library.lastISO(for: stock.stockId))
                currentISO = library.lastISO(for: stock.stockId)
            }
            restoreDevelopControls()
            await developModel.adoptExistingJobs(jobs)
            // Restore the actual prior recipe after stock observation settles,
            // rather than silently replacing it with the camera's last settings.
            developWhiteBalance = first.developmentWhiteBalance ?? .neutral
            if let gauge = first.printGauge { developGauge = gauge }
            if let pushPull = first.pushPull {
                developPushPullAutomatic = false
                developPushPullStops = pushPull.stops
            }
            // The panel's onAppear/stock-change hooks restore this same recipe,
            // rather than racing a later view update back to stale preferences.
            persistDevelopControls()
        }
    }

    /// Seed Develop's controls from the chosen stock's remembered preference.
    private func restoreDevelopControls() {
        guard let stock = selectedStock else { return }
        developGauge = library.lastGauge(for: stock.stockId) ?? .neutral
        let remembered = library.lastPushPull(for: stock.stockId)
        developPushPullAutomatic = remembered.isAutomatic
        developPushPullStops = remembered.manualStops
    }

    private func persistDevelopControls() {
        guard let stock = selectedStock else { return }
        library.setGauge(developGauge, for: stock.stockId)
        library.setPushPull(PushPullPreference(isAutomatic: developPushPullAutomatic,
                                               manualStops: developPushPullStops),
                            for: stock.stockId)
    }

    private var developIsBusy: Bool {
        developModel.hasActiveRenders
    }

    /// Say why a mode change was refused, where the operator is looking.
    private func showModeRefusal(_ text: String) {
        modeRefusalNotice = text
        modeRefusalTask?.cancel()
        modeRefusalTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            if modeRefusalNotice == text { modeRefusalNotice = nil }
        }
    }

    /// A dimmed row is not a dead one: a tap answers from the same gate that dims
    /// it, so a refusal is never silent and never has to be a standing label.
    private func explainBlockedModeTap(_ mode: CameraMode) {
        guard let reason = cameraModeRefusal(mode) else { return }
        showModeRefusal(reason)
    }

    private func selectCameraMode(_ mode: CameraMode) {
        guard canSelectCameraMode(mode) else {
            explainBlockedModeTap(mode)
            return
        }
        guard CameraMode.visibleModes(photoAvailable: photoModeAvailable).contains(mode),
              mode != cameraMode.selected else { return }
        if mode == .photo {
            cameraViewModel.setDevelopmentPhotoMode(true) { result in
                guard case .success = result else {
                    if case .failure(let error) = result,
                       (error as? CameraError)?.isPhotoCapabilityRefusal == true {
                        showModeRefusal("Photo isn't available on this camera")
                    } else {
                        showModeRefusal("Photo needs the shared camera, which is not ready")
                    }
                    return
                }
                _ = cameraMode.select(.photo, enabled: true, photoAvailable: photoModeAvailable)
                developModel.leaveDevelop()
            }
            return
        }
        if cameraMode.selected == .photo {
            cameraViewModel.setDevelopmentPhotoMode(false) { result in
                guard case .success = result else {
                    showModeRefusal("The camera is still finishing the photo mode change")
                    return
                }
                _ = cameraMode.select(mode, enabled: true, photoAvailable: photoModeAvailable)
                if mode == .video { developModel.leaveDevelop() }
            }
            return
        }
        guard cameraMode.select(mode, enabled: true, photoAvailable: photoModeAvailable) else { return }
        // Develop shares the video graph, so its commits land here; the photo
        // transitions reset from the camera model once their graph commits.
        if cameraViewModel.canChangeShootingMode { cameraViewModel.resetFocusAreaToCenter() }
        if mode == .video {
            developModel.leaveDevelop()
        } else {
            cameraViewModel.endSlowZoom()
            pinchIsActive = false
        }
    }

    /// The shooting bar's horizontal margin. In Frame Mode it aligns the bar's
    /// outer LCD/stock and exposure edges with the viewfinder's side edges, read
    /// from the same preview rectangle the camera layer uses, clamped so the row
    /// never overlaps. The immersive preview, and the first frame before the
    /// control bounds exist, keep the established 16pt margin.
    ///
    /// Pure geometry only: the value never reads capture state or the
    /// orientation glyph rotation, and the bar's measured height — the only
    /// dimension the preview reads — never depends on it, so deriving the inset
    /// cannot feed back into the preview.
    private func controlBarHorizontalInset(in geometry: GeometryProxy) -> CGFloat {
        guard showFramedPreview else { return CameraControlGeometry.defaultHorizontalInset }
        let preview = previewRect(in: geometry)
        guard preview.width > 0 else { return CameraControlGeometry.defaultHorizontalInset }
        return CameraControlGeometry.controlBarHorizontalInset(
            previewEdgeInset: preview.minX, canvasWidth: geometry.size.width)
    }

    // MARK: - Error Overlays

    private var errorOverlays: some View {
        Group {
            // A durable queue failure is the one message that still needs its own
            // banner: it has a Resume action and blocks delivery. Every other
            // warning and error is a camera notice, so there is one place to look.
            if let renderError = renderQueueViewModel.rendererErrorMessage,
               renderQueueViewModel.isPersistenceBlocked {
                VStack {
                    Spacer()
                    renderErrorBanner(renderError)
                        .padding(.bottom, 140)
                }
            }
            // Photo keeps nothing floating over the shutter. A refusal or a
            // delayed delivery is reported through `errorMessage`, which the camera
            // already shows, so the frame above the button stays clear.
            if showsRecordingFailure {
                RecordingFailureOverlay(detail: failureDetail)
                    .transition(.opacity)
            }
        }
    }

    /// The mode row's own status face, the same capsule the photo strip uses.
    private func modeStatusCapsule(_ status: String) -> some View {
        statusCapsule(status, identifier: "camera.modeStatus")
    }

    private func statusCapsule(_ status: String, identifier: String) -> some View {
        Text(status)
            .foregroundStyle(.white)
            .font(NitrateTypography.font(.caption))
            .cameraUpright()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.black.opacity(0.72))
            .clipShape(Capsule())
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(status)
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
    }

    private func cameraUnavailablePanel(_ message: String) -> some View {
        // Keep both actions reachable even in a short compatibility window.
        ScrollView {
            VStack(spacing: 8) {
                Text("Camera unavailable")
                    .font(NitrateTypography.font(.headline))
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(NitrateTypography.font(.caption))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Develop") { selectCameraMode(.develop) }
                    .disabled(!canSelectCameraMode(.develop))
                    .accessibilityIdentifier("camera.unavailable.openDevelop")
                Button("Pricing") {
                    guard !captureBusy, !cameraViewModel.isPhotoCaptureBusy else { return }
                    openPricing = true
                    showSettings = true
                }
                .accessibilityIdentifier("camera.unavailable.pricing")
            }
            .controlSize(.large)
            .buttonStyle(.bordered)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private func renderErrorBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .cameraUpright()
            Text(message).foregroundStyle(.white).font(NitrateTypography.font(.caption))
                .cameraUpright()
            Spacer()
            Button {
                renderQueueViewModel.dismissRendererError()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.7))
                    .cameraUpright()
            }
        }
        .padding(12)
        .background(.black.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 16)
    }

    // MARK: - Sheets

    private func stockSheet(entry: CameraStockEntry) -> some View {
        StockSheetView(
            library: library,
            renderQueueViewModel: renderQueueViewModel,
            sourceURL: isDevelopMode ? nil : currentSourceURL,
            awaitingStockJobId: isDevelopMode ? nil : awaitingStockJobId,
            capturePolicy: isDevelopMode ? nil : currentSourceURL.flatMap { cameraViewModel.capturePolicy(for: $0) },
            isPresented: stockSheetPresented,
            selectedStock: $selectedStock,
            currentISO: $currentISO,
            meteredOffsetEV: cameraViewModel.hasExposureMeter
                ? cameraViewModel.liveExposureTargetOffset : nil,
            selectionOnly: isDevelopMode,
            photoMode: cameraViewModel.isDevelopmentPhotoMode,
            appliedShutterSeconds: cameraViewModel.photoExposureSnapshot?.durationSeconds
                ?? cameraViewModel.liveShutterSeconds,
            lampAvailable: cameraViewModel.hasLamp,
            entry: entry
        )
    }

    private var queueSheet: some View {
        QueueSheetView(
            viewModel: renderQueueViewModel,
            cameraViewModel: cameraViewModel,
            isPresented: $showQueueSheet,
            onRedevelop: redevelop,
            onBulkRedevelop: { ids in
                reviewDevelops(renderQueueViewModel.jobs.filter { ids.contains($0.id) })
            }
        )
    }

    // MARK: - Helpers

    /// Flash the failure treatment, then take it away: it is an attention grab,
    /// not something the user has to dismiss.
    private func flashRecordingFailure() {
        failureFlashGeneration &+= 1
        let generation = failureFlashGeneration
        withAnimation(.easeIn(duration: 0.08)) { showsRecordingFailure = true }
        Task { @MainActor in
            // Hold for the whole animation: cutting it short mid-cycle is what made
            // the first version look like a fast strobe.
            try? await Task.sleep(for: .seconds(RecordingFailureOverlay.flashDuration + 0.4))
            guard generation == failureFlashGeneration else { return }
            withAnimation(.easeOut(duration: 0.25)) { showsRecordingFailure = false }
        }
    }
}

// MARK: - Stock Sheet

private struct StockSheetView: View {
    let library: FilmStockLibrary
    let renderQueueViewModel: RenderQueueViewModel
    var sourceURL: URL?
    /// When set, rendering assigns the stock to this durable awaiting entry
    /// instead of creating a second job for the same take.
    var awaitingStockJobId: UUID?
    /// The policy snapshotted for this take, read from the view model — never
    /// from the live mode, which may already have reset for the next session.
    var capturePolicy: RenderCapturePolicy?
    @Binding var isPresented: Bool
    @Binding var selectedStock: FilmStockConfig?
    @Binding var currentISO: Float
    /// Live metered offset from the operator's EV target (EV, positive = over),
    /// or nil when the device has no meter reading yet. Auto resolves against
    /// this snapshot when the sheet renders.
    var meteredOffsetEV: Float?
    var selectionOnly = false
    /// Photo mode reads its own lamp controls: intensity and the duration of the
    /// exposure the lamp covers. Video has one level and no window to shape.
    var photoMode = false
    /// The exposure the still will actually be taken at, read back from the
    /// device. The duration control is honest only against this value.
    var appliedShutterSeconds: Double = 0
    /// A camera with no lamp hides the cell entirely: a disabled lamp control
    /// would imply a hardware fault the operator cannot fix.
    var lampAvailable = false
    /// The height the camera bar asked this presentation to open at: the short
    /// picker on a tap, the large one with the sample preview on a hold. Already
    /// resolved against the style; both heights stay reachable by dragging.
    var entry: CameraStockEntry = .compact

    @AppStorage(CameraControlColorPreference.preferenceKey)
    private var controlColorRaw = CameraControlColorPreference.defaultValue.rawValue
    @State private var stocks: [FilmStockConfig] = []
    @State private var localSelection: FilmStockConfig?
    @State private var gauge: PrintGauge = .thirtyFiveMillimetre
    /// Auto is checked by default: a stock renders neutral until the meter says
    /// the scene sits over target. Turning it off hands the ladder to the user.
    @State private var pushPullAutomatic = true
    @State private var pushPullStops: PushPullStops = .none

    /// The detent the operator dragged to, once they have. Nil until then, so
    /// the first presentation is the height the entry asked for instead of
    /// flashing the other one and animating to it.
    @State private var presentationOverride: CameraStockEntry?

    var body: some View {
        NavigationStack {
            VStack(spacing: CompactStockPickerLayout.rowSpacing) {
                CompactStockPicker(stocks: stocks, selectedStockId: selectedStockIdBinding,
                                   gauge: $gauge, resolvedPushPull: resolvedPushPull,
                                   isAutomatic: $pushPullAutomatic, manualStops: $pushPullStops,
                                   onPushPullChange: persistPreferences,
                                   expanded: isExpanded)
                // Only the expanded state has room for the note under the
                // controls; at the compact height it would crowd them.
                if isExpanded { sheetFooter }
            }
            .padding()
            .navigationTitle("Film Stock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { isPresented = false }
                }
                if let url = sourceURL, !selectionOnly {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            performRender(sourceURL: url)
                        } label: {
                            Label("Render", systemImage: "play.rectangle.fill")
                        }
                    }
                }
            }
            .onAppear {
                stocks = library.videoStocks()
                if localSelection == nil {
                    localSelection = library.preferredVisibleStock(for: selectedStock?.stockId)
                        .map { $0.overridingISO(library.lastISO(for: $0.stockId)) }
                    gauge = localSelection.flatMap { library.lastGauge(for: $0.stockId) } ?? .thirtyFiveMillimetre
                    restorePushPull(for: localSelection)
                }
                currentISO = localSelection?.defaultISO ?? 400
                persistPreferences()
            }
            .onDisappear {
                if let stock = localSelection {
                    selectedStock = stock
                    currentISO = stock.defaultISO
                    library.setSelectedStock(stock.stockId)
                    library.setGauge(gauge, for: stock.stockId)
                    library.setPushPull(pushPullPreference, for: stock.stockId)
                }
            }
            .onChange(of: localSelection) { _, _ in persistPreferences() }
            .onChange(of: gauge) { _, _ in persistPreferences() }
        }
        .environment(\.cameraControlAccent,
                     CameraControlColorPreference.resolved(controlColorRaw).color(lightType: localSelection?.lightType))
        // Both heights from either entry: a tap opens the short picker, a hold
        // opens it with the sample preview, and a drag between the two reveals
        // or hides that same preview without a second layout.
        .presentationDetents([.height(360), .large], selection: detentSelection)
        .presentationDragIndicator(.visible)
    }

    // MARK: - Height state

    /// What this presentation resolved to: the entry the camera bar asked for,
    /// until a drag picks the other detent.
    private var resolvedEntry: CameraStockEntry { presentationOverride ?? entry }

    /// Whether the sheet is showing its large state, and so whether the picker
    /// reveals the sample preview above its controls.
    private var isExpanded: Bool { resolvedEntry == .full }

    /// The detents the sheet offers, read from the resolved entry. Only the
    /// setter writes — and only to the override — so the initial detent is the
    /// entry's own rather than something the sheet settles onto after appearing.
    private var detentSelection: Binding<PresentationDetent> {
        Binding(
            get: { resolvedEntry == .full ? .large : .height(360) },
            set: { newValue in
                let target: CameraStockEntry = newValue == .large ? .full : .compact
                guard target != resolvedEntry else { return }
                presentationOverride = target
            }
        )
    }

    // MARK: - Selection

    /// The chips and the sheet share one selection: a chip writes the id of the
    /// stock it shows through this binding, and the sheet resolves it back to a
    /// config (ISO + remembered gauge + remembered push/pull).
    private var selectedStockIdBinding: Binding<String?> {
        Binding(
            get: { localSelection?.stockId },
            set: { newValue in
                guard let newValue, let stock = stocks.first(where: { $0.stockId == newValue }) else { return }
                select(stock)
            }
        )
    }

    /// Render, or the note that there is nothing to render yet. The expanded
    /// state seats it under the controls; the compact height has no room for it.
    @ViewBuilder private var sheetFooter: some View {
        if sourceURL == nil, !selectionOnly {
            Text("Record a video to render.")
                .font(NitrateTypography.font(.caption))
                .foregroundStyle(.secondary)
        }
    }

    /// Adopt a stock as the local selection. ISO follows the stock; the remembered
    /// gauge is only restored when the selection actually changes, so re-tapping
    /// the centred stock never resets a gauge the user dialled in.
    private func select(_ stock: FilmStockConfig) {
        let previous = localSelection
        localSelection = stock
        currentISO = stock.defaultISO
        if let restored = StockCarouselSelection.gauge(
            onSelecting: stock.stockId,
            from: previous?.stockId,
            remembered: library.lastGauge(for: stock.stockId)
        ) {
            gauge = restored
        }
        if previous?.stockId != stock.stockId {
            restorePushPull(for: stock)
        }
    }

    private func persistPreferences() {
        guard let stock = localSelection else { return }
        library.setSelectedStock(stock.stockId)
        library.setGauge(gauge, for: stock.stockId)
        library.setPushPull(pushPullPreference, for: stock.stockId)
    }

    // MARK: - Push / Pull

    /// The sheet's live preference: auto, or the manual rung.
    private var pushPullPreference: PushPullPreference {
        PushPullPreference(isAutomatic: pushPullAutomatic, manualStops: pushPullStops)
    }

    /// What the render will actually do, resolved against the meter now.
    private var resolvedPushPull: PushPullExposure {
        pushPullPreference.resolved(meteredOffsetEV: meteredOffsetEV)
    }

    private func restorePushPull(for stock: FilmStockConfig?) {
        let remembered = stock.map { library.lastPushPull(for: $0.stockId) } ?? .standard
        pushPullAutomatic = remembered.isAutomatic
        pushPullStops = remembered.manualStops
    }

    /// Commits the selected stock (and its push/pull) to the take. The sheet's
    /// toolbar calls this; there is no separate full-width Render bar under the
    /// cards, which read as a second competing commit action.
    private func performRender(sourceURL: URL) {
        guard let stock = localSelection else {
            renderQueueViewModel.reportRenderError("Select a film stock first.")
            return
        }
        if let jobId = awaitingStockJobId {
            // Resume the durable entry created for this take.
            renderQueueViewModel.assignStock(
                jobId: jobId,
                stockId: stock.stockId,
                iso: stock.defaultISO,
                gauge: gauge,
                pushPull: resolvedPushPull
            )
        } else {
            renderQueueViewModel.enqueue(
                sourceURL: sourceURL,
                stockId: stock.stockId,
                iso: stock.defaultISO,
                gauge: gauge,
                pushPull: resolvedPushPull,
                capturePolicy: capturePolicy
            )
        }
        isPresented = false
    }
}

/// Dims everything in the live preview that the 4:3 delivery will not keep.
///
/// Deliberately inert: `Canvas` draws the scrim and the caller disables hit
/// testing, so the focus/exposure tap still lands on the camera surface and
/// `captureDevicePointConverted(fromLayerPoint:)` sees the same geometry.
private struct DeliveryFramingScrim: View {
    /// The delivered region in this view's own coordinates. Nil means there is
    /// nothing to guide, and no scrim is drawn.
    let cropRect: CGRect?

    /// The dimmer over the discarded edges. Strong enough to read as "outside
    /// the frame" against a bright scene, light enough to keep the scene
    /// visible for framing.
    private static let scrim = Color.black.opacity(0.55)

    var body: some View {
        if let cropRect {
            Canvas { context, size in
                var path = Path(CGRect(origin: .zero, size: size))
                path.addRect(cropRect)
                // Even-odd fill: everything except the delivered rectangle.
                context.fill(path, with: .color(Self.scrim), style: FillStyle(eoFill: true))
            }
        }
    }
}
