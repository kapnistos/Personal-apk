import 'package:flutter/material.dart';

import '../apps/spaces/my_spaces.dart';
import '../core/astryx.dart' show pinnedMenuIds;
import '../core/db/database.dart';
import '../core/mini_app.dart';
import '../core/settings.dart';
import 'shell.dart';

/// What the side menu lists under Ember, in order, separately from the bottom bar. Ids are a tab's id
/// ('calendar', 'wallet'…), `app:ID` for a mini-app, `space:ID` for one of your spaces or `made:UID` for an app
/// Ember made.
const sideMenuKey = 'shell.menu';

/// One thing that can go in the side menu or on the bar.
class MenuChoice {
  const MenuChoice({required this.id, required this.title, required this.icon, this.tab, this.page});
  final String id;
  final String title;
  final IconData icon;

  /// Set for the built-in tabs (and apps, which also get a bar id).
  final int? tab;

  /// How it opens as a page when it is not on the bar.
  final WidgetBuilder? page;
}

/// Everything the owner can put in the menu or on the bar: the tabs, every app, and their own spaces.
List<MenuChoice> menuChoices(AppSettings s, List<Space> spaces, {List<MiniApp> made = const []}) => [
  for (final t in tabSpecs.skip(1))
    if (s.aiEnabled || t.tab != ShellTab.ai)
      MenuChoice(id: t.id, title: t.label, icon: t.icon, tab: t.tab, page: (_) => t.page()),
  for (final a in barApps())
    MenuChoice(id: 'app:${a.id}', title: a.title, icon: a.icon, tab: appTab(a.id), page: a.builder),
  for (final a in customSpaceApps(spaces)) MenuChoice(id: a.id, title: a.title, icon: a.icon, page: a.builder),
  for (final a in made) MenuChoice(id: a.id, title: a.title, icon: a.icon, page: a.builder),
];

/// The side menu's entries. Until the owner edits it, it starts as the bar's tabs plus the apps pinned in
/// earlier versions, so nothing they had disappears.
List<String> sideMenuIds(AppSettings s) {
  final raw = s.raw(sideMenuKey);
  final out = <String>[];
  void add(String id) {
    final v = id.trim();
    // Notes had its own tab once; it lives in Lists now.
    final n = v == 'notes' ? 'todo' : v;
    if (n.isNotEmpty && n != 'home' && !out.contains(n)) out.add(n);
  }

  if (raw != null) {
    raw.split(',').forEach(add);
    return out;
  }
  for (final t in barTabs(s)) {
    add(tabSpec(t).id);
  }
  pinnedMenuIds(s).forEach(add);
  return out;
}

Future<void> setSideMenuIds(AppSettings s, List<String> ids) => s.setRaw(sideMenuKey, ids.join(','));

/// The bar's entries as ids, the same way the menu names them.
List<String> barIds(AppSettings s) => [for (final t in barTabs(s)) tabSpec(t).id];

/// Saves the bar from ids. Unknown ones are dropped; at most [maxExtraTabs] are kept.
Future<void> setBarIds(AppSettings s, List<String> ids) {
  final byId = {for (final t in tabSpecs.skip(1)) t.id: t.tab};
  final tabs = <int>[];
  for (final id in ids) {
    final t = id.startsWith('app:') ? appTab(id.substring(4)) : byId[id];
    if (t != null && !tabs.contains(t) && tabs.length < maxExtraTabs) tabs.add(t);
  }
  // A hidden AI tab (AI help switched off) keeps its place for when it comes back.
  if (!s.aiEnabled && barTabs(s).contains(ShellTab.ai) && !tabs.contains(ShellTab.ai)) tabs.add(ShellTab.ai);
  return setBarTabs(s, tabs);
}
