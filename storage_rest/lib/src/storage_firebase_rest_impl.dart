import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:tekartik_firebase/firebase_mixin.dart';
// The storage exception is not exported by the storage package.
// ignore: implementation_imports
import 'package:tekartik_firebase_storage/src/storage.dart'
    show StorageException, StorageExceptionType;
import 'package:tekartik_firebase_storage/storage.dart';
import 'package:tekartik_firebase_storage/utils/content_type.dart';
import 'package:tekartik_firebase_storage_rest/src/storage_rest_impl.dart'
    show FirebaseStorageRest;

/// The Firebase Storage v0 REST endpoint.
const firebaseStorageFirebaseRestRootUrl =
    'https://firebasestorage.googleapis.com/v0';

/// Firebase Storage through its v0 REST endpoint, signed in as a user: each
/// request carries the user's ID token (`Authorization: Firebase <token>`),
/// so the Storage security rules apply, as with the Firebase client SDKs.
///
/// `storage(app)` uses the `storageBucket` of the app options as the
/// default bucket.
abstract class FirebaseStorageServiceFirebaseRest
    implements FirebaseStorageService {
  /// [idToken] gives the current user's ID token, read before each request
  /// (null: the request goes without credentials). [client] is the http
  /// client (a new one by default), [rootUrl] the endpoint
  /// ([firebaseStorageFirebaseRestRootUrl] by default).
  factory FirebaseStorageServiceFirebaseRest({
    required Future<String?> Function() idToken,
    http.Client? client,
    Uri? rootUrl,
  }) => _FirebaseStorageServiceFirebaseRest(
    idToken: idToken,
    client: client,
    rootUrl: rootUrl,
  );
}

/// The Firebase Storage service signed in with the user's [idToken], see
/// [FirebaseStorageServiceFirebaseRest].
FirebaseStorageServiceFirebaseRest firebaseStorageServiceFirebaseRest({
  required Future<String?> Function() idToken,
  http.Client? client,
}) => FirebaseStorageServiceFirebaseRest(idToken: idToken, client: client);

/// The storage of an app of [FirebaseStorageServiceFirebaseRest].
///
/// A [FirebaseStorageRest], so the emulator switch of a rest context
/// (`useStorageEmulator`) works on it too: there it points to
/// `http://<host>:<port>/v0`. Call it before the first request.
abstract class FirebaseStorageFirebaseRest implements FirebaseStorageRest {}

class _FirebaseStorageServiceFirebaseRest
    with FirebaseProductServiceMixin<FirebaseStorage>
    implements FirebaseStorageServiceFirebaseRest {
  final Future<String?> Function() idToken;
  final http.Client? client;
  final Uri? rootUrl;

  _FirebaseStorageServiceFirebaseRest({
    required this.idToken,
    required this.client,
    required this.rootUrl,
  });

  @override
  FirebaseStorage storage(App app) => getInstance(
    app,
    () => _FirebaseStorageFirebaseRest(
      service: this,
      app: app,
      client: client ?? http.Client(),
      rootUrl: (rootUrl ?? Uri.parse(firebaseStorageFirebaseRestRootUrl))
          .toString(),
    ),
  );
}

