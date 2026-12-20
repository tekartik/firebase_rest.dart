import 'dart:typed_data';

import 'package:path/path.dart';
import 'package:tekartik_firebase/firebase_mixin.dart';
import 'package:tekartik_firebase_rest/firebase_rest.dart';
import 'package:tekartik_firebase_storage/storage.dart';
import 'package:tekartik_firebase_storage/utils/content_type.dart';
import 'package:tekartik_firebase_storage/utils/link.dart';
import 'package:tekartik_firebase_storage_rest/src/bucket_rest.dart';
import 'package:tekartik_firebase_storage_rest/src/file_rest.dart';
import 'package:tekartik_firebase_storage_rest/src/reference_rest.dart';
import 'package:tekartik_firebase_storage_rest/src/storage/v1.dart' as api;
import 'package:tekartik_http/http.dart';

import 'import.dart';

/// Compat
final storageGoogleApisReadWriteScope = firebaseStorageGoogleApisReadWriteScope;

/// Api scope
final firebaseStorageGoogleApisReadWriteScope =
    api.StorageApi.devstorageReadWriteScope;

/// Compat
typedef StorageServiceRest = FirebaseStorageServiceRest;

/// Compat
typedef StorageRest = FirebaseStorageRest;

/// Compat
final storageServiceRest = firebaseStorageServiceRest;

/// The acl of the uploaded objects unless told otherwise: world readable.
const firebaseStorageRestDefaultPredefinedAcl = 'publicRead';

/// The default service
final FirebaseStorageServiceRest firebaseStorageServiceRest =
    StorageServiceRestImpl();

/// Rest service
abstract class FirebaseStorageServiceRest extends StorageService {}

/// Storage rest helper.
abstract class FirebaseStorageRest extends Storage {
  /// Build a storage rest client from an auth client.
  ///
  /// [predefinedAcl] is the acl of the objects uploaded: `publicRead` by
  /// default (world readable, the existing behaviour), `null` for none: the
  /// object then gets the default acl of its bucket, which a bucket with
  /// uniform bucket-level access requires (it refuses a predefined acl).
  factory FirebaseStorageRest.fromAuthClient({
    // StorageServiceRest? serviceRest,
    required Client authClient,
    String? predefinedAcl = firebaseStorageRestDefaultPredefinedAcl,
  }) {
    return StorageRestImpl.fromAuthClient(
      serviceRest: firebaseStorageServiceRest,
      authClient: authClient,
      predefinedAcl: predefinedAcl,
    );
  }

  /// Changes this instance to point to a Storage emulator running locally.
  ///
  /// Set the [host] and [port] of the local emulator, such as "localhost"
  /// with port 9199.
  ///
  /// Note: Must be called immediately, prior to accessing storage methods.
  /// Do not use with production credentials as emulator traffic is not
  /// encrypted.
  Future<void> useStorageEmulator(String host, int port);
}

/// Storage service rest implementation.
class StorageServiceRestImpl
    with FirebaseProductServiceMixin<FirebaseStorage>
    implements FirebaseStorageServiceRest {
  @override
  Storage storage(App app) {
    return getInstance(app, () {
      assert(app is FirebaseAppRest, 'invalid firebase app type');

      return StorageRestImpl(this, app as FirebaseAppRest);
    });
  }
}

