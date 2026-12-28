"""Narrow source-wiring checks; these do not replace device interaction tests."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]


def section(text, start, end=None):
    """The source slice after `start`, so a missing seam fails as an assertion."""
    assert start in text, f'missing source seam: {start}'
    body = text.split(start, 1)[1]
    if end is not None:
        assert end in body, f'missing source seam: {end}'
        body = body.split(end, 1)[0]
    return body


class PhotoFieldWiringTests(unittest.TestCase):
    def setUp(self):
        self.content = (ROOT / 'App/ContentView.swift').read_text()

    def test_settings_entry_does_not_require_camera_readiness(self):
        action = section(self.content, 'private func openSettings()', 'private var settingsButton:')
        self.assertIn('showSettings = true', action)
        self.assertIn('guard !captureBusy, !cameraViewModel.isPhotoCaptureBusy', action)
        self.assertNotIn('canChangeShootingMode', action)

    def test_failed_start_releases_the_profile_transition_for_navigation(self):
        model = (ROOT / 'App/Modules/CameraCapture/CameraViewModel.swift').read_text()
        configure = section(model, 'private func configureAndStart(', 'private func startSession(')
        failure = section(configure, 'if let error {', 'return')
        self.assertIn('self.cameraStartupFailed(', failure)
        permissions = section(model, 'private func requestCameraAccess(', 'private func configureAndStart(')
        self.assertEqual(permissions.count('cameraStartupFailed('), 3)
        handler = section(model, 'private func cameraStartupFailed(', '\n    }')
        self.assertIn('isChangingCaptureProfile = false', handler)
        self.assertIn('cameraConfigured = false', handler)
        self.assertIn('cameraUnavailableMessage = message', handler)

    def test_unavailable_viewfinder_offers_develop_without_covering_settings(self):
        view = section(self.content, 'private var shippingBody:', '// An in-camera overlay')
        self.assertIn('cameraViewModel.cameraUnavailableMessage', view)
        self.assertIn('boundedPreviewRect(in: geometry)', view)
        banner = section(self.content, 'private func cameraUnavailablePanel(', 'private func renderErrorBanner(')
        self.assertIn('Button("Open Develop") { selectCameraMode(.develop) }', banner)
        modes = section(self.content, 'private func cameraModeRefusal(', 'private func canSelectCameraMode(')
        self.assertIn('cameraMode.selected == .photo || mode == .photo', modes)

    def test_camera_failure_has_direct_pricing_route_and_compact_fallback(self):
        panel = section(self.content, 'private func cameraUnavailablePanel(', 'private func renderErrorBanner(')
        self.assertIn('Button("Pricing")', panel)
        self.assertIn('openPricing = true', panel)
        self.assertIn('showSettings = true', panel)
        self.assertIn('ScrollView', panel)
        self.assertNotIn('.cameraUpright()', panel)  # glyph-only transform must not move controls
        self.assertIn('FrameRulerSlot(rect: bounds, rotationDegrees: statusRotationDegrees)', self.content)
        self.assertIn('openPricing: openPricing', self.content)
        self.assertIn('openPricing = false', self.content.split('onDismiss: {', 1)[1])

    def test_unsupported_camera_enters_develop_without_requesting_camera_access(self):
        model = (ROOT / 'App/Modules/CameraCapture/CameraViewModel.swift').read_text()
        activation = section(model, 'private func activateCameraIfNeeded()', 'private func requestMicrophoneAccess()')
        self.assertIn('guard supportsStartupCapture', activation)
        self.assertLess(activation.index('guard supportsStartupCapture'), activation.index('requestCameraAccess(generation:'))
        self.assertIn('usesDevelopOnly = true', activation)
        self.assertIn('cameraViewModel.usesDevelopOnly || cameraMode.selected == .develop', self.content)

    def test_develop_uses_full_settings_sheet_and_hides_unavailable_video(self):
        panel = section(self.content, 'private var developPanel:', 'private func redevelop(')
        self.assertIn('onOpenSettings: openSettings', panel)
        self.assertIn('canReturnToVideo: !cameraViewModel.usesDevelopOnly', panel)
        settings = section(self.content, 'private func openSettings()', 'private var settingsButton:')
        self.assertIn('showSettings = true', settings)
        preview = (ROOT / 'App/Modules/VideoImport/DevelopPreview.swift').read_text()
        header = section(preview, 'private var labHeader:', 'private var stockPicker:')
        self.assertIn('Button(action: onOpenSettings)', header)
        self.assertIn('if canReturnToVideo', header)

    def test_photo_shutter_resolves_current_library_gauge(self):
        callback = self.content.split('onPhotoCapture:', 1)[1].split('photoExposure:', 1)[0]
        self.assertIn('library.lastGauge(for:', callback)
        self.assertRegex(callback, r'takeDevelopmentPhoto\(gauge:\s*gauge\)')

    def test_rescue_uses_requested_ev_in_neutral_meter_coordinates(self):
        body = self.content.split('private var shouldOfferDaylightRescue:', 1)[1].split('\n    }', 1)[0]
        self.assertNotIn('isManualExposure ? 0', body)
        self.assertIn('targetEV: cameraViewModel.liveExposureBias', body)

    def test_photo_and_debug_share_output_interpretation(self):
        renderer = (ROOT / 'App/Modules/ProcessingPipeline/DevelopmentPhotoRenderer.swift').read_text()
        self.assertIn('FilmOutputDisplayConverter.linearImage(fromGamma24: finished)', renderer)

    def test_still_renderer_does_not_apply_orientation_twice(self):
        # Measured: CIRAWFilter returns an already-oriented image, so a second
        # rotation delivers every frame 90 degrees out.
        renderer = (ROOT / 'App/Modules/ProcessingPipeline/DevelopmentPhotoRenderer.swift').read_text()
        self.assertNotIn('oriented(forExifOrientation:', renderer)

    def test_still_capture_sets_the_photo_connection_rotation_before_the_request(self):
        # The DNG's EXIF orientation follows the photo connection's angle, so the
        # angle must be installed on the connection immediately before capturePhoto.
        capture = (ROOT / 'App/Modules/CameraCapture/CameraPhotoCapture.swift').read_text()
        applied = capture.index('        applyCaptureRotation()')
        request = capture.index('output.capturePhoto(with: settings, delegate: self)')
        self.assertLess(applied, request)
        self.assertIn('isVideoRotationAngleSupported(requested)', capture)

    def test_still_capture_manifest_records_requested_applied_and_support(self):
        capture = (ROOT / 'App/Modules/CameraCapture/CameraPhotoCapture.swift').read_text()
        manifest = capture.split('private func writeManifest', 1)[1]
        for key in ('rotationAngleRequested', 'rotationAngleApplied', 'rotationAngleSupported'):
            self.assertIn(f'"{key}"', manifest)

    def test_frozen_tap_orientation_reaches_the_photo_request(self):
        session = (ROOT / 'App/Modules/CameraCapture/CameraSession.swift').read_text()
        self.assertIn('captureRotationAngle(for: frozenOrientation ?? .unknown)', session)
        self.assertIn('controller.capture(rotationAngle: rotationAngle', session)
        view_model = (ROOT / 'App/Modules/CameraCapture/CameraViewModel.swift').read_text()
        self.assertIn('CameraOrientationObserver.shared.deliveryOrientation', view_model)
        self.assertIn('session.captureDevelopmentPhoto(frozenOrientation: frozenOrientation,',
                      view_model)
        # The shutter tap is where the still's lamp settings are read: the lamp is
        # part of the same request as the frozen angle, not a second call.
        self.assertIn('flash: flashStore.settings', view_model)

    def test_every_pending_still_resume_carries_the_frozen_angle(self):
        controller = (ROOT / 'App/Modules/CameraCapture/DevelopmentPhotoController.swift').read_text()
        self.assertGreaterEqual(controller.count('rotationAngle: pending.rotationAngle'), 3)
        self.assertIn('rotationAngle: rotationAngle', controller)

    def test_focus_area_reset_moves_indicator_and_device_together(self):
        view_model = (ROOT / 'App/Modules/CameraCapture/CameraViewModel.swift').read_text()
        body = section(view_model, 'func resetFocusAreaToCenter()', '\n    }')
        self.assertIn('setMeteringPoint(', body)
        self.assertIn('session.recenterFocusAndExposurePoint()', body)

    def test_focus_points_of_interest_written_in_one_place(self):
        # The tap path and the switch reset must share the device write; a second
        # copy of the point assignments is how the box and the sensor drift apart.
        session = (ROOT / 'App/Modules/CameraCapture/CameraSession.swift').read_text()
        self.assertEqual(session.count('device.focusPointOfInterest = point'), 1)
        self.assertEqual(session.count('device.exposurePointOfInterest = point'), 1)
        self.assertEqual(session.count('.focusPointOfInterest = '), 1)
        self.assertEqual(session.count('.exposurePointOfInterest = '), 1)
        recenter = section(session, 'func recenterFocusAndExposurePoint()', '\n    }')
        self.assertIn('writeFocusAndExposurePoint(', recenter)

    def test_focus_area_reset_keeps_manual_locks_and_white_balance(self):
        session = (ROOT / 'App/Modules/CameraCapture/CameraSession.swift').read_text()
        recenter = section(session, 'func recenterFocusAndExposurePoint()', '\n    }')
        # A switch reset must not drop a held exposure pin or re-pin the film
        # shutter; it moves the metering area only.
        self.assertNotIn('invalidateMetering()', recenter)
        self.assertNotIn('pinShutterToFilm()', recenter)
        self.assertNotIn('applyWhiteBalanceLock', recenter)
        helper = section(session, 'private func writeFocusAndExposurePoint(', '\n    }')
        self.assertIn('CameraManualFocusPolicy.allowsAutofocusOnTap(', helper)
        self.assertNotIn('exposureMode =', helper)
        self.assertNotIn('focusMode = .locked', helper)

    def test_lens_switch_resets_only_after_a_successful_real_switch(self):
        view_model = (ROOT / 'App/Modules/CameraCapture/CameraViewModel.swift').read_text()
        body = section(view_model, 'func selectLens(_ lens: CameraLens',
                       'private func restoreExposureAfterLensSwitch')
        self.assertEqual(body.count('resetFocusAreaToCenter()'), 1)
        reset_at = body.index('resetFocusAreaToCenter()')
        self.assertGreater(reset_at, body.index('if error == nil {'))
        self.assertGreater(reset_at, body.index('previousLens != lens'))
        self.assertGreater(reset_at, body.index('session.selectCamera(lens, photoIntent: isDevelopmentPhotoMode)'))

    def test_aperture_read_reports_the_video_intent_not_the_idle_device(self):
        # The shared idle still profile holds Auto on the device while Video's
        # choice waits for the take, so the poll must not overwrite that choice.
        view_model = (ROOT / 'App/Modules/CameraCapture/CameraViewModel.swift').read_text()
        # Both reads — the 0.5s poll and the shared-idle snapshot callback — must
        # use the same intent, or one overwrites the choice between the other and
        # the control flickers between the device iris and the selection.
        self.assertEqual(
            view_model.count('session.readApertureSnapshot(videoIntent: !isDevelopmentPhotoMode)'), 2)
        self.assertNotIn('session.readApertureSnapshot(videoIntent: false)', view_model)
        session = (ROOT / 'App/Modules/CameraCapture/CameraSession.swift').read_text()
        body = section(session, 'func readApertureSnapshot(', '/// A Gray-World estimate')
        self.assertIn('CameraAperturePolicy.reportedSelection(', body)
        self.assertIn('sharedIdleLeaseActive: self.sharedIdleLeaseActive', body)

    def test_photo_mode_switch_is_a_project_configuration(self):
        # The on/off switch lives in project.yml per configuration, is copied
        # into Info.plist under the key the policy reads, and is read there
        # rather than from a stored preference.
        project = (ROOT / 'project.yml').read_text()
        self.assertEqual(project.count('PHOTO_MODE_ENABLED: YES'), 3)
        self.assertIn('PhotoModeEnabled: $(PHOTO_MODE_ENABLED)', project)
        policy = (ROOT / 'App/Modules/CameraCapture/DevelopmentPhotoFeature.swift').read_text()
        self.assertIn('infoPlistKey = "PhotoModeEnabled"', policy)
        self.assertIn('object(forInfoDictionaryKey: infoPlistKey)', policy)

    def test_video_fallback_swaps_the_session_input(self):
        # The still profile's own entry transaction normally swaps the video
        # input. A fallback install is handed a sensor the session has never
        # held, so it must swap it itself or the preview, the recording and the
        # lens row disagree about which camera is live.
        session = (ROOT / 'App/Modules/CameraCapture/CameraSession.swift').read_text()
        body = section(session, 'private func installSharedVideoOnQueue(',
                       'private func launchSharedVideoRequest')
        self.assertIn('explicit.uniqueID != activeDevice?.uniqueID', body)
        self.assertLess(body.index('try addDevice(explicit)'),
                        body.index('session.sessionPreset = .inputPriority'))

    def test_photo_mode_change_resets_only_after_the_switch_commits(self):
        view_model = (ROOT / 'App/Modules/CameraCapture/CameraViewModel.swift').read_text()
        body = section(view_model, 'func setDevelopmentPhotoMode(_ enabled: Bool',
                       'private func presentPhotoExposure')
        self.assertEqual(body.count('resetFocusAreaToCenter()'), 1)
        self.assertGreater(body.index('resetFocusAreaToCenter()'),
                           body.index('isDevelopmentPhotoMode = enabled'))
        self.assertGreater(body.index('resetFocusAreaToCenter()'),
                           body.index('guard enabled != isDevelopmentPhotoMode'))

    def test_content_view_resets_on_a_committed_non_photo_mode_change(self):
        body = section(self.content, 'private func selectCameraMode(_ mode: CameraMode)',
                       'private func controlBarHorizontalInset')
        self.assertIn('cameraViewModel.resetFocusAreaToCenter()', body)
        reset_at = body.rindex('cameraViewModel.resetFocusAreaToCenter()')
        self.assertGreater(reset_at, body.index('cameraMode.select(mode, enabled: true'))

    def test_held_aperture_with_a_floating_iso_resolves_the_gain(self):
        # Reported: 0 EV metered at f/8, then f/4.0, and the meter sat at the
        # aperture delta because the pre-change ISO was written again. A held
        # aperture with a floating ISO must resolve gain from the metered
        # baseline and report a target the ISO range cannot reach.
        controller = (ROOT / 'App/Modules/CameraCapture/DevelopmentPhotoController.swift').read_text()
        apply = section(controller, 'private func applyCurrentIntent()',
                        'let iso = isoLocked ? (pinnedISO ?? device.iso) : device.iso')
        self.assertIn('resolvedISO(for: aperture)', apply)
        resolve = section(controller, 'private func resolvedISO(for aperture: Float)',
                          'private func meteredBaseline')
        self.assertIn('PhotoApertureExposurePolicy.resolveISO(', resolve)
        self.assertIn('targetLimited = resolution.targetLimited', resolve)
        self.assertIn('apertureBaseline = nil', section(controller, 'func restoreIntent(',
                                                        'func setISO('))

    def test_aperture_resolution_scales_gain_by_the_iris_and_the_ev_delta(self):
        policy = (ROOT / 'App/Modules/CameraCapture/PhotoExposurePolicy.swift').read_text()
        body = section(policy, 'static func resolveISO(baseline:',
                       'enum PhotoExposurePolicyError')
        self.assertIn('Double(aperture) / Double(baseline.aperture)', body)
        self.assertIn('pow(2.0, Double(ev - baseline.ev))', body)
        self.assertIn('targetLimited:', body)

    def test_debug_snapshots_selected_gauge(self):
        body = self.content.split('private func openDebugFrame()', 1)[1].split('\n    }', 1)[0]
        self.assertIn('library.lastGauge(for:', body)
        self.assertIn('overridingGauge(gauge)', body)


if __name__ == '__main__':
    unittest.main()