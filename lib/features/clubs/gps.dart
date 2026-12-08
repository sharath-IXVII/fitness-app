import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import 'domain/club_challenge.dart';

/// Why location can't be used, in plain words; null when it's ready.
typedef LocationCheck = Future<String?> Function();

/// The phone's GPS for club challenges. Overridden in tests.
class Gps {
  const Gps();

  /// Asks for location if needed.
  Future<String?> ensure() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return 'Turn on Location (GPS) in your phone settings, then try again.';
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
      if (p == LocationPermission.denied) return 'Allow location so FittArc can measure your route.';
      if (p == LocationPermission.deniedForever) {
        return 'Location is blocked for FittArc. Allow it in Settings → Apps → FittArc → Permissions.';
      }
      // "Approximate" location is off by hundreds of metres: useless for a route.
      if (await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.reduced) {
        return 'Turn on "Precise location" for FittArc so your distance is measured accurately.';
      }
      return null;
    } catch (e) {
      debugPrint('location check failed: $e');
      return "Couldn't use location on this phone.";
    }
  }

  /// Whether Location (GPS) is switched on in the phone's settings.
  Future<bool> locationOn() async {
    try {
      return await Geolocator.isLocationServiceEnabled();
    } catch (_) {
      return true;
    }
  }

  /// Opens the phone's Location settings so the user can switch it on.
  Future<void> openLocationSettings() async {
    try {
      await Geolocator.openLocationSettings();
    } catch (_) {}
  }

  Future<GpsFix?> current() async {
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, timeLimit: Duration(seconds: 20)),
      );
      return GpsFix(p.latitude, p.longitude, p.accuracy, p.timestamp);
    } catch (_) {
      return null;
    }
  }

  /// Readings while the challenge runs. On Android a notification keeps
  /// tracking going when the screen is off.
  Stream<GpsFix> track() {
    final settings = defaultTargetPlatform == TargetPlatform.android
        ? AndroidSettings(
            // Google's fused location (GPS + Wi-Fi + motion sensors), every
            // second; the tracker drops noisy or impossible readings.
            accuracy: LocationAccuracy.bestForNavigation,
            forceLocationManager: false,
            distanceFilter: 2,
            intervalDuration: const Duration(seconds: 1),
            foregroundNotificationConfig: const ForegroundNotificationConfig(
              notificationTitle: 'FittArc challenge running',
              notificationText: 'Measuring your route. Open FittArc to see your progress.',
              enableWakeLock: true,
            ),
          )
        : const LocationSettings(accuracy: LocationAccuracy.bestForNavigation, distanceFilter: 2);
    return Geolocator.getPositionStream(locationSettings: settings).map(
      (p) => GpsFix(p.latitude, p.longitude, p.accuracy, p.timestamp, speed: p.speed, speedAccuracy: p.speedAccuracy),
    );
  }
}

final gpsProvider = Provider<Gps>((ref) => const Gps());
