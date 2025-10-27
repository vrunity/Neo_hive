// lib/offline_cache.dart
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// ------------ Data models ------------

class MediaItem {
  final String url;        // remote url (absolute)
  final String localPath;  // downloaded local file path
  final int duration;      // seconds
  final bool isVideo;
  final Map<String, dynamic> template; // per-item template (may be {})

  MediaItem({
    required this.url,
    required this.localPath,
    required this.duration,
    required this.isVideo,
    Map<String, dynamic>? template,
  }) : template = (template ?? {}).cast<String, dynamic>();

  Map<String, dynamic> toJson() => {
    'url': url,
    'localPath': localPath,
    'duration': duration,
    'isVideo': isVideo,
    'template': template,
  };

  factory MediaItem.fromJson(Map<String, dynamic> j) => MediaItem(
    url: j['url'] as String,
    localPath: j['localPath'] as String,
    duration: (j['duration'] as num).toInt(),
    isVideo: j['isVideo'] == true,
    template: (j['template'] as Map?)?.cast<String, dynamic>(),
  );
}

class SlideshowManifest {
  final String companyId;
  final String date; // YYYY-MM-DD
  final Map<String, dynamic> template; // global template
  final List<MediaItem> items;

  SlideshowManifest({
    required this.companyId,
    required this.date,
    required this.template,
    required this.items,
  });

  Map<String, dynamic> toJson() => {
    'companyId': companyId,
    'date': date,
    'template': template,
    'items': items.map((e) => e.toJson()).toList(),
  };

  factory SlideshowManifest.fromJson(Map<String, dynamic> j) =>
      SlideshowManifest(
        companyId: j['companyId'] as String,
        date: j['date'] as String,
        template: (j['template'] as Map?)?.cast<String, dynamic>() ?? {},
        items: ((j['items'] as List?) ?? [])
            .map((e) => MediaItem.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
}

/// ------------ Local storage helpers ------------

Future<String> _dirFor(String companyId, String date) async {
  final base = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(base.path, 'slideshow', companyId, date));
  if (!dir.existsSync()) dir.createSync(recursive: true);
  return dir.path;
}

String _prefsKeyManifest(String companyId, String date) =>
    'offline_manifest_${companyId}_$date';
String _prefsKeyEvents(String companyId) => 'events_json_$companyId';
String _prefsKeyEventsETag(String companyId) => 'events_etag_$companyId';
String _prefsKeyEventsLastFetch(String companyId) =>
    'events_lastfetch_$companyId';

Future<SlideshowManifest?> loadCached(String companyId, String date) async {
  final prefs = await SharedPreferences.getInstance();
  final s = prefs.getString(_prefsKeyManifest(companyId, date));
  if (s == null) return null;
  try {
    final manifest =
    SlideshowManifest.fromJson(jsonDecode(s) as Map<String, dynamic>);
    // ensure all files exist
    for (final m in manifest.items) {
      if (!File(m.localPath).existsSync()) return null;
    }
    return manifest;
  } catch (_) {
    return null;
  }
}

Future<void> _saveManifest(SlideshowManifest m) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
    _prefsKeyManifest(m.companyId, m.date),
    jsonEncode(m.toJson()),
  );
}

/// ------------ File / HTTP utils ------------

String _safeFileName(String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  return cleaned.trim().isEmpty ? 'media' : cleaned;
}

bool _isVideoName(String fileName) =>
    RegExp(r'\.(mp4|webm|ogg|mov)$', caseSensitive: false).hasMatch(fileName);

Future<http.Response> _httpGet(Uri uri) async {
  try {
    return await http.get(uri).timeout(const Duration(seconds: 10));
  } on Exception {
    return await http.get(uri).timeout(const Duration(seconds: 15));
  }
}

/// Downloads bytes from [url] to [destPath] if needed (ETag/Last-Modified aware).
Future<String> _downloadIfNeeded(String url, String destPath) async {
  final file = File(destPath);
  final metaFile = File('$destPath.meta.json');

  String? oldEtag;
  String? oldLastModified;
  int? oldLength;

  if (await metaFile.exists()) {
    try {
      final j =
      jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
      oldEtag = j['etag'] as String?;
      oldLastModified = j['lastModified'] as String?;
      oldLength = j['length'] is int
          ? j['length'] as int
          : (j['length'] is String ? int.tryParse(j['length']) : null);
    } catch (_) {}
  }

  http.Response? headRes;
  try {
    headRes =
    await http.head(Uri.parse(url)).timeout(const Duration(seconds: 8));
  } catch (_) {}

  bool needsDownload = !await file.exists();

  if (!needsDownload && headRes != null && headRes.statusCode < 400) {
    final newEtag = headRes.headers['etag'];
    final newLastMod = headRes.headers['last-modified'];
    final newLen = int.tryParse(headRes.headers['content-length'] ?? '');

    if (newEtag != null && oldEtag != null && newEtag != oldEtag) {
      needsDownload = true;
    }
    if (newLastMod != null &&
        oldLastModified != null &&
        newLastMod != oldLastModified) {
      needsDownload = true;
    }
    if (newLen != null && oldLength != null && newLen != oldLength) {
      needsDownload = true;
    }
  }

  if (needsDownload) {
    final res = await _httpGet(Uri.parse(url));
    if (res.statusCode != 200) {
      if (await file.exists()) return destPath; // keep old
      throw Exception('Download failed ${res.statusCode} for $url');
    }

    await file.writeAsBytes(res.bodyBytes);

    final headers = res.headers.isNotEmpty ? res.headers : (headRes?.headers ?? {});
    final meta = <String, dynamic>{
      'url': url,
      'etag': headers['etag'],
      'lastModified': headers['last-modified'],
      'length': int.tryParse(headers['content-length'] ?? '') ?? await file.length(),
      'fetchedAt': DateTime.now().toIso8601String(),
    };
    await metaFile.writeAsString(jsonEncode(meta));
  }

  return destPath;
}

