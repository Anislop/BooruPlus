import 'dart:convert';

import 'content_policy.dart';
import 'edition.dart';

enum Board {
  safebooru,
  danbooru,
  konachan,
  yandere,
  e926,
  e621,
  gelbooru,
  rule34,
  sankaku,
  idolcomplex,
  tbib,
  aibooru,
  nozomi,
  sakugabooru,
  xbooru,
  mspabooru,
  eshuushuu,
  mikubooru,
  nanbooru,
  realbooru,
  derpibooru,
}

/// Websites the app offers, in enum order: every board except retired ones
/// and those this edition leaves out ([ContentPolicy.offers]).
final List<Board> listedBoards = List.unmodifiable(
  Board.values.where(
    (board) => !board.isRetired && ContentPolicy.current.offers(board),
  ),
);

extension BoardInfo on Board {
  String get label => switch (this) {
    Board.safebooru => 'Safebooru',
    Board.danbooru => 'Danbooru',
    Board.konachan => 'Konachan',
    Board.yandere => 'Yande.re',
    Board.e926 => 'e926',
    Board.e621 => 'e621',
    Board.gelbooru => 'Gelbooru',
    Board.rule34 => 'Rule34',
    Board.sankaku => 'Sankaku Complex',
    Board.idolcomplex => 'Idol Complex',
    Board.tbib => 'TBIB',
    Board.aibooru => 'AIBooru',
    Board.nozomi => 'Nozomi',
    Board.sakugabooru => 'Sakugabooru',
    Board.xbooru => 'XBooru',
    Board.mspabooru => 'MSPABooru',
    Board.eshuushuu => 'E-Shuushuu',
    Board.mikubooru => 'Mikubooru',
    Board.nanbooru => 'Nanbooru',
    Board.realbooru => 'Realbooru',
    Board.derpibooru => 'Derpibooru',
  };

  String get host => switch (this) {
    Board.safebooru => 'safebooru.org',
    Board.danbooru => 'danbooru.donmai.us',
    // The Play edition uses konachan.net, the site's safe-mode mirror, only.
    Board.konachan => kPlayEdition ? 'konachan.net' : 'konachan.com',
    Board.yandere => 'yande.re',
    Board.e926 => 'e926.net',
    Board.e621 => 'e621.net',
    Board.gelbooru => 'gelbooru.com',
    Board.rule34 => 'rule34.xxx',
    Board.sankaku => 'www.sankakucomplex.com',
    Board.idolcomplex => 'www.idolcomplex.com',
    Board.tbib => 'tbib.org',
    // aibooru.org is a parked domain; the site and its API live here.
    Board.aibooru => 'aibooru.online',
    Board.nozomi => 'nozomi.la',
    Board.sakugabooru => 'www.sakugabooru.com',
    Board.xbooru => 'xbooru.com',
    Board.mspabooru => 'mspabooru.com',
    Board.eshuushuu => 'e-shuushuu.net',
    // Mikubooru (Hybooru) and Nanbooru (Shimmie) live on these hosts.
    Board.mikubooru => 'booru.funmaker.moe',
    Board.nanbooru => 'emmytherobot.art',
    Board.realbooru => 'realbooru.com',
    Board.derpibooru => 'derpibooru.org',
  };

  bool get requiresAuth => this == Board.rule34 || this == Board.gelbooru;

  /// Boards searched with Gelbooru 0.2 syntax: `sort:` ordering, no date
  /// searches, and ratings filtered locally.
  bool get usesGelbooruSyntax =>
      this == Board.gelbooru ||
      this == Board.rule34 ||
      this == Board.tbib ||
      this == Board.xbooru ||
      this == Board.mspabooru ||
      this == Board.realbooru;

  /// Boards whose listings carry only thumbnails (Realbooru, read from HTML
  /// because its API is off). A listed post's `url` is its thumbnail until
  /// [AppState.resolveMedia] reads the file from the post's page.
  bool get listsThumbnailsOnly => this == Board.realbooru;

  /// Boards rating on Danbooru's scale (g/s/q/e), where `s` is *sensitive*,
  /// not safe as on Moebooru, e621, and Sankaku.
  bool get usesDanbooruRatings =>
      this == Board.danbooru || this == Board.aibooru;

  /// The `rating:` value searching [rating] on this board, or null when the
  /// board has no such rating: only Danbooru's scale has sensitive (Gelbooru
  /// has it too, but Gelbooru-syntax boards filter ratings locally).
  String? ratingQuery(Rating rating) {
    if (usesDanbooruRatings) {
      return switch (rating) {
        Rating.general => 'g',
        Rating.sensitive => 's',
        Rating.questionable => 'q',
        Rating.explicit => 'e',
      };
    }
    final short = this == Board.konachan || isSankakuFamily;
    return switch (rating) {
      Rating.general => short ? 's' : 'safe',
      Rating.sensitive => null,
      Rating.questionable => short ? 'q' : 'questionable',
      Rating.explicit => short ? 'e' : 'explicit',
    };
  }

  /// Whether posts carry a rating. Nozomi, E-Shuushuu, Mikubooru, and
  /// Nanbooru do not rate posts, so rating filters do not apply there.
  bool get hasRatings => !const {
    Board.nozomi,
    Board.eshuushuu,
    Board.mikubooru,
    Board.nanbooru,
  }.contains(this);

  /// Whether a search can start at an upload date (Dart sends
  /// `created_at:>=` or `date:`; native clients translate it).
  bool get supportsDateSearch =>
      !usesGelbooruSyntax && this != Board.nozomi && this != Board.mikubooru;

  /// Whether searches can order by favorite count.
  bool get supportsFavoriteOrder =>
      !usesGelbooruSyntax &&
      !isSankakuFamily &&
      this != Board.sakugabooru &&
      this != Board.mikubooru;

  /// Boards made of AI-generated media, where the no-AI setting is ignored.
  bool get isAiBoard => this == Board.aibooru;

  /// Whether the website suggests tags while typing. Konachan, Yande.re,
  /// and Realbooru return no suggestions.
  bool get suggestsTags =>
      this != Board.konachan &&
      this != Board.yandere &&
      this != Board.realbooru;

  /// Boards the app no longer offers. Their code and saved data stay, but
  /// they are left out of the website lists, searches, and booruShorts.
  /// None are retired at the moment.
  bool get isRetired => false;

  /// Boards served by Sankaku's API (Sankaku Complex and Idol Complex): the
  /// same search syntax, tag limits, keyset paging, and signed media URLs.
  bool get isSankakuFamily =>
      this == Board.sankaku || this == Board.idolcomplex;

  /// Boards with an optional username/password sign-in. The password is
  /// exchanged natively for a session token; only the token is stored.
  bool get supportsSignIn => this == Board.sankaku;

  /// Boards whose connection is managed in Settings.
  bool get supportsAuth => requiresAuth || supportsSignIn;

  /// The query that limits a search to videos, for booruShorts; null on
  /// boards without usable video (Safebooru and TBIB return only GIFs for
  /// `video`; Konachan, Yande.re, MSPABooru, E-Shuushuu, and Mikubooru host
  /// images). See docs/booru-shorts.md.
  List<String>? get shortsVideoQuery => switch (this) {
    // A metatag: it does not count toward the anonymous tag limit.
    Board.danbooru || Board.aibooru => const ['filetype:mp4,webm'],
    Board.e621 || Board.e926 => const ['~type:webm', '~type:mp4'],
    Board.gelbooru ||
    Board.rule34 ||
    Board.sankaku ||
    Board.idolcomplex ||
    Board.nozomi ||
    Board.xbooru ||
    Board.nanbooru => const ['video'],
    // Philomena's MIME type field; native code passes field searches as is.
    Board.derpibooru => const ['mime_type:video/*'],
    // Listings carry thumbnails only, so a video is not known to be one
    // until its page is read.
    Board.realbooru => null,
    // Sakugabooru's clips are tagged `animated`.
    Board.sakugabooru => const ['animated'],
    Board.safebooru ||
    Board.tbib ||
    Board.konachan ||
    Board.yandere ||
    Board.mspabooru ||
    Board.eshuushuu ||
    Board.mikubooru => null,
  };

  bool get hasShorts => shortsVideoQuery != null;

  String get authUrl => switch (this) {
    Board.rule34 => 'https://rule34.xxx/index.php?page=account&s=options',
    Board.gelbooru => 'https://gelbooru.com/index.php?page=account&s=options',
    _ => 'https://$host',
  };
}

enum TagCategory {
  general,
  artist,
  copyright,
  character,
  species,
  meta,
  lore,
  unknown,
}

/// Content ratings, mildest first. Sensitive is Danbooru's and Gelbooru's
/// level between general and questionable; other websites do not use it.
enum Rating { general, sensitive, questionable, explicit }

/// The app palette: the BooruPlus dark theme, a white theme, or pure black
/// for OLED screens.
enum ThemeChoice { standard, white, amoled }

extension ThemeChoiceInfo on ThemeChoice {
  String get label => switch (this) {
    ThemeChoice.standard => 'Default',
    ThemeChoice.white => 'White',
    ThemeChoice.amoled => 'AMOLED',
  };
}

/// How often booruShorts shows something outside the viewer's interests.
enum ShortsExploration { low, normal, high }

/// Which ratings booruShorts keeps: everything, no explicit videos, or
/// general videos only (no questionable or explicit ones).
enum ShortsContent { all, noExplicit, safeOnly }

extension ShortsContentInfo on ShortsContent {
  String get label => switch (this) {
    ShortsContent.all => 'All',
    ShortsContent.noExplicit => 'No explicit',
    ShortsContent.safeOnly => 'Safe only',
  };

  /// Whether a post with [rating] stays in booruShorts. With a filter on,
  /// posts without a known rating (websites without ratings) are left out.
  bool allows(Rating? rating) => switch (this) {
    ShortsContent.all => true,
    ShortsContent.noExplicit => rating != null && rating != Rating.explicit,
    ShortsContent.safeOnly => rating == Rating.general,
  };
}

/// When the viewer loads a website's smaller sample instead of the original.
enum DataSaverMode { off, mobileData, always }

extension DataSaverModeInfo on DataSaverMode {
  String get label => switch (this) {
    DataSaverMode.off => 'Off',
    DataSaverMode.mobileData => 'On mobile data',
    DataSaverMode.always => 'Always',
  };
}

/// The hand that holds the phone in one-handed mode; the floating button
/// and the bottom action order follow it.
enum Handedness { right, left }

extension HandednessInfo on Handedness {
  String get label => switch (this) {
    Handedness.right => 'Right hand',
    Handedness.left => 'Left hand',
  };
}

extension RatingInfo on Rating {
  String get label => switch (this) {
    Rating.general => 'General',
    Rating.sensitive => 'Sensitive',
    Rating.questionable => 'Questionable',
    Rating.explicit => 'Explicit',
  };

  /// Reads a rating as the native bridge reports it. `s`/`safe` is general:
  /// the bridge reports Danbooru's `s` as `sensitive`, and
  /// [MediaPost.fromMap] reads posts saved before it did with their board.
  static Rating? parse(dynamic value) {
    final text = '$value'.trim().toLowerCase();
    return switch (text) {
      'general' || 'safe' || 's' || 'g' => Rating.general,
      'sensitive' || 'se' => Rating.sensitive,
      'questionable' || 'q' => Rating.questionable,
      'explicit' || 'e' => Rating.explicit,
      _ => null,
    };
  }
}

extension TagCategoryInfo on TagCategory {
  String get label => switch (this) {
    TagCategory.general => 'General',
    TagCategory.artist => 'Artist',
    TagCategory.copyright => 'Copyright',
    TagCategory.character => 'Character',
    TagCategory.species => 'Species',
    TagCategory.meta => 'Meta',
    TagCategory.lore => 'Lore',
    TagCategory.unknown => 'Unknown',
  };

  String get value => name;

  static TagCategory parse(dynamic value) {
    final text = '$value'.trim().toLowerCase();
    return switch (text) {
      'general' => TagCategory.general,
      'artist' => TagCategory.artist,
      'copyright' => TagCategory.copyright,
      'character' => TagCategory.character,
      'species' => TagCategory.species,
      'meta' => TagCategory.meta,
      'lore' => TagCategory.lore,
      _ => TagCategory.unknown,
    };
  }
}

class TagInfo {
  const TagInfo({required this.name, required this.category});
  final String name;
  final TagCategory category;

  Map<String, dynamic> toMap() => {'name': name, 'category': category.name};

  factory TagInfo.fromMap(Map<dynamic, dynamic> map) => TagInfo(
    name: '${map['name'] ?? map['tag'] ?? map['value'] ?? ''}'.trim(),
    category: TagCategoryInfo.parse(map['category'] ?? map['type']),
  );
}

class TagSuggestion {
  const TagSuggestion({
    required this.name,
    required this.category,
    this.postCount,
  });
  final String name;
  final TagCategory category;
  final int? postCount;

  Map<String, dynamic> toMap() => {
    'name': name,
    'category': category.name,
    if (postCount != null) 'postCount': postCount,
  };

  factory TagSuggestion.fromMap(Map<dynamic, dynamic> map) => TagSuggestion(
    name: '${map['name'] ?? map['tag'] ?? map['value'] ?? ''}'.trim(),
    category: TagCategoryInfo.parse(map['category'] ?? map['type']),
    postCount: map['postCount'] is num
        ? (map['postCount'] as num).toInt()
        : int.tryParse('${map['postCount'] ?? ''}'),
  );
}

/// A lower-bitrate rendition of a video post, when the provider supplies one.
class VideoVariant {
  const VideoVariant({
    required this.label,
    required this.url,
    this.width = 0,
    this.height = 0,
    this.quality = 0,
  });
  final String label, url;
  final int width, height;

  /// Resolution tier such as 720 for "720p". Providers name tiers by the
  /// short side, so a portrait 720p rendition can be 1440 pixels tall.
  final int quality;

  Map<String, dynamic> toMap() => {
    'label': label,
    'url': url,
    'width': width,
    'height': height,
    'quality': quality,
  };

  factory VideoVariant.fromMap(Map<dynamic, dynamic> map) {
    final width = MediaPost._int(map['width']);
    final height = MediaPost._int(map['height']);
    final label = '${map['label'] ?? ''}'.trim();
    final named = int.tryParse(
      RegExp(r'^(\d+)p').firstMatch(label)?.group(1) ?? '',
    );
    final quality = MediaPost._int(map['quality']) > 0
        ? MediaPost._int(map['quality'])
        : named ?? MediaPost._tier(width, height);
    return VideoVariant(
      label: label.isEmpty && quality > 0 ? '${quality}p' : label,
      url: '${map['url'] ?? ''}'.trim(),
      width: width,
      height: height,
      quality: quality,
    );
  }
}

/// API credentials, or for [BoardInfo.supportsSignIn] boards a session:
/// [userId] is the account name, [apiKey] the access token, plus an optional
/// [refreshToken] and access-token expiry.
class Credentials {
  const Credentials({
    required this.userId,
    required this.apiKey,
    this.refreshToken = '',
    this.expiresAt,
  });
  final String userId;
  final String apiKey;
  final String refreshToken;
  final DateTime? expiresAt;
  bool get isValid => userId.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  /// Whether the access token should be renewed before use. Unknown expiry
  /// is treated as valid; a rejected request triggers renewal instead.
  bool expiresSoon(DateTime now) =>
      expiresAt != null &&
      !now.isBefore(expiresAt!.subtract(const Duration(minutes: 5)));

  Map<String, dynamic> toMap() => {
    'userId': userId,
    'apiKey': apiKey,
    if (refreshToken.isNotEmpty) 'refreshToken': refreshToken,
    if (expiresAt != null) 'expiresAt': expiresAt!.millisecondsSinceEpoch,
  };

  factory Credentials.fromMap(Map<dynamic, dynamic> map) {
    final expiresAt = map['expiresAt'];
    return Credentials(
      userId: '${map['userId'] ?? ''}',
      apiKey: '${map['apiKey'] ?? map['accessToken'] ?? ''}',
      refreshToken: '${map['refreshToken'] ?? ''}',
      expiresAt: expiresAt is num
          ? DateTime.fromMillisecondsSinceEpoch(expiresAt.toInt())
          : null,
    );
  }
}

class MediaPost {
  const MediaPost({
    required this.id,
    this.providerId,
    required this.url,
    required this.previewUrl,
    required this.tags,
    required this.rating,
    required this.uploader,
    required this.source,
    required this.width,
    required this.height,
    required this.score,
    required this.description,
    required this.isVideo,
    required this.extension,
    this.tagDetails = const [],
    this.postUrl,
    this.videoVariants = const [],
    this.md5 = '',
    this.parentId,
    this.hasChildren = false,
    this.sampleUrl = '',
    this.pools = const [],
  });

  /// With [board], a Danbooru-scale post saved before the bridge reported
  /// sensitive (as `safe`, or AIBooru's raw `s`) reads as sensitive.
  factory MediaPost.fromMap(Map<dynamic, dynamic> map, {Board? board}) {
    final url = '${map['url'] ?? ''}';
    var rating = '${map['rating'] ?? ''}';
    if (board?.usesDanbooruRatings == true &&
        const {'safe', 's'}.contains(rating.trim().toLowerCase())) {
      rating = 'sensitive';
    }
    final rawTags = map['tags'];
    final tags = rawTags is List
        ? rawTags
              .map((tag) => '$tag'.trim())
              .where((tag) => tag.isNotEmpty)
              .toList(growable: false)
        : '$rawTags'.trim().isEmpty || rawTags == null
        ? const <String>[]
        : '$rawTags'.split(RegExp(r'\s+'));
    final detailsValue = map['tagDetails'] ?? map['typedTags'];
    final details = <TagInfo>[];
    final seen = <String>{};
    if (detailsValue is List) {
      for (final value in detailsValue.whereType<Map>()) {
        final tag = TagInfo.fromMap(value);
        final key = tag.name.toLowerCase();
        if (tag.name.isNotEmpty && seen.add(key)) details.add(tag);
      }
    }
    if (details.isEmpty) {
      details.addAll(
        tags.map((tag) => TagInfo(name: tag, category: TagCategory.general)),
      );
    } else {
      for (final tag in tags) {
        if (seen.add(tag.toLowerCase())) {
          details.add(TagInfo(name: tag, category: TagCategory.unknown));
        }
      }
    }
    final extension = _extension(url);
    final variantsValue = map['videoVariants'];
    final variants = variantsValue is List
        ? variantsValue
              .whereType<Map>()
              .map(VideoVariant.fromMap)
              .where((variant) => variant.url.isNotEmpty && variant.url != url)
              .toList(growable: false)
        : const <VideoVariant>[];
    final id = _int(map['id']);
    final md5 = '${map['md5'] ?? ''}'.trim().toLowerCase();
    final parent = '${map['parentId'] ?? ''}'.trim();
    final poolsValue = map['pools'];
    return MediaPost(
      id: id,
      providerId: id > 0 ? null : _providerId(map['id']),
      url: url,
      previewUrl: '${map['previewUrl'] ?? map['preview_url'] ?? url}',
      tags: tags,
      rating: rating,
      uploader: '${map['uploader'] ?? map['owner'] ?? ''}',
      source: '${map['source'] ?? ''}',
      width: _int(map['width']),
      height: _int(map['height']),
      score: _int(map['score']),
      description: '${map['description'] ?? ''}',
      isVideo:
          _bool(map['isVideo']) ||
          const {'mp4', 'webm', 'mov', 'avi'}.contains(extension),
      extension: extension,
      tagDetails: List.unmodifiable(details),
      postUrl: _stringOrNull(map['postUrl'] ?? map['post_url']),
      videoVariants: variants,
      md5: RegExp(r'^[0-9a-f]{32}$').hasMatch(md5) ? md5 : '',
      parentId: RegExp(r'^[A-Za-z0-9]{1,32}$').hasMatch(parent) && parent != '0'
          ? parent
          : null,
      hasChildren: _bool(map['hasChildren']),
      sampleUrl: '${map['sampleUrl'] ?? ''}',
      pools: poolsValue is List
          ? poolsValue
                .map((pool) => '$pool'.trim())
                .where((pool) => RegExp(r'^\d{1,12}$').hasMatch(pool))
                .toList(growable: false)
          : const [],
    );
  }

  /// Numeric provider post ID, or 0 when the provider's ID is not numeric.
  final int id;

  /// Opaque provider post ID (Sankaku uses alphanumeric IDs); null when [id]
  /// holds the provider's ID.
  final String? providerId;
  final String url,
      previewUrl,
      rating,
      uploader,
      source,
      description,
      extension;
  final List<String> tags;
  final List<TagInfo> tagDetails;
  final String? postUrl;
  final int width, height, score;
  final bool isVideo;
  final List<VideoVariant> videoVariants;

  /// The file's MD5 hash (lowercase hex), or empty when not supplied.
  final String md5;

  /// The parent post's ID, when this post has one.
  final String? parentId;
  final bool hasChildren;

  /// A resized image for the viewer's data saver, or empty.
  final String sampleUrl;

  /// IDs of the pools this post belongs to, when the website lists them.
  final List<String> pools;

  bool get hasId => id > 0 || providerId != null;

  /// The provider's post ID as shown in links, file names, and labels.
  String get displayId => providerId ?? '$id';

  /// The file format from [extension], such as JPG or MP4; empty when the
  /// URL names none.
  String get fileType => switch (extension) {
    'jpeg' => 'JPG',
    _ => extension.toUpperCase(),
  };

  /// Resolution tier of the original file (its short side).
  int get videoQuality => _tier(width, height);

  /// The best stream at or below the [maxQuality] tier; null means the
  /// original file. A [maxQuality] of 0 always selects the original.
  VideoVariant? videoVariantFor(int maxQuality) {
    if (maxQuality <= 0 || videoVariants.isEmpty) return null;
    final original = videoQuality;
    if (original > 0 && original <= maxQuality) return null;
    VideoVariant? best;
    for (final variant in videoVariants) {
      if (variant.quality <= 0 || variant.quality > maxQuality) continue;
      if (best == null || variant.quality > best.quality) best = variant;
    }
    if (best != null) return best;
    // Every rendition exceeds the request: the smallest is still closest.
    return videoVariants.reduce((a, b) => a.quality <= b.quality ? a : b);
  }

  MediaPost withUrls({
    required String url,
    required String previewUrl,
    String? sampleUrl,
  }) => MediaPost(
    id: id,
    providerId: providerId,
    url: url,
    previewUrl: previewUrl,
    tags: tags,
    rating: rating,
    uploader: uploader,
    source: source,
    width: width,
    height: height,
    score: score,
    description: description,
    isVideo: isVideo,
    extension: extension,
    tagDetails: tagDetails,
    postUrl: postUrl,
    videoVariants: videoVariants,
    md5: md5,
    parentId: parentId,
    hasChildren: hasChildren,
    sampleUrl: sampleUrl ?? this.sampleUrl,
    pools: pools,
  );

  Map<String, dynamic> toMap() => {
    'id': providerId ?? id,
    'url': url,
    'previewUrl': previewUrl,
    'tags': tags,
    'rating': rating,
    'uploader': uploader,
    'source': source,
    'width': width,
    'height': height,
    'score': score,
    'description': description,
    'isVideo': isVideo,
    'extension': extension,
    'tagDetails': tagDetails.map((tag) => tag.toMap()).toList(growable: false),
    'postUrl': postUrl,
    if (videoVariants.isNotEmpty)
      'videoVariants': videoVariants
          .map((variant) => variant.toMap())
          .toList(growable: false),
    if (md5.isNotEmpty) 'md5': md5,
    if (parentId != null) 'parentId': parentId,
    if (hasChildren) 'hasChildren': true,
    if (sampleUrl.isNotEmpty) 'sampleUrl': sampleUrl,
    if (pools.isNotEmpty) 'pools': pools,
  };

  static int _int(dynamic value) =>
      value is num ? value.toInt() : int.tryParse('$value') ?? 0;
  static int _tier(int width, int height) =>
      width > 0 && height > 0 ? (width < height ? width : height) : height;
  static String? _providerId(dynamic value) {
    // Digit-only strings are numeric IDs (or the "0" placeholder for none).
    final text = value is String ? value.trim() : '';
    return RegExp(r'^(?=.*[A-Za-z])[A-Za-z0-9]{1,32}$').hasMatch(text)
        ? text
        : null;
  }

  static String? _stringOrNull(dynamic value) =>
      value is String && value.trim().isNotEmpty ? value : null;
  static bool _bool(dynamic value) =>
      value == true || value == 1 || value == 'true';
  static String _extension(String url) {
    final clean = url.split('?').first.split('#').first;
    final dot = clean.lastIndexOf('.');
    return dot >= 0 && dot + 1 < clean.length
        ? clean.substring(dot + 1).toLowerCase()
        : '';
  }
}

class SavedPost {
  const SavedPost({required this.board, required this.post});
  final Board board;
  final MediaPost post;

  String get identity =>
      post.hasId ? '${board.name}:id:${post.displayId}' : _urlIdentity;

  /// The identity this post had before its website reported post IDs
  /// (Danbooru before 2026-10), so earlier favorites and hidden posts still
  /// match it. Null when there is no older form.
  String? get legacyIdentity =>
      board == Board.danbooru && post.hasId ? _urlIdentity : null;

  String get _urlIdentity =>
      '${board.name}:url:${_withoutCredentials(post.url)}|preview:${_withoutCredentials(post.previewUrl)}|tags:${post.tags.join(' ')}|source:${post.source}|size:${post.width}x${post.height}|description:${post.description}';

  SavedPost authorized(Credentials? credentials) {
    if (board != Board.gelbooru ||
        credentials == null ||
        !credentials.isValid) {
      return this;
    }
    return SavedPost(
      board: board,
      post: post.withUrls(
        url: _authorizeUrl(post.url, credentials),
        previewUrl: _authorizeUrl(post.previewUrl, credentials),
        sampleUrl: _authorizeUrl(post.sampleUrl, credentials),
      ),
    );
  }

  SavedPost sanitized() => SavedPost(
    board: board,
    post: post.withUrls(
      url: _withoutCredentials(post.url),
      previewUrl: _withoutCredentials(post.previewUrl),
      sampleUrl: _withoutCredentials(post.sampleUrl),
    ),
  );

  Map<String, dynamic> toMap() => {'board': board.name, 'post': post.toMap()};
  factory SavedPost.fromMap(Map<dynamic, dynamic> map) {
    final board = Board.values.firstWhere(
      (value) => value.name == map['board'],
      orElse: () => Board.safebooru,
    );
    return SavedPost(
      board: board,
      post: MediaPost.fromMap((map['post'] as Map?) ?? map, board: board),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SavedPost && other.identity == identity;

  @override
  int get hashCode => identity.hashCode;

  static String _authorizeUrl(String value, Credentials credentials) {
    if (value.trim().isEmpty) return value;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        !(uri.host == 'gelbooru.com' || uri.host.endsWith('.gelbooru.com'))) {
      return value;
    }
    final query = Map<String, String>.from(uri.queryParameters)
      ..['api_key'] = credentials.apiKey
      ..['user_id'] = credentials.userId;
    return uri.replace(queryParameters: query).toString();
  }

  static String _withoutCredentials(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.query.isEmpty) return value;
    final query = Map<String, String>.from(uri.queryParameters)
      ..remove('api_key')
      ..remove('user_id');
    return uri.replace(queryParameters: query).toString();
  }
}

/// A post saved to the device, for the downloaded marker and history.
class DownloadRecord {
  const DownloadRecord({
    required this.saved,
    required this.savedAt,
    this.location = '',
  });

  /// The post, without credentials.
  final SavedPost saved;
  final DateTime savedAt;

  /// The content URI the file was written to.
  final String location;

  Map<String, dynamic> toMap() => {
    ...saved.sanitized().toMap(),
    'savedAt': savedAt.millisecondsSinceEpoch,
    if (location.isNotEmpty) 'location': location,
  };

  factory DownloadRecord.fromMap(Map<dynamic, dynamic> map) => DownloadRecord(
    saved: SavedPost.fromMap(map).sanitized(),
    savedAt: DateTime.fromMillisecondsSinceEpoch(
      map['savedAt'] is num ? (map['savedAt'] as num).toInt() : 0,
    ),
    location: '${map['location'] ?? ''}',
  );
}

/// A download in the queue that has not finished, kept so the queue
/// survives restarts. One that was running when the app closed is waiting
/// again; [partial] is the file it had started, which the next attempt
/// continues.
class PendingDownload {
  const PendingDownload({
    required this.saved,
    required this.addedAt,
    this.paused = false,
    this.failed = false,
    this.partial = '',
    this.partialDirectory,
    this.total,
  });

  /// The post, without credentials.
  final SavedPost saved;
  final DateTime addedAt;
  final bool paused, failed;

  /// The content URI of the partly written file, or empty; the download
  /// folder it was written to (null: Download/BooruPlus); and the size the
  /// website reported for it, which a resumed download must match.
  final String partial;
  final String? partialDirectory;
  final int? total;

  Map<String, dynamic> toMap() => {
    ...saved.sanitized().toMap(),
    'addedAt': addedAt.millisecondsSinceEpoch,
    if (paused) 'paused': true,
    if (failed) 'failed': true,
    if (partial.isNotEmpty) 'partial': partial,
    if (partial.isNotEmpty && partialDirectory != null)
      'partialDirectory': partialDirectory,
    if (partial.isNotEmpty && total != null) 'total': total,
  };

  factory PendingDownload.fromMap(Map<dynamic, dynamic> map) => PendingDownload(
    saved: SavedPost.fromMap(map).sanitized(),
    addedAt: DateTime.fromMillisecondsSinceEpoch(
      map['addedAt'] is num ? (map['addedAt'] as num).toInt() : 0,
    ),
    paused: map['paused'] == true,
    failed: map['failed'] == true,
    partial: map['partial'] is String ? map['partial'] as String : '',
    partialDirectory: map['partialDirectory'] is String
        ? map['partialDirectory'] as String
        : null,
    total: map['total'] is num ? (map['total'] as num).toInt() : null,
  );
}

/// The default [AppSettings.filenameTemplate].
const defaultFilenameTemplate = '{site}_{id}';

/// The drawer order before the user changes it: [listedBoards], as a
/// constant for [AppSettings]'s default.
const _defaultBoardOrder = [
  Board.safebooru,
  Board.danbooru,
  Board.konachan,
  Board.yandere,
  Board.e926,
  Board.e621,
  Board.gelbooru,
  Board.rule34,
  Board.sankaku,
  Board.idolcomplex,
  Board.tbib,
  Board.aibooru,
  Board.nozomi,
  Board.sakugabooru,
  Board.xbooru,
  Board.mspabooru,
  Board.eshuushuu,
  Board.mikubooru,
  Board.nanbooru,
  Board.realbooru,
  Board.derpibooru,
];

/// [bytes] as KB, MB, or GB.
String formatBytes(int bytes) {
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// The name [post]'s media is saved or shared under: [template] with
/// `{site}`, `{id}`, `{md5}`, `{artist}`, `{character}`, `{copyright}`,
/// `{rating}`, `{width}`, and `{height}` filled in, made safe for a file
/// name, plus the media's extension from [url].
String mediaFileName(
  Board board,
  MediaPost post,
  String url, {
  String template = defaultFilenameTemplate,
}) {
  final path = Uri.tryParse(url)?.path ?? '';
  final extension = path.contains('.')
      ? path.split('.').last.replaceAll(RegExp('[^a-zA-Z0-9]'), '')
      : '';
  String tagOf(TagCategory category) =>
      post.tagDetails
          .where((tag) => tag.category == category)
          .map((tag) => tag.name)
          .firstOrNull ??
      '';
  final values = {
    'site': board.name,
    'id': post.hasId ? post.displayId : '',
    'md5': post.md5,
    'artist': tagOf(TagCategory.artist),
    'character': tagOf(TagCategory.character),
    'copyright': tagOf(TagCategory.copyright),
    'rating': post.rating.toLowerCase(),
    'width': post.width > 0 ? '${post.width}' : '',
    'height': post.height > 0 ? '${post.height}' : '',
  };
  String expand(String pattern) => pattern.replaceAllMapped(
    RegExp(r'\{(\w+)\}'),
    (match) => values[match[1]!.toLowerCase()] ?? match[0]!,
  );
  String clean(String value) => value
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'_{2,}'), '_')
      .replaceAll(RegExp(r'^[\s._-]+|[\s._-]+$'), '');
  var base = clean(expand(template));
  if (base.isEmpty) base = clean(expand(defaultFilenameTemplate));
  if (base.length > 150) base = base.substring(0, 150);
  return '$base.${extension.isEmpty ? 'jpg' : extension}';
}

class AppSettings {
  const AppSettings({
    this.columns = 3,
    this.rows = 4,
    this.batchSize = 50,
    this.blacklist = const [],
    this.downloadDirectory,
    this.excludeAi = true,
    this.gesturesEnabled = true,
    this.hierarchicalGrid = false,
    this.hidePostTags = false,
    this.blurExplicit = false,
    this.blurQuestionable = false,
    this.savedQueries = const [],
    this.recentSearches = const [],
    this.selectedRatings = const [
      Rating.general,
      Rating.sensitive,
      Rating.questionable,
      Rating.explicit,
    ],
    this.searchedTagCounts = const {},
    this.browsedTagCounts = const {},
    this.videoQuality = 0,
    this.boardOrder = _defaultBoardOrder,
    this.hiddenBoards = const [],
    this.boardBlacklists = const {},
    this.boardSavedQueries = const {},
    this.globalSavedQueries = false,
    this.theme = ThemeChoice.standard,
    this.secureScreen = false,
    this.appLock = false,
    this.incognito = false,
    this.noShare = false,
    this.dataSaver = DataSaverMode.off,
    this.slideshowSeconds = 5,
    this.doubleTapFavorite = false,
    this.holdQuickActions = false,
    this.volumeKeyPaging = false,
    this.oneHanded = true,
    this.handedness = Handedness.right,
    this.classicDrawer = false,
    this.surfaceOpacity = 80,
    this.surfaceBlur = 16,
    this.panelOpacity = 80,
    this.detailsOpacity = 80,
    this.hidePanelOnScroll = true,
    this.reduceMotion = false,
    this.aiExemptBoards = const [Board.aibooru],
    this.aiNoticeShown = false,
    this.multiSearchOff = const [],
    this.filenameTemplate = defaultFilenameTemplate,
    this.autoFavoriteOnDownload = false,
    this.boardHiddenUploaders = const {},
    this.savedSearchMarks = const {},
    this.shortsTags = const [],
    this.shortsOff = const [],
    this.shortsMuted = false,
    this.shortsAutoAdvance = false,
    this.shortsPersonalized = true,
    this.shortsExploration = ShortsExploration.normal,
    this.shortsContent = ShortsContent.all,
    this.shortsFollowing = const [],
    this.shortsAutoScrollSeconds = 0,
    this.shortsPictureInPicture = true,
    this.checkUpdates = true,
    this.downloadConcurrency = 2,
    this.safeMode = false,
    this.safeModeRatings = const [],
    this.safeModeBlurExplicit = false,
    this.safeModeBlurQuestionable = false,
    this.pinnedSearches = const [],
    this.resumeFeed = true,
    this.multiSearchHistory = const [],
    this.recentlyViewedLimit = defaultRecentlyViewedLimit,
    this.recentSearchBoards = const {},
  });
  final int columns, rows, batchSize;

  /// Preferred maximum video tier (e.g. 720 for 720p); 0 streams the
  /// original file.
  final int videoQuality;
  final List<String> blacklist;
  final String? downloadDirectory;
  final bool excludeAi;
  final bool gesturesEnabled;
  final bool hierarchicalGrid;
  final bool hidePostTags;
  final bool blurExplicit;
  final bool blurQuestionable;
  final List<List<String>> savedQueries;
  final List<List<String>> recentSearches;
  final List<Rating> selectedRatings;
  final Map<String, int> searchedTagCounts;
  final Map<String, int> browsedTagCounts;

  /// Drawer order for websites; always a full permutation once normalized.
  final List<Board> boardOrder;

  /// Websites left out of the drawer. At least one always stays visible.
  final List<Board> hiddenBoards;

  /// Websites shown in the drawer, in the user's order.
  List<Board> get visibleBoards => boardOrder
      .where(
        (board) =>
            !board.isRetired &&
            ContentPolicy.current.offers(board) &&
            !hiddenBoards.contains(board),
      )
      .toList();

  /// Blocked tags that apply to one website only; [blacklist] applies to
  /// every website.
  final Map<Board, List<String>> boardBlacklists;

  /// Bookmarked searches per website, used unless [globalSavedQueries] is
  /// on. [savedQueries] holds the searches shared by every website.
  final Map<Board, List<List<String>>> boardSavedQueries;
  final bool globalSavedQueries;

  /// The palette: default dark, white, or pure black (AMOLED).
  final ThemeChoice theme;

  /// Hides the app's content from the recent-apps screen and screenshots.
  final bool secureScreen;

  /// Asks for the device's screen lock (or biometrics) when the app opens or
  /// returns from the background.
  final bool appLock;

  /// Pauses recent searches and searched/browsed tag counts.
  final bool incognito;

  /// Hides every share button and action; copying links stays.
  final bool noShare;

  /// When the viewer shows the website's smaller sample image instead of
  /// the original. Downloads always save the original.
  final DataSaverMode dataSaver;

  /// Seconds each image stays on screen during a slideshow.
  final int slideshowSeconds;

  /// Double-tapping an image in the viewer favorites it instead of zooming.
  final bool doubleTapFavorite;

  /// Holding a feed post opens the drag-to-choose quick actions (preview,
  /// favorite, hide) instead of starting multi-select.
  final bool holdQuickActions;

  /// The volume keys move between posts in the viewer.
  final bool volumeKeyPaging;

  /// Search, filters, and feed actions sit at the bottom of the screen
  /// within thumb reach.
  final bool oneHanded;

  /// The hand used in [oneHanded] mode.
  final Handedness handedness;

  /// The navigation drawer uses its original layout: a long list of
  /// entries above a short website list.
  final bool classicDrawer;

  /// Opacity (percent) of the drawer's frosted website list. The one-handed
  /// panel and the viewer's details have their own [panelOpacity] and
  /// [detailsOpacity].
  final int surfaceOpacity;

  /// Blur strength behind the frosted surfaces; 0 turns blurring off.
  final int surfaceBlur;

  /// Opacity (percent) of the one-handed bottom panel.
  final int panelOpacity;

  /// Opacity (percent) of the viewer's details panel.
  final int detailsOpacity;

  /// In [oneHanded] mode, the bottom panel slides away while the feed is
  /// scrolled down and returns when it is scrolled up.
  final bool hidePanelOnScroll;

  /// Skips the splash animation and turns off the blur behind frosted
  /// surfaces, for slower phones.
  final bool reduceMotion;

  /// Websites where [excludeAi] does not apply, in enum order. AIBooru,
  /// which only hosts AI-generated posts, is listed by default.
  final List<Board> aiExemptBoards;

  /// Whether the notice that an AI-only website ignores [excludeAi] was
  /// already shown, so it appears once rather than on every start.
  final bool aiNoticeShown;

  /// Websites switched off in Search all sites, in enum order, kept so the
  /// next search starts with the same choice. Websites not listed (such as
  /// one signed in to later) start switched on.
  final List<Board> multiSearchOff;

  /// Whether [excludeAi] applies on [board].
  bool excludesAiOn(Board? board) =>
      excludeAi && (board == null || !aiExemptBoards.contains(board));

  /// Download file name pattern; see [mediaFileName].
  final String filenameTemplate;

  /// Downloading a post also adds it to favorites.
  final bool autoFavoriteOnDownload;

  /// Uploaders whose posts are hidden, per website (lowercase names).
  final Map<Board, List<String>> boardHiddenUploaders;

  /// The highest post ID seen per saved search, keyed by
  /// [savedSearchKey], for the new-posts count.
  final Map<String, int> savedSearchMarks;

  /// booruShorts shows videos with any of these tags (all videos when
  /// empty).
  final List<String> shortsTags;

  /// Websites switched off in booruShorts, in enum order.
  final List<Board> shortsOff;

  /// booruShorts plays without sound.
  final bool shortsMuted;

  /// booruShorts moves to the next video when one ends instead of looping.
  final bool shortsAutoAdvance;

  /// booruShorts learns from likes, dislikes, and watch time, and orders
  /// videos by the viewer's interests.
  final bool shortsPersonalized;
  final ShortsExploration shortsExploration;

  /// The ratings booruShorts keeps, on top of the feed's rating filter.
  final ShortsContent shortsContent;

  /// Tags followed in booruShorts' Following tab (artists, characters).
  final List<String> shortsFollowing;

  /// The longest a video plays during auto-scroll, in seconds; 0 plays it
  /// to the end.
  final int shortsAutoScrollSeconds;
  static const shortsAutoScrollChoices = [0, 10, 15, 30, 60];

  /// booruShorts shrinks into picture-in-picture when leaving the app
  /// while a video plays.
  final bool shortsPictureInPicture;

  /// The app looks for a newer release when it starts and offers to
  /// install it.
  final bool checkUpdates;

  /// How many queued downloads run at the same time.
  final int downloadConcurrency;
  static const maxDownloadConcurrency = 4;

  /// Safe mode, switched from the drawer: only safe ratings, with blurring
  /// on. Switching it off restores [safeModeRatings] and the two blur
  /// settings saved when it was switched on.
  final bool safeMode;
  final List<Rating> safeModeRatings;
  final bool safeModeBlurExplicit, safeModeBlurQuestionable;

  /// Recent searches pinned to the top of the history; pinned ones are
  /// kept when older searches drop off.
  final List<List<String>> pinnedSearches;

  /// The feed reopens each website where it was left (posts, page, scroll
  /// position) after the app restarts.
  final bool resumeFeed;

  /// Recent searches made in Search all sites, newest first; kept apart
  /// from [recentSearches], which belong to the feed.
  final List<List<String>> multiSearchHistory;

  /// How many opened posts Recently viewed keeps, between
  /// [minRecentlyViewedLimit] and [maxRecentlyViewedLimit].
  final int recentlyViewedLimit;
  static const defaultRecentlyViewedLimit = 100;
  static const minRecentlyViewedLimit = 30;
  static const maxRecentlyViewedLimit = 400;

  /// The website each recent or pinned search last ran on, keyed by
  /// [recentSearchKey]; searches saved before this was kept have none.
  final Map<String, Board> recentSearchBoards;

  /// The [recentSearchBoards] key for [query].
  static String recentSearchKey(List<String> query) =>
      _normalizedTags(query).join(' ');

  /// The [savedSearchMarks] key for [query] on [board].
  static String savedSearchKey(Board board, List<String> query) =>
      '${board.name}|${_normalizedTags(query).join(' ')}';

  /// Whether [uploader] is hidden on [board].
  bool hidesUploader(Board? board, String uploader) {
    if (board == null) return false;
    final name = _normalizeTag(uploader);
    return name.isNotEmpty &&
        (boardHiddenUploaders[board]?.contains(name) ?? false);
  }

  /// Every tag blocked on [board]: the shared list, then its own.
  List<String> blacklistFor(Board? board) {
    final own = board == null ? null : boardBlacklists[board];
    if (own == null || own.isEmpty) return blacklist;
    return _normalizedTags([...blacklist, ...own]);
  }

