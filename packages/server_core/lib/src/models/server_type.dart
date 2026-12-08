enum ServerType {
  jellyfin;

  /// The query parameter that carries the access token on media URLs.
  String get tokenQueryParam => 'ApiKey';

  bool get supportsSubtitleDrop => true;

  bool get hasJellyfinUserImagePath => true;

  String get productName => 'Jellyfin';

  static ServerType detect(String? productName, String? version) =>
      ServerType.jellyfin;
}
