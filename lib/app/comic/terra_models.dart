/// 《泰拉记事社》官方漫画数据模型。
library;

enum TerraReadMode { verticalScroll, horizontalPage }

enum TerraReadDirection { rtl, ltr }

class TerraComicSummary {
  const TerraComicSummary({
    required this.cid,
    required this.type,
    required this.cover,
    required this.title,
    required this.subtitle,
    required this.authors,
  });

  final String cid;

  /// 官方漫画类型：`1` 正剧长篇、`2` 插画相簿、`3` 日常四格/条漫。
  final int type;
  final String cover;
  final String title;
  final String subtitle;
  final List<String> authors;

  String get typeLabel => switch (type) {
    1 => '正剧长篇',
    2 => '插画相簿',
    3 => '日常四格',
    _ => '官方漫画',
  };

  String get authorLabel => authors.isEmpty ? '鹰角网络' : authors.join(' / ');

  factory TerraComicSummary.fromJson(Map<String, dynamic> json) =>
      TerraComicSummary(
        cid: '${json['cid'] ?? ''}',
        type: json['type'] is int ? json['type'] as int : 1,
        cover: '${json['cover'] ?? ''}'.trim(),
        title: '${json['title'] ?? ''}'.trim(),
        subtitle: '${json['subtitle'] ?? ''}'.trim(),
        authors: _parseStrings(json['authors']),
      );
}

class TerraEpisodeSummary {
  const TerraEpisodeSummary({
    required this.cid,
    required this.type,
    required this.shortTitle,
    required this.title,
    required this.displayTime,
  });

  final String cid;
  final int type;
  final String shortTitle;
  final String title;
  final int displayTime;

  String get displayLabel {
    if (shortTitle.isEmpty) return title;
    if (title.isEmpty || title == shortTitle) return shortTitle;
    if (shortTitle.contains(title)) return shortTitle;
    return '$shortTitle · $title';
  }

  factory TerraEpisodeSummary.fromJson(Map<String, dynamic> json) =>
      TerraEpisodeSummary(
        cid: '${json['cid'] ?? ''}',
        type: json['type'] is int ? json['type'] as int : 1,
        shortTitle: '${json['shortTitle'] ?? ''}'.trim(),
        title: '${json['title'] ?? ''}'.trim(),
        displayTime: json['displayTime'] is int ? json['displayTime'] as int : 0,
      );
}

class TerraReadConfig {
  const TerraReadConfig({
    this.pageMode = '',
    this.displayDirection = '',
  });

  final String pageMode;
  final String displayDirection;

  bool get prefersDoublePage => pageMode.toLowerCase() == 'double';

  factory TerraReadConfig.fromJson(Object? raw) {
    if (raw is! Map) return const TerraReadConfig();
    return TerraReadConfig(
      pageMode: '${raw['pageMode'] ?? ''}'.trim(),
      displayDirection: '${raw['displayDirection'] ?? ''}'.trim(),
    );
  }
}

class TerraComicDetail {
  const TerraComicDetail({
    required this.cid,
    required this.type,
    required this.cover,
    required this.title,
    required this.subtitle,
    required this.authors,
    required this.keywords,
    required this.introduction,
    required this.direction,
    required this.readConfig,
    required this.episodes,
    required this.updateTime,
  });

  final String cid;
  final int type;
  final String cover;
  final String title;
  final String subtitle;
  final List<String> authors;
  final List<String> keywords;
  final String introduction;

  /// 官方翻页方向：`left` 表示从右向左（日漫），`right` 表示从左向右。
  final String direction;
  final TerraReadConfig readConfig;

  /// 官方接口默认按最新话在前排列。
  final List<TerraEpisodeSummary> episodes;
  final int updateTime;

  String get typeLabel => switch (type) {
    1 => '正剧长篇',
    2 => '插画相簿',
    3 => '日常四格',
    _ => '官方漫画',
  };

  String get authorLabel => authors.isEmpty ? '鹰角网络' : authors.join(' / ');