/// Convert relative server path to absolute URL.
String _toAbsoluteUrl(String raw) {
  if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
  return 'https://esheapp.in$raw';
}

/// ------------ Logo cache (offline-first) ------------

Future<String?> loadCachedLogoPath(String companyId) async {
  final base = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(base.path, 'slideshow', 'logos'));
  for (final ext in const ['png', 'jpg', 'jpeg']) {
    final f = File(p.join(dir.path, '$companyId.$ext'));
    if (f.existsSync()) return f.path;
  }
  return null;
}

/// Try png, jpg, jpeg. Called while online during media sync.
Future<String?> fetchAndCacheLogo(String companyId) async {
  final base = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(base.path, 'slideshow', 'logos'));
  if (!dir.existsSync()) dir.createSync(recursive: true);

  for (final ext in const ['png', 'jpg', 'jpeg']) {
    final url =
        'https://esheapp.in/kiosk/neo_hive/logo/$companyId/$companyId.$ext';
    final dest = p.join(dir.path, '$companyId.$ext');
    try {
      final saved = await _downloadIfNeeded(url, dest);
      if (File(saved).existsSync()) return saved;
    } catch (_) {
      // try next ext
    }
  }
  return null;
}

/// ------------ Events JSON (offline copy) ------------

Future<Map<String, dynamic>> fetchAndCacheEventsJson(String companyId) async {
  final url = 'https://esheapp.in/kiosk/neo_hive/events/$companyId.json';
  final res = await _httpGet(Uri.parse(url));
  if (res.statusCode != 200) {
    throw Exception('Events JSON fetch failed (${res.statusCode})');
  }

  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(_prefsKeyEvents(companyId), res.body);
  if (res.headers['etag'] != null) {
    await prefs.setString(_prefsKeyEventsETag(companyId), res.headers['etag']!);
  }
  await prefs.setString(
      _prefsKeyEventsLastFetch(companyId), DateTime.now().toIso8601String());

  return jsonDecode(res.body) as Map<String, dynamic>;
}

