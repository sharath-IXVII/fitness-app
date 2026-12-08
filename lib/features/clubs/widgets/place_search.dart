import 'dart:async';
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

/// Photon (komoot), the OpenStreetMap geocoder built for type-ahead search.
Future<List<Place>> photonSearch(String query, LatLngPair? near) async {
  final q = query.trim();
  if (q.length < 3) return const [];
  final url = Uri.https('photon.komoot.io', '/api/', {
    'q': q,
    'limit': '6',
    'lang': 'en',
    if (near != null) 'lat': near.$1.toStringAsFixed(4),
    if (near != null) 'lon': near.$2.toStringAsFixed(4),
  });
  final http.Response res;
  try {
    res = await http
        .get(url, headers: {'User-Agent': 'FittArc (com.GetYr_io.FittArc)'})
        .timeout(const Duration(seconds: 8));
  } catch (_) {
    throw const PlaceSearchFailure();
  }
  if (res.statusCode != 200) throw const PlaceSearchFailure();
  try {
    final features = (jsonDecode(res.body) as Map<String, dynamic>)['features'] as List<dynamic>;
    return [for (final f in features.cast<Map<String, dynamic>>()) ?_place(f)];
  } catch (_) {
    throw const PlaceSearchFailure();
  }
}

Place? _place(Map<String, dynamic> f) {
  final c = (f['geometry'] as Map<String, dynamic>?)?['coordinates'] as List<dynamic>?;
  final p = f['properties'] as Map<String, dynamic>? ?? const {};
  if (c == null || c.length < 2) return null;
  final name = (p['name'] ?? p['street'] ?? p['city']) as String?;
  if (name == null) return null;
  final detail = [
    for (final k in const ['street', 'district', 'city', 'state', 'country'])
      if (p[k] is String && p[k] != name) p[k] as String,
  ].take(3).join(', ');
  return Place(name, detail, ((c[1] as num).toDouble(), (c[0] as num).toDouble()));
}

final placeFinderProvider = Provider<PlaceFinder>((ref) => photonSearch);

/// A search box with suggestions as you type. Waits for a pause in typing
/// and sends at most one lookup a second; slow or stale answers are dropped.
class PlaceSearchBox extends ConsumerStatefulWidget {
  const PlaceSearchBox({super.key, required this.onPick, this.near, this.hint = 'Search a place'});

  final void Function(Place place) onPick;

  /// Where to look first (the map's centre or the user).
  final LatLngPair? near;
  final String hint;

  @override
  ConsumerState<PlaceSearchBox> createState() => _PlaceSearchBoxState();
}

class _PlaceSearchBoxState extends ConsumerState<PlaceSearchBox> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  int _query = 0;
  List<Place> _results = const [];
  bool _loading = false;
  String? _note;

  @override
  void dispose() {
    _debounce?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String q) {
    _debounce?.cancel();
    if (q.trim().length < 3) {
      setState(() {
        _results = const [];
        _note = null;
        _loading = false;
      });
      return;
    }
    // A pause in typing, and never more than one lookup a second.
    final wait = const Duration(milliseconds: 1000) - DateTime.now().difference(_lastSent);
    final delay = wait > const Duration(milliseconds: 450) ? wait : const Duration(milliseconds: 450);
    _debounce = Timer(delay, () => _search(q));
  }

  Future<void> _search(String q) async {
    final run = ++_query;
    _lastSent = DateTime.now();
    setState(() {
      _loading = true;
      _note = null;
    });
    try {
      final r = await ref.read(placeFinderProvider)(q, widget.near).timeout(const Duration(seconds: 10));
      if (!mounted || run != _query) return;
      setState(() {
        _results = r;
        _note = r.isEmpty ? 'No places found. Try another name, or tap the map.' : null;
      });
    } catch (_) {
      if (!mounted || run != _query) return;
      setState(() {
        _results = const [];
        _note = "Couldn't search right now. Check your internet, or tap the map instead.";
      });
    } finally {
      if (mounted && run == _query) setState(() => _loading = false);
    }
  }

  void _pick(Place p) {
    _debounce?.cancel();
    _query++;
    _focus.unfocus();
    setState(() {
      _text.text = p.name;
      _results = const [];
      _note = null;
      _loading = false;
    });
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
          onChanged: _changed,
          textInputAction: TextInputAction.search,
          onSubmitted: (q) {
            _debounce?.cancel();
            if (q.trim().length >= 3) _search(q);
          },
          decoration: InputDecoration(
            isDense: true,
            hintText: tr(widget.hint),
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _loading
                ? const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                : _text.text.isEmpty
                ? null
                : IconButton(
                    tooltip: tr('Clear'),
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () {
                      _text.clear();
                      _changed('');
                    },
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
            constraints: const BoxConstraints(maxHeight: 240),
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