  TerraReadDirection get defaultDirection =>
      direction.toLowerCase() == 'left'
          ? TerraReadDirection.rtl
          : TerraReadDirection.ltr;

  /// 根据漫画类型与屏幕形态计算默认阅读模式：
  /// - `type == 3`（条漫/四格如《123罗德岛！？》）始终默认竖向连续滚动；
  /// - 移动端窄屏默认竖向连续滚动，桌面宽屏对正剧长篇与插画相簿默认横向翻页。
  TerraReadMode defaultReadMode({required bool wideScreen}) {
    if (type == 3) return TerraReadMode.verticalScroll;
    if (!wideScreen) return TerraReadMode.verticalScroll;
    return TerraReadMode.horizontalPage;
  }

  /// 返回正序（从第 1 话到最新话）的话数列表。
  List<TerraEpisodeSummary> get chronologicalEpisodes =>
      List.unmodifiable(episodes.reversed);

  factory TerraComicDetail.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = json['episodes'];
    final episodes = <TerraEpisodeSummary>[
      if (rawEpisodes is List)
        for (final item in rawEpisodes)
          if (item is Map<String, dynamic>) TerraEpisodeSummary.fromJson(item),
    ];
    return TerraComicDetail(
      cid: '${json['cid'] ?? ''}',
      type: json['type'] is int ? json['type'] as int : 1,
      cover: '${json['cover'] ?? ''}'.trim(),
      title: '${json['title'] ?? ''}'.trim(),
      subtitle: '${json['subtitle'] ?? ''}'.trim(),
      authors: _parseStrings(json['authors']),
      keywords: _parseStrings(json['keywords']),
      introduction: '${json['introduction'] ?? ''}'.trim(),
      direction: '${json['direction'] ?? 'right'}'.trim(),
      readConfig: TerraReadConfig.fromJson(json['readConfig']),
      episodes: List.unmodifiable(episodes),
      updateTime: json['updateTime'] is int ? json['updateTime'] as int : 0,
    );
  }
}

class TerraPageInfo {
  const TerraPageInfo({
    required this.width,
    required this.height,
    required this.doublePage,
  });

  final int width;
  final int height;
  final bool doublePage;

  double get aspectRatio {
    if (width > 0 && height > 0) return width / height;
    return 0.71;
  }

  factory TerraPageInfo.fromJson(Map<String, dynamic> json) => TerraPageInfo(
    width: json['width'] is int ? json['width'] as int : 0,
    height: json['height'] is int ? json['height'] as int : 0,
    doublePage: json['doublePage'] == true,
  );
}

class TerraEpisodeDetail {
  const TerraEpisodeDetail({
    required this.title,
    required this.shortTitle,
    required this.type,
    required this.likes,
    required this.pageInfos,
  });

  final String title;
  final String shortTitle;
  final int type;
  final int likes;
  final List<TerraPageInfo> pageInfos;

  int get pageCount => pageInfos.length;

  factory TerraEpisodeDetail.fromJson(Map<String, dynamic> json) {
    final rawPages = json['pageInfos'];
    final pages = <TerraPageInfo>[
      if (rawPages is List)
        for (final item in rawPages)
          if (item is Map<String, dynamic>) TerraPageInfo.fromJson(item),
    ];
    return TerraEpisodeDetail(
      title: '${json['title'] ?? ''}'.trim(),
      shortTitle: '${json['shortTitle'] ?? ''}'.trim(),
      type: json['type'] is int ? json['type'] as int : 1,
      likes: json['likes'] is int ? json['likes'] as int : 0,
      pageInfos: List.unmodifiable(pages),
    );
  }
}

/// 单部漫画的持久化阅读进度与已读话数记录。
class TerraReadingProgress {
  const TerraReadingProgress({
    required this.comicCid,
    required this.comicTitle,
    required this.coverUrl,
    required this.episodeCid,
    required this.episodeLabel,
    required this.pageNum,
    required this.totalPages,
    required this.readEpisodeCids,
    required this.updatedAt,
  });

