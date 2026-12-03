import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_logs/flutter_logs.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_floating_search_bar/material_floating_search_bar.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:yuuna/language.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/models.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';

/// A global [Provider] for serving a local ッツ Ebook Reader.
final ttuServerProvider =
    FutureProvider.family<TtuAssetsServer, Language>((ref, language) {
  return ReaderTtuSource.instance.serveLocalAssets(language);
});

/// A global [Provider] for getting ッツ Ebook Reader books from IndexedDB.
final ttuBooksProvider =
    FutureProvider.family<List<MediaItem>, Language>((ref, language) {
  // Read, not watch: watching re-ran this (a headless WebView reading every
  // book out of IndexedDB) and flashed the grid to a spinner each time
  // AppModel notified its listeners for something unrelated. The language is
  // the family key, and closing the reader invalidates the provider (see
  // [ReaderTtuSource.onSourceExit]).
  return ReaderTtuSource.instance.getBooksHistory(
    appModel: ref.read(appProvider),
    language: language,
  );
});

/// A media source that allows the user to read from ッツ Ebook Reader.
class ReaderTtuSource extends ReaderMediaSource {
  /// Define this media source.
  ReaderTtuSource._privateConstructor()
      : super(
          uniqueKey: 'reader_ttu',
          sourceName: 'ッツ Ebook Reader',
          description: 'Read EPUBs and mine sentences via an embedded web'
              ' reader.',
          icon: Icons.chrome_reader_mode_outlined,
          implementsSearch: false,
          implementsHistory: false,
        );

  /// Get the singleton instance of this media type.
  static ReaderTtuSource get instance => _instance;

  static final ReaderTtuSource _instance =
      ReaderTtuSource._privateConstructor();

  /// Default scrolling speed when in continuous page turning mode.
  static int get defaultScrollingSpeed => 100;

  @override
  Future<void> onSourceExit({
    required AppModel appModel,
    required WidgetRef ref,
  }) async {
    // The reader page that owns [ref] has been popped by now, and a disposed
    // ref throws, which left the book grid showing what it held before the
    // reader was opened. Go through a context that is still in the tree.
    final context = appModel.navigatorKey.currentContext;
    if (context != null) {
      ProviderScope.containerOf(context, listen: false)
          .invalidate(ttuBooksProvider(appModel.targetLanguage));
    }
    // await exportBackup(appModel: appModel);
  }

  /// Import persisted backup data back to IndexedDB if it exists.
  Future<void> importBackup({
    required InAppWebViewController controller,
    required Language language,
    required String data,
  }) async {
    FlutterLogs.logInfo(
      mediaType.uniqueKey,
      uniqueKey,
      'Restored IndexedDB.',
    );
  }

  /// Get the IndexedDB backup key for a language
  String getIndexedDBKey(Language language) {
    return 'idb_${getPortForLanguage(language)}';
  }

  /// Get the port for the current language. This port should ideally not conflict but should remain the same for
  /// caching purposes.
  int getPortForLanguage(Language language) {
    /// Language Customizable
    if (language is JapaneseLanguage) {
      return 52059;
    } else if (language is EnglishLanguage) {
      return 52060;
    }

    throw UnimplementedError();
  }

  /// Used to delay the serve if the server failed to launch last time. Makes
  /// retry look better for port conflicts.
  bool _lastServeFailed = false;

  /// For serving the reader assets locally.
  Future<TtuAssetsServer> serveLocalAssets(Language language) async {
    int port = getPortForLanguage(language);

    if (_lastServeFailed) {
      await Future.delayed(const Duration(seconds: 1));
    }

    try {
      _lastServeFailed = false;
      final server = TtuAssetsServer(
        address: InternetAddress.loopbackIPv4,
        port: port,
        assetsBasePath: 'assets/ttu-ebook-reader',
      );

      await server.serve();

      return server;
    } catch (e) {
      _lastServeFailed = true;
      rethrow;
    }
  }

  @override
  BaseSourcePage buildLaunchPage({
    MediaItem? item,
  }) {
    return ReaderTtuSourcePage(item: item);
  }

