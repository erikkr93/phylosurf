import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/models.dart';

class UserPreferences {
  const UserPreferences({
    this.bookmarks = const [],
    this.recents = const [],
    this.preferredVoiceModelId,
    this.hideNonSpecific = true,
    this.hideSubspecies = true,
    this.nameFilter = NameFilter.all,
    this.desktopTreePaneWidth,
    this.treeGrabPanEnabled = true,
    this.treeAutoFollowHorizontal = true,
  });

  static const UserPreferences defaults = UserPreferences();

  factory UserPreferences.fromJson(Map<String, dynamic> json) {
    List<SavedTaxon> parseTaxa(Object? raw) {
      if (raw is! List) return const [];
      final parsed = <SavedTaxon>[];
      final seen = <int>{};
      for (final item in raw) {
        if (item is! Map) continue;
        final taxon = SavedTaxon.fromJson(Map<String, dynamic>.from(item));
        if (taxon.taxId <= 0 || taxon.scientificName.isEmpty) continue;
        if (seen.add(taxon.taxId)) {
          parsed.add(taxon);
        }
      }
      return List<SavedTaxon>.unmodifiable(parsed);
    }

    NameFilter parseNameFilter(Object? raw) {
      if (raw is String) {
        for (final value in NameFilter.values) {
          if (value.name == raw) return value;
        }
      }
      return NameFilter.all;
    }

    bool parseBool(Object? raw, {required bool fallback}) {
      return raw is bool ? raw : fallback;
    }

    final rawModelId = json['preferredVoiceModelId'];
    final preferredVoiceModelId =
        rawModelId is String && rawModelId.trim().isNotEmpty
            ? rawModelId.trim()
            : null;

    final rawWidth = json['desktopTreePaneWidth'];
    final parsedWidth = rawWidth is num ? rawWidth.toDouble() : null;
    final desktopTreePaneWidth =
        parsedWidth != null && parsedWidth.isFinite && parsedWidth > 0
            ? parsedWidth
            : null;

    return UserPreferences(
      bookmarks: parseTaxa(json['bookmarks']),
      recents: parseTaxa(json['recents']),
      preferredVoiceModelId: preferredVoiceModelId,
      hideNonSpecific: parseBool(json['hideNonSpecific'], fallback: true),
      hideSubspecies: parseBool(json['hideSubspecies'], fallback: true),
      nameFilter: parseNameFilter(json['nameFilter']),
      desktopTreePaneWidth: desktopTreePaneWidth,
      treeGrabPanEnabled:
          parseBool(json['treeGrabPanEnabled'], fallback: true),
      treeAutoFollowHorizontal:
          parseBool(json['treeAutoFollowHorizontal'], fallback: true),
    );
  }

  final List<SavedTaxon> bookmarks;
  final List<SavedTaxon> recents;
  final String? preferredVoiceModelId;
  final bool hideNonSpecific;
  final bool hideSubspecies;
  final NameFilter nameFilter;
  final double? desktopTreePaneWidth;
  final bool treeGrabPanEnabled;
  final bool treeAutoFollowHorizontal;

  UserPreferences copyWith({
    List<SavedTaxon>? bookmarks,
    List<SavedTaxon>? recents,
    String? preferredVoiceModelId,
    bool clearPreferredVoiceModelId = false,
    bool? hideNonSpecific,
    bool? hideSubspecies,
    NameFilter? nameFilter,
    double? desktopTreePaneWidth,
    bool clearDesktopTreePaneWidth = false,
    bool? treeGrabPanEnabled,
    bool? treeAutoFollowHorizontal,
  }) {
    return UserPreferences(
      bookmarks: bookmarks ?? this.bookmarks,
      recents: recents ?? this.recents,
      preferredVoiceModelId: clearPreferredVoiceModelId
          ? null
          : (preferredVoiceModelId ?? this.preferredVoiceModelId),
      hideNonSpecific: hideNonSpecific ?? this.hideNonSpecific,
      hideSubspecies: hideSubspecies ?? this.hideSubspecies,
      nameFilter: nameFilter ?? this.nameFilter,
      desktopTreePaneWidth: clearDesktopTreePaneWidth
          ? null
          : (desktopTreePaneWidth ?? this.desktopTreePaneWidth),
      treeGrabPanEnabled: treeGrabPanEnabled ?? this.treeGrabPanEnabled,
      treeAutoFollowHorizontal:
          treeAutoFollowHorizontal ?? this.treeAutoFollowHorizontal,
    );
  }