class _FirebaseStorageFirebaseRest
    with FirebaseAppProductMixin<FirebaseStorage>, FirebaseStorageMixin
    implements FirebaseStorageFirebaseRest {
  @override
  final _FirebaseStorageServiceFirebaseRest service;
  @override
  final App app;
  final http.Client client;
  String rootUrl;

  _FirebaseStorageFirebaseRest({
    required this.service,
    required this.app,
    required this.client,
    required this.rootUrl,
  });

  @override
  Future<void> useStorageEmulator(String host, int port) async {
    rootUrl = 'http://$host:$port/v0';
  }

  @override
  Bucket bucket([String? name]) {
    name ??= app.options.storageBucket;
    if (name == null) {
      throw StateError('No storage bucket in the options of the app');
    }
    return _Bucket(this, name);
  }

  @override
  Reference ref([String? path]) => _Reference();

  /// `<root>/b/<bucket>/o`.
  String _objectsUrl(String bucket) =>
      '$rootUrl/b/${Uri.encodeComponent(bucket)}/o';

  /// `<root>/b/<bucket>/o/<name>`, the name encoded once (its `/` too).
  Uri _objectUri(String bucket, String name, [Map<String, String>? query]) {
    var uri = Uri.parse('${_objectsUrl(bucket)}/${Uri.encodeComponent(name)}');
    return query == null ? uri : uri.replace(queryParameters: query);
  }

  Future<Map<String, String>> _headers([Map<String, String>? headers]) async {
    var token = await service.idToken();
    return {...?headers, if (token != null) 'authorization': 'Firebase $token'};
  }

  /// Sends [request], throws a [StorageException] when it fails.
  Future<http.Response> _send(
    String method,
    Uri uri, {
    Map<String, String>? headers,
    Object? body,
    required String name,
  }) async {
    var request = http.Request(method, uri)
      ..headers.addAll(await _headers(headers));
    if (body is Uint8List) {
      request.bodyBytes = body;
    } else if (body is String) {
      request.body = body;
    }
    var response = await http.Response.fromStream(await client.send(request));
    var status = response.statusCode;
    if (status >= 200 && status < 300) {
      return response;
    }
    var detail = '$method $name ($status) ${response.body}';
    if (status == 404) {
      throw StorageException(
        StorageExceptionType.notFound,
        'not found $detail',
      );
    }
    if (status == 401 || status == 403) {
      throw StorageException(
        StorageExceptionType.other,
        'permission denied $detail',
      );
    }
    throw StorageException(StorageExceptionType.other, 'failed $detail');
  }

  /// Uploads [bytes] in one request, whatever the [options]: the security
  /// rules see the whole object at once (an `allow create` is enough) and the
  /// file never exists without its metadata.
  Future<void> upload(
    _Bucket bucket,
    String name,
    Uint8List bytes,
    StorageUploadFileOptions? options,
  ) async {
    var contentType =
        options?.contentType ??
        firebaseStorageContentTypeFromFilename(p.url.basename(name)) ??
        'application/octet-stream';
    // The query built by hand: `Uri.replace` would encode a space as `+`.
    var url = '${_objectsUrl(bucket.name)}?name=${Uri.encodeComponent(name)}';
    var metadata = <String, Object?>{
      if (options?.cacheControl != null) 'cacheControl': options!.cacheControl,
      if (options?.contentDisposition != null)
        'contentDisposition': options!.contentDisposition,
      if (options?.metadata != null) 'metadata': options!.metadata,
    };
    if (metadata.isEmpty) {
      await _send(
        'POST',
        Uri.parse('$url&uploadType=media'),
        headers: {'content-type': contentType},
        body: bytes,
        name: name,
      );
      return;
    }
    // The raw upload carries the content type only: the metadata and the
    // bytes in one multipart request, as the Firebase client SDKs do.
    var boundary = _newMultipartBoundary();
    await _send(
      'POST',
      Uri.parse(url),
      headers: {
        'x-goog-upload-protocol': 'multipart',
        'content-type': 'multipart/related; boundary=$boundary',
      },
      body: _multipartBody(
        boundary: boundary,
        metadata: {'name': name, 'contentType': contentType, ...metadata},
        contentType: contentType,
        bytes: bytes,
      ),
      name: name,
    );
  }

  Future<Uint8List> read(_Bucket bucket, String name) async {
    var response = await _send(
      'GET',
      _objectUri(bucket.name, name, {'alt': 'media'}),
      name: name,
    );
    return response.bodyBytes;
  }

  Future<_FileMetadata> getMetadata(_Bucket bucket, String name) async {
    var response = await _send(
      'GET',
      _objectUri(bucket.name, name),
      name: name,
    );
    return _FileMetadata.fromMap(jsonDecode(response.body) as Map);
  }

  Future<bool> exists(_Bucket bucket, String name) async {
    try {
      await getMetadata(bucket, name);
      return true;
    } on StorageException catch (e) {
      if (e.type == StorageExceptionType.notFound) {
        return false;
      }
      rethrow;
    }
  }

  Future<void> delete(_Bucket bucket, String name) async {
    await _send('DELETE', _objectUri(bucket.name, name), name: name);
  }

  Future<GetFilesResponse> getFiles(
    _Bucket bucket,
    GetFilesOptions options,
  ) async {
    var files = <File>[];
    var pageToken = options.pageToken;
    while (true) {
      var query = <String, String>{
        if (options.prefix != null) 'prefix': options.prefix!,
        if (options.maxResults != null) 'maxResults': '${options.maxResults}',
        'pageToken': ?pageToken,
      };
      var uri = Uri.parse(_objectsUrl(bucket.name));
      if (query.isNotEmpty) {
        uri = uri.replace(queryParameters: query);
      }
      var response = await _send(
        'GET',
        uri,
        name: '${bucket.name}/${options.prefix ?? ''}',
      );
      var map = jsonDecode(response.body) as Map;
      for (var item in (map['items'] as List?) ?? const []) {
        files.add(_File(bucket, (item as Map)['name'] as String));
      }
      pageToken = map['nextPageToken'] as String?;
      if (pageToken == null) {
        return GetFilesResponse(files: files);
      }
      if (!options.autoPaginate) {
        return GetFilesResponse(
          files: files,
          nextQuery: options.copyWith(pageToken: pageToken),
        );
      }
    }
  }
}

