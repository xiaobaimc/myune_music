import 'package:flutter_test/flutter_test.dart';

import 'package:myune_music/window/taskbar_controller.dart';

void main() {
  group('TaskbarController.computeProgressFraction', () {
    test('returns null when total duration is zero or negative', () {
      expect(
        TaskbarController.computeProgressFraction(
          const Duration(seconds: 10),
          Duration.zero,
        ),
        isNull,
      );
      expect(
        TaskbarController.computeProgressFraction(
          const Duration(seconds: 10),
          const Duration(seconds: -5),
        ),
        isNull,
      );
    });

    test('computes normalized fraction within [0.0, 1.0]', () {
      expect(
        TaskbarController.computeProgressFraction(
          Duration.zero,
          const Duration(seconds: 200),
        ),
        0.0,
      );
      expect(
        TaskbarController.computeProgressFraction(
          const Duration(seconds: 50),
          const Duration(seconds: 200),
        ),
        closeTo(0.25, 1e-9),
      );
      expect(
        TaskbarController.computeProgressFraction(
          const Duration(seconds: 200),
          const Duration(seconds: 200),
        ),
        1.0,
      );
    });

    test('clamps negative and overflowing positions safely', () {
      expect(
        TaskbarController.computeProgressFraction(
          const Duration(seconds: -3),
          const Duration(seconds: 100),
        ),
        0.0,
      );
      expect(
        TaskbarController.computeProgressFraction(
          const Duration(seconds: 120),
          const Duration(seconds: 100),
        ),
        1.0,
      );
    });
  });
}
