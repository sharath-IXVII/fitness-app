import 'package:fitalarm/features/clubs/widgets/place_search.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(PlaceFinder f, void Function(Place) onPick) => ProviderScope(
  overrides: [placeFinderProvider.overrideWithValue(f)],
  child: MaterialApp(
    home: Scaffold(
      body: PlaceSearchBox(onPick: onPick, near: (12.3, 76.6)),
    ),
  ),
);

void main() {
  testWidgets('type a place, see suggestions, pick one', (t) async {
    final asked = <String>[];
    Place? picked;
    await t.pumpWidget(
      _app((q, near) async {
        asked.add(q);
        expect(near, (12.3, 76.6));
        return const [Place('Mysore Palace', 'Mysuru, Karnataka', (12.3052, 76.6552))];
      }, (p) => picked = p),
    );
    await t.enterText(find.byType(TextField), 'Mys');
    await t.pump(const Duration(milliseconds: 100));
    await t.enterText(find.byType(TextField), 'Mysore Pal');
    await t.pump(const Duration(milliseconds: 1100));
    await t.pump();
    expect(asked, ['Mysore Pal']); // debounced: one lookup
    await t.tap(find.text('Mysore Palace'));
    await t.pump();
    expect(picked?.point, (12.3052, 76.6552));
  });

  testWidgets('no results and no internet are explained', (t) async {
    var fail = false;
    await t.pumpWidget(
      _app((q, _) async {
        if (fail) throw const PlaceSearchFailure();
        return const [];
      }, (_) {}),
    );
    await t.enterText(find.byType(TextField), 'zzzzzz');
    await t.pump(const Duration(milliseconds: 1100));
    await t.pump();
    expect(find.textContaining('No places found'), findsOneWidget);
    fail = true;
    await t.enterText(find.byType(TextField), 'zzzzzzz');
    await t.pump(const Duration(milliseconds: 1100));
    await t.pump();
    expect(find.textContaining("Couldn't search right now"), findsOneWidget);
  });
}
