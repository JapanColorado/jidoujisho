import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:path/path.dart' as p;
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/src/mokuro/google_drive_config.dart';

/// A file or folder on Google Drive, with the metadata the app asks for.
class DriveFile {
  /// Initialise this object.
  const DriveFile({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.parents,
    this.size,
    this.modifiedTime,
    this.createdTime,
    this.md5Checksum,
  });

  /// Parse a Drive v3 `File` resource.
  factory DriveFile.fromJson(Map<String, dynamic> json) {
    return DriveFile(
      id: json['id'] as String,
      name: (json['name'] ?? '') as String,
      mimeType: (json['mimeType'] ?? '') as String,
      parents: ((json['parents'] as List?) ?? const []).cast<String>(),
      size: int.tryParse('${json['size'] ?? ''}'),
      modifiedTime: DateTime.tryParse('${json['modifiedTime'] ?? ''}'),
      createdTime: DateTime.tryParse('${json['createdTime'] ?? ''}'),
      md5Checksum: json['md5Checksum'] as String?,
    );
  }

  /// File id.
  final String id;

  /// File name.
  final String name;

  /// MIME type; folders are [GoogleDriveClient.folderMimeType].
  final String mimeType;

  /// Ids of the parent folders.
  final List<String> parents;

  /// Size in bytes, for files with content.
  final int? size;

  /// Last modification on the server.
  final DateTime? modifiedTime;

  /// Creation on the server.
  final DateTime? createdTime;

  /// MD5 of the content, for files with content.
  final String? md5Checksum;

  /// Whether this is a folder.
  bool get isFolder => mimeType == GoogleDriveClient.folderMimeType;
}

/// A Drive request failed. [toString] is worded for the user.
class GoogleDriveException implements Exception {
  /// Initialise this object.
  const GoogleDriveException(this.message, {this.statusCode});

  /// What went wrong, for the user.
  final String message;

  /// HTTP status, if the server answered.
  final int? statusCode;

  @override
  String toString() => message;
}

/// Drive access is missing or expired; the user has to sign in again.
class GoogleDriveAuthException extends GoogleDriveException {
  /// Initialise this object.
  const GoogleDriveAuthException(super.message, {super.statusCode});
}

/// One copy of a JSON file in a `mokuro-reader` folder.
class DriveJsonCopy {
  /// Initialise this object.
  const DriveJsonCopy({required this.file, required this.json});

  /// The file.
  final DriveFile file;

  /// Its decoded content.
  final Object? json;
}

/// Every copy of one root JSON file, and the reader folders searched.
class DriveRootJson {
  /// Initialise this object.
  const DriveRootJson({required this.readerFolders, required this.copies});

  /// Every `mokuro-reader` folder, the web reader's write folder first.
  final List<DriveFile> readerFolders;

  /// Every copy of the file across [readerFolders], newest first.
  final List<DriveJsonCopy> copies;
}

/// Google sign-in and the Drive v3 REST calls needed to share a library
/// with reader.mokuro.app.
///
/// Sign-in uses `google_sign_in` 7: Drive access (the full
/// [GoogleDriveConfig.scopes]) is requested through the authorization
/// client, which on Android is Google Play services' AuthorizationClient and
/// identifies the app by package name and signing certificate. When a web
/// client id is configured, Credential Manager sign-in runs first to pick
/// the account. Access tokens are fetched without UI, and refetched once on
/// a 401.
class GoogleDriveClient extends ChangeNotifier {
  GoogleDriveClient._();

  /// The singleton instance.
  static final GoogleDriveClient instance = GoogleDriveClient._();

  /// MIME type of Drive folders.
  static const String folderMimeType = 'application/vnd.google-apps.folder';

  /// The web reader's library folder.
  static const String readerFolderName = 'mokuro-reader';

