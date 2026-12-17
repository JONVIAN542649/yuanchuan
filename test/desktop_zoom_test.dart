import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:local_file_drop/services/app_state.dart';

void main() {
  test('effectiveDesktopUiScale returns clamped baseScale when not maximized', () {
    expect(
      effectiveDesktopUiScale(
        baseScale: 1.0,
        autoZoomOnMaximize: true,
        maximized: false,
        mode: DisplayMode.full,
        windowSize: const Size(1920, 1080),
      ),
      1.0,
    );
    expect(
      effectiveDesktopUiScale(
        baseScale: 1.2,
        autoZoomOnMaximize: true,
        maximized: false,
        mode: DisplayMode.full,
        windowSize: const Size(1920, 1080),
      ),
      1.2,
    );
    expect(
      effectiveDesktopUiScale(
        baseScale: 0.5,
        autoZoomOnMaximize: true,
        maximized: false,
        mode: DisplayMode.full,
        windowSize: const Size(1920, 1080),
      ),
      0.85,
    );
    expect(
      effectiveDesktopUiScale(
        baseScale: 2.0,
        autoZoomOnMaximize: true,
        maximized: false,
        mode: DisplayMode.full,
        windowSize: const Size(1920, 1080),
      ),
      1.5,
    );
  });

  test('effectiveDesktopUiScale boosts proportionally when maximized in full mode', () {
    expect(
      effectiveDesktopUiScale(
        baseScale: 1.0,
        autoZoomOnMaximize: true,
        maximized: true,
        mode: DisplayMode.full,
        windowSize: const Size(1920, 1080),
      ),
      closeTo(1.20, 1e-6),
    );
    expect(
      effectiveDesktopUiScale(
        baseScale: 1.0,
        autoZoomOnMaximize: true,
        maximized: true,
        mode: DisplayMode.full,
        windowSize: const Size(1440, 900),
      ),
      closeTo(1.15, 1e-6),
    );
    expect(
      effectiveDesktopUiScale(
        baseScale: 1.0,
        autoZoomOnMaximize: true,
        maximized: true,
        mode: DisplayMode.full,
        windowSize: const Size(1280, 720),
      ),
      closeTo(1.08, 1e-6),
    );
  });

  test('effectiveDesktopUiScale respects toggle, panel mode, and upper clamp', () {
    expect(
      effectiveDesktopUiScale(
        baseScale: 1.1,
        autoZoomOnMaximize: false,
        maximized: true,
        mode: DisplayMode.full,
        windowSize: const Size(1920, 1080),
      ),
      1.1,
    );
    expect(
      effectiveDesktopUiScale(
        baseScale: 1.0,
        autoZoomOnMaximize: true,
        maximized: true,
        mode: DisplayMode.panel,
        windowSize: const Size(1920, 1080),
      ),
      1.0,
    );
    expect(
      effectiveDesktopUiScale(
        baseScale: 1.5,
        autoZoomOnMaximize: true,
        maximized: true,
        mode: DisplayMode.full,
        windowSize: const Size(1920, 1080),
      ),
      1.65,
    );
  });
}
