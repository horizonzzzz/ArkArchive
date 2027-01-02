/// 塞壬唱片（Monster Siren Records）数据模型。
library;

class MsrAlbumSummary {
  const MsrAlbumSummary({
    required this.cid,
    required this.name,
    required this.coverUrl,
    required this.artistes,
  });

  final String cid;
  final String name;
  final String coverUrl;
  final List<String> artistes;

  String get artistLabel => artistes.isEmpty ? '塞壬唱片-MSR' : artistes.join(' / ');

  factory MsrAlbumSummary.fromJson(Map<String, dynamic> json) =>
      MsrAlbumSummary(
        cid: '${json['cid'] ?? ''}',
        name: '${json['name'] ?? ''}'.trim(),
        coverUrl: '${json['coverUrl'] ?? ''}'.trim(),
        artistes: _parseStringList(json['artistes'] ?? json['artists']),
      );

  Map<String, Object?> toJson() => {
    'cid': cid,
    'name': name,
    'coverUrl': coverUrl,
    'artistes': artistes,
  };
}

class MsrSongSummary {
  const MsrSongSummary({
    required this.cid,
    required this.name,
    required this.albumCid,
    required this.artists,
  });

  final String cid;
  final String name;
  final String albumCid;
  final List<String> artists;

  String get artistLabel => artists.isEmpty ? '塞壬唱片-MSR' : artists.join(' / ');

  factory MsrSongSummary.fromJson(
    Map<String, dynamic> json, {
    String fallbackAlbumCid = '',
  }) => MsrSongSummary(
    cid: '${json['cid'] ?? ''}',
    name: '${json['name'] ?? ''}'.trim(),
    albumCid: '${json['albumCid'] ?? fallbackAlbumCid}',
    artists: _parseStringList(json['artists'] ?? json['artistes']),
  );

  Map<String, Object?> toJson() => {
    'cid': cid,
    'name': name,
    'albumCid': albumCid,
    'artists': artists,
  };
}

class MsrAlbumDetail {
  const MsrAlbumDetail({
    required this.cid,
    required this.name,
    required this.intro,
    required this.belong,
    required this.coverUrl,
    required this.coverDeUrl,
    required this.songs,
  });

  final String cid;
  final String name;
  final String intro;
  final String belong;
  final String coverUrl;
  final String coverDeUrl;
  final List<MsrSongSummary> songs;

  factory MsrAlbumDetail.fromJson(Map<String, dynamic> json) {
    final cid = '${json['cid'] ?? ''}';
    final rawSongs = json['songs'];
    final songs = <MsrSongSummary>[
      if (rawSongs is List)
        for (final item in rawSongs)
          if (item is Map<String, dynamic>)
            MsrSongSummary.fromJson(item, fallbackAlbumCid: cid),
    ];
    return MsrAlbumDetail(
      cid: cid,
      name: '${json['name'] ?? ''}'.trim(),
      intro: '${json['intro'] ?? ''}'.trim(),
      belong: '${json['belong'] ?? ''}'.trim(),
      coverUrl: '${json['coverUrl'] ?? ''}'.trim(),
      coverDeUrl: '${json['coverDeUrl'] ?? ''}'.trim(),
      songs: List.unmodifiable(songs),
    );
  }
}

class MsrSongDetail {
  const MsrSongDetail({
    required this.cid,
    required this.name,
    required this.albumCid,
    required this.sourceUrl,
    required this.lyricUrl,
    required this.mvUrl,
    required this.mvCoverUrl,
    required this.artists,
  });

  final String cid;
  final String name;
  final String albumCid;
  final String sourceUrl;
  final String? lyricUrl;
  final String? mvUrl;
  final String? mvCoverUrl;
  final List<String> artists;

  bool get hasLyrics => lyricUrl != null && lyricUrl!.isNotEmpty;
  bool get hasMv => mvUrl != null && mvUrl!.isNotEmpty;

  factory MsrSongDetail.fromJson(Map<String, dynamic> json) {
    String? optionalUrl(Object? raw) {
      final value = raw is String ? raw.trim() : '';
      return value.isEmpty ? null : value;
    }

    return MsrSongDetail(
      cid: '${json['cid'] ?? ''}',
      name: '${json['name'] ?? ''}'.trim(),
      albumCid: '${json['albumCid'] ?? ''}',
      sourceUrl: '${json['sourceUrl'] ?? ''}'.trim(),
      lyricUrl: optionalUrl(json['lyricUrl']),
      mvUrl: optionalUrl(json['mvUrl']),
      mvCoverUrl: optionalUrl(json['mvCoverUrl']),
      artists: _parseStringList(json['artists'] ?? json['artistes']),
    );
  }
}

