import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../../core/i18n/i18n.dart';
import '../../../core/theme/app_colors.dart';
import 'route_map.dart' show LatLngPair;

/// A place found by name.
class Place {
  const Place(this.name, this.detail, this.point);

  final String name;

  /// "Mysuru, Karnataka".
  final String detail;
  final LatLngPair point;
}

/// Thrown when places can't be looked up (no internet, server down).
class PlaceSearchFailure implements Exception {
  const PlaceSearchFailure();
}

/// Looks places up by name, nearest to [near] first. Overridden in tests.
typedef PlaceFinder = Future<List<Place>> Function(String query, LatLngPair? near);

/// Nominatim, OpenStreetMap's own geocoder. Its usage policy allows a
/// search when the user asks for one (not on every key), at most one a
/// second, with an identifying User-Agent; results near [near] come first.
Future<List<Place>> nominatimSearch(String query, LatLngPair? near) async {
  final q = query.trim();
  if (q.length < 2) return const [];
  final url = Uri.https('nominatim.openstreetmap.org', '/search', {
    'q': q,
    'format': 'jsonv2',
    'limit': '6',
    'addressdetails': '1',
    'accept-language': 'en',
    if (near != null)
      'viewbox': [
        near.$2 - 0.6,
        near.$1 + 0.6,
        near.$2 + 0.6,
        near.$1 - 0.6,
      ].map((v) => v.toStringAsFixed(4)).join(','),
  });
  final http.Response res;
  try {
    res = await http
        .get(url, headers: {'User-Agent': 'FittArc/1.0 (com.GetYr_io.FittArc; https://fittarc.in)'})
        .timeout(const Duration(seconds: 10));
  } catch (_) {
    throw const PlaceSearchFailure();
  }
  if (res.statusCode != 200) throw const PlaceSearchFailure();
  try {
    return [for (final j in (jsonDecode(res.body) as List<dynamic>).cast<Map<String, dynamic>>()) ?_nominatim(j)];
  } catch (_) {
    throw const PlaceSearchFailure();
  }
}

Place? _nominatim(Map<String, dynamic> j) {
  final lat = double.tryParse('${j['lat']}'), lon = double.tryParse('${j['lon']}');
  if (lat == null || lon == null) return null;
  final display = j['display_name'] as String? ?? '';
  final name = (j['name'] as String?)?.trim();
  final parts = display.split(', ');
  final title = name == null || name.isEmpty ? parts.first : name;
  final detail = parts.where((p) => p != title && !RegExp(r'^\d+$').hasMatch(p)).take(3).join(', ');
  return Place(title, detail, (lat, lon));
}

final placeFinderProvider = Provider<PlaceFinder>((ref) => nominatimSearch);

/// A search box: type a place and press Search (or Enter) to see matches.
/// At most one lookup a second; slow or stale answers are dropped.
class PlaceSearchBox extends ConsumerStatefulWidget {
  const PlaceSearchBox({super.key, required this.onPick, this.near, this.hint = 'Search a place', this.onActive});

  final void Function(Place place) onPick;

  /// Where to look first (the map's centre or the user).
  final LatLngPair? near;
  final String hint;

  /// Told when the box starts or stops being in use (typing or showing
  /// results), so the screen can make room above the keyboard.
  final void Function(bool active)? onActive;

  @override
  ConsumerState<PlaceSearchBox> createState() => PlaceSearchBoxState();
}

class PlaceSearchBoxState extends ConsumerState<PlaceSearchBox> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  int _query = 0;
  List<Place> _results = const [];
  bool _loading = false;
  String? _note;
  bool _wasActive = false;

  bool get active => _focus.hasFocus || _results.isNotEmpty || _note != null || _loading;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_report);
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _report() {
    if (!mounted) return;
    setState(() {});
    final a = active;
    if (a != _wasActive) {
      _wasActive = a;
      widget.onActive?.call(a);
    }
  }

  /// Closes the keyboard and the results. Returns false when there was
  /// nothing to close (so Back can leave the screen).
  bool dismiss() {
    if (!active) return false;
    _query++;
    _focus.unfocus();
    _results = const [];
    _note = null;
    _loading = false;
    _report();
    return true;
  }

  Future<void> _search() async {
    final q = _text.text.trim();
    if (q.length < 2) return;
    final wait = const Duration(seconds: 1) - DateTime.now().difference(_lastSent);
    if (wait > Duration.zero) await Future<void>.delayed(wait);
    if (!mounted) return;
    final run = ++_query;
    _lastSent = DateTime.now();
    _loading = true;
    _note = null;
    _report();
    try {
      final r = await ref.read(placeFinderProvider)(q, widget.near).timeout(const Duration(seconds: 12));
      if (!mounted || run != _query) return;
      _results = r;
      _note = r.isEmpty ? 'No places found. Try another name, or tap the map.' : null;
    } catch (_) {
      if (!mounted || run != _query) return;
      _results = const [];
      _note = "Couldn't search right now. Check your internet, or tap the map instead.";
    } finally {
      if (mounted && run == _query) {
        _loading = false;
        _report();
      }
    }
  }

  void _pick(Place p) {
    _query++;
    _focus.unfocus();
    _text.text = p.name;
    _results = const [];
    _note = null;
    _loading = false;
    _report();
    widget.onPick(p);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _text,
          focusNode: _focus,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _search(),
          decoration: InputDecoration(
            isDense: true,
            hintText: tr(widget.hint),
            prefixIcon: const Icon(Icons.place_outlined),
            suffixIcon: _loading
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : IconButton(
                    tooltip: tr('Search'),
                    icon: const Icon(Icons.search_rounded),
                    onPressed: _text.text.trim().length < 2 ? null : _search,
                  ),
          ),
        ),
        if (_note != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_note!, style: text.bodySmall),
          ),
        if (_results.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: Material(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                children: [
                  for (final p in _results)
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.place_rounded, color: AppColors.primary),
                      title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: p.detail.isEmpty ? null : Text(p.detail, maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => _pick(p),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
