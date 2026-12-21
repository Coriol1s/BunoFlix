import 'package:flutter/material.dart';

import '../theme_spec.dart';

/// BunoFlix's default look, after Navigator: a near-black page, neutral grey
/// surfaces, thin hairlines, an inverted white Play button and one accent.
/// The accent is the user's pick (Settings › Customization › Accent colour),
/// so the spec is built from it rather than declared once.
ThemeSpec navigatorThemeSpec(Color accent) {
  const onAccent = Color(0xFFFFFFFF);
  return ThemeSpec(
    id: 'navigator',
    displayName: 'Navigator',
    fontFamily: 'SunghyunSans',
    navSurface: ThemeNavSurface.glass,
    cardFocusScale: 1.0,
    semantic: ThemeSemanticTokens(
      statusAvailable: const Color(0xFF30D158),
      statusRequested: const Color(0xFFBF5AF2),
      statusPending: const Color(0xFFFFD60A),
      statusDownloading: accent,
      statusError: const Color(0xFFFF6467),
      mediaTypeBadgeMovie: accent,
      mediaTypeBadgeShow: const Color(0xFFBF5AF2),
    ),
    colors: ThemeColorTokens(
      background: const Color(0xFF0A0A0A),
      onBackground: const Color(0xFFFAFAFA),
      surface: const Color(0xFF171717),
      onSurface: const Color(0xFFFAFAFA),
      surfaceVariant: const Color(0xFF262626),
      scrim: const Color(0x99060A0C),
      accent: accent,
      onAccent: onAccent,
      buttonNormal: const Color(0x1FFFFFFF),
      buttonFocused: const Color(0xFFFAFAFA),
      buttonDisabled: const Color(0x14FFFFFF),
      buttonActive: accent,
      onButtonNormal: const Color(0xFFFAFAFA),
      onButtonFocused: const Color(0xFF0A0A0A),
      onButtonDisabled: const Color(0x66FFFFFF),
      inputBackground: const Color(0x1FFFFFFF),
      inputFocused: const Color(0x29FFFFFF),
      inputBorder: const Color(0x1FFFFFFF),
      inputBorderFocused: accent,
      rangeTrack: const Color(0x38FFFFFF),
      rangeProgress: const Color(0xFFFAFAFA),
      rangeThumb: const Color(0xFFFFFFFF),
      seekbarBuffered: const Color(0x59FFFFFF),
      badgeBackground: accent.withValues(alpha: 0.9),
      onBadge: onAccent,
      badgeUnplayed: accent,
      badgeWatched: const Color(0xFF30D158),
      recordingActive: const Color(0xFFFF453A),
      recordingScheduled: const Color(0xFFFF9F0A),
    ),
    borders: ThemeBorderTokens(
      cardBorder: const BorderSide(color: Color(0x1AFFFFFF), width: 1),
      chipBorder: const BorderSide(color: Color(0x1AFFFFFF), width: 1),
      focusBorder: const BorderSide(color: Color(0xFFFFFFFF), width: 2),
      navBorder: const BorderSide(color: Color(0x1FFFFFFF), width: 1),
      cardRadius: const BorderRadius.all(Radius.circular(12)),
      chipRadius: const BorderRadius.all(Radius.circular(999)),
      chipBackground: const Color(0x1AFFFFFF),
      focusGlow: const [],
    ),
  );
}