  /// The bookmarked searches shown on [board].
  List<List<String>> savedQueriesFor(Board? board) =>
      globalSavedQueries || board == null
      ? savedQueries
      : boardSavedQueries[board] ?? const [];

  AppSettings normalized() => AppSettings(
    columns: columns.clamp(1, 6),
    rows: rows.clamp(2, 8),
    batchSize: ((batchSize.clamp(50, 200) - 50) ~/ 10) * 10 + 50,
    blacklist: _normalizedTags(blacklist),
    downloadDirectory: downloadDirectory,
    excludeAi: excludeAi,
    gesturesEnabled: gesturesEnabled,
    hierarchicalGrid: hierarchicalGrid,
    hidePostTags: hidePostTags,
    blurExplicit: blurExplicit,
    blurQuestionable: blurQuestionable,
    savedQueries: _normalizedQueries(savedQueries),
    recentSearches: _normalizedQueries(recentSearches, limit: 30),
    selectedRatings: _normalizedRatings(selectedRatings),
    searchedTagCounts: _normalizedCounts(searchedTagCounts),
    browsedTagCounts: _normalizedCounts(browsedTagCounts),
    videoQuality: videoQuality < 0 ? 0 : videoQuality,
    boardOrder: _normalizedBoardOrder(boardOrder),
    hiddenBoards: _normalizedHiddenBoards(hiddenBoards),
    boardBlacklists: _normalizedBoardTags(boardBlacklists),
    boardSavedQueries: _normalizedBoardQueries(boardSavedQueries),
    globalSavedQueries: globalSavedQueries,
    theme: theme,
    secureScreen: secureScreen,
    appLock: appLock,
    incognito: incognito,
    noShare: noShare,
    dataSaver: dataSaver,
    slideshowSeconds: slideshowSeconds.clamp(2, 60),
    doubleTapFavorite: doubleTapFavorite,
    holdQuickActions: holdQuickActions,
    volumeKeyPaging: volumeKeyPaging,
    oneHanded: oneHanded,
    handedness: handedness,
    classicDrawer: classicDrawer,
    surfaceOpacity: surfaceOpacity.clamp(20, 100),
    surfaceBlur: surfaceBlur.clamp(0, 30),
    panelOpacity: panelOpacity.clamp(20, 100),
    detailsOpacity: detailsOpacity.clamp(20, 100),
    hidePanelOnScroll: hidePanelOnScroll,
    reduceMotion: reduceMotion,
    aiExemptBoards: List.unmodifiable(
      Board.values.where(aiExemptBoards.toSet().contains),
    ),
    aiNoticeShown: aiNoticeShown,
    multiSearchOff: List.unmodifiable(
      Board.values.where(multiSearchOff.toSet().contains),
    ),
    filenameTemplate: filenameTemplate.trim().isEmpty
        ? defaultFilenameTemplate
        : filenameTemplate.trim().length > 120
        ? filenameTemplate.trim().substring(0, 120)
        : filenameTemplate.trim(),
    autoFavoriteOnDownload: autoFavoriteOnDownload,
    boardHiddenUploaders: _normalizedBoardTags(boardHiddenUploaders),
    savedSearchMarks: _normalizedMarks(savedSearchMarks),
    shortsTags: List.unmodifiable(_normalizedTags(shortsTags).take(20)),
    shortsOff: List.unmodifiable(
      Board.values.where(shortsOff.toSet().contains),
    ),
    shortsMuted: shortsMuted,
    shortsAutoAdvance: shortsAutoAdvance,
    shortsPersonalized: shortsPersonalized,
    shortsExploration: shortsExploration,
    shortsContent: shortsContent,
    shortsFollowing: List.unmodifiable(
      _normalizedTags(shortsFollowing).take(50),
    ),
    shortsAutoScrollSeconds:
        shortsAutoScrollChoices.contains(shortsAutoScrollSeconds)
        ? shortsAutoScrollSeconds
        : 0,
    shortsPictureInPicture: shortsPictureInPicture,
    checkUpdates: checkUpdates,
    downloadConcurrency: downloadConcurrency.clamp(1, maxDownloadConcurrency),
    safeMode: safeMode,
    safeModeRatings: safeMode
        ? _normalizedRatings(safeModeRatings)
        : const <Rating>[],
    safeModeBlurExplicit: safeMode && safeModeBlurExplicit,
    safeModeBlurQuestionable: safeMode && safeModeBlurQuestionable,
    pinnedSearches: _normalizedQueries(pinnedSearches, limit: 20),
    resumeFeed: resumeFeed,
    multiSearchHistory: _normalizedQueries(multiSearchHistory, limit: 30),
    recentlyViewedLimit: recentlyViewedLimit.clamp(
      minRecentlyViewedLimit,
      maxRecentlyViewedLimit,
    ),
    recentSearchBoards: _normalizedSearchBoards(recentSearchBoards, [
      ..._normalizedQueries(recentSearches, limit: 30),
      ..._normalizedQueries(pinnedSearches, limit: 20),
    ]),
  );

  AppSettings copyWith({
    int? columns,
    int? rows,
    int? batchSize,
    List<String>? blacklist,
    Object? downloadDirectory = _unset,
    bool? excludeAi,
    bool? gesturesEnabled,
    bool? hierarchicalGrid,
    bool? hidePostTags,
    bool? blurExplicit,
    bool? blurQuestionable,
    List<List<String>>? savedQueries,
    List<List<String>>? recentSearches,
    List<Rating>? selectedRatings,
    Map<String, int>? searchedTagCounts,
    Map<String, int>? browsedTagCounts,
    int? videoQuality,
    List<Board>? boardOrder,
    List<Board>? hiddenBoards,
    Map<Board, List<String>>? boardBlacklists,
    Map<Board, List<List<String>>>? boardSavedQueries,
    bool? globalSavedQueries,
    ThemeChoice? theme,
    bool? secureScreen,
    bool? appLock,
    bool? incognito,
    bool? noShare,
    DataSaverMode? dataSaver,
    int? slideshowSeconds,
    bool? doubleTapFavorite,
    bool? holdQuickActions,
    bool? volumeKeyPaging,
    bool? oneHanded,
    Handedness? handedness,
    bool? classicDrawer,
    int? surfaceOpacity,
    int? surfaceBlur,
    int? panelOpacity,
    int? detailsOpacity,
    bool? hidePanelOnScroll,
    bool? reduceMotion,
    List<Board>? aiExemptBoards,
    bool? aiNoticeShown,
    List<Board>? multiSearchOff,
    String? filenameTemplate,
    bool? autoFavoriteOnDownload,
    Map<Board, List<String>>? boardHiddenUploaders,
    Map<String, int>? savedSearchMarks,
    List<String>? shortsTags,
    List<Board>? shortsOff,
    bool? shortsMuted,
    bool? shortsAutoAdvance,
    bool? shortsPersonalized,
    ShortsExploration? shortsExploration,
    ShortsContent? shortsContent,
    List<String>? shortsFollowing,
    int? shortsAutoScrollSeconds,
    bool? shortsPictureInPicture,
    bool? checkUpdates,
    int? downloadConcurrency,
    bool? safeMode,
    List<Rating>? safeModeRatings,
    bool? safeModeBlurExplicit,
    bool? safeModeBlurQuestionable,
    List<List<String>>? pinnedSearches,
    bool? resumeFeed,
    List<List<String>>? multiSearchHistory,
    int? recentlyViewedLimit,
    Map<String, Board>? recentSearchBoards,
  }) => AppSettings(
    columns: columns ?? this.columns,
    rows: rows ?? this.rows,
    batchSize: batchSize ?? this.batchSize,
    blacklist: blacklist ?? this.blacklist,
    downloadDirectory: identical(downloadDirectory, _unset)
        ? this.downloadDirectory
        : downloadDirectory as String?,
    excludeAi: excludeAi ?? this.excludeAi,
    gesturesEnabled: gesturesEnabled ?? this.gesturesEnabled,
    hierarchicalGrid: hierarchicalGrid ?? this.hierarchicalGrid,
    hidePostTags: hidePostTags ?? this.hidePostTags,
    blurExplicit: blurExplicit ?? this.blurExplicit,
    blurQuestionable: blurQuestionable ?? this.blurQuestionable,
    savedQueries: savedQueries ?? this.savedQueries,
    recentSearches: recentSearches ?? this.recentSearches,
    selectedRatings: selectedRatings ?? this.selectedRatings,
    searchedTagCounts: searchedTagCounts ?? this.searchedTagCounts,
    browsedTagCounts: browsedTagCounts ?? this.browsedTagCounts,
    videoQuality: videoQuality ?? this.videoQuality,
    boardOrder: boardOrder ?? this.boardOrder,
    hiddenBoards: hiddenBoards ?? this.hiddenBoards,
    boardBlacklists: boardBlacklists ?? this.boardBlacklists,
    boardSavedQueries: boardSavedQueries ?? this.boardSavedQueries,
    globalSavedQueries: globalSavedQueries ?? this.globalSavedQueries,
    theme: theme ?? this.theme,
    secureScreen: secureScreen ?? this.secureScreen,
    appLock: appLock ?? this.appLock,
    incognito: incognito ?? this.incognito,
    noShare: noShare ?? this.noShare,
    dataSaver: dataSaver ?? this.dataSaver,
    slideshowSeconds: slideshowSeconds ?? this.slideshowSeconds,
    doubleTapFavorite: doubleTapFavorite ?? this.doubleTapFavorite,
    holdQuickActions: holdQuickActions ?? this.holdQuickActions,
    volumeKeyPaging: volumeKeyPaging ?? this.volumeKeyPaging,
    oneHanded: oneHanded ?? this.oneHanded,
    handedness: handedness ?? this.handedness,
    classicDrawer: classicDrawer ?? this.classicDrawer,
    surfaceOpacity: surfaceOpacity ?? this.surfaceOpacity,
    surfaceBlur: surfaceBlur ?? this.surfaceBlur,
    panelOpacity: panelOpacity ?? this.panelOpacity,
    detailsOpacity: detailsOpacity ?? this.detailsOpacity,
    hidePanelOnScroll: hidePanelOnScroll ?? this.hidePanelOnScroll,
    reduceMotion: reduceMotion ?? this.reduceMotion,
    aiExemptBoards: aiExemptBoards ?? this.aiExemptBoards,
    aiNoticeShown: aiNoticeShown ?? this.aiNoticeShown,
    multiSearchOff: multiSearchOff ?? this.multiSearchOff,
    filenameTemplate: filenameTemplate ?? this.filenameTemplate,
    autoFavoriteOnDownload:
        autoFavoriteOnDownload ?? this.autoFavoriteOnDownload,
    boardHiddenUploaders: boardHiddenUploaders ?? this.boardHiddenUploaders,
    savedSearchMarks: savedSearchMarks ?? this.savedSearchMarks,
    shortsTags: shortsTags ?? this.shortsTags,
    shortsOff: shortsOff ?? this.shortsOff,
    shortsMuted: shortsMuted ?? this.shortsMuted,
    shortsAutoAdvance: shortsAutoAdvance ?? this.shortsAutoAdvance,
    shortsPersonalized: shortsPersonalized ?? this.shortsPersonalized,
    shortsExploration: shortsExploration ?? this.shortsExploration,
    shortsContent: shortsContent ?? this.shortsContent,
    shortsFollowing: shortsFollowing ?? this.shortsFollowing,
    shortsAutoScrollSeconds:
        shortsAutoScrollSeconds ?? this.shortsAutoScrollSeconds,
    shortsPictureInPicture:
        shortsPictureInPicture ?? this.shortsPictureInPicture,
    checkUpdates: checkUpdates ?? this.checkUpdates,
    downloadConcurrency: downloadConcurrency ?? this.downloadConcurrency,
    safeMode: safeMode ?? this.safeMode,
    safeModeRatings: safeModeRatings ?? this.safeModeRatings,
    safeModeBlurExplicit: safeModeBlurExplicit ?? this.safeModeBlurExplicit,
    safeModeBlurQuestionable:
        safeModeBlurQuestionable ?? this.safeModeBlurQuestionable,
    pinnedSearches: pinnedSearches ?? this.pinnedSearches,
    resumeFeed: resumeFeed ?? this.resumeFeed,
    multiSearchHistory: multiSearchHistory ?? this.multiSearchHistory,
    recentlyViewedLimit: recentlyViewedLimit ?? this.recentlyViewedLimit,
    recentSearchBoards: recentSearchBoards ?? this.recentSearchBoards,
  ).normalized();
  static const _unset = Object();

