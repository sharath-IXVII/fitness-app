import 'package:fitalarm/features/clubs/widgets/place_search.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final _key = GlobalKey<PlaceSearchBoxState>();

Widget _app(PlaceFinder f, void Function(Place) onPick, {void Function(bool)? onActive}) => ProviderScope(
  overrides: [placeFinderProvider.overrideWithValue(f)],
  child: MaterialApp(
    home: Scaffold(
      body: PlaceSearchBox(key: _key, onPick: onPick, near: (12.3, 76.6), onActive: onActive),
    ),
  ),
);

void main() {
  testWidgets('type a place, press Search, pick a match', (t) async {
    final asked = <String>[];
    final active = <bool>[];
    Place? picked;
    await t.pumpWidget(
      _app(
        (q, near) async {
          asked.add(q);
          expect(near, (12.3, 76.6));
          return const [Place('Mysore Palace', 'Mysuru, Karnataka', (12.3052, 76.6552))];
        },
        (p) => picked = p,
        onActive: active.add,
      ),
    );
    await t.tap(find.byType(TextField));
    await t.enterText(find.byType(TextField), 'Mysore Palace');
    await t.pump();
    expect(asked, isEmpty); // no lookup per key (Nominatim's policy)
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    await t.pump();
    expect(asked, ['Mysore Palace']);
    expect(active.first, isTrue);
    await t.tap(find.text('Mysore Palace').last);
    await t.pump();
    expect(picked?.point, (12.3052, 76.6552));
    expect(active.last, isFalse);
  });

  testWidgets('no results and no internet are explained; dismiss closes them', (t) async {
    var fail = false;
    await t.pumpWidget(
      _app((q, _) async {
        if (fail) throw const PlaceSearchFailure();
        return const [];
      }, (_) {}),
    );
    await t.enterText(find.byType(TextField), 'zzzzzz');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    await t.pump();
    expect(find.textContaining('No places found'), findsOneWidget);
    fail = true;
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byTooltip('Search'));
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(find.textContaining("Couldn't search right now"), findsOneWidget);
    expect(_key.currentState!.dismiss(), isTrue);
    await t.pump();
    expect(find.textContaining("Couldn't search"), findsNothing);
    expect(_key.currentState!.dismiss(), isFalse);
  });
}