  @override
  List<Widget> getActions({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    return [
      buildTweaksButton(
        context: context,
        ref: ref,
        appModel: appModel,
      ),
      buildSettingsButton(
        context: context,
        ref: ref,
        appModel: appModel,
      ),
      buildLaunchButton(
        context: context,
        ref: ref,
        appModel: appModel,
      ),
    ];
  }

  /// Allows user to close the floating search bar of a media type tab page
  /// when open.
  Widget buildLaunchButton({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    return FloatingSearchBarAction(
      showIfOpened: true,
      child: JidoujishoIconButton(
        size: Theme.of(context).textTheme.titleLarge?.fontSize,
        tooltip: t.manager,
        icon: Icons.local_library_outlined,
        onTap: () {
          appModel.openMedia(
            ref: ref,
            mediaSource: this,
          );
        },
      ),
    );
  }

  /// Allows user to close the floating search bar of a media type tab page
  /// when open.
  Widget buildSettingsButton({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    int port = getPortForLanguage(appModel.targetLanguage);

    return FloatingSearchBarAction(
      showIfOpened: true,
      child: JidoujishoIconButton(
        size: Theme.of(context).textTheme.titleLarge?.fontSize,
        tooltip: t.settings,
        icon: Icons.settings,
        onTap: () {
          appModel.openMedia(
            ref: ref,
            mediaSource: this,
            item: MediaItem(
              mediaIdentifier: 'http://localhost:$port/settings.html',
              title: '',
              mediaTypeIdentifier: ReaderTtuSource.instance.mediaType.uniqueKey,
              mediaSourceIdentifier: ReaderTtuSource.instance.uniqueKey,
              position: 0,
              duration: 1,
              canDelete: false,
              canEdit: true,
            ),
          );
        },
      ),
    );
  }

  /// Tweaks bar action.
  Widget buildTweaksButton(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) {
    return FloatingSearchBarAction(
      child: JidoujishoIconButton(
        size: Theme.of(context).textTheme.titleLarge?.fontSize,
        tooltip: t.tweaks,
        icon: Icons.tune,
        onTap: () {
          showDialog(
            context: context,
            builder: (context) => const TtuSettingsDialogPage(),
          );
        },
      ),
    );
  }

  /// Shows when the clear button is pressed.
  void showClearPrompt(
      {required BuildContext context,
      required WidgetRef ref,
      required AppModel appModel}) async {}

  @override
  BasePage buildHistoryPage({MediaItem? item}) {
    return const ReaderTtuSourceHistoryPage();
  }

  /// Fetch JSON for all books in IndexedDB.
  Future<List<MediaItem>> getBooksHistory({
    required AppModel appModel,
    required Language language,
    bool recursive = false,
  }) async {
    int port = getPortForLanguage(appModel.targetLanguage);

    final completer = Completer<List<MediaItem>>();
    void finish(List<MediaItem> items) {
      if (!completer.isCompleted) {
        completer.complete(items);
      }
    }

    HeadlessInAppWebView webView = HeadlessInAppWebView(
      initialUrlRequest: URLRequest(
        url: WebUri('http://localhost:$port/'),
      ),
      onLoadStop: (controller, url) async {
        controller.evaluateJavascript(source: getHistoryJs);
      },
      onConsoleMessage: (controller, message) async {
        try {
          Map<String, dynamic> messageJson = jsonDecode(message.message);

          if (messageJson['messageType'] != null) {
            switch (messageJson['messageType']) {
              case 'history':
                try {
                  finish(getItemsFromJson(messageJson, port));
                } catch (error, stack) {
                  finish([]);
                  debugPrint('$error');
                  debugPrint('$stack');
                }
                break;
              case 'empty':
                if (!appModel.targetLanguage.preferVerticalReading) {
                  await controller.evaluateJavascript(
                      source:
                          'javascript:window.localStorage.setItem("writingMode", "horizontal-tb")');
                  await controller.evaluateJavascript(
                      source:
                          'javascript:window.localStorage.setItem("fontSize", 16)');
                } else {
                  await controller.evaluateJavascript(
                      source:
                          'javascript:window.localStorage.setItem("fontSize", 24)');
                }

                finish([]);
                break;
              case 'error':
                // Not final: the script logs this for a store it could not
                // read, carries on with an empty list for that store and
                // still reports "history" at the end.
                debugPrint('ッツ history: ${message.message}');
                break;
            }
          }
        } on FormatException catch (_) {}
      },
    );

    try {
      await webView.run();
      // A page that never loads or never logs its result would otherwise
      // leave the grid on a spinner for good; the grid shows the timeout as
      // an error instead, and reloads the next time the reader is closed.
      return await completer.future.timeout(const Duration(seconds: 30));
    } finally {
      await webView.dispose();
    }
  }

  /// Fetch the list of history items given JSON from IndexedDB.
  ///
  /// A record that cannot be read (a missing id, a number where text is
  /// expected) is skipped, not allowed to throw: one odd book used to empty
  /// the whole grid.
  List<MediaItem> getItemsFromJson(Map<String, dynamic> json, int port) {
    final List<dynamic> bookmarks =
        jsonDecode(json['bookmark'] as String) as List<dynamic>;
    final List<dynamic> datas =
        jsonDecode(json['data'] as String) as List<dynamic>;

    final Map<int, Map<String, dynamic>> bookmarksById = {};
    for (final bookmark in bookmarks) {
      if (bookmark is Map && bookmark['dataId'] is num) {
        bookmarksById[(bookmark['dataId'] as num).toInt()] =
            Map<String, dynamic>.from(bookmark);
      }
    }

    final List<MapEntry<int, MediaItem>> itemsByLastOpen = [];
    for (final data in datas) {
      try {
        if (data is! Map || data['id'] is! num) {
          continue;
        }
        final int dataId = (data['id'] as num).toInt();

        int position = 0;
        int duration = 1;

        final Map<String, dynamic>? bookmark = bookmarksById[dataId];
        if (bookmark != null) {
          position = (bookmark['exploredCharCount'] as num?)?.toInt() ?? 0;
          final double progress =
              double.tryParse(bookmark['progress'].toString()) ?? 0;
          if (progress > 0 && progress.isFinite) {
            duration = position ~/ progress;
          }
          if (duration < 1) {
            duration = 1;
          }
        }

        final String id = dataId.toString();
        final Object? rawTitle = data['title'];
        final String title = rawTitle is String ? rawTitle : ' ';
        final Object? cover = data['coverImage'];
        final String? base64Image = cover is String ? cover : null;
        final Object? lastOpen = data['lastBookOpen'];

        itemsByLastOpen.add(
          MapEntry(
            lastOpen is num ? lastOpen.toInt() : 0,
            MediaItem(
              mediaIdentifier:
                  'http://localhost:$port/b.html?id=$id&?title=$title',
              title: title,
              base64Image: base64Image,
              mediaTypeIdentifier:
                  ReaderTtuSource.instance.mediaType.uniqueKey,
              mediaSourceIdentifier: ReaderTtuSource.instance.uniqueKey,
              position: position,
              duration: duration,
              canDelete: false,
              canEdit: true,
            ),
          ),
        );
      } catch (error, stack) {
        debugPrint('Skipping an unreadable ッツ book record: $error');
        debugPrint('$stack');
      }
    }

    itemsByLastOpen.sort((a, b) => b.key.compareTo(a.key));
    return itemsByLastOpen.map((e) => e.value).toList();
  }

  /// Whether the bundled ッツ reader syncs with reader.ttsu.app through the
  /// user's Google Drive (books, progress, statistics, audiobook data).
  bool get driveSyncEnabled {
    return getPreference<bool>(key: 'drive_sync_enabled', defaultValue: false);
  }

  /// Turn [driveSyncEnabled] on or off. Takes effect the next time a ttsu
  /// page loads (see [hostUserScript]).
  Future<void> setDriveSyncEnabled({required bool value}) async {
    await setPreference<bool>(key: 'drive_sync_enabled', value: value);
  }

  /// Name of ttsu's built-in Google Drive storage source.
  static const String ttuGDriveSource = 'ttu-gdrive-default';

  /// Runs at document start on every ttsu page. Marks the page as hosted by
  /// jidoujisho, so the patched ttsu (see `ttu/patches/`) asks the app for
  /// Google tokens instead of opening an OAuth popup, and applies the native
  /// sync switch to ttsu's own settings once each time it changes, so the
  /// user can still fine-tune them in ttsu afterwards.
  String get hostUserScript {
    final want = driveSyncEnabled ? 'on' : 'off';
    return """
window.__jidoujishoHost = true;
(function () {
  try {
    var want = '$want';
    var s = window.localStorage;
    if (s.getItem('jidoujishoDriveSync') === want) return;
    if (want === 'on') {
      s.setItem('gDriveStorageSource', '$ttuGDriveSource');
      s.setItem('syncTarget', '$ttuGDriveSource');
      s.setItem('autoReplication', 'all');
    } else if (s.getItem('jidoujishoDriveSync') === 'on') {
      if (s.getItem('syncTarget') === '$ttuGDriveSource') s.setItem('syncTarget', '');
      s.setItem('autoReplication', 'off');
    }
    s.setItem('jidoujishoDriveSync', want);
  } catch (e) {}
})();
""";
  }

  /// Answer the patched ttsu's `jidoujishoGoogleToken` request with a Drive
  /// access token from the app's Google sign-in. Only pages served by
  /// [TtuAssetsServer] get one: the token can read the whole Drive.
  Future<Map<String, dynamic>> answerGoogleTokenRequest({
    required WebUri? pageUrl,
    required List<dynamic> arguments,
  }) async {
    final host = pageUrl?.host;
    if (host != 'localhost' && host != '127.0.0.1') {
      return {'error': 'Not allowed'};
    }
    final options = arguments.isNotEmpty && arguments.first is Map
        ? arguments.first as Map
        : const {};
    try {
      final token = await GoogleDriveClient.instance
          .accessToken(forceRefresh: options['forceRefresh'] == true);
      return {'accessToken': token.token, 'expiresIn': token.expiresIn};
    } on GoogleDriveAuthException {
      return {
        'error': 'Sign in to Google Drive in jidoujisho first: ッツ Ebook '
            'Reader tab, sliders button, Google Drive sync.',
      };
    } on GoogleDriveException catch (e) {
      return {'error': e.message};
    } catch (e) {
      return {'error': 'Google Drive is unavailable: $e'};
    }
  }

  /// Whether or not using the volume buttons in the Reader should turn the
  /// page.
  bool get volumePageTurningEnabled {
    return getPreference<bool>(
        key: 'volume_page_turning_enabled', defaultValue: true);
  }

  /// Toggles the volume page turning option.
  void toggleVolumePageTurningEnabled() async {
    await setPreference<bool>(
      key: 'volume_page_turning_enabled',
      value: !volumePageTurningEnabled,
    );
  }

  /// Controls which direction is up or down for volume button page turning.
  bool get volumePageTurningInverted {
    return getPreference<bool>(
        key: 'volume_page_turning_inverted', defaultValue: false);
  }

  /// Inverts the current volume button page turning direction preference.
  void toggleVolumePageTurningInverted() async {
    await setPreference<bool>(
      key: 'volume_page_turning_inverted',
      value: !volumePageTurningInverted,
    );
  }

  /// Whether or not to add to extend the webpage beyond the navigation bar.
  /// This may be helpful for devices that don't have difficulty accessing the
  /// top bar (i.e. don't have a teardrop notch).
  bool get extendPageBeyondNavigationBar {
    return getPreference<bool>(
        key: 'extend_page_beyond_navbar', defaultValue: false);
  }

  /// Toggles the extend navbar option.
  void toggleExtendPageBeyondNavigationBar() async {
    await setPreference<bool>(
      key: 'extend_page_beyond_navbar',
      value: !extendPageBeyondNavigationBar,
    );
  }

  /// Whether or not the dictionary popup should adapt to the reader's theme.
  bool get adaptTtuTheme {
    return getPreference<bool>(key: 'adapt_ttu_theme', defaultValue: true);
  }

  /// Toggles whether dictionary popup should adapt to the reader's theme.
  void toggleAdaptTtuTheme() async {
    await setPreference<bool>(
      key: 'adapt_ttu_theme',
      value: !adaptTtuTheme,
    );
  }

  /// Controls the speed for volume button page turning.
  int get volumePageTurningSpeed {
    return getPreference<int>(
        key: 'volume_page_turning_speed', defaultValue: defaultScrollingSpeed);
  }

  /// Sets the speed for volume button page turning.
  void setVolumePageTurningSpeed(int speed) async {
    await setPreference<int>(
      key: 'volume_page_turning_speed',
      value: speed,
    );
  }

  /// Whether the reader will highlight words on tap.
  bool get highlightOnTap {
    return getPreference<bool>(
      key: 'highlight_on_tap',
      defaultValue: true,
    );
  }

  /// Toggles whether the reader will highlight words on tap.
  void toggleHighlightOnTap() async {
    await setPreference<bool>(
      key: 'highlight_on_tap',
      value: !highlightOnTap,
    );
  }

  /// Used to fetch JSON for all books in IndexedDB.
  static const String getHistoryJs = '''
indexedDB.databases().then((databases) => {
  if (databases.length > 0) {
    var bookmarkJson = JSON.stringify([]);
    var dataJson = JSON.stringify([]);
    var lastItemJson = JSON.stringify([]);

    var blobToBase64 = function(blob) {
      return new Promise(resolve => {
        let reader = new FileReader();
        reader.onload = function() {
          let dataUrl = reader.result;
          resolve(dataUrl);
        };
        reader.readAsDataURL(blob);
      });
    }

    function getAllFromIDBStore(storeName) {
      return new Promise(
        function(resolve, reject) {
          var dbRequest = indexedDB.open("books");

          dbRequest.onerror = function(event) {
            reject(Error("Error opening DB"));
          };

          dbRequest.onupgradeneeded = function(event) {
            reject(Error('Not found'));
          };

          dbRequest.onsuccess = function(event) {
            var database = event.target.result;

            try {
              var transaction = database.transaction([storeName], 'readwrite');
              var objectStore;
              try {
                objectStore = transaction.objectStore(storeName);
              } catch (e) {
                reject(Error('Error getting objects'));
              }

              var objectRequest = objectStore.getAll();

              objectRequest.onerror = function(event) {
                reject(Error('Error getting objects'));
              };

              objectRequest.onsuccess = function(event) {
                if (objectRequest.result) resolve(objectRequest.result);
                else reject(Error('Objects not found'));
              }; 
            } catch (e) {
              console.log(JSON.stringify({messageType: "error", error: e.name}));
              reject(Error('Error getting objects'));
            }
          };
        }
      );
    }

    async function getTtuData() {
      try {
        items = await getAllFromIDBStore("data");
        await Promise.all(items.map(async (item) => {
          try {
            item["coverImage"] = await blobToBase64(item["coverImage"]);
          } catch (e) {}
        }));
        
        dataJson = JSON.stringify(items);
      } catch (e) {
        dataJson = JSON.stringify([]);
      }

      try {
        bookmarkJson = JSON.stringify(await getAllFromIDBStore("bookmark"));
      } catch (e) {
        bookmarkJson = JSON.stringify([]);
      }
      
      try {
        lastItemJson = JSON.stringify(await getAllFromIDBStore("lastItem"));
      } catch (e) {
        lastItemJson = JSON.stringify([]);
      }

      console.log(JSON.stringify({messageType: "history", lastItem: lastItemJson, bookmark: bookmarkJson, data: dataJson}));
    }

    try {
      getTtuData();
    } catch (e) {
      console.log(JSON.stringify({messageType: "history", lastItem: lastItemJson, bookmark: bookmarkJson, data: dataJson}));
    }
  } else {
  
    console.log(JSON.stringify({messageType: "empty"}));
    
  }
});
''';

  /// This ensures that the internal version included with the app always uses
  /// the cache and is consistent. If this version changes and the current stored
  /// last version mismatches, a load from network is forced. The app will then
  /// update its new last version, and all new loads will be from the cache
  /// unless there is a new app version loaded with a different internal version.
  static const ttuInternalVersion = 2;

  /// Used to check for the current version.
  int? get currentTtuInternalVersion {
    return getPreference<int?>(key: 'ttu_internal_version', defaultValue: null);
  }

  /// Sets the new version.
  void setTtuInternalVersion() async {
    await setPreference<int?>(
      key: 'ttu_internal_version',
      value: ttuInternalVersion,
    );
  }
}

/// Serves the bundled ッツ Ebook Reader assets over a localhost HTTP server.
///
/// The upstream reader is a SvelteKit static export that uses clean route
/// paths (e.g. `/auth`, `/manage`) which map to `<route>.html` files at the
/// asset root. Requests that fail an exact-name lookup fall through to a
/// `.html` candidate, then to the bundled `404.html`.
class TtuAssetsServer {
  /// Bind a server at [address] and [port], serving Flutter assets rooted at
  /// [assetsBasePath].
  TtuAssetsServer({
    required this.address,
    required this.port,
    required this.assetsBasePath,
  });

  /// Address to bind to.
  final InternetAddress address;

  /// Port to bind to.
  final int port;

  /// Asset bundle path that the server resolves requests against.
  final String assetsBasePath;

  HttpServer? _server;
  final Map<String, ByteData> _cache = {};

  /// The actual port the underlying [HttpServer] is bound to once [serve] has
  /// been awaited; `null` before that.
  int? get boundPort => _server?.port;

  /// Bind and start handling requests.
  Future<InternetAddress> serve() async {
    final s = await HttpServer.bind(address, port);
    s.listen(_handle);
    _server = s;
    return s.address;
  }

  /// Stop serving and clear the in-memory asset cache.
  Future<void> stop() async {
    _cache.clear();
    await _server?.close();
  }

  Future<void> _handle(HttpRequest request) async {
    var path = request.requestedUri.path.replaceFirst('/', '');
    if (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path.isEmpty) {
      path = 'index.html';
    }

    final resolved = await _resolve(path);
    final mime = lookupMimeType(p.basename(resolved.path)) ??
        'application/octet-stream';

    request.response.statusCode = resolved.statusCode;
    request.response.headers.contentType =
        ContentType.parse('$mime; charset=utf-8');
    request.response.add(resolved.bytes.buffer.asUint8List());
    await request.response.close();
  }

  Future<_ResolvedAsset> _resolve(String path) async {
    final bytes = await _load(path);
    if (bytes != null) {
      return _ResolvedAsset(path, bytes, 200);
    }

    if (p.extension(path).isEmpty) {
      final htmlPath = '$path.html';
      final htmlBytes = await _load(htmlPath);
      if (htmlBytes != null) {
        return _ResolvedAsset(htmlPath, htmlBytes, 200);
      }
    }

    final notFoundBytes = await _load('404.html');
    if (notFoundBytes != null) {
      return _ResolvedAsset('404.html', notFoundBytes, 404);
    }
    return _ResolvedAsset(path, ByteData(0), 404);
  }

  Future<ByteData?> _load(String path) async {
    final cached = _cache[path];
    if (cached != null) {
      return cached;
    }
    try {
      final data = await rootBundle.load(p.join(assetsBasePath, path));
      _cache[path] = data;
      return data;
    } catch (_) {
      return null;
    }
  }
}

class _ResolvedAsset {
  _ResolvedAsset(this.path, this.bytes, this.statusCode);

  final String path;
  final ByteData bytes;
  final int statusCode;
}