  Map<String, dynamic> toMap() => {
    'columns': columns,
    'rows': rows,
    'batchSize': batchSize,
    'blacklist': blacklist,
    'downloadDirectory': downloadDirectory,
    'excludeAi': excludeAi,
    'gesturesEnabled': gesturesEnabled,
    'hierarchicalGrid': hierarchicalGrid,
    'hidePostTags': hidePostTags,
    'blurExplicit': blurExplicit,
    'blurQuestionable': blurQuestionable,
    'savedQueries': savedQueries,
    'recentSearches': recentSearches,
    'selectedRatings': selectedRatings.map((rating) => rating.name).toList(),
    'ratingsVersion': _ratingsVersion,
    'searchedTagCounts': searchedTagCounts,
    'browsedTagCounts': browsedTagCounts,
    'videoQuality': videoQuality,
    'boardOrder': boardOrder.map((board) => board.name).toList(),
    'hiddenBoards': hiddenBoards.map((board) => board.name).toList(),
    'boardBlacklists': {
      for (final entry in boardBlacklists.entries) entry.key.name: entry.value,
    },
    'boardSavedQueries': {
      for (final entry in boardSavedQueries.entries)
        entry.key.name: entry.value,
    },
    'globalSavedQueries': globalSavedQueries,
    'theme': theme.name,
    'secureScreen': secureScreen,
    'appLock': appLock,
    'incognito': incognito,
    'noShare': noShare,
    'dataSaver': dataSaver.name,
    'slideshowSeconds': slideshowSeconds,
    'doubleTapFavorite': doubleTapFavorite,
    'holdQuickActions': holdQuickActions,
    'volumeKeyPaging': volumeKeyPaging,
    'oneHanded': oneHanded,
    'handedness': handedness.name,
    'classicDrawer': classicDrawer,
    'surfaceOpacity': surfaceOpacity,
    'surfaceBlur': surfaceBlur,
    'panelOpacity': panelOpacity,
    'detailsOpacity': detailsOpacity,
    'hidePanelOnScroll': hidePanelOnScroll,
    'reduceMotion': reduceMotion,
    'aiExemptBoards': aiExemptBoards.map((board) => board.name).toList(),
    'aiNoticeShown': aiNoticeShown,
    'multiSearchOff': multiSearchOff.map((board) => board.name).toList(),
    'filenameTemplate': filenameTemplate,
    'autoFavoriteOnDownload': autoFavoriteOnDownload,
    'boardHiddenUploaders': {
      for (final entry in boardHiddenUploaders.entries)
        entry.key.name: entry.value,
    },
    'savedSearchMarks': savedSearchMarks,
    'shortsTags': shortsTags,
    'shortsOff': shortsOff.map((board) => board.name).toList(),
    'shortsMuted': shortsMuted,
    'shortsAutoAdvance': shortsAutoAdvance,
    'shortsPersonalized': shortsPersonalized,
    'shortsExploration': shortsExploration.name,
    'shortsContent': shortsContent.name,
    'shortsFollowing': shortsFollowing,
    'shortsAutoScrollSeconds': shortsAutoScrollSeconds,
    'shortsPictureInPicture': shortsPictureInPicture,
    'checkUpdates': checkUpdates,
    'downloadConcurrency': downloadConcurrency,
    'safeMode': safeMode,
    'safeModeRatings': safeModeRatings.map((rating) => rating.name).toList(),
    'safeModeBlurExplicit': safeModeBlurExplicit,
    'safeModeBlurQuestionable': safeModeBlurQuestionable,
    'pinnedSearches': pinnedSearches,
    'resumeFeed': resumeFeed,
    'multiSearchHistory': multiSearchHistory,
    'recentlyViewedLimit': recentlyViewedLimit,
    'recentSearchBoards': {
      for (final entry in recentSearchBoards.entries)
        entry.key: entry.value.name,
    },
  };
  factory AppSettings.fromMap(Map<dynamic, dynamic> map) => AppSettings(
    columns: _asInt(map['columns'], 3),
    rows: _asInt(map['rows'], 4),
    batchSize: _asInt(map['batchSize'], 50),
    blacklist: (map['blacklist'] as List? ?? const [])
        .map((e) => '$e')
        .toList(),
    downloadDirectory: map['downloadDirectory'] as String?,
    excludeAi: _asBool(map['excludeAi'] ?? map['noAi'], true),
    gesturesEnabled: _asBool(map['gesturesEnabled'], true),
    hierarchicalGrid: _asBool(map['hierarchicalGrid'], false),
    hidePostTags: _asBool(map['hidePostTags'], false),
    blurExplicit: _asBool(map['blurExplicit'], false),
    blurQuestionable: _asBool(map['blurQuestionable'], false),
    savedQueries: _queriesFromMap(map['savedQueries']),
    recentSearches: _queriesFromMap(map['recentSearches']),
    selectedRatings: _ratingsFromMap(
      map['selectedRatings'],
      legacy: _asInt(map['ratingsVersion'], 1) < _ratingsVersion,
    ),
    searchedTagCounts: _countsFromMap(map['searchedTagCounts']),
    browsedTagCounts: _countsFromMap(map['browsedTagCounts']),
    videoQuality: _asInt(map['videoQuality'], 0),
    boardOrder: _boardsFromMap(map['boardOrder']),
    hiddenBoards: _boardsFromMap(map['hiddenBoards']),
    boardBlacklists: _boardMapFrom(
      map['boardBlacklists'],
      (value) => value is List ? value.map((tag) => '$tag').toList() : null,
    ),
    boardSavedQueries: _boardMapFrom(
      map['boardSavedQueries'],
      (value) => value is List ? _queriesFromMap(value) : null,
    ),
    globalSavedQueries: _asBool(map['globalSavedQueries'], false),
    // Settings saved before the theme choice stored an AMOLED switch.
    theme:
        ThemeChoice.values.asNameMap()['${map['theme']}'] ??
        (_asBool(map['amoledTheme'], false)
            ? ThemeChoice.amoled
            : ThemeChoice.standard),
    secureScreen: _asBool(map['secureScreen'], false),
    appLock: _asBool(map['appLock'], false),
    incognito: _asBool(map['incognito'], false),
    noShare: _asBool(map['noShare'], false),
    dataSaver:
        DataSaverMode.values.asNameMap()['${map['dataSaver']}'] ??
        DataSaverMode.off,
    slideshowSeconds: _asInt(map['slideshowSeconds'], 5),
    doubleTapFavorite: _asBool(map['doubleTapFavorite'], false),
    holdQuickActions: _asBool(map['holdQuickActions'], false),
    volumeKeyPaging: _asBool(map['volumeKeyPaging'], false),
    oneHanded: _asBool(map['oneHanded'], false),
    handedness:
        Handedness.values.asNameMap()['${map['handedness']}'] ??
        Handedness.right,
    classicDrawer: _asBool(map['classicDrawer'], false),
    surfaceOpacity: _asInt(map['surfaceOpacity'], 80),
    surfaceBlur: _asInt(map['surfaceBlur'], 16),
    // Settings saved before the separate opacities used the shared one.
    panelOpacity: _asInt(map['panelOpacity'] ?? map['surfaceOpacity'], 80),
    detailsOpacity: _asInt(map['detailsOpacity'] ?? map['surfaceOpacity'], 80),
    hidePanelOnScroll: _asBool(map['hidePanelOnScroll'], true),
    reduceMotion: _asBool(map['reduceMotion'], false),
    aiExemptBoards: map['aiExemptBoards'] is List
        ? _boardsFromMap(map['aiExemptBoards'])
        : const [Board.aibooru],
    aiNoticeShown: _asBool(map['aiNoticeShown'], false),
    multiSearchOff: _boardsFromMap(map['multiSearchOff']),
    filenameTemplate: map['filenameTemplate'] is String
        ? map['filenameTemplate'] as String
        : defaultFilenameTemplate,
    autoFavoriteOnDownload: _asBool(map['autoFavoriteOnDownload'], false),
    boardHiddenUploaders: _boardMapFrom(
      map['boardHiddenUploaders'],
      (value) => value is List ? value.map((name) => '$name').toList() : null,
    ),
    savedSearchMarks: _countsFromMap(map['savedSearchMarks']),
    shortsTags: (map['shortsTags'] as List? ?? const [])
        .map((tag) => '$tag')
        .toList(),
    shortsOff: _boardsFromMap(map['shortsOff']),
    shortsMuted: _asBool(map['shortsMuted'], false),
    shortsAutoAdvance: _asBool(map['shortsAutoAdvance'], false),
    shortsPersonalized: _asBool(map['shortsPersonalized'], true),
    shortsExploration:
        ShortsExploration.values.asNameMap()['${map['shortsExploration']}'] ??
        ShortsExploration.normal,
    shortsContent:
        ShortsContent.values.asNameMap()['${map['shortsContent']}'] ??
        ShortsContent.all,
    shortsFollowing: (map['shortsFollowing'] as List? ?? const [])
        .map((tag) => '$tag')
        .toList(),
    shortsAutoScrollSeconds: _asInt(map['shortsAutoScrollSeconds'], 0),
    shortsPictureInPicture: _asBool(map['shortsPictureInPicture'], true),
    checkUpdates: _asBool(map['checkUpdates'], true),
    downloadConcurrency: _asInt(map['downloadConcurrency'], 2),
    safeMode: _asBool(map['safeMode'], false),
    safeModeRatings: map['safeModeRatings'] is List
        ? _ratingsFromMap(
            map['safeModeRatings'],
            legacy: _asInt(map['ratingsVersion'], 1) < _ratingsVersion,
          )
        : const [],
    safeModeBlurExplicit: _asBool(map['safeModeBlurExplicit'], false),
    safeModeBlurQuestionable: _asBool(map['safeModeBlurQuestionable'], false),
    pinnedSearches: _queriesFromMap(map['pinnedSearches']),
    resumeFeed: _asBool(map['resumeFeed'], true),
    multiSearchHistory: _queriesFromMap(map['multiSearchHistory']),
    recentlyViewedLimit: _asInt(
      map['recentlyViewedLimit'],
      defaultRecentlyViewedLimit,
    ),
    recentSearchBoards: _searchBoardsFromMap(map['recentSearchBoards']),
  ).normalized();
  String encode() => jsonEncode(toMap());
  factory AppSettings.decode(String value) =>
      AppSettings.fromMap(jsonDecode(value) as Map);
  static int _asInt(dynamic value, int fallback) =>
      value is num ? value.toInt() : int.tryParse('$value') ?? fallback;
  static bool _asBool(dynamic value, bool fallback) => value is bool
      ? value
      : value == 1 || value == '1' || value == 'true'
      ? true
      : value == 0 || value == '0' || value == 'false'
      ? false
      : fallback;

