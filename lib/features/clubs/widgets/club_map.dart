import 'dart:convert';
import 'dart:math' as math;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../../../core/theme/app_colors.dart';
import '../domain/club_challenge.dart';
import 'route_map.dart' show LatLngPair;

LatLng _ll(LatLngPair p) => LatLng(p.$1, p.$2);

/// A real map (OpenStreetMap tiles) with the club route, the member's own
/// track, start (green) and finish (red) pins, and where they are now.
///
/// With [follow] the map keeps the member in view as they move; otherwise it
/// fits the route. [onTap] makes the map pickable (creating a group run).
class ClubMap extends StatefulWidget {
  const ClubMap({
    super.key,
    this.plan = const [],
    this.route = const [],
    this.start,
    this.finish,
    this.me,
    this.follow = false,
    this.onTap,
    this.center,
    this.interactive = true,
    this.checkpoints = const [],
    this.passed = const {},
    this.focus,
    this.onMoved,
  });

  /// When this changes, the map flies there (a searched place).
  final LatLngPair? focus;

  /// Called with the centre of the map whenever it's moved.
  final void Function(LatLngPair center)? onMoved;

  /// Numbered checkpoints between the start and the finish.
  final List<LatLngPair> checkpoints;

  /// Indexes of the checkpoints already passed (shown with a tick).
  final Set<int> passed;

  final List<LatLngPair> plan;
  final List<LatLngPair> route;
  final LatLngPair? start;
  final LatLngPair? finish;
  final LatLngPair? me;
  final bool follow;
  final void Function(LatLngPair point)? onTap;

  /// Where to look when there is nothing to show yet.
  final LatLngPair? center;
  final bool interactive;

  @override
  State<ClubMap> createState() => _ClubMapState();
}

class _ClubMapState extends State<ClubMap> {
  final _controller = MapController();
  bool _ready = false;

  List<LatLngPair> get _all => [
    ...widget.plan,
    ...widget.route,
    ...widget.checkpoints,
    ?widget.start,
    ?widget.finish,
    ?widget.me,
  ];

  CameraFit? get _fit {
    final pts = _all;
    if (pts.length < 2) return null;
    final bounds = LatLngBounds.fromPoints([for (final p in pts) _ll(p)]);
    // A single place (start == finish): don't zoom in to the street level max.
    return CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(36), maxZoom: 17);
  }

  @override
  void didUpdateWidget(ClubMap old) {
    super.didUpdateWidget(old);
    if (!_ready) return;
    if (widget.focus != null && widget.focus != old.focus) {
      _controller.move(_ll(widget.focus!), math.max(_controller.camera.zoom, 16));
    } else if (widget.follow && widget.me != null && widget.me != old.me) {
      _controller.move(_ll(widget.me!), _controller.camera.zoom < 15 ? 16 : _controller.camera.zoom);
    } else if (!widget.follow &&
        widget.onTap == null &&
        (widget.plan.length != old.plan.length || widget.route.length != old.route.length)) {
      final f = _fit;
      if (f != null) _controller.fitCamera(f);
    }
  }

  @override
  Widget build(BuildContext context) {
    final centre = widget.me ?? widget.start ?? widget.center ?? (widget.plan.isEmpty ? null : widget.plan.first);
    return FlutterMap(
      mapController: _controller,
      options: MapOptions(
        initialCenter: centre == null ? const LatLng(12.9716, 77.5946) : _ll(centre),
        initialZoom: centre == null ? 11 : 15,
        initialCameraFit: widget.follow ? null : _fit,
        onMapReady: () => _ready = true,
        onPositionChanged: widget.onMoved == null
            ? null
            : (camera, _) => widget.onMoved!((camera.center.latitude, camera.center.longitude)),
        onTap: widget.onTap == null ? null : (_, p) => widget.onTap!((p.latitude, p.longitude)),
        interactionOptions: InteractionOptions(
          flags: widget.interactive ? InteractiveFlag.all & ~InteractiveFlag.rotate : InteractiveFlag.none,
        ),
      ),
      children: [
        // No map pictures in widget tests (no network, no cache folder).
        if (!_inTests)
          TileLayer(
            // FittArc's own map look: muted greyscale streets washed in the
            // app's colours, so the route and pins stand out.
            // One colour filter per tile (the brand look and the tint in a
            // single matrix): two nested filters cost a layer each.
            tileBuilder: (context, tile, _) => ColorFiltered(colorFilter: _tileFilter, child: tile),
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.GetYr_io.FittArc',
            maxZoom: 19,
          ),
        PolylineLayer(
          polylines: [
            if (widget.plan.length > 1)
              Polyline(
                points: [for (final p in widget.plan) _ll(p)],
                strokeWidth: 7,
                color: AppColors.accent.withValues(alpha: 0.55),
              ),
            if (widget.route.length > 1)
              Polyline(
                points: [for (final p in widget.route) _ll(p)],
                strokeWidth: 5,
                color: AppColors.primary,
                borderStrokeWidth: 1.5,
                borderColor: Colors.white,
              ),
          ],
        ),
        MarkerLayer(
          markers: [
            if (widget.start ?? (widget.plan.isEmpty ? null : widget.plan.first) case final s?)
              Marker(point: _ll(s), width: 30, height: 30, child: const _Pin(Color(0xFF2E8B57), Icons.flag_rounded)),
            if (widget.finish ?? (widget.plan.length < 2 ? null : widget.plan.last) case final f?)
              Marker(
                point: _ll(f),
                width: 30,
                height: 30,
                child: const _Pin(Color(0xFFC0392B), Icons.sports_score_rounded),
              ),
            for (final (i, cp) in widget.checkpoints.indexed)
              Marker(
                point: _ll(cp),
                width: 28,
                height: 28,
                child: _Checkpoint(i + 1, passed: widget.passed.contains(i)),
              ),
            if (widget.me case final m?)
              Marker(
                point: _ll(m),
                width: 22,
                height: 22,
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E88E5),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3),
                    boxShadow: const [BoxShadow(blurRadius: 6, color: Colors.black26)],
                  ),
                ),
              ),
          ],
        ),
        const FittArcMapLabel(),
        SimpleAttributionLayer.singleLink(text: '© OpenStreetMap contributors'),
      ],
    );
  }
}