  Map<String, Object?> toJson() => {
    'bookmarks': [for (final item in bookmarks) item.toJson()],
    'recents': [for (final item in recents) item.toJson()],
    if (preferredVoiceModelId != null && preferredVoiceModelId!.isNotEmpty)
      'preferredVoiceModelId': preferredVoiceModelId,
    'hideNonSpecific': hideNonSpecific,
    'hideSubspecies': hideSubspecies,
    'nameFilter': nameFilter.name,
    if (desktopTreePaneWidth != null)
      'desktopTreePaneWidth': desktopTreePaneWidth,
    'treeGrabPanEnabled': treeGrabPanEnabled,
    'treeAutoFollowHorizontal': treeAutoFollowHorizontal,
  };
}

class UserPreferencesStore {
  static const String fileName = 'user_prefs.json';

  UserPreferencesStore({
    Future<Directory> Function()? baseDirProvider,
    this.inMemory = false,
  }) : _baseDirProvider = baseDirProvider ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _baseDirProvider;
  final bool inMemory;

  UserPreferences _memoryPrefs = UserPreferences.defaults;
  UserPreferences? _queuedPrefs;
  Future<void>? _activeDrain;

  Future<void> flush() async {
    if (inMemory) return;
    while (_activeDrain != null) {
      await _activeDrain;
    }
  }

  Future<UserPreferences> load() async {
    if (inMemory) {
      return _memoryPrefs;
    }
    try {
      await flush();
      final file = await _resolveFile();
      final primary = await _tryReadPrefsFile(file);
      if (primary != null) {
        return primary;
      }
      final fallback = await _tryReadPrefsFile(File('${file.path}.tmp'));
      if (fallback != null) {
        return fallback;
      }
      return UserPreferences.defaults;
    } catch (_) {
      return UserPreferences.defaults;
    }
  }

  Future<UserPreferences?> _tryReadPrefsFile(File file) async {
    try {
      if (!file.existsSync()) {
        return null;
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      return UserPreferences.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  Future<void> save(UserPreferences prefs) {
    final snapshot = UserPreferences(
      bookmarks: List<SavedTaxon>.unmodifiable(prefs.bookmarks),
      recents: List<SavedTaxon>.unmodifiable(prefs.recents),
      preferredVoiceModelId: prefs.preferredVoiceModelId,
      hideNonSpecific: prefs.hideNonSpecific,
      hideSubspecies: prefs.hideSubspecies,
      nameFilter: prefs.nameFilter,
      desktopTreePaneWidth: prefs.desktopTreePaneWidth,
      treeGrabPanEnabled: prefs.treeGrabPanEnabled,
      treeAutoFollowHorizontal: prefs.treeAutoFollowHorizontal,
    );
    if (inMemory) {
      _memoryPrefs = snapshot;
      return Future<void>.value();
    }
    _queuedPrefs = snapshot;
    return _activeDrain ??= _drainWrites();
  }

  Future<void> _drainWrites() async {
    try {
      while (_queuedPrefs != null) {
        final snapshot = _queuedPrefs!;
        _queuedPrefs = null;
        await _writeToDisk(snapshot);
      }
    } finally {
      _activeDrain = null;
    }
  }

  Future<void> _writeToDisk(UserPreferences snapshot) async {
    try {
      final file = await _resolveFile();
      final parent = file.parent;
      if (!parent.existsSync()) {
        await parent.create(recursive: true);
      }
      final encoded = jsonEncode(snapshot.toJson());
      final tmpFile = File('${file.path}.tmp');
      await tmpFile.writeAsString(encoded, flush: true);
      try {
        await tmpFile.rename(file.path);
      } catch (_) {
        await file.writeAsString(encoded, flush: true);
        if (tmpFile.existsSync()) {
          try {
            await tmpFile.delete();
          } catch (_) {}
        }
      }
    } catch (_) {
      // Swallow non-fatal I/O errors gracefully.
    }
  }

  Future<File> _resolveFile() async {
    final dir = await _baseDirProvider();
    return File(p.join(dir.path, fileName));
  }
}