  static String _normalizeTag(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  static List<String> _normalizedTags(Iterable<String> values) {
    final result = <String>[];
    final seen = <String>{};
    for (final value in values) {
      final tag = _normalizeTag(value);
      if (tag.isNotEmpty && seen.add(tag)) result.add(tag);
    }
    return List.unmodifiable(result);
  }

  static List<List<String>> _normalizedQueries(
    Iterable<List<String>> values, {
    int limit = 50,
  }) {
    final result = <List<String>>[];
    final seen = <String>{};
    for (final query in values) {
      final tags = _normalizedTags(query);
      if (tags.isEmpty) continue;
      final key = tags.join('\u0000');
      if (seen.add(key)) result.add(tags);
      if (result.length == limit) break;
    }
    return List.unmodifiable(result);
  }

  static List<List<String>> _queriesFromMap(dynamic value) => value is List
      ? value
            .whereType<List>()
            .map((query) => query.map((tag) => '$tag').toList())
            .toList()
      : const [];

  /// Settings saved before [Rating.sensitive] existed have no
  /// `ratingsVersion`; 2 adds sensitive.
  static const _ratingsVersion = 2;

  /// [legacy] lists come from before sensitive existed, when Danbooru's
  /// sensitive posts passed as general. They gain sensitive only when they
  /// kept both levels around it (general and questionable), so "General
  /// only" now means general alone.
  static List<Rating> _ratingsFromMap(dynamic value, {bool legacy = false}) {
    if (value is! List) return Rating.values;
    final ratings = value.map(RatingInfo.parse).whereType<Rating>().toList();
    if (legacy &&
        ratings.contains(Rating.general) &&
        ratings.contains(Rating.questionable)) {
      ratings.add(Rating.sensitive);
    }
    return ratings;
  }

  static Map<Board, T> _boardMapFrom<T>(
    dynamic value,
    T? Function(dynamic) parse,
  ) {
    if (value is! Map) return const {};
    final byName = Board.values.asNameMap();
    final result = <Board, T>{};
    for (final entry in value.entries) {
      final board = byName['${entry.key}'];
      final parsed = parse(entry.value);
      if (board != null && parsed != null) result[board] = parsed;
    }
    return result;
  }

  static Map<Board, List<String>> _normalizedBoardTags(
    Map<Board, List<String>> values,
  ) {
    final result = <Board, List<String>>{};
    for (final board in Board.values) {
      final tags = _normalizedTags(values[board] ?? const []);
      if (tags.isNotEmpty) result[board] = tags;
    }
    return Map.unmodifiable(result);
  }

  static Map<Board, List<List<String>>> _normalizedBoardQueries(
    Map<Board, List<List<String>>> values,
  ) {
    final result = <Board, List<List<String>>>{};
    for (final board in Board.values) {
      final queries = _normalizedQueries(values[board] ?? const []);
      if (queries.isNotEmpty) result[board] = queries;
    }
    return Map.unmodifiable(result);
  }

  static Map<String, Board> _searchBoardsFromMap(dynamic value) {
    if (value is! Map) return const {};
    final byName = Board.values.asNameMap();
    final result = <String, Board>{};
    for (final entry in value.entries) {
      final board = byName['${entry.value}'];
      if (board != null) result['${entry.key}'] = board;
    }
    return result;
  }

  /// [values] for the searches in [queries] only, so an entry leaves with
  /// its search; retired websites and ones this edition does not offer
  /// are dropped.
  static Map<String, Board> _normalizedSearchBoards(
    Map<String, Board> values,
    Iterable<List<String>> queries,
  ) {
    final result = <String, Board>{};
    for (final query in queries) {
      final key = query.join(' ');
      final board = values[key];
      if (board != null &&
          !board.isRetired &&
          ContentPolicy.current.offers(board)) {
        result[key] = board;
      }
    }
    return Map.unmodifiable(result);
  }

  static List<Board> _boardsFromMap(dynamic value) {
    if (value is! List) return const [];
    final byName = Board.values.asNameMap();
    return value.map((name) => byName['$name']).whereType<Board>().toList();
  }

  // Unknown or missing boards (e.g. ones added in a later version) are
  // appended in their default position order; retired boards are dropped.
  static List<Board> _normalizedBoardOrder(Iterable<Board> values) {
    final result = <Board>{...values, ...listedBoards};
    return List.unmodifiable(
      result.where(
        (board) => !board.isRetired && ContentPolicy.current.offers(board),
      ),
    );
  }

  static List<Board> _normalizedHiddenBoards(Iterable<Board> values) {
    final hidden = values.toSet();
    if (listedBoards.every(hidden.contains)) return const [];
    return List.unmodifiable(listedBoards.where(hidden.contains));
  }

  static List<Rating> _normalizedRatings(Iterable<Rating> values) =>
      List.unmodifiable(Rating.values.where(values.toSet().contains));

  static Map<String, int> _countsFromMap(dynamic value) => value is Map
      ? value.map((key, count) => MapEntry('$key', _asInt(count, 0)))
      : const {};

  // Keys keep their case-sensitive board prefix; only the newest 200 stay.
  static Map<String, int> _normalizedMarks(Map<String, int> values) {
    final entries = values.entries
        .where((entry) => entry.key.contains('|') && entry.value > 0)
        .toList();
    final kept = entries.length > 200
        ? entries.sublist(entries.length - 200)
        : entries;
    return Map.unmodifiable(Map.fromEntries(kept));
  }

  static Map<String, int> _normalizedCounts(Map<String, int> values) {
    final result = <String, int>{};
    for (final entry in values.entries) {
      final key = _normalizeTag(entry.key);
      if (key.isNotEmpty && entry.value > 0) {
        result[key] = (result[key] ?? 0) + entry.value;
      }
    }
    final entries = result.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount == 0 ? a.key.compareTo(b.key) : byCount;
      });
    return Map.unmodifiable(Map.fromEntries(entries.take(100)));
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! AppSettings) return false;
    if (other.columns != columns ||
        other.rows != rows ||
        other.batchSize != batchSize ||
        other.downloadDirectory != downloadDirectory ||
        other.excludeAi != excludeAi ||
        other.gesturesEnabled != gesturesEnabled ||
        other.hierarchicalGrid != hierarchicalGrid ||
        other.hidePostTags != hidePostTags ||
        other.blurExplicit != blurExplicit ||
        other.blurQuestionable != blurQuestionable ||
        other.videoQuality != videoQuality ||
        !_sameBoards(other.boardOrder, boardOrder) ||
        !_sameBoards(other.hiddenBoards, hiddenBoards) ||
        other.globalSavedQueries != globalSavedQueries ||
        other.theme != theme ||
        other.secureScreen != secureScreen ||
        other.appLock != appLock ||
        other.incognito != incognito ||
        other.noShare != noShare ||
        other.dataSaver != dataSaver ||
        other.slideshowSeconds != slideshowSeconds ||
        other.doubleTapFavorite != doubleTapFavorite ||
        other.holdQuickActions != holdQuickActions ||
        other.volumeKeyPaging != volumeKeyPaging ||
        other.oneHanded != oneHanded ||
        other.handedness != handedness ||
        other.classicDrawer != classicDrawer ||
        other.surfaceOpacity != surfaceOpacity ||
        other.surfaceBlur != surfaceBlur ||
        other.panelOpacity != panelOpacity ||
        other.detailsOpacity != detailsOpacity ||
        other.hidePanelOnScroll != hidePanelOnScroll ||
        other.reduceMotion != reduceMotion ||
        !_sameBoards(other.aiExemptBoards, aiExemptBoards) ||
        other.aiNoticeShown != aiNoticeShown ||
        !_sameBoards(other.multiSearchOff, multiSearchOff) ||
        other.filenameTemplate != filenameTemplate ||
        other.autoFavoriteOnDownload != autoFavoriteOnDownload ||
        !_sameBoardTags(other.boardHiddenUploaders, boardHiddenUploaders) ||
        !_sameCounts(other.savedSearchMarks, savedSearchMarks) ||
        !_sameTags(other.shortsTags, shortsTags) ||
        !_sameBoards(other.shortsOff, shortsOff) ||
        other.shortsMuted != shortsMuted ||
        other.shortsAutoAdvance != shortsAutoAdvance ||
        other.shortsPersonalized != shortsPersonalized ||
        other.shortsExploration != shortsExploration ||
        other.shortsContent != shortsContent ||
        !_sameTags(other.shortsFollowing, shortsFollowing) ||
        other.shortsAutoScrollSeconds != shortsAutoScrollSeconds ||
        other.shortsPictureInPicture != shortsPictureInPicture ||
        other.checkUpdates != checkUpdates ||
        other.downloadConcurrency != downloadConcurrency ||
        other.safeMode != safeMode ||
        !_sameRatings(other.safeModeRatings, safeModeRatings) ||
        other.safeModeBlurExplicit != safeModeBlurExplicit ||
        other.safeModeBlurQuestionable != safeModeBlurQuestionable ||
        !_sameQueries(other.pinnedSearches, pinnedSearches) ||
        other.resumeFeed != resumeFeed ||
        !_sameQueries(other.multiSearchHistory, multiSearchHistory) ||
        other.recentlyViewedLimit != recentlyViewedLimit ||
        !_sameSearchBoards(other.recentSearchBoards, recentSearchBoards) ||
        !_sameBoardTags(other.boardBlacklists, boardBlacklists) ||
        !_sameBoardQueries(other.boardSavedQueries, boardSavedQueries) ||
        other.blacklist.length != blacklist.length ||
        other.savedQueries.length != savedQueries.length ||
        other.recentSearches.length != recentSearches.length) {
      return false;
    }
    if (other.selectedRatings.length != selectedRatings.length ||
        other.searchedTagCounts.length != searchedTagCounts.length ||
        other.browsedTagCounts.length != browsedTagCounts.length ||
        !_sameRatings(other.selectedRatings, selectedRatings) ||
        !_sameCounts(other.searchedTagCounts, searchedTagCounts) ||
        !_sameCounts(other.browsedTagCounts, browsedTagCounts)) {
      return false;
    }
    for (var i = 0; i < blacklist.length; i++) {
      if (blacklist[i] != other.blacklist[i]) return false;
    }
    return _sameQueries(savedQueries, other.savedQueries) &&
        _sameQueries(recentSearches, other.recentSearches);
  }

  static bool _sameTags(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameQueries(List<List<String>> a, List<List<String>> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_sameTags(a[i], b[i])) return false;
    }
    return true;
  }

  static bool _sameBoardTags(
    Map<Board, List<String>> a,
    Map<Board, List<String>> b,
  ) =>
      a.length == b.length &&
      a.entries.every((entry) {
        final other = b[entry.key];
        return other != null && _sameTags(entry.value, other);
      });

  static bool _sameSearchBoards(Map<String, Board> a, Map<String, Board> b) =>
      a.length == b.length &&
      a.entries.every((entry) => b[entry.key] == entry.value);

  static bool _sameBoardQueries(
    Map<Board, List<List<String>>> a,
    Map<Board, List<List<String>>> b,
  ) =>
      a.length == b.length &&
      a.entries.every((entry) {
        final other = b[entry.key];
        return other != null && _sameQueries(entry.value, other);
      });

  @override
  int get hashCode => Object.hashAll([
    columns,
    rows,
    batchSize,
    downloadDirectory,
    excludeAi,
    gesturesEnabled,
    hierarchicalGrid,
    hidePostTags,
    blurExplicit,
    blurQuestionable,
    Object.hashAll(blacklist),
    Object.hashAll(savedQueries.map(Object.hashAll)),
    Object.hashAll(recentSearches.map(Object.hashAll)),
    Object.hashAll(selectedRatings),
    _countsHash(searchedTagCounts),
    _countsHash(browsedTagCounts),
    videoQuality,
    Object.hashAll(boardOrder),
    Object.hashAll(hiddenBoards),
    globalSavedQueries,
    theme,
    secureScreen,
    appLock,
    incognito,
    noShare,
    dataSaver,
    slideshowSeconds,
    doubleTapFavorite,
    holdQuickActions,
    volumeKeyPaging,
    oneHanded,
    handedness,
    classicDrawer,
    surfaceOpacity,
    surfaceBlur,
    panelOpacity,
    detailsOpacity,
    hidePanelOnScroll,
    reduceMotion,
    Object.hashAll(aiExemptBoards),
    aiNoticeShown,
    Object.hashAll(multiSearchOff),
    filenameTemplate,
    autoFavoriteOnDownload,
    _countsHash(savedSearchMarks),
    Object.hashAll(shortsTags),
    Object.hashAll(shortsOff),
    shortsMuted,
    shortsAutoAdvance,
    shortsPersonalized,
    shortsExploration,
    shortsContent,
    Object.hashAll(shortsFollowing),
    shortsAutoScrollSeconds,
    shortsPictureInPicture,
    checkUpdates,
    downloadConcurrency,
    safeMode,
    Object.hashAll(safeModeRatings),
    safeModeBlurExplicit,
    safeModeBlurQuestionable,
    Object.hashAll(pinnedSearches.map(Object.hashAll)),
    resumeFeed,
    Object.hashAll(multiSearchHistory.map(Object.hashAll)),
    recentlyViewedLimit,
    Object.hashAllUnordered(
      recentSearchBoards.entries.map(
        (entry) => Object.hash(entry.key, entry.value),
      ),
    ),
    Object.hashAll(
      boardHiddenUploaders.entries.map(
        (entry) => Object.hash(entry.key, Object.hashAll(entry.value)),
      ),
    ),
    Object.hashAll(
      boardBlacklists.entries.map(
        (entry) => Object.hash(entry.key, Object.hashAll(entry.value)),
      ),
    ),
    Object.hashAll(
      boardSavedQueries.entries.map(
        (entry) => Object.hash(
          entry.key,
          Object.hashAll(entry.value.map(Object.hashAll)),
        ),
      ),
    ),
  ]);

  static bool _sameBoards(List<Board> a, List<Board> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameRatings(List<Rating> a, List<Rating> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _sameCounts(Map<String, int> a, Map<String, int> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  static int _countsHash(Map<String, int> counts) => Object.hashAll(
    (counts.entries.toList()..sort((a, b) => a.key.compareTo(b.key))).map(
      (entry) => Object.hash(entry.key, entry.value),
    ),
  );
}

/// A post or search named by a website link opened with, or shared to, the
/// app: the website, and either the post's ID or the searched tags.
class PostLink {
  const PostLink(this.board, {this.postId, this.tags = const []});
  final Board board;
  final String? postId;
  final List<String> tags;

  static final _url = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);
  static final _numericId = RegExp(r'^\d{1,12}$');
  // Sankaku and Idol Complex post IDs are opaque alphanumeric strings.
  static final _opaqueId = RegExp(r'^[A-Za-z0-9]{1,64}$');

  /// The first link in [text] to a supported website's post or search;
  /// null when there is none. Retired websites are not recognized.
  static PostLink? parse(String text) {
    for (final match in _url.allMatches(text).take(5)) {
      final uri = Uri.tryParse(_trimTrailing(match[0]!));
      final board = uri == null ? null : _boardFor(uri.host);
      if (board == null) continue;
      try {
        final link = _read(board, uri!);
        if (link != null) return link;
      } on FormatException {
        continue;
      } on ArgumentError {
        // Malformed percent-encoding in the query.
        continue;
      }
    }
    return null;
  }

  /// Drops punctuation that ends the sentence around a link, and a closing
  /// parenthesis that has no opening one inside the link.
  static String _trimTrailing(String url) {
    var value = url.replaceFirst(RegExp(r'[.,;:!?]+$'), '');
    if (value.endsWith(')') &&
        ')'.allMatches(value).length > '('.allMatches(value).length) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  static Board? _boardFor(String host) {
    var name = host.toLowerCase();
    if (name.startsWith('www.')) name = name.substring(4);
    return switch (name) {
      'safebooru.org' => Board.safebooru,
      'danbooru.donmai.us' || 'safebooru.donmai.us' => Board.danbooru,
      'konachan.com' || 'konachan.net' => Board.konachan,
      'yande.re' => Board.yandere,
      'e926.net' => Board.e926,
      'e621.net' => Board.e621,
      'gelbooru.com' => Board.gelbooru,
      'rule34.xxx' => Board.rule34,
      'sankakucomplex.com' ||
      'chan.sankakucomplex.com' ||
      'sankaku.app' => Board.sankaku,
      'idolcomplex.com' || 'idol.sankakucomplex.com' => Board.idolcomplex,
      'tbib.org' => Board.tbib,
      'nozomi.la' => Board.nozomi,
      'sakugabooru.com' => Board.sakugabooru,
      'xbooru.com' => Board.xbooru,
      'mspabooru.com' => Board.mspabooru,
      'e-shuushuu.net' => Board.eshuushuu,
      'booru.funmaker.moe' => Board.mikubooru,
      'emmytherobot.art' => Board.nanbooru,
      'realbooru.com' => Board.realbooru,
      'derpibooru.org' || 'trixiebooru.org' => Board.derpibooru,
      'aibooru.online' => Board.aibooru,
      _ => null,
    };
  }

  static PostLink? _read(Board board, Uri uri) {
    final path = uri.pathSegments.where((part) => part.isNotEmpty).toList();
    final query = uri.queryParameters;
    // The segment after [prefix] in the path, such as the ID in
    // `/post/show/<id>`.
    String? after(List<String> prefix) {
      for (var i = 0; i + prefix.length < path.length; i++) {
        var matches = true;
        for (var j = 0; j < prefix.length; j++) {
          if (path[i + j].toLowerCase() != prefix[j]) matches = false;
        }
        if (matches) return path[i + prefix.length];
      }
      return null;
    }

    final gelbooruPages = board == Board.safebooru || board.usesGelbooruSyntax;
    final id = switch (board) {
      _ when gelbooruPages =>
        query['page'] == 'post' && query['s'] == 'view' ? query['id'] : null,
      Board.danbooru ||
      Board.aibooru ||
      Board.e621 ||
      Board.e926 ||
      Board.mikubooru => after(['posts']),
      // Sankaku's current `/posts/<id>` (often after a language such as
      // `/en`) and older `/post/show/<id>` links.
      Board.sankaku ||
      Board.idolcomplex => after(['posts']) ?? after(['post', 'show']),
      Board.konachan ||
      Board.yandere ||
      Board.sakugabooru => after(['post', 'show']),
      Board.nanbooru => after(['post', 'view']),
      Board.nozomi => after(['post'])?.replaceFirst(RegExp(r'\.html$'), ''),
      // Derpibooru links images both as `/images/<id>` and as `/<id>`.
      Board.derpibooru =>
        after(['images']) ??
            (path.length == 1 && _numericId.hasMatch(path.first)
                ? path.first
                : null),
      Board.eshuushuu => after(['image']),
      _ => null,
    };
    if (id != null) {
      final valid = board.isSankakuFamily ? _opaqueId : _numericId;
      return valid.hasMatch(id) ? PostLink(board, postId: id) : null;
    }
    final last = path.isEmpty ? '' : path.last.toLowerCase();
    final String? search = switch (board) {
      _ when gelbooruPages =>
        query['page'] == 'post' && query['s'] == 'list' ? query['tags'] : null,
      Board.danbooru ||
      Board.aibooru ||
      Board.e621 ||
      Board.e926 ||
      Board.sankaku ||
      Board.idolcomplex => last == 'posts' ? query['tags'] : null,
      Board.mikubooru => last == 'posts' ? query['query'] : null,
      Board.konachan ||
      Board.yandere ||
      Board.sakugabooru => last == 'post' ? query['tags'] : null,
      // Shimmie: `/post/list/<tags>/<page>`.
      Board.nanbooru => after(['post', 'list']),
      // Nozomi: `/tag/<tag>-<page>.html`.
      Board.nozomi => after(['tag'])?.replaceFirst(RegExp(r'-\d+\.html$'), ''),
      // Philomena separates tags with commas; tag names have spaces, which
      // the app writes as underscores.
      Board.derpibooru =>
        last == 'search'
            ? query['q']
                  ?.split(',')
                  .map((tag) => tag.trim().replaceAll(' ', '_'))
                  .join(' ')
            : null,
      _ => null,
    };
    final tags = (search ?? '')
        .split(RegExp(r'\s+'))
        .where((tag) => tag.isNotEmpty && tag.toLowerCase() != 'all')
        .take(20)
        .toList(growable: false);
    return tags.isEmpty ? null : PostLink(board, tags: tags);
  }
}