Future<Map<String, dynamic>?> loadCachedEventsJson(String companyId) async {
  final prefs = await SharedPreferences.getInstance();
  final s = prefs.getString(_prefsKeyEvents(companyId));
  if (s == null) return null;
  try {
    return jsonDecode(s) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}

/// ------------ Main fetch: build a manifest for [date] ------------
/// Uses events <companyId>.json and kiosk endpoints for folders/images list.
Future<SlideshowManifest> fetchAndCacheToday(
    String companyId,
    String date,
    ) async {
  // 1) Load events JSON (online). If fails, try cached copy.
  Map<String, dynamic>? eventsJson;
  try {
    eventsJson = await fetchAndCacheEventsJson(companyId);
  } catch (_) {
    eventsJson = await loadCachedEventsJson(companyId);
    if (eventsJson == null) {
      throw Exception('No events JSON available (online & cache failed)');
    }
  }

  final events = (eventsJson['events'] as List?)?.cast<Map<String, dynamic>>() ?? [];
  final event = events.firstWhere(
        (e) => e['date']?.toString() == date,
    orElse: () => <String, dynamic>{},
  );
  if (event.isEmpty) throw Exception('No event scheduled for date: $date');

  final globalTemplate =
      (event['template'] as Map?)?.cast<String, dynamic>() ?? {'layout': '100-0'};

  // 2) Folders list (used to translate folder index -> path)
  final foldersRes = await _httpGet(Uri.parse(
      'https://esheapp.in/kiosk/neo_hive/kiosk.php?path=folders&company_id=$companyId'));
  if (foldersRes.statusCode != 200) {
    throw Exception('Folders fetch failed (${foldersRes.statusCode})');
  }
  final foldersJson =
  jsonDecode(foldersRes.body) as Map<String, dynamic>;
  final folders =
      (foldersJson['folders'] as List?)?.cast<Map<String, dynamic>>() ?? [];

// 3) Build media list from event.images
  final scheduledGroups =
      (event['images'] as List?)?.cast<Map<String, dynamic>>() ?? [];
  final destDir = await _dirFor(companyId, date);
  final List<MediaItem> items = [];

// Treat these folders as "company scoped": …/Images/<name>/<companyId>/...
  const companyScoped = {
    'others',
    'winners',
    'qrcode',
    'safety_dashboard',
    'welcome',
    'awards', // NEW
  };

  for (final group in scheduledGroups) {
    // NEW: prefer folderPath (string). Fallback to legacy "folder" (index).
    String? folderPath = (group['folderPath'] as String?);

    if (folderPath == null || folderPath.trim().isEmpty) {
      // ---- Legacy path by index (kept for backward-compat) ----
      final folderNum = (group['folder'] as num?)?.toInt() ?? 0;
      if (folderNum <= 0) continue;
      final idx = folderNum - 1;
      if (idx >= folders.length) continue;

      final folder = folders[idx];
      folderPath = (folder['path'] ?? '').toString(); // e.g. "Images/winners"
    }

    // If the base folder is company-scoped, append /<companyId>
    final baseName = folderPath.split('/').where((s) => s.isNotEmpty).last.toLowerCase();
    if (companyScoped.contains(baseName)) {
      folderPath = '$folderPath/$companyId';
    }

    // Fetch actual files in that folder
    final imagesRes = await _httpGet(Uri.parse(
        'https://esheapp.in/kiosk/neo_hive/kiosk.php?path=images&folder=${Uri.encodeComponent(folderPath)}'));
    if (imagesRes.statusCode != 200) continue;

    final imagesJson = jsonDecode(imagesRes.body) as Map<String, dynamic>;
    final allImages = (imagesJson['images'] as List?)?.cast<Map<String, dynamic>>() ?? [];

    // Support both new "items":[{name,duration,template?}] and legacy "images":[{"2":5}]
    final legacyList = (group['images'] as List?) ?? const [];
    final itemsList = (group['items'] as List?) ??
        legacyList.map((obj) {
          final map = (obj as Map);
          final k = map.keys.first.toString();
          final dur = int.tryParse(map[k].toString()) ?? 5;
          if (int.tryParse(k) != null) {
            return {'index': int.parse(k), 'duration': dur, 'template': {'layout': '100-0'}};
          } else {
            return {'name': k, 'duration': dur, 'template': {'layout': '100-0'}};
          }
        }).toList();

    for (final raw in itemsList) {
      final item = (raw as Map).cast<String, dynamic>();
      Map<String, dynamic> itemTemplate =
          (item['template'] as Map?)?.cast<String, dynamic>() ?? {};

      Map<String, dynamic> media = const {};

      if (item.containsKey('index')) {
        // Legacy by index (1-based)
        final i = ((item['index'] as num?)?.toInt() ?? 1) - 1;
        if (i >= 0 && i < allImages.length) {
          media = allImages[i];
        }
      } else {
        // By file name
        final want = (item['name'] ?? '').toString().toLowerCase();
        media = allImages.firstWhere(
              (img) => (img['name'] ?? '').toString().toLowerCase() == want,
          orElse: () => <String, dynamic>{},
        );
      }

      if (media.isEmpty) continue;

      final remoteUrl = _toAbsoluteUrl(media['path'].toString());
      final fileName = _safeFileName(media['name'].toString());
      final localPath = await _downloadIfNeeded(remoteUrl, p.join(destDir, fileName));

      items.add(MediaItem(
        url: remoteUrl,
        localPath: localPath,
        duration: (item['duration'] as num?)?.toInt() ?? 5,
        isVideo: _isVideoName(fileName),
        template: itemTemplate,
      ));
    }
  }


  if (items.isEmpty) {
    throw Exception('No valid media items could be resolved for $date');
  }

  // 4) Save manifest
  final manifest = SlideshowManifest(
    companyId: companyId,
    date: date,
    template: globalTemplate,
    items: items,
  );
  await _saveManifest(manifest);

  // 5) Also cache the company logo while we're online
  await fetchAndCacheLogo(companyId);

  return manifest;
}

/// Find the most recent valid cached manifest for this company.
Future<SlideshowManifest?> loadMostRecentCached(String companyId) async {
  final prefs = await SharedPreferences.getInstance();
  final prefix = 'offline_manifest_${companyId}_';

  final dates = prefs
      .getKeys()
      .where((k) => k.startsWith(prefix))
      .map((k) => k.substring(prefix.length))
      .where((d) => RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(d))
      .toList()
    ..sort();

  for (final d in dates.reversed) {
    final m = await loadCached(companyId, d);
    if (m != null) return m;
  }
  return null;
}
