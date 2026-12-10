import '../../core/settings.dart';

const _pins = 'spaces.pins';
const _order = 'spaces.order';

List<String> _read(AppSettings s, String key) => [
  for (final id in (s.raw(key) ?? '').split(','))
    if (id.isNotEmpty) id,
];

/// Ids of the spaces and made apps kept at the top of the grid ("space:3", "made:…"), the first pinned first. Kept
/// on this device, like the rest of the layout.
List<String> pinnedSpaces(AppSettings s) => _read(s, _pins);

Future<void> togglePin(AppSettings s, String id) {
  final now = pinnedSpaces(s);
  return s.setRaw(_pins, (now.contains(id) ? (now..remove(id)) : [...now, id]).join(','));
}

/// [ids] the way the owner put them: pinned first, then what was never moved, which is new, then the rest.
List<String> arrangeSpaces(AppSettings s, List<String> ids) {
  final there = ids.toSet(), pins = pinnedSpaces(s), order = _read(s, _order);
  final placed = {...pins, ...order};
  return {
    ...pins.where(there.contains),
    ...ids.where((id) => !placed.contains(id)),
    ...order.where(there.contains),
  }.toList();
}

/// Keeps the order [ids] are in now. Pins that are not in it stay, at the end of the pins.
Future<void> saveSpaceOrder(AppSettings s, List<String> ids) async {
  final pins = pinnedSpaces(s);
  final now = [...ids.where(pins.contains), ...pins.where((id) => !ids.contains(id))];
  if (now.join(',') != pins.join(',')) await s.setRaw(_pins, now.join(','));
  await s.setRaw(_order, ids.where((id) => !pins.contains(id)).join(','));
}