/// Desaturates and lightens map tiles (keeps a hint of colour for parks and
/// water), then mixes in 10% of the app's colour.
ColorFilter get _tileFilter {
  final c = AppColors.primary;
  if (_cached?.$1 == c) return _cached!.$2;
  const m = [
    [0.45, 0.35, 0.08, 30.0],
    [0.30, 0.50, 0.08, 30.0],
    [0.30, 0.35, 0.25, 34.0],
  ];
  const keep = 0.9;
  final tint = [c.r * 255 * 0.1, c.g * 255 * 0.1, c.b * 255 * 0.1];
  final f = ColorFilter.matrix([
    for (var i = 0; i < 3; i++) ...[m[i][0] * keep, m[i][1] * keep, m[i][2] * keep, 0, m[i][3] * keep + tint[i]],
    0,
    0,
    0,
    1,
    0,
  ]);
  _cached = (c, f);
  return f;
}

(Color, ColorFilter)? _cached;

/// "FITTARC" in a corner of every FittArc map: the name in text only.
class FittArcMapLabel extends StatelessWidget {
  const FittArcMapLabel({super.key, this.alignment = Alignment.bottomLeft});

  final Alignment alignment;

  @override
  Widget build(BuildContext context) => Align(
    alignment: alignment,
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(6)),
        child: Text(
          'FITTARC',
          style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.w900, fontSize: 11, letterSpacing: 2),
        ),
      ),
    ),
  );
}

final _inTests = !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

class _Pin extends StatelessWidget {
  const _Pin(this.color, this.icon);

  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 2),
      boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black26)],
    ),
    child: Icon(icon, color: Colors.white, size: 16),
  );
}

/// A numbered checkpoint pin; a tick once it's passed.
class _Checkpoint extends StatelessWidget {
  const _Checkpoint(this.n, {required this.passed});

  final int n;
  final bool passed;

  @override
  Widget build(BuildContext context) => Container(
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: passed ? const Color(0xFF2E8B57) : AppColors.amber,
      shape: BoxShape.circle,
      border: Border.all(color: Colors.white, width: 2),
      boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black26)],
    ),
    child: passed
        ? const Icon(Icons.check_rounded, color: Colors.white, size: 16)
        : Text(
            '$n',
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 13),
          ),
  );
}

/// A route along roads through every point of [stops] in order (start,
/// checkpoints, finish), one leg at a time.
Future<List<LatLngPair>> routeThrough(RouteFinder find, List<LatLngPair> stops) async {
  if (stops.length < 2) return stops;
  final legs = await Future.wait([for (var i = 1; i < stops.length; i++) find(stops[i - 1], stops[i])]);
  return [for (final (i, leg) in legs.indexed) ...(i == 0 ? leg : leg.skip(1))];
}

/// Finds a walking/running route along roads and paths between two points.
/// Overridden in tests.
typedef RouteFinder = Future<List<LatLngPair>> Function(LatLngPair from, LatLngPair to);

/// Uses the free OpenStreetMap routing service (FOSSGIS, foot profile).
/// Falls back to a straight line when it can't be reached.
Future<List<LatLngPair>> osmFootRoute(LatLngPair from, LatLngPair to) async {
  try {
    final url = Uri.parse(
      'https://routing.openstreetmap.de/routed-foot/route/v1/foot/'
      '${from.$2},${from.$1};${to.$2},${to.$1}?overview=full&geometries=geojson',
    );
    final res = await http
        .get(url, headers: {'User-Agent': 'FittArc (com.GetYr_io.FittArc)'})
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return [from, to];
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    final routes = j['routes'] as List<dynamic>?;
    if (routes == null || routes.isEmpty) return [from, to];
    final coords = ((routes.first as Map<String, dynamic>)['geometry'] as Map<String, dynamic>)['coordinates'] as List;
    final pts = [for (final c in coords.cast<List<dynamic>>()) ((c[1] as num).toDouble(), (c[0] as num).toDouble())];
    return pts.length < 2 ? [from, to] : [from, ...pts, to];
  } catch (_) {
    return [from, to];
  }
}

final routeFinderProvider = Provider<RouteFinder>((ref) => osmFootRoute);

/// Thins a route to at most [max] points (Firestore keeps up to 200),
/// always keeping the first and last.
List<LatLngPair> thinRoute(List<LatLngPair> r, {int max = 190}) {
  if (r.length <= max) return r;
  final step = (r.length - 1) / (max - 1);
  return [for (var i = 0; i < max; i++) r[(i * step).round().clamp(0, r.length - 1)]];
}

/// Length of [r] in metres.
double pathLength(List<LatLngPair> r) {
  var m = 0.0;
  for (var i = 1; i < r.length; i++) {
    m += distanceBetween(r[i - 1], r[i]);
  }
  return m;
}