  static const String _api = 'https://www.googleapis.com/drive/v3';
  static const String _upload = 'https://www.googleapis.com/upload/drive/v3';
  static const String _fileFields =
      'id,name,mimeType,parents,size,modifiedTime,createdTime,md5Checksum';

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 60),
  ));

  Future<void>? _initialising;
  StreamSubscription<GoogleSignInAuthenticationEvent>? _events;
  GoogleSignInAccount? _account;
  String? _email;
  bool _signedIn = false;
  bool _wasSignedIn = false;
  String? _accessToken;
  DateTime? _tokenAt;
  Future<String>? _tokenFuture;
  String? _myDriveRootId;

  /// Email of the signed-in account, when known.
  String? get email => _email;

  /// Whether Drive can be used without asking the user.
  bool get isSignedIn => _signedIn;

  /// Whether the user signed in before and hasn't signed out, even if the
  /// session couldn't be restored (then [signIn] is needed).
  bool get wasSignedIn => _wasSignedIn;

  File get _accountFile =>
      File(p.join(MokuroLibrary.instance.root.path, 'drive-account.json'));

  /// Set up Google sign-in. Safe to call more than once.
  Future<void> initialise() => _initialising ??= _initialise();

  Future<void> _initialise() async {
    await MokuroLibrary.instance.initialise();
    try {
      if (_accountFile.existsSync()) {
        final json = jsonDecode(await _accountFile.readAsString()) as Map;
        _wasSignedIn = json['signedIn'] == true;
        _email = json['email'] as String?;
      }
    } catch (e) {
      debugPrint('Drive account state unreadable: $e');
    }
    await GoogleSignIn.instance.initialize(
      serverClientId: GoogleDriveConfig.hasServerClientId
          ? GoogleDriveConfig.serverClientId
          : null,
    );
    _events = GoogleSignIn.instance.authenticationEvents.listen(
      (event) {
        if (event is GoogleSignInAuthenticationEventSignIn) {
          _account = event.user;
        }
      },
      onError: (Object e) => debugPrint('Google sign-in event error: $e'),
    );
  }

  @override
  void dispose() {
    _events?.cancel();
    super.dispose();
  }

  Future<void> _saveAccount() async {
    try {
      await _accountFile.writeAsString(
          jsonEncode({'signedIn': _wasSignedIn, 'email': _email}));
    } catch (e) {
      debugPrint('Could not save Drive account state: $e');
    }
  }

  GoogleSignInAuthorizationClient get _authClient =>
      _account?.authorizationClient ??
      GoogleSignIn.instance.authorizationClient;

  /// Restore a previous session without showing anything. Returns whether
  /// Drive is usable. Does nothing if the user never signed in or signed out.
  Future<bool> restoreSession() async {
    await initialise();
    if (_signedIn) {
      return true;
    }
    if (!_wasSignedIn) {
      return false;
    }
    GoogleSignInClientAuthorization? authz;
    try {
      authz = await _authClient.authorizationForScopes(GoogleDriveConfig.scopes);
    } catch (e) {
      debugPrint('Silent Drive authorization failed: $e');
    }
    if (authz == null && GoogleDriveConfig.hasServerClientId) {
      try {
        final account =
            await GoogleSignIn.instance.attemptLightweightAuthentication();
        if (account != null) {
          _account = account;
          _email = account.email;
          authz = await account.authorizationClient
              .authorizationForScopes(GoogleDriveConfig.scopes);
        }
      } catch (e) {
        debugPrint('Lightweight Google sign-in failed: $e');
      }
    }
    if (authz == null) {
      return false;
    }
    _setToken(authz.accessToken);
    _signedIn = true;
    notifyListeners();
    if (_email == null) {
      unawaited(_refreshEmail());
    }
    return true;
  }

  /// Sign in and grant Drive access, showing Google's account picker and
  /// consent screen as needed. Throws [GoogleSignInException] (code
  /// `canceled` if the user backed out).
  Future<void> signIn() async {
    await initialise();
    GoogleSignInAccount? account;
    if (GoogleDriveConfig.hasServerClientId &&
        GoogleSignIn.instance.supportsAuthenticate()) {
      try {
        account = await GoogleSignIn.instance
            .authenticate(scopeHint: GoogleDriveConfig.scopes);
      } on GoogleSignInException catch (e) {
        if (e.code == GoogleSignInExceptionCode.canceled ||
            e.code == GoogleSignInExceptionCode.interrupted) {
          rethrow;
        }
        // A Credential Manager problem (e.g. the web client id) shouldn't
        // block Drive access: fall back to authorization alone.
        debugPrint('Google sign-in failed, asking for Drive access only: $e');
      }
    }
    final client =
        account?.authorizationClient ?? GoogleSignIn.instance.authorizationClient;
    final authz = await client.authorizeScopes(GoogleDriveConfig.scopes);
    _account = account;
    _setToken(authz.accessToken);
    _signedIn = true;
    _wasSignedIn = true;
    _email = account?.email;
    _myDriveRootId = null;
    if (_email == null) {
      await _refreshEmail();
    }
    await _saveAccount();
    notifyListeners();
  }

  /// Sign out and revoke this app's Drive access, so the next sign-in can
  /// pick another account.
  Future<void> signOut() async {
    await initialise();
    String? token = _accessToken;
    if (token == null && _signedIn) {
      try {
        token = (await _authClient
                .authorizationForScopes(GoogleDriveConfig.scopes))
            ?.accessToken;
      } catch (_) {}
    }
    _signedIn = false;
    _wasSignedIn = false;
    _account = null;
    _email = null;
    _accessToken = null;
    _tokenAt = null;
    _myDriveRootId = null;
    await _saveAccount();
    notifyListeners();

    if (token != null) {
      try {
        await _dio.post<void>(
          'https://oauth2.googleapis.com/revoke',
          data: {'token': token},
          options: Options(contentType: Headers.formUrlEncodedContentType),
        );
      } catch (e) {
        debugPrint('Could not revoke Drive token: $e');
      }
      try {
        await GoogleSignIn.instance.authorizationClient
            .clearAuthorizationToken(accessToken: token);
      } catch (_) {}
    }
    try {
      await GoogleSignIn.instance.signOut();
    } catch (_) {}
  }

  Future<void> _refreshEmail() async {
    try {
      final res = await _send<Map<String, dynamic>>((headers) => _dio.get(
            '$_api/about',
            queryParameters: {'fields': 'user(emailAddress)'},
            options: Options(headers: headers),
          ));
      final email = (res.data?['user'] as Map?)?['emailAddress'] as String?;
      if (email != null && email != _email) {
        _email = email;
        await _saveAccount();
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Could not read the Drive account email: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Tokens and requests
  // ---------------------------------------------------------------------------

  void _setToken(String token) {
    _accessToken = token;
    _tokenAt = DateTime.now();
  }

  Future<String> _token() {
    final token = _accessToken;
    final at = _tokenAt;
    if (token != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 40)) {
      return Future.value(token);
    }
    return _tokenFuture ??= _fetchToken().whenComplete(() => _tokenFuture = null);
  }

  /// An access token for code outside this client, such as the bundled
  /// ッツ reader's own Drive sync, with how many seconds it stays usable.
  /// [forceRefresh] drops the cached token first (after a 401). Throws a
  /// [GoogleDriveAuthException] when the user has to sign in.
  Future<({String token, int expiresIn})> accessToken({
    bool forceRefresh = false,
  }) async {
    if (forceRefresh) {
      await _dropToken();
    }
    final token = await _token();
    final age = DateTime.now().difference(_tokenAt ?? DateTime.now());
    final left = const Duration(minutes: 40) - age;
    return (token: token, expiresIn: left.inSeconds.clamp(60, 2400));
  }

  Future<String> _fetchToken() async {
    await initialise();
    if (!_signedIn) {
      throw const GoogleDriveAuthException(
          'Not signed in to Google Drive.');
    }
    GoogleSignInClientAuthorization? authz;
    try {
      authz = await _authClient.authorizationForScopes(GoogleDriveConfig.scopes);
    } on GoogleSignInException catch (e) {
      throw GoogleDriveAuthException(
          'Google sign-in failed: ${e.description ?? e.code.name}');
    }
    if (authz == null) {
      _signedIn = false;
      notifyListeners();
      throw const GoogleDriveAuthException(
          'Google Drive access has expired. Sign in again.');
    }
    _setToken(authz.accessToken);
    return authz.accessToken;
  }

  Future<void> _dropToken() async {
    final old = _accessToken;
    _accessToken = null;
    _tokenAt = null;
    if (old != null) {
      try {
        await _authClient.clearAuthorizationToken(accessToken: old);
      } catch (_) {}
    }
  }

  /// Run a request with a bearer token. Refetches the token once on a 401,
  /// retries rate limits, server errors and dropped connections a few times
  /// with backoff, and turns failures into [GoogleDriveException]s. A
  /// cancelled request rethrows the [DioException].
  Future<Response<T>> _send<T>(
    Future<Response<T>> Function(Map<String, dynamic> headers) send,
  ) async {
    bool refreshed = false;
    int retries = 0;
    while (true) {
      final token = await _token();
      try {
        return await send({'Authorization': 'Bearer $token'});
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) {
          rethrow;
        }
        final status = e.response?.statusCode;
        if (status == 401 && !refreshed) {
          refreshed = true;
          await _dropToken();
          continue;
        }
        if (_isRetryable(e) && retries < 3) {
          retries++;
          await Future<void>.delayed(
              Duration(milliseconds: 600 * (1 << retries)));
          continue;
        }
        throw _describe(e);
      }
    }
  }

  static bool _isRetryable(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return true;
      case DioExceptionType.badCertificate:
      case DioExceptionType.cancel:
      case DioExceptionType.unknown:
        return false;
      case DioExceptionType.badResponse:
        break;
    }
    final status = e.response?.statusCode ?? 0;
    if (status == 429 || status >= 500) {
      return true;
    }
    if (status == 403) {
      final reason = _errorReason(e.response?.data);
      return reason == 'rateLimitExceeded' || reason == 'userRateLimitExceeded';
    }
    return false;
  }

  static Map<String, dynamic>? _errorBody(Object? data) {
    Object? body = data;
    if (body is List<int>) {
      try {
        body = utf8.decode(body);
      } catch (_) {
        return null;
      }
    }
    if (body is String) {
      try {
        body = jsonDecode(body);
      } catch (_) {
        return null;
      }
    }
    if (body is Map && body['error'] is Map) {
      return (body['error'] as Map).cast<String, dynamic>();
    }
    return null;
  }

  static String? _errorReason(Object? data) {
    final errors = _errorBody(data)?['errors'];
    if (errors is List && errors.isNotEmpty && errors.first is Map) {
      return (errors.first as Map)['reason'] as String?;
    }
    return null;
  }

  static GoogleDriveException _describe(DioException e) {
    final status = e.response?.statusCode;
    if (status == null) {
      return const GoogleDriveException(
          'Could not reach Google Drive. Check your connection.');
    }
    final message = _errorBody(e.response?.data)?['message'] as String?;
    if (status == 401) {
      return GoogleDriveAuthException(
          'Google Drive refused the sign-in. Sign in again.',
          statusCode: status);
    }
    if (status == 403 && _errorReason(e.response?.data) == 'storageQuotaExceeded') {
      return GoogleDriveException('Your Google Drive is full.',
          statusCode: status);
    }
    if (status == 404) {
      return GoogleDriveException('File not found on Google Drive.',
          statusCode: status);
    }
    return GoogleDriveException(
        'Google Drive error $status${message == null ? '' : ': $message'}',
        statusCode: status);
  }

  /// Quote a value for a Drive `q` string.
  static String escapeQuery(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

  // ---------------------------------------------------------------------------
  // Drive operations
  // ---------------------------------------------------------------------------

  /// Every file matching the Drive query [q], following pages.
  Future<List<DriveFile>> listFiles(String q,
      {String fields = _fileFields}) async {
    final out = <DriveFile>[];
    String? pageToken;
    do {
      final token = pageToken;
      final res = await _send<Map<String, dynamic>>((headers) => _dio.get(
            '$_api/files',
            queryParameters: {
              'q': q,
              'fields': 'nextPageToken,files($fields)',
              'pageSize': 1000,
              'spaces': 'drive',
              if (token != null) 'pageToken': token,
            },
            options: Options(headers: headers),
          ));
      final data = res.data ?? const <String, dynamic>{};
      for (final f in (data['files'] as List?) ?? const []) {
        out.add(DriveFile.fromJson((f as Map).cast<String, dynamic>()));
      }
      pageToken = data['nextPageToken'] as String?;
    } while (pageToken != null && pageToken.isNotEmpty);
    return out;
  }

  /// Children of any of [parentIds] owned by the user and not trashed.
  /// [query] is appended to the Drive query, e.g. ` and name='x'`.
  Future<List<DriveFile>> listChildren(
    List<String> parentIds, {
    String query = '',
    String fields = _fileFields,
  }) async {
    final out = <DriveFile>[];
    for (int i = 0; i < parentIds.length; i += 40) {
      final parents = parentIds
          .skip(i)
          .take(40)
          .map((id) => "'${escapeQuery(id)}' in parents")
          .join(' or ');
      out.addAll(await listFiles(
          "($parents) and trashed=false and 'me' in owners$query",
          fields: fields));
    }
    return out;
  }

  Future<String?> _rootId() async {
    if (_myDriveRootId != null) {
      return _myDriveRootId;
    }
    try {
      final res = await _send<Map<String, dynamic>>((headers) => _dio.get(
            '$_api/files/root',
            queryParameters: {'fields': 'id'},
            options: Options(headers: headers),
          ));
      _myDriveRootId = res.data?['id'] as String?;
    } catch (e) {
      debugPrint('Could not read the My Drive folder id: $e');
    }
    return _myDriveRootId;
  }

  /// Every `mokuro-reader` folder the user owns, ordered as the web reader
  /// picks its library folder (`pickReaderFolder`): one directly in My Drive
  /// first, then the oldest, then the smaller id.
  Future<List<DriveFile>> readerFolders() async {
    final folders = await listFiles(
        "name='$readerFolderName' and mimeType='$folderMimeType' "
        "and 'me' in owners and trashed=false");
    if (folders.length > 1) {
      final root = await _rootId();
      int created(DriveFile f) => f.createdTime?.millisecondsSinceEpoch ?? 0;
      bool top(DriveFile f) => root != null && f.parents.contains(root);
      folders.sort((a, b) {
        final byTop = (top(b) ? 1 : 0) - (top(a) ? 1 : 0);
        if (byTop != 0) {
          return byTop;
        }
        final byAge = created(a).compareTo(created(b));
        return byAge != 0 ? byAge : a.id.compareTo(b.id);
      });
    }
    return folders;
  }

  /// Download a file's content into memory.
  Future<Uint8List> downloadBytes(String fileId, {CancelToken? cancelToken}) async {
    final res = await _send<List<int>>((headers) => _dio.get(
          '$_api/files/${Uri.encodeComponent(fileId)}',
          queryParameters: {'alt': 'media'},
          options: Options(headers: headers, responseType: ResponseType.bytes),
          cancelToken: cancelToken,
        ));
    final data = res.data ?? const <int>[];
    return data is Uint8List ? data : Uint8List.fromList(data);
  }

  /// Download a file to [target], reporting bytes received.
  Future<void> downloadToFile(
    String fileId,
    File target, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    target.parent.createSync(recursive: true);
    await _send<dynamic>((headers) => _dio.download(
          '$_api/files/${Uri.encodeComponent(fileId)}',
          target.path,
          queryParameters: {'alt': 'media'},
          options: Options(headers: headers),
          cancelToken: cancelToken,
          onReceiveProgress: onProgress,
        ));
  }

  /// Read and decode a JSON file.
  Future<Object?> readJson(String fileId) async {
    final bytes = await downloadBytes(fileId);
    String text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('﻿')) {
      text = text.substring(1);
    }
    return jsonDecode(text);
  }

  /// Every copy of the root file [name] across the `mokuro-reader` folders,
  /// decoded. Throws if a copy isn't valid JSON, so it is never overwritten.
  Future<DriveRootJson> readRootJson(String name) async {
    final folders = await readerFolders();
    if (folders.isEmpty) {
      return DriveRootJson(readerFolders: folders, copies: const []);
    }
    final files = await listChildren(
      folders.map((f) => f.id).toList(),
      query: " and name='${escapeQuery(name)}' and mimeType!='$folderMimeType'",
    );
    final copies = <DriveJsonCopy>[];
    for (final file in files) {
      Object? json;
      try {
        json = await readJson(file.id);
      } on FormatException {
        throw GoogleDriveException(
            '$name on Google Drive is not valid JSON, so it was not synced.');
      }
      copies.add(DriveJsonCopy(file: file, json: json));
    }
    // Newest first, as the web reader picks the copy to keep.
    copies.sort((a, b) {
      final ta = a.file.modifiedTime?.millisecondsSinceEpoch ?? -1;
      final tb = b.file.modifiedTime?.millisecondsSinceEpoch ?? -1;
      if (ta != tb) {
        return tb.compareTo(ta);
      }
      return b.file.id.compareTo(a.file.id);
    });
    return DriveRootJson(readerFolders: folders, copies: copies);
  }

  /// Replace a file's content in place, keeping its id, name and folder.
  Future<DriveFile> updateFileContent(
    String fileId,
    Uint8List bytes, {
    String mimeType = 'application/json',
  }) async {
    final res = await _send<Map<String, dynamic>>((headers) => _dio.patch(
          '$_upload/files/${Uri.encodeComponent(fileId)}',
          queryParameters: {'uploadType': 'media', 'fields': _fileFields},
          data: Stream<List<int>>.value(bytes),
          options: Options(
            headers: {...headers, Headers.contentLengthHeader: bytes.length},
            contentType: mimeType,
          ),
        ));
    return DriveFile.fromJson(res.data!);
  }

  /// Replace a JSON file's content in place.
  Future<DriveFile> updateJsonFile(String fileId, Object? json) =>
      updateFileContent(fileId, Uint8List.fromList(utf8.encode(jsonEncode(json))));

  /// Create a folder, in My Drive if [parentId] is null.
  Future<DriveFile> createFolder(String name, {String? parentId}) async {
    final res = await _send<Map<String, dynamic>>((headers) => _dio.post(
          '$_api/files',
          queryParameters: {'fields': _fileFields},
          data: {
            'name': name,
            'mimeType': folderMimeType,
            if (parentId != null) 'parents': [parentId],
          },
          options: Options(headers: headers, contentType: Headers.jsonContentType),
        ));
    return DriveFile.fromJson(res.data!);
  }

  /// Create a file with content in [parentId].
  Future<DriveFile> createFile({
    required String name,
    required String parentId,
    required Uint8List bytes,
    String mimeType = 'application/json',
  }) async {
    const boundary = 'jidoujisho-mokuro-sync-boundary';
    final metadata = jsonEncode({
      'name': name,
      'parents': [parentId],
      'mimeType': mimeType,
    });
    final body = BytesBuilder(copy: false)
      ..add(utf8.encode('--$boundary\r\n'
          'Content-Type: application/json; charset=UTF-8\r\n\r\n'
          '$metadata\r\n'
          '--$boundary\r\n'
          'Content-Type: $mimeType\r\n\r\n'))
      ..add(bytes)
      ..add(utf8.encode('\r\n--$boundary--\r\n'));
    final payload = body.takeBytes();
    final res = await _send<Map<String, dynamic>>((headers) => _dio.post(
          '$_upload/files',
          queryParameters: {'uploadType': 'multipart', 'fields': _fileFields},
          data: Stream<List<int>>.value(payload),
          options: Options(
            headers: {...headers, Headers.contentLengthHeader: payload.length},
            contentType: 'multipart/related; boundary=$boundary',
          ),
        ));
    return DriveFile.fromJson(res.data!);
  }

  /// Create the root JSON file [name] when no copy exists anywhere: in the
  /// web reader's library folder (the first of [readerFolders]), creating a
  /// `mokuro-reader` folder in My Drive only if there is none.
  Future<DriveFile> createRootJsonFile(
    String name,
    Object? json, {
    required List<DriveFile> readerFolders,
  }) async {
    final folderId = readerFolders.isNotEmpty
        ? readerFolders.first.id
        : (await createFolder(readerFolderName)).id;
    return createFile(
      name: name,
      parentId: folderId,
      bytes: Uint8List.fromList(utf8.encode(jsonEncode(json))),
    );
  }
}