/// Storage rest implementation.
class StorageRestImpl
    with FirebaseAppProductMixin<FirebaseStorage>, StorageMixin
    implements FirebaseStorageRest {
  /// Owning service.
  late final FirebaseStorageServiceRest serviceRest;

  /// Owning app.
  late final FirebaseAppRest appRest;

  /// The http client to use.
  Client get authClient => _authClient ?? appRest.apiClient;
  Client? _authClient;
  api.StorageApi? _storageApi;

  /// The acl of the uploaded objects, null for the default acl of the
  /// bucket (see [FirebaseStorageRest.fromAuthClient]).
  String? predefinedAcl = firebaseStorageRestDefaultPredefinedAcl;

  /// Root url override, set when pointing to a Storage emulator.
  String? rootUrl;

  /// The googleapis storage client.
  api.StorageApi get storageApi => _storageApi ??= rootUrl != null
      ? api.StorageApi(authClient, rootUrl: rootUrl!)
      : api.StorageApi(authClient);

  /// Storage rest implementation.
  StorageRestImpl(this.serviceRest, this.appRest);

  /// Builds a storage rest implementation from an auth client.
  StorageRestImpl.fromAuthClient({
    required this.serviceRest,
    required Client authClient,
    this.predefinedAcl = firebaseStorageRestDefaultPredefinedAcl,
  }) {
    _authClient = authClient;
  }

  @override
  Future<void> useStorageEmulator(String host, int port) async {
    rootUrl = 'http://$host:$port/';
    _storageApi = null;
  }

  @override
  Bucket bucket([String? name]) => BucketRest(
    this,
    name ??
        appRest.options.storageBucket ??
        '${appRest.options.projectId}.appspot.com',
  );

  /// Whether the file at [path] in [bucket] exists.
  Future<bool> fileExists(BucketRest bucket, String path) async {
    try {
      var meta = await storageApi.objects.get(bucket.name, path) as api.Object;
      // devPrint(jsonPretty(meta.toJson()));
      return (meta.id != null);
    } on api.DetailedApiRequestError catch (e) {
      // DetailedApiRequestError(status: 404, message: No such object:xxxx.appspot.com/dummy-file-that-should-not-exists)
      if (e.status == httpStatusCodeNotFound) {
        return false;
      }
      // print(e.runtimeType);
      rethrow;
    }
    // TODO: implement exists
    // return super.exists();
  }

  /// Writes [bytes] to the file at [path] in [bucket].
  Future<void> writeFile(
    BucketRest bucket,
    String path,
    Uint8List bytes,
    StorageUploadFileOptions? options,
  ) async {
    var object = api.Object()
      ..name = path
      ..bucket = bucket.name
      ..cacheControl = options?.cacheControl
      ..contentDisposition = options?.contentDisposition
      ..metadata = options?.metadata;
    var contentType =
        options?.contentType ??
        firebaseStorageContentTypeFromFilename(url.basename(path));
    var stream = Stream.fromIterable([bytes]);
    var media = contentType != null
        ? api.Media(stream, bytes.length, contentType: contentType)
        : api.Media(stream, bytes.length);

    // The Storage emulator does not correctly parse multipart upload
    // bodies (the format used by [api.UploadOptions]), nor does it expose
    // the resumable upload path used by the googleapis client
    // (`/resumable/upload/...`). Perform a manual resumable upload against
    // the emulator's `/upload/storage/v1/b/{bucket}/o` route instead.
    if (rootUrl != null) {
      object.contentType = contentType;
      object = await _writeFileEmulator(bucket, path, bytes, object, media);
    } else {
      object = await storageApi.objects.insert(
        object,
        bucket.name,
        name: path,
        predefinedAcl: predefinedAcl,
        uploadOptions: const api.UploadOptions(),
        uploadMedia: media,
      );
    }
  }

  Future<api.Object> _writeFileEmulator(
    BucketRest bucket,
    String path,
    Uint8List bytes,
    api.Object object,
    api.Media media,
  ) async {
    var initiateUri = Uri.parse(
      '$rootUrl'
      'upload/storage/v1/b/${Uri.encodeComponent(bucket.name)}/o',
    ).replace(queryParameters: {'uploadType': 'resumable', 'name': path});
    var initiateResponse = await authClient.post(
      initiateUri,
      headers: {
        'content-type': 'application/json; charset=utf-8',
        'x-upload-content-type': media.contentType,
        'x-upload-content-length': '${bytes.length}',
      },
      body: jsonEncode(object.toJson()),
    );
    var uploadUrl = initiateResponse.headers['location'];
    if (initiateResponse.statusCode != 200 || uploadUrl == null) {
      throw StateError(
        'Invalid response for resumable upload attempt '
        '(status was: ${initiateResponse.statusCode})',
      );
    }
    var uploadResponse = await authClient.put(
      Uri.parse(uploadUrl),
      headers: {'content-type': media.contentType},
      body: bytes,
    );
    if (uploadResponse.statusCode != 200 && uploadResponse.statusCode != 201) {
      throw StateError(
        'Resumable upload failed (status was: ${uploadResponse.statusCode})',
      );
    }
    return api.Object.fromJson(
      jsonDecode(uploadResponse.body) as Map<String, Object?>,
    );
  }

  /// Lists the files in [bucket] matching [options].
  Future<GetFilesResponse> getFiles(
    BucketRest bucket,
    GetFilesOptions options,
  ) async {
    // maxResults is the page size, the api default (1000) otherwise.
    var objects = await storageApi.objects.list(
      bucket.name,
      prefix: options.prefix,
      pageToken: options.pageToken,
      maxResults: options.maxResults,
    );
    // devPrint(objects.toJson());
    var items = objects.items ?? <api.Object>[];
    var pageToken = objects.nextPageToken;
    // A page token means more files: the same query from there.
    var nextQuery = pageToken == null
        ? null
        : options.copyWith(pageToken: pageToken);
    var response = GetFilesResponseRest()
      ..files = items.map((object) {
        // devPrint(object.toJson());
        return FileRest(
          bucket,
          object.name!,
          FileMetadataRest.fromObject(object),
        );
      }).toList()
      ..nextQuery = nextQuery;

    return response;
  }

  /// Flattens a list of lists into a single list.
  List<T> flatten<T>(Iterable<Iterable<T>> list) => [
    for (var sublist in list) ...sublist,
  ];

  /// Reads the content of the file at [path] in [bucket].
  Future<Uint8List> readFile(BucketRest bucket, String path) async {
    var media =
        (await storageApi.objects.get(
              bucket.name,
              path,
              downloadOptions: api.DownloadOptions.fullMedia,
            ))
            as api.Media;
    var listOfList = await media.stream.toList();

    return Uint8List.fromList(flatten(listOfList));
  }

  /// Fetches the metadata of the file at [path] in [bucket].
  Future<FileMetadataRest> getMetadata(BucketRest bucket, String path) async {
    var object =
        (await storageApi.objects.get(
              bucket.name,
              path,
              downloadOptions: api.DownloadOptions.metadata,
            ))
            as api.Object;
    return FileMetadataRest.fromObject(object);
  }

  /// Deletes the file at [path] in [bucket].
  Future<void> deleteFile(BucketRest bucket, String path) async {
    await storageApi.objects.delete(bucket.name, path);
  }

  /// Whether [bucketRest] exists.
  Future<bool> bucketExists(BucketRest bucketRest) async {
    try {
      await storageApi.buckets.get(bucketRest.name);
      return true;
    } on api.DetailedApiRequestError catch (e) {
      // DetailedApiRequestError(status: 404, message: The specified bucket does not exist.)
      if (e.status == httpStatusCodeNotFound) {
        return false;
      }
      rethrow;
    }
  }

  @override
  Reference ref([String? path]) {
    var uri = Uri.tryParse(path ?? '');
    if (uri == null || uri.scheme.isEmpty) {
      var fileRef = StorageFileRef(appRest.options.storageBucket!, path ?? '');

      return ReferenceRestImpl(storage: this, fileRef: fileRef);
    }

    var fileRef = StorageFileRef.fromLink(uri);

    return ReferenceRestImpl(storage: this, fileRef: fileRef);
  }

  @override
  FirebaseApp get app => appRest;

  @override
  FirebaseStorageService get service => serviceRest;
}

/// Rest [GetFilesResponse] implementation.
class GetFilesResponseRest implements GetFilesResponse {
  @override
  late List<File> files;

  @override
  GetFilesOptions? nextQuery;
}
