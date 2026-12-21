import 'package:flutter/painting.dart';
import 'package:get_it/get_it.dart';
import 'package:moonfin_design/moonfin_design.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';

import '../preference/preference_constants.dart';
import '../preference/user_preferences.dart';
import '../util/platform_detection.dart';

/// The accent colours Navigator style offers. Blue is BunoFlix's own.
enum NavAccent {
  blue(Color(0xFF3B8BFF)),
  teal(Color(0xFF1DB6A5)),
  red(Color(0xFFE5484D)),
  purple(Color(0xFF8E6CF0)),
  pink(Color(0xFFE8559A)),
  orange(Color(0xFFF2994A)),
  green(Color(0xFF30C060)),
  gold(Color(0xFFD9A63A));

  const NavAccent(this.color);
  final Color color;

  String get label => '${name[0].toUpperCase()}${name.substring(1)}';
}

/// Navigator style's switches. They are new keys only, so an older build
/// reading the same storage ignores them and keeps its own settings.
class NavPrefs {
  const NavPrefs._();

  /// The Navigator look: theme, Home, title pages and player chrome. On by
  /// default; turning it off brings back whatever style was picked before.
  static const style = Preference<bool>(
    key: 'buno_navigator_style',
    defaultValue: true,
  );

  static const accent = EnumPreference<NavAccent>(
    key: 'buno_navigator_accent',
    defaultValue: NavAccent.blue,
    values: NavAccent.values,
  );

  /// Ask Buno, the on-device assistant. Shown only where Apple's model
  /// is available.
  static const ask = Preference<bool>(
    key: 'buno_navigator_ask',
    defaultValue: true,
  );

  /// Once: skips become 10 seconds both ways, as asked. Settings › Video
  /// playback still changes them.
  /// Seek settings are kept per account, and the first try at this ran
  /// before anyone was signed in, so it's done once per account: when the
  /// app starts and again when the player opens.
  static void applyOnce() {
    if (!GetIt.instance.isRegistered<UserPreferences>()) return;
    final p = _prefs;
    // Settings may not be kept per account at all; then there's one set.
    final scope = p.activeProfileScopeSuffix() ?? 'device';
    final done = Preference(key: 'buno_seek_ten_v3_$scope', defaultValue: false);
    if (p.get(done)) return;
    // Both ways 10 seconds, as asked; Settings › Video playback changes it.
    p.set(UserPreferences.skipForwardLength, 10000);
    p.set(UserPreferences.skipBackLength, 10000);
    p.set(done, true);
  }

  /// Continue Watching plays where you left off, as asked, even where an
  /// older setting on this account said to open the title page. Once per
  /// account; the setting can still be changed afterwards.
  static void applyPlayOnSelectOnce() {
    if (!GetIt.instance.isRegistered<UserPreferences>()) return;
    final p = _prefs;
    // Settings may not be kept per account at all; then there's one set.
    final scope = p.activeProfileScopeSuffix() ?? 'device';
    final done = Preference(key: 'buno_cw_play_v3_$scope', defaultValue: false);
    if (p.get(done)) return;
    p.set(UserPreferences.continueWatchingDefaultAction, ContinueWatchingDefaultAction.play);
    p.set(done, true);
  }

  static UserPreferences get _prefs => GetIt.instance<UserPreferences>();

  static bool get enabled =>
      GetIt.instance.isRegistered<UserPreferences>() && _prefs.get(style);

  /// Navigator's own screens are drawn for touch: phones and tablets.
  static bool get touchLayout => enabled && PlatformDetection.useMobileUi;

  static Color get accentColor => GetIt.instance.isRegistered<UserPreferences>()
      ? _prefs.get(accent).color
      : ThemeRegistry.defaultNavigatorAccent;
}