  final String comicCid;
  final String comicTitle;
  final String coverUrl;
  final String episodeCid;
  final String episodeLabel;

  /// 1 基页码。
  final int pageNum;
  final int totalPages;
  final Set<String> readEpisodeCids;
  final DateTime updatedAt;

  Map<String, Object?> toJson() => {
    'comicCid': comicCid,
    'comicTitle': comicTitle,
    'coverUrl': coverUrl,
    'episodeCid': episodeCid,
    'episodeLabel': episodeLabel,
    'pageNum': pageNum,
    'totalPages': totalPages,
    'readEpisodeCids': readEpisodeCids.toList()..sort(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  static TerraReadingProgress? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final comicCid = raw['comicCid'];
    final episodeCid = raw['episodeCid'];
    if (comicCid is! String ||
        comicCid.isEmpty ||
        episodeCid is! String ||
        episodeCid.isEmpty) {
      return null;
    }
    final readSet = <String>{
      if (raw['readEpisodeCids'] is List)
        for (final id in raw['readEpisodeCids'] as List)
          if (id is String && id.isNotEmpty) id,
    };
    return TerraReadingProgress(
      comicCid: comicCid,
      comicTitle: raw['comicTitle'] is String ? raw['comicTitle'] as String : '',
      coverUrl: raw['coverUrl'] is String ? raw['coverUrl'] as String : '',
      episodeCid: episodeCid,
      episodeLabel:
          raw['episodeLabel'] is String ? raw['episodeLabel'] as String : '',
      pageNum: raw['pageNum'] is int && (raw['pageNum'] as int) > 0
          ? raw['pageNum'] as int
          : 1,
      totalPages: raw['totalPages'] is int && (raw['totalPages'] as int) > 0
          ? raw['totalPages'] as int
          : 1,
      readEpisodeCids: Set.unmodifiable(readSet),
      updatedAt: raw['updatedAt'] is String
          ? (DateTime.tryParse(raw['updatedAt'] as String)?.toUtc() ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

/// 横向翻页模式下的单屏页组（支持自动识别 `doublePage` 跨页不拆散）。
class TerraPageSpread {
  const TerraPageSpread({required this.pageNumbers, required this.isDoublePage});

  /// 1 基页码列表（1 页或 2 页）。
  final List<int> pageNumbers;
  final bool isDoublePage;

  int get primaryPage => pageNumbers.first;

  /// 将 `pageInfos` 编组为翻页屏：
  /// - `doublePageEnabled == false` 时每屏严格 1 页；
  /// - `doublePageEnabled == true` 时：封面（第 1 页）或 `doublePage == true` 独占一屏，
  ///   其余相邻非跨页两两拼成对开双页。
  static List<TerraPageSpread> buildSpreads(
    List<TerraPageInfo> pages, {
    required bool doublePageEnabled,
  }) {
    if (pages.isEmpty) return const [];
    if (!doublePageEnabled) {
      return [
        for (var i = 0; i < pages.length; i++)
          TerraPageSpread(
            pageNumbers: [i + 1],
            isDoublePage: pages[i].doublePage,
          ),
      ];
    }
    final spreads = <TerraPageSpread>[];
    var i = 0;
    while (i < pages.length) {
      final current = pages[i];
      if (i == 0 || current.doublePage) {
        spreads.add(
          TerraPageSpread(
            pageNumbers: [i + 1],
            isDoublePage: current.doublePage,
          ),
        );
        i++;
        continue;
      }
      if (i + 1 < pages.length && !pages[i + 1].doublePage) {
        spreads.add(
          TerraPageSpread(pageNumbers: [i + 1, i + 2], isDoublePage: false),
        );
        i += 2;
      } else {
        spreads.add(
          TerraPageSpread(pageNumbers: [i + 1], isDoublePage: false),
        );
        i++;
      }
    }
    return List.unmodifiable(spreads);
  }
}

List<String> _parseStrings(Object? raw) {
  if (raw is! List) return const <String>[];
  return List.unmodifiable(
    raw
        .whereType<String>()
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty),
  );
}