class MsrCatalog {
  const MsrCatalog({required this.albums, required this.songs});

  static const empty = MsrCatalog(albums: [], songs: []);

  final List<MsrAlbumSummary> albums;
  final List<MsrSongSummary> songs;

  MsrAlbumSummary? albumByCid(String cid) {
    for (final album in albums) {
      if (album.cid == cid) return album;
    }
    return null;
  }

  MsrSongSummary? songByCid(String cid) {
    for (final song in songs) {
      if (song.cid == cid) return song;
    }
    return null;
  }
}

/// 播放器队列项（不含短时效签名音频地址，起播前按需实时换链或走离线文件）。
class MsrQueueTrack {
  const MsrQueueTrack({
    required this.cid,
    required this.name,
    required this.albumCid,
    required this.albumName,
    required this.coverUrl,
    required this.artists,
  });

  final String cid;
  final String name;
  final String albumCid;
  final String albumName;
  final String coverUrl;
  final List<String> artists;

  String get artistLabel => artists.isEmpty ? '塞壬唱片-MSR' : artists.join(' / ');

  factory MsrQueueTrack.fromSummary(
    MsrSongSummary song, {
    MsrAlbumSummary? album,
  }) => MsrQueueTrack(
    cid: song.cid,
    name: song.name,
    albumCid: song.albumCid,
    albumName: album?.name ?? '',
    coverUrl: album?.coverUrl ?? '',
    artists: song.artists.isNotEmpty
        ? song.artists
        : (album?.artistes ?? const []),
  );
}

/// 已主动离线缓存的塞壬唱片单曲索引条目。
class MsrCachedTrack {
  const MsrCachedTrack({
    required this.songCid,
    required this.name,
    required this.albumCid,
    required this.albumName,
    required this.coverUrl,
    required this.artists,
    required this.extension,
    required this.bytes,
    required this.cachedAt,
  });

  final String songCid;
  final String name;
  final String albumCid;
  final String albumName;
  final String coverUrl;
  final List<String> artists;
  final String extension;
  final int bytes;
  final DateTime cachedAt;

  MsrQueueTrack toQueueTrack() => MsrQueueTrack(
    cid: songCid,
    name: name,
    albumCid: albumCid,
    albumName: albumName,
    coverUrl: coverUrl,
    artists: artists,
  );

  Map<String, Object?> toJson() => {
    'songCid': songCid,
    'name': name,
    'albumCid': albumCid,
    'albumName': albumName,
    'coverUrl': coverUrl,
    'artists': artists,
    'extension': extension,
    'bytes': bytes,
    'cachedAt': cachedAt.toUtc().toIso8601String(),
  };

  static MsrCachedTrack? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final cid = raw['songCid'];
    final name = raw['name'];
    if (cid is! String || cid.isEmpty || name is! String || name.isEmpty) {
      return null;
    }
    final ext = raw['extension'] is String && (raw['extension'] as String).isNotEmpty
        ? raw['extension'] as String
        : '.wav';
    return MsrCachedTrack(
      songCid: cid,
      name: name,
      albumCid: raw['albumCid'] is String ? raw['albumCid'] as String : '',
      albumName: raw['albumName'] is String ? raw['albumName'] as String : '',
      coverUrl: raw['coverUrl'] is String ? raw['coverUrl'] as String : '',
      artists: _parseStringList(raw['artists']),
      extension: ext.startsWith('.') ? ext : '.$ext',
      bytes: raw['bytes'] is int ? raw['bytes'] as int : 0,
      cachedAt: raw['cachedAt'] is String
          ? (DateTime.tryParse(raw['cachedAt'] as String)?.toUtc() ??
                DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    );
  }
}

enum MsrPlayMode { sequence, repeatOne, shuffle }

List<String> _parseStringList(Object? raw) {
  if (raw is! List) return const <String>[];
  return List.unmodifiable(
    raw
        .whereType<String>()
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty),
  );
}