/// A boundary that no content holds: 128 random bits.
String _newMultipartBoundary() {
  var random = Random.secure();
  var digits = [
    for (var i = 0; i < 32; i++) random.nextInt(16).toRadixString(16),
  ];
  return 'tekartik-${digits.join()}';
}

/// The `multipart/related` body of an upload: the json [metadata] of the
/// object, then its [bytes].
Uint8List _multipartBody({
  required String boundary,
  required Map<String, Object?> metadata,
  required String contentType,
  required Uint8List bytes,
}) {
  if (contentType.contains(RegExp('[\r\n]'))) {
    // It would end the header of its part.
    throw ArgumentError.value(contentType, 'contentType', 'has a line break');
  }
  return (BytesBuilder(copy: false)
        ..add(
          utf8.encode(
            '--$boundary\r\n'
            'Content-Type: application/json; charset=utf-8\r\n\r\n'
            '${jsonEncode(metadata)}\r\n'
            '--$boundary\r\n'
            'Content-Type: $contentType\r\n\r\n',
          ),
        )
        ..add(bytes)
        ..add(utf8.encode('\r\n--$boundary--\r\n')))
      .takeBytes();
}

class _Bucket with BucketMixin implements Bucket {
  final _FirebaseStorageFirebaseRest storage;
  @override
  final String name;

  _Bucket(this.storage, this.name);

  @override
  File file(String path) => _File(this, path);

  /// A user cannot check a bucket: it is the one of the app.
  @override
  Future<bool> exists() async => true;

  @override
  Future<void> create() =>
      throw UnsupportedError('A user cannot create a bucket');

  @override
  Future<GetFilesResponse> getFiles([GetFilesOptions? options]) =>
      storage.getFiles(this, options ?? GetFilesOptions());
}

class _File with FileMixin implements File {
  @override
  final _Bucket bucket;
  @override
  final String name;

  _File(this.bucket, this.name);

  _FirebaseStorageFirebaseRest get _storage => bucket.storage;

  /// The listing of the v0 endpoint gives names only.
  @override
  FileMetadata? get metadata => null;

  @override
  Future<void> upload(Uint8List bytes, {StorageUploadFileOptions? options}) =>
      _storage.upload(bucket, name, bytes, options);

  @override
  Future<Uint8List> download() => _storage.read(bucket, name);

  @override
  Future<Uint8List> readAsBytes() => _storage.read(bucket, name);

  @override
  Future<FileMetadata> getMetadata() => _storage.getMetadata(bucket, name);

  @override
  Future<bool> exists() => _storage.exists(bucket, name);

  @override
  Future<void> delete() => _storage.delete(bucket, name);

  @override
  String toString() => 'File(${bucket.name}/$name)';
}

class _FileMetadata with FileMetadataMixin implements FileMetadata {
  @override
  final int size;
  @override
  final DateTime dateUpdated;
  @override
  final String md5Hash;
  @override
  final String? contentType;
  @override
  final String? cacheControl;

  _FileMetadata({
    required this.size,
    required this.dateUpdated,
    required this.md5Hash,
    required this.contentType,
    required this.cacheControl,
  });

  factory _FileMetadata.fromMap(Map map) {
    var updated = map['updated'] ?? map['timeCreated'];
    return _FileMetadata(
      size: int.tryParse('${map['size']}') ?? 0,
      dateUpdated: updated is String
          ? DateTime.parse(updated)
          : DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      md5Hash: map['md5Hash'] as String? ?? '',
      contentType: map['contentType'] as String?,
      cacheControl: map['cacheControl'] as String?,
    );
  }
}

/// No download url: the v0 endpoint gives one only with a token of the
/// file, which a user must not read from the rules' side.
class _Reference with ReferenceMixin implements Reference {
  @override
  Future<String> getDownloadUrl() => throw UnsupportedError(
    'getDownloadUrl: no token urls with a user signed in, read the file',
  );
}
