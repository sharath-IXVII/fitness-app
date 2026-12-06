import 'package:fitalarm/features/workout/domain/exercise.dart';
import 'package:fitalarm/features/workout/domain/rep_counter.dart';
import 'package:fitalarm/features/workout/domain/routine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_pose_detection/google_mlkit_pose_detection.dart';

import 'rep_counter_test.dart' show standing;

PoseLandmark _lm(PoseLandmarkType t, double x, double y) => PoseLandmark(type: t, x: x, y: y, z: 0, likelihood: 0.95);

/// Front view, standing; [leftLift]/[rightLift] raise each knee towards hip
/// height (0 = hanging, 1 = at the hip).
Landmarks knees(double leftLift, double rightLift) {
  const shoulderY = 100.0, hipY = 250.0, torso = 150.0;
  double kneeY(double lift) => hipY + torso * 0.9 - lift * torso * 0.75;
  return {
    PoseLandmarkType.leftShoulder: _lm(PoseLandmarkType.leftShoulder, 160, shoulderY),
    PoseLandmarkType.rightShoulder: _lm(PoseLandmarkType.rightShoulder, 240, shoulderY),
    PoseLandmarkType.leftHip: _lm(PoseLandmarkType.leftHip, 170, hipY),
    PoseLandmarkType.rightHip: _lm(PoseLandmarkType.rightHip, 230, hipY),
    PoseLandmarkType.leftKnee: _lm(PoseLandmarkType.leftKnee, 170, kneeY(leftLift)),
    PoseLandmarkType.rightKnee: _lm(PoseLandmarkType.rightKnee, 230, kneeY(rightLift)),
  };
}

void main() {
  test('alarm routines never ask for push-ups, knee push-ups or other hard-to-see moves', () {
    for (final r in Routine.presets) {
      final a = r.forAlarm();
      expect(a.steps, isNotEmpty, reason: r.name);
      for (final s in a.steps) {
        expect(s.exercise.alarmFriendly, isTrue, reason: '${r.name}: ${s.exercise}');
        expect(s.target, greaterThan(0));
      }
    }
    expect(Routine.gentle.forAlarm().steps.map((s) => s.exercise), [Exercise.squat]);
    expect(Exercise.kneePushUp.alarmFriendly, isFalse);
    expect(Exercise.pushUp.alarmFriendly, isFalse);
  });

  test('a comfortable (not deep) squat counts', () {
    final c = SquatCounter();
    var t = 0;
    for (var rep = 0; rep < 3; rep++) {
      // About 15 camera frames per rep, bottoming out at 110°.
      for (final angle in <double>[175.0, 160, 145, 130, 118, 112, 110, 110, 112, 125, 140, 155, 168, 175, 175]) {
        c.update(standing(kneeAngle: angle), Duration(milliseconds: t += 80));
      }
    }
    expect(c.reps, 3);
  });

  test('a modest jumping jack counts', () {
    final c = JumpingJackCounter();
    var t = 0;
    for (var rep = 0; rep < 5; rep++) {
      c.update(standing(), Duration(milliseconds: t += 250));
      // Feet 1.25 shoulder widths apart.
      c.update(standing(armsUp: true, feetApart: 100), Duration(milliseconds: t += 250));
      c.update(standing(), Duration(milliseconds: t += 250));
    }
    expect(c.reps, 5);
  });

  test('high knees count each leg, even at a quick pace, from about two thirds of hip height', () {
    final c = HighKneesCounter();
    var t = 0;
    for (var i = 0; i < 5; i++) {
      c.update(knees(0, 0), Duration(milliseconds: t += 120));
      c.update(knees(0.75, 0), Duration(milliseconds: t += 120));
      c.update(knees(0, 0), Duration(milliseconds: t += 120));
      c.update(knees(0, 0.75), Duration(milliseconds: t += 120));
    }
    expect(c.reps, 10);
  });
}
