import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:tekartik_common_utils/env_utils.dart';
import 'package:tekartik_firebase/firebase_mixin.dart';
import 'package:tekartik_firebase_auth_rest/auth_rest.dart'
    show BuiltInAuthProviderRest, FirebaseAuth, FirebaseAuthRest;
import 'package:tekartik_firebase_firestore/utils/auto_id_generator.dart';
import 'package:tekartik_firebase_firestore_rest/src/collection_reference_rest.dart';
import 'package:tekartik_firebase_firestore_rest/src/document_reference_rest.dart';
import 'package:tekartik_firebase_firestore_rest/src/document_rest_impl.dart';
import 'package:tekartik_firebase_firestore_rest/src/firestore_exeption.dart';
import 'package:tekartik_firebase_firestore_rest/src/firestore_rest_client.dart';
import 'package:tekartik_firebase_firestore_rest/src/patch_document_rest_impl.dart';
import 'package:tekartik_firebase_firestore_rest/src/query_rest.dart';
import 'package:tekartik_firebase_firestore_rest/src/transaction_rest.dart';
import 'package:tekartik_firebase_firestore_rest/src/write_batch.dart';
import 'package:tekartik_firebase_rest/firebase_rest.dart';
import 'package:tekartik_http/http.dart';

import 'aggregate_query_rest.dart';
import 'firestore/v1.dart' as api;
import 'firestore/v1.dart';
import 'import.dart';
import 'import_firestore.dart';

/// Like the official SDKs.
const _transactionMaxAttempts = 5;

/// The delay before running a transaction again after [attempt] (1 for the
/// first one): random, so that the clients in competition do not all come back
/// at once.
Duration _transactionRetryDelay(int attempt) =>
    Duration(milliseconds: 50 + _random.nextInt(100 << attempt));

final _random = Random();

/// Field mask used when listing documents to only get their name.
const _listDocumentsNameMask = firestoreNameFieldPath;

void _log(Object? message) {
  // ignore: avoid_print
  print(message);
}

/// Rest firestore service.
abstract class FirestoreServiceRest implements FirestoreService {
  @override
  FirestoreRest firestore(FirebaseApp app);
}

/// Rest firestore interface.
abstract class FirestoreRest implements Firestore {
  /// Use the firestore emulator.
  /// Typical port is 8080
  ///
  /// When [owner] is true, requests are sent as the emulator owner (admin),
  /// bypassing the security rules. Only ever use this against an emulator,
  /// typically to setup or teardown test data.
  Future<void> useFirestoreEmulator(String host, int port, {bool? owner});
}

/// Rest null value.
const restNullValue = 'NULL_VALUE';

/// Rest request time.
const restRequestTime = 'REQUEST_TIME';

/// Log debug message.
void logDebug(Object? message) {
  // ignore: avoid_print
  print(message);
}

/// Debug flag.
bool get debugRest => debugFirestoreRest; // devWarning(true); // false

/// Exported for strict debugging
var debugFirestoreRest = false; // devWarning(true);

/// A field name that can be used as is in a rest field path.
final _restSimpleFieldNameRegExp = RegExp(r'^[a-zA-Z_][a-zA-Z_0-9]*$');

/// Escape a field name (a single segment of a field path) for a rest field
/// path: a simple name (`[a-zA-Z_][a-zA-Z_0-9]*`) is kept as is, any other
/// one is quoted with backticks, backticks and backslashes being escaped
/// with a backslash (Firestore field path syntax).
String restEscapeKey(String key) {
  if (_restSimpleFieldNameRegExp.hasMatch(key)) {
    return key;
  }
  return '`${key.replaceAll(r'\', r'\\').replaceAll('`', r'\`')}`';
}

/// Convert a field path of the firestore api (segments separated by `.`, a
/// field path enclosed in backticks being a single field name) to a rest
/// field path, see [restEscapeKey].
String? _restFieldPath(String? fieldPath) {
  if (fieldPath == null || fieldPath == firestoreNameFieldPath) {
    return fieldPath;
  }
  return getFieldParts(fieldPath).map(restEscapeKey).join('.');
}

/// Throw [e] as a [FirestoreException] (see [wrapFirestoreRestException]),
/// keeping [st].
Never _throwFirestoreRestException(Object e, StackTrace st) {
  Error.throwWithStackTrace(wrapFirestoreRestException(e), st);
}

/// Date or timestamp value.
dynamic dateOrTimestampValue(
  FirestoreDocumentContext firestore,
  String timestampValue,
) {
  var timestamp = Timestamp.tryParse(timestampValue);
  /*
  if (firestore?.impl?.firestoreSettings?.timestampsInSnapshots ?? true) {
    return timestamp;
  } else {
    return timestamp?.toDateTime();
  }
   */
  return timestamp;
}

/// Convert from rest value.
Object? fromRestValue(FirestoreDocumentContext firestore, Value restValue) {
  if (restValue.nullValue == restNullValue) {
    return null;
  } else if (restValue.stringValue != null) {
    return restValue.stringValue;
  } else if (restValue.booleanValue != null) {
    return restValue.booleanValue;
  } else if (restValue.integerValue != null) {
    return int.tryParse(restValue.integerValue!) ??
        restNonFiniteDouble(restValue.integerValue!);
  } else if (restValue.doubleValue != null) {
    return restValue.doubleValue;
  } else if (restValue.geoPointValue != null) {
    // A 0 is omitted in the answers (proto3 json).
    return GeoPoint(
      restValue.geoPointValue!.latitude ?? 0,
      restValue.geoPointValue!.longitude ?? 0,
    );
  } else if (restValue.timestampValue != null) {
    return dateOrTimestampValue(firestore, restValue.timestampValue!);
  } else if (restValue.mapValue != null) {
    return mapFromMapValue(firestore, restValue.mapValue);
  } else if (restValue.arrayValue != null) {
    return _listFromArrayValue(firestore, restValue.arrayValue);
  } else if (restValue.bytesValue != null) {
    return Blob(Uint8List.fromList(restValue.bytesValueAsBytes));
  } else if (restValue.referenceValue != null) {
    return DocumentReferenceRestImpl(
      firestore.impl,
      firestore.getDocumentPath(restValue.referenceValue)!,
    );
  } else {
    // This is null!
    if (isDebug) {
      logDebug(
        '[firestore_rest] unsupported type ${restValue.runtimeType}: $restValue ${restValue.toJson()}',
      );
      if (debugFirestoreRest) {
        throw UnsupportedError(
          '[firestore_rest] unsupported type ${restValue.runtimeType}: $restValue ${restValue.toJson()}',
        );
      }
    }
    return null;
  }
}

/// Rest value to string.
String? restValueToString(FirestoreDocumentContext firestore, Value restValue) {
  if (restValue.nullValue == restNullValue) {
    return restValue.nullValue;
  } else if (restValue.stringValue != null) {
    return restValue.stringValue;
  } else if (restValue.booleanValue != null) {
    return restValue.booleanValue.toString();
  } else if (restValue.integerValue != null) {
    return restValue.integerValue;
  } else if (restValue.doubleValue != null) {
    return restValue.doubleValue.toString();
  } else if (restValue.geoPointValue != null) {
    return 'GeoPoint(${restValue.geoPointValue!.latitude}, ${restValue.geoPointValue!.longitude})';
  } else if (restValue.timestampValue != null) {
    return restValue.timestampValue;
  } else if (restValue.mapValue != null) {
    return mapFromMapValue(firestore, restValue.mapValue)?.toString();
  } else if (restValue.arrayValue != null) {
    return _listFromArrayValue(firestore, restValue.arrayValue).toString();
  } else if (restValue.bytesValue != null) {
    return Blob(Uint8List.fromList(restValue.bytesValueAsBytes)).toString();
  } else if (restValue.referenceValue != null) {
    return DocumentReferenceRestImpl(
      firestore.impl,
      firestore.getDocumentPath(restValue.referenceValue)!,
    ).toString();
  } else {
    throw UnsupportedError('type ${restValue.runtimeType}: $restValue');
  }
}

Value _mapToRestValue(FirestoreRestImpl firestore, Map map) {
  var mapValue = MapValue()..fields = _mapToFields(firestore, map);
  return Value()..mapValue = mapValue;
}

Map<String, Value> _mapToFields(FirestoreRestImpl firestore, Map map) {
  var fields = map.map(
    (key, value) => MapEntry(key.toString(), toRestValue(firestore, value)),
  );
  return fields;
}

/// Map from map value.
Map<String, Object?>? mapFromMapValue(
  FirestoreDocumentContext firestore,
  MapValue? mapValue,
) {
  if (mapValue != null) {
    return mapFromFields(firestore, mapValue.fields) ?? <String, Object?>{};
  }
  return null;
}

/// Map from fields.
Map<String, Object?>? mapFromFields(
  FirestoreDocumentContext firestore,
  Map<String, Value>? fields,
) {
  if (fields == null) {
    return null;
  }
  var map = fields.map(
    (key, value) => MapEntry(key.toString(), fromRestValue(firestore, value)),
  );
  return map;
}

Value _listToRestValue(FirestoreRestImpl firestore, Iterable list) {
  var arrayValue = ArrayValue()..values = listToRestValues(firestore, list);
  return Value()..arrayValue = arrayValue;
}

/// List to rest values.
List<Value> listToRestValues(FirestoreRestImpl firestore, Iterable list) {
  return list
      .map((value) => toRestValue(firestore, value))
      .toList(growable: false);
}

List<Object?> _listFromArrayValue(
  FirestoreDocumentContext firestore,
  ArrayValue? arrayValue,
) {
  var list = arrayValue?.values
      ?.map((restValue) => fromRestValue(firestore, restValue))
      .toList(growable: false);
  return list ?? <Object?>[];
}

/// To rest value.
Value toRestValue(FirestoreRestImpl firestore, dynamic value) {
  Value restValue;
  if (value == null) {
    restValue = Value()..nullValue = 'NULL_VALUE';
  } else if (value is String) {
    restValue = Value()..stringValue = value;
  } else if (value is bool) {
    restValue = Value()..booleanValue = value;
  } else if (value is int) {
    restValue = Value()..integerValue = value.toString();
  } else if (value is double) {
    restValue = value.isFinite
        ? (Value()..doubleValue = value)
        : NonFiniteDoubleValue(value);
  } else if (value is GeoPoint) {
    var geoPointValue = LatLng()
      ..latitude = value.latitude.toDouble()
      ..longitude = value.longitude.toDouble();
    restValue = Value()..geoPointValue = geoPointValue;
  } else if (value is Timestamp) {
    restValue = Value()..timestampValue = value.toString();
  } else if (value is DateTime) {
    restValue = Value()
      ..timestampValue = Timestamp.fromDateTime(value).toIso8601String();
  } else if (value is Map) {
    restValue = _mapToRestValue(firestore, value);
  } else if (value is Iterable) {
    restValue = _listToRestValue(firestore, value);
  } else if (value is Blob) {
    restValue = Value()..bytesValueAsBytes = value.data;
  } else if (value is DocumentReference) {
    restValue = Value()..referenceValue = firestore.getDocumentName(value.path);
    // else  if (value is FieldValue) {
    //restValue = Value()..nullValue= 'NULL_VALUE';
  } else if (value is FieldValue) {
    // serverTimestamp and increment are written as transforms of the
    // document (see WriteDocument), they are not supported as a value (for
    // example in an array).
    throw UnsupportedError('FieldValue ${value.runtimeType}: $value');
  } else if (value is VectorValue) {
    return _listToRestValue(firestore, value.toArray());
  } else {
    throw UnsupportedError('type ${value.runtimeType}: $value');
  }
  return restValue;
}

/// Firestore rest implementation.
class FirestoreRestImpl
    with
        FirebaseAppProductMixin<Firestore>,
        FirestoreDefaultMixin,
        FirestoreMixin
    implements FirestoreRest, FirestoreDocumentContext {
  /// Service.
  @override
  final FirestoreServiceRestImpl service;

  /// App implementation.
  final FirebaseAppRest appImpl;
  api.FirestoreApi? _firestoreApi;

  http.Client? _lastApiClient;

  /// Changes this instance to point to an Auth emulator running locally.
  ///
  /// Set the [host] and [port] of the local emulator, such as "localhost"
  /// with port 9099
  ///
  /// Note: Must be called immediately, prior to accessing auth methods.
  /// Do not use with production credentials as emulator traffic is not encrypted.
  @override
  Future<void> useFirestoreEmulator(
    String host,
    int port, {
    bool? owner,
  }) async {
    _emulatorRootUrl = 'http://$host:$port/';
    _emulatorRootOwner = owner;
    // The api client is built lazily and cached, drop any existing one so the
    // owner setting is taken into account.
    _firestoreApi = null;
  }

  String? _emulatorRootUrl;

  /// Emulator root URL.
  String? get emulatorRootUrl => _emulatorRootUrl;

  bool? _emulatorRootOwner;

  /// `true` when running against the emulator as its owner (admin), see
  /// [useFirestoreEmulator].
  bool get emulatorOwner =>
      _emulatorRootUrl != null && _emulatorRootOwner == true;

  /// `true` when metadata operations (such as listing missing documents) are
  /// allowed: admin (service account) credentials or emulator owner.
  bool get hasAdminAccess =>
      appImpl.hasAdminCredentials ||
      (_emulatorRootUrl != null && _emulatorRootOwner == true);

  /// Firestore api.
  api.FirestoreApi get firestoreApi {
    var emulatorRootUrl = _emulatorRootUrl;

    if (_firestoreApi != null && _lastApiClient == appImpl.client) {
      return _firestoreApi!;
    } else {
      if (debugRest) {
        _log(
          'New api client for firestore ${emulatorRootUrl != null ? ' (emulator)' : ''}',
        );
      }
      var apiClient = appImpl.apiClient;
      _lastApiClient = apiClient;
      // For the ids in the urls.
      FirestoreRestClient newClient(http.Client client) =>
          FirestoreRestClient(client);
      if (emulatorRootUrl != null) {
        // Emulator: act as the emulator owner (admin). Metadata operations (such
        // as listCollectionIds) require admin authentication, and the emulator
        // accepts `Bearer owner` for that. We use a dedicated client rather than
        // the app client so the owner token is not overridden by a signed-in
        // user's authenticated client.
        var owner = _emulatorRootOwner == true;
        _firestoreApi = FirestoreApi(
          newClient(
            owner ? _FirestoreEmulatorClient(http.Client()) : apiClient,
          ),
          rootUrl: emulatorRootUrl,
        );
      } else {
        _firestoreApi = FirestoreApi(newClient(apiClient));
      }
    }
    return _firestoreApi!;
  }

  /// Project id.
  String? get projectId => appImpl.options.projectId;

  /// Constructor.
  FirestoreRestImpl(this.service, this.appImpl) {
    assert(projectId != null);
  }

  /// Transactions require authenticated requests.
  ///
  /// This is `true` when the app was initialized with admin credentials
  /// (service account) or when the user is signed in using the built-in
  /// (email/password, anonymous) or the google sign in provider.
  ///
  /// This is `false` when not authenticated (api key only access).
  ///
  /// Beware that this is only known once auth is ready, i.e. after the
  /// current user has been restored (`await auth.onCurrentUser.first`).
  @override
  bool get supportsTransaction {
    /// Admin (service account) credentials.
    if (appImpl.hasAdminCredentials) {
      return true;
    }
    var auth = appImpl.getProduct<FirebaseAuth>();
    if (auth is FirebaseAuthRest) {
      var currentUser = auth.currentUser;
      if (currentUser == null) {
        return false;
      }
      var providerId = auth.currentUser?.providerId;
      if (providerId == BuiltInAuthProviderRest.emailPasswordProviderId) {
        return false;
      }
      return true;
    }
    return false;
  }

  @override
  WriteBatch batch() => WriteBatchRestImpl(this);

  @override
  CollectionReference collection(String path) {
    return CollectionReferenceRestImpl(this, path);
  }

  // 'projects/${projectId}/databases/(default)/documents/$path'
  @override
  String getDocumentName(String? path) {
    var rootName = getDocumentRootName();
    return path == null ? rootName : getPathChild(rootName, path);
  }

  /// Get document root name.
  String getDocumentRootName() {
    return '${getDatabaseName()}/documents';
  }

  /// Remove the 5 segments of the document root name.
  @override
  String getDocumentPath(String? name) {
    return name!.split('/').sublist(5).join('/');
  }

  /// Get database name.
  String getDatabaseName() {
    return 'projects/$projectId/databases/(default)';
  }

  /// The name of the parent of the collection at [path]: a document or the
  /// root.
  String _getCollectionParentName(String path) =>
      getDocumentName(getParentPathOrNull(path));

  @override
  DocumentReference doc(String path) {
    return DocumentReferenceRestImpl(this, path);
  }

  /// Get a document.
  Future<DocumentSnapshot> getDocument(
    String path, {
    String? transactionId,
  }) async {
    var name = getDocumentName(path);
    try {
      // devPrint('name $name');
      if (debugRest) {
        logDebug('documentGetRequest: $name, transactionId: $transactionId');
      }
      var document = await firestoreApi.projects.databases.documents.get(
        restUrlName(name),
        transaction: transactionId,
      );
      // Debug read
      if (debugRest) {
        logDebug('documentGet: ${jsonPretty(document.toJson())}');
      }
      return DocumentSnapshotRestImpl(this, document);
    } catch (e, st) {
      if (debugRest) {
        logDebug('getDocument error: $e\n$st');
      }
      if (e is api.DetailedApiRequestError) {
        // devPrint(e.status);
        if (_isDocumentNotFound(e)) {
          return DocumentSnapshotRestImpl(this, Document()..name = name);
        }
      }
      _throwFirestoreRestException(e, st);
    }
  }

  /// Delete a document.
  Future deleteDocument(String path) async {
    if (debugRest) {
      logDebug('delete $path');
    }
    var name = getDocumentName(path);
    try {
      await firestoreApi.projects.databases.documents.delete(restUrlName(name));
    } catch (e, st) {
      if (e is api.DetailedApiRequestError) {
        // Deleting a missing document is a no-op, any other error (typically
        // a permission denied) must be reported.
        if (_isDocumentNotFound(e)) {
          return;
        }
      }
      _throwFirestoreRestException(e, st);
    }
  }

  @override
  Future<T> runTransaction<T>(
    FutureOr<T> Function(Transaction transaction) updateFunction,
  ) async {
    String? retryTransactionId;
    for (var attempt = 1; ; attempt++) {
      var transaction = TransactionRestImpl(this);
      var transactionId = transaction.transactionId = await beginTransaction(
        retryTransactionId: retryTransactionId,
      );
      try {
        var result = await updateFunction(transaction);
        await commitBatch(transaction);
        return result;
      } catch (e) {
        await _rollback(transactionId);
        // Like the official SDKs, run again when another client changed one
        // of the documents.
        if (attempt < _transactionMaxAttempts &&
            e is FirestoreExceptionRest &&
            e.code == 'aborted') {
          retryTransactionId = transactionId;
          await Future<void>.delayed(_transactionRetryDelay(attempt));
          continue;
        }
        rethrow;
      }
    }
  }

  /// Base uri.
  String get baseUri =>
      'https://firestore.googleapis.com/v1beta1/$projectId/tekartik-free-dev/databases/(default)';

  /// Get uri path.
  String getUriPath(String path) {
    return getPathChild(baseUri, path);
  }

  /// Create a document.
  Future<DocumentReference> createDocument(
    String path,
    Map<String, Object?> data,
  ) async {
    var patch = SetDocument(this, data);
    if (patch.fieldTransforms != null) {
      // The createDocument API does not support transforms
      // (FieldValue.increment): commit a write creating the document (with
      // a generated id) instead.
      var docPath = getPathChild(path, AutoIdGenerator.autoId());
      var write = _writeOperation(docPath, patch, updateMask: null)
        ..currentDocument = (Precondition()..exists = false);
      if (debugRest) {
        logDebug(
          'createDocumentRequest (commit): ${jsonPretty(write.toJson())}',
        );
      }
      await _commitTransaction(null, writes: [write]);
      return DocumentReferenceRestImpl(this, docPath);
    }
    var document = Document()..fields = _mapToFields(this, data);

    var parent = _getCollectionParentName(path);
    var collectionId = getPathId(path);
    if (debugRest) {
      logDebug(
        'createDocumentRequest: ${jsonPretty(document.toJson())}, parent: $parent, collectionId: $collectionId',
      );
    }
    try {
      document = await firestoreApi.projects.databases.documents.createDocument(
        document,
        restUrlName(parent),
        restUrlName(collectionId),
      );
    } catch (e, st) {
      // Like the other document operations, surface a FirestoreException (a
      // security rules denial is a permission-denied one).
      _throwFirestoreRestException(e, st);
    }
    if (debugRest) {
      logDebug('createDocument: ${jsonPretty(document.toJson())}');
    }
    return DocumentReferenceRestImpl(
      this,
      localPathReferencePath(document.name!),
    );
  }

  /// Write a document.
  ///
  /// Sent as a commit write, like in a batch, so that a merge only writes
  /// the given fields (an empty merge leaves the document unchanged) and so
  /// that transforms (`FieldValue.increment`) are supported.
  Future<DocumentReference> writeDocument(
    String path,
    Map<String, Object?> data, {
    required bool? merge,
    String? transactionId,
  }) async {
    var write = writeOperationSet(path, data, merge: merge);
    if (debugRest) {
      logDebug('writeDocumentRequest (commit): ${jsonPretty(write.toJson())}');
    }
    await _commitTransaction(null, writes: [write]);
    return DocumentReferenceRestImpl(this, path);
  }

  /// Build the [Write] deleting the document at [path], to send in a
  /// commit request.
  Write writeOperationDelete(String path) =>
      Write()..delete = getDocumentName(path);

  /// Build the [Write] setting the document at [path], to send in a commit
  /// request. Matches what [writeDocument] sends as a single patch request.
  Write writeOperationSet(
    String path,
    Map<String, Object?> data, {
    required bool? merge,
  }) {
    WriteDocument patch;
    if (merge ?? false) {
      patch = SetMergedDocument(this, data);
    } else {
      patch = SetDocument(this, data);
    }
    return _writeSetOperation(path, patch);
  }

  /// Build the [Write] setting the document at [path] from [patch].
  Write _writeSetOperation(String path, WriteDocument patch) {
    // A merge always has field paths (possibly none, then no field is
    // written, like the official SDKs): only the listed fields are written,
    // the others are left untouched. Without, the document is replaced.
    var fieldPaths = patch.fieldPaths;
    return _writeOperation(
      path,
      patch,
      updateMask: fieldPaths == null
          ? null
          : (DocumentMask()..fieldPaths = fieldPaths),
    );
  }

  /// Build the [Write] writing [patch] (its document, [updateMask] if any
  /// and its transforms) at [path].
  Write _writeOperation(
    String path,
    WriteDocument patch, {
    required DocumentMask? updateMask,
  }) {
    var write = Write()
      ..update = (patch.document..name = getDocumentName(path));
    if (updateMask != null) {
      write.updateMask = updateMask;
    }
    var fieldTransforms = patch.fieldTransforms;
    if (fieldTransforms != null) {
      // Applied after the update, atomically.
      write.updateTransforms = fieldTransforms;
    }
    return write;
  }

  /// Build the [Write] updating the document at [path], to send in a commit
  /// request. Matches what [updateDocument] sends as a single patch request.
  Write writeOperationUpdate(String path, Map<String, Object?> data) {
    var patch = UpdateDocument(this, data);
    return _writeUpdateOperation(path, patch);
  }

  /// Build the [Write] updating the document at [path] from [patch].
  Write _writeUpdateOperation(String path, WriteDocument patch) {
    return _writeOperation(
        path,
        patch,
        updateMask: DocumentMask()..fieldPaths = patch.fieldPaths,
      )
      // The document must exist.
      ..currentDocument = (Precondition()..exists = true);
  }

  /// Update a document.
  ///
  /// Sent as a commit write, like in a batch: the document must exist, only
  /// the given fields are written (an empty update leaves the document
  /// unchanged but still fails on a missing document).
  Future<DocumentReference> updateDocument(
    String path,
    Map<String, Object?> data,
  ) async {
    var write = writeOperationUpdate(path, data);
    if (debugRest) {
      logDebug('updateDocumentRequest (commit): ${jsonPretty(write.toJson())}');
    }
    await _commitTransaction(null, writes: [write]);
    return DocumentReferenceRestImpl(this, path);
  }

  /// Convert where info to filters, one per condition set (several
  /// conditions can be set by one `where()` call), all of them must match.
  ///
  /// [collectionPath] is the collection of the query, needed for the ids of
  /// a filter on [firestoreNameFieldPath].
  List<Filter> whereToFilters(WhereInfo whereInfo, {String? collectionPath}) {
    var isName =
        collectionPath != null && whereInfo.fieldPath == firestoreNameFieldPath;
    Value filterValue(Object value) {
      if (isName) {
        return value is Iterable
            ? (Value()
                ..arrayValue = (ArrayValue()
                  ..values = [
                    for (var item in value)
                      _nameToRestValue(collectionPath, item as Object),
                  ]))
            : _nameToRestValue(collectionPath, value);
      }
      return toRestValue(this, value);
    }

    FieldReference field() =>
        FieldReference()..fieldPath = _restFieldPath(whereInfo.fieldPath);
    var filters = <Filter>[];
    void addUnary(String op) {
      filters.add(
        Filter()
          ..unaryFilter = (UnaryFilter()
            ..field = field()
            ..op = op),
      );
    }

    // Operator
    //A field filter operator.
    //
    //Enums
    //OPERATOR_UNSPECIFIED	Unspecified. This value must not be used.
    //LESS_THAN	Less than. Requires that the field come first in orderBy.
    //LESS_THAN_OR_EQUAL	Less than or equal. Requires that the field come first in orderBy.
    //GREATER_THAN	Greater than. Requires that the field come first in orderBy.
    //GREATER_THAN_OR_EQUAL	Greater than or equal. Requires that the field come first in orderBy.
    //EQUAL	Equal.
    //ARRAY_CONTAINS	Contains. Requires that the field is an array.
    void add(String op, Object? value) {
      if (value != null) {
        filters.add(
          Filter()
            ..fieldFilter = (FieldFilter()
              ..field = field()
              ..op = op
              ..value = filterValue(value)),
        );
      }
    }

    if (whereInfo.isNull != null) {
      addUnary(whereInfo.isNull! ? 'IS_NULL' : 'IS_NOT_NULL');
    }
    add('EQUAL', whereInfo.isEqualTo);
    add('GREATER_THAN', whereInfo.isGreaterThan);
    add('GREATER_THAN_OR_EQUAL', whereInfo.isGreaterThanOrEqualTo);
    add('LESS_THAN', whereInfo.isLessThan);
    add('LESS_THAN_OR_EQUAL', whereInfo.isLessThanOrEqualTo);
    add('ARRAY_CONTAINS', whereInfo.arrayContains);
    add('ARRAY_CONTAINS_ANY', whereInfo.arrayContainsAny);
    add('IN', whereInfo.whereIn);
    add('NOT_IN', whereInfo.notIn);
    if (filters.isEmpty) {
      throw UnsupportedError('where $whereInfo');
    }
    return filters;
  }

  /// Index alias.
  String indexAlias(int index) => 'field_$index';

  /// Alias index.
  int aliasIndex(String alias) => int.parse(alias.substring('field_'.length));

  /// To aggregation.
  Aggregation toAggregation(int index, AggregateField aggregateField) {
    var alias = indexAlias(index);
    if (aggregateField is AggregateFieldCount) {
      return Aggregation(alias: alias, count: Count());
    } else if (aggregateField is AggregateFieldSum) {
      return Aggregation(
        alias: alias,
        sum: Sum()
          ..field = (FieldReference()
            ..fieldPath = _restFieldPath(aggregateField.field)),
      );
    } else if (aggregateField is AggregateFieldAverage) {
      return Aggregation(
        alias: alias,
        avg: Avg()
          ..field = (FieldReference()
            ..fieldPath = _restFieldPath(aggregateField.field)),
      );
    }
    throw ArgumentError(aggregateField);
  }

  /// To structured aggregation query.
  StructuredAggregationQuery toStructuredAggregationQuery(
    AggregateQueryRest aggregateQueryRest,
  ) {
    var queryRest = aggregateQueryRest.queryRest;
    var structuredQuery = toStructuredQuery(queryRest);
    var structuredAggregationQuery = StructuredAggregationQuery()
      ..structuredQuery = structuredQuery;
    structuredAggregationQuery.aggregations = aggregateQueryRest.fields.indexed
        .map((e) => toAggregation(e.$1, e.$2))
        .toList(growable: false);
    return structuredAggregationQuery;
  }

  /// The value of [firestoreNameFieldPath] for a document of the collection at
  /// [collectionPath]: [value] is its id, its path or its reference. The
  /// service only takes a reference.
  Value _nameToRestValue(String collectionPath, Object value) {
    var text = value is DocumentReference ? value.path : value.toString();
    var path = text.contains('/')
        ? sanitizeReferencePath(text)
        : getPathChild(collectionPath, text);
    return Value()..referenceValue = getDocumentName(path);
  }

  /// To structured query.
  StructuredQuery toStructuredQuery(QueryRestImpl queryRestImpl) {
    var queryInfo = queryRestImpl.queryInfo;
    var collectionPath = queryRestImpl.path;
    var structuredQuery = StructuredQuery();

    // Support from
    structuredQuery.from = [
      CollectionSelector()..collectionId = getPathId(collectionPath),
    ];

    // Support select
    if (queryInfo.selectKeyPaths != null) {
      structuredQuery.select = Projection()
        ..fields = queryInfo.selectKeyPaths!
            .map((key) => FieldReference()..fieldPath = _restFieldPath(key))
            .toList(growable: false);
    }
    // Support where
    var filters = queryInfo.wheres
        .expand(
          (where) => whereToFilters(where, collectionPath: collectionPath),
        )
        .toList();
    if (filters.length == 1) {
      structuredQuery.where = filters.first;
    } else if (filters.isNotEmpty) {
      structuredQuery.where = Filter()
        ..compositeFilter = (CompositeFilter()
          ..op = 'AND'
          ..filters = filters);
    }

    // Support limit and offset
    structuredQuery.limit = queryInfo.limit;
    structuredQuery.offset = queryInfo.offset;

    List<Value> toRestValues(List list) {
      var restValues = <Value>[];
      for (var i = 0; i < list.length; i++) {
        if (queryInfo.orderBys[i].fieldPath == firestoreNameFieldPath) {
          restValues.add(_nameToRestValue(collectionPath, list[i] as Object));
        } else {
          restValues.add(toRestValue(this, list[i]));
        }
      }
      return restValues;
    }

    // TODO support startAt
    if (queryInfo.startLimit != null) {
      // StartAt/StartAfter
      structuredQuery.startAt = Cursor()
        ..before = queryInfo.startLimit!.inclusive
        ..values = toRestValues(queryInfo.startLimit!.values!);
    }
    if (queryInfo.endLimit != null) {
      // StartAt/StartAfter
      structuredQuery.endAt = Cursor()
        ..before = !queryInfo.endLimit!.inclusive
        ..values = toRestValues(queryInfo.endLimit!.values!);
    }

    structuredQuery.orderBy = queryInfo.orderBys
        .map(
          (info) => Order()
            ..field = (FieldReference()
              ..fieldPath = _restFieldPath(info.fieldPath))
            ..direction = toRestDirection(info.ascending),
        )
        .toList(growable: false);

    return structuredQuery;
  }

  /// To rest direction.
  String toRestDirection(bool? ascending) {
    /// 'DIRECTION_UNSPECIFIED';
    /// 'ASCENDING' : Ascending.
    /// 'DESCENDING'
    if (ascending == true) {
      return 'ASCENDING';
    } else if (ascending == null) {
      return 'DIRECTION_UNSPECIFIED';
    } else {
      return 'DESCENDING';
    }
  }

  /// Run aggregation query.
  Future<AggregateQuerySnapshotRest> runAggregationQuery(
    AggregateQueryRest aggregateQueryRest,
  ) async {
    var queryRest = aggregateQueryRest.queryRest;
    var request = RunAggregationQueryRequest()
      ..structuredAggregationQuery = toStructuredAggregationQuery(
        aggregateQueryRest,
      );

    var parent = _getCollectionParentName(queryRest.path);
    try {
      // Debug
      // devPrint('request: ${jsonPretty(request.toJson())}');
      // devPrint('parent: $parent');
      var response = await firestoreApi.projects.databases.documents
          .runAggregationQuery(request, restUrlName(parent));

      // devPrint(jsonPretty(response.map((e) => e.toJson()).toList()));
      // Example:
      // [
      //   {
      //     "readTime": "2024-01-30T23:30:18.619327Z",
      //     "result": {
      //       "aggregateFields": {
      //         "field_0": {
      //           "integerValue": "1"
      //         },
      //         "field_1": {
      //           "doubleValue": 2.0
      //         },
      //         "field_2": {
      //           "integerValue": "2"
      //         }
      //       }
      //     }
      //   }
      // ]
      // devPrint('get ${jsonPretty(response.toJson())}');
      return AggregateQuerySnapshotRest(aggregateQueryRest, response);
    } catch (e, st) {
      _throwFirestoreRestException(e, st);
    }
  }

  /// Run query.
  Future<QuerySnapshot> runQuery(QueryRestImpl queryRestImpl) async {
    var structuredQuery = toStructuredQuery(queryRestImpl);

    var request = RunQueryRequest()..structuredQuery = structuredQuery;

    var parent = _getCollectionParentName(queryRestImpl.path);

    try {
      // Debug
      // devPrint('request: ${jsonPretty(request.toJson())}');
      // devPrint('parent: $parent');
      var response = await firestoreApi.projects.databases.documents.runQuery(
        request,
        restUrlName(parent),
      );

      // devPrint(jsonPretty(response.toJson()));
      // devPrint('get ${jsonPretty(response.toJson())}');
      return QuerySnapshotRestImpl(this, response);
    } catch (e, st) {
      // Like the document operations, surface a FirestoreException (a
      // security rules denial is a permission-denied one).
      _throwFirestoreRestException(e, st);
    }
  }

  @override
  FirestoreRestImpl get impl => this;

  /// Begin a transaction.
  ///
  /// [retryTransactionId] is the aborted transaction this one runs again.
  Future<String?> beginTransaction({
    bool? readOnly,
    String? retryTransactionId,
  }) async {
    readOnly ??= false;
    var beginTransactionRequest = BeginTransactionRequest()
      ..options = (TransactionOptions()
        ..readWrite = readOnly
            ? null
            : (ReadWrite()..retryTransaction = retryTransactionId)
        ..readOnly = readOnly ? ReadOnly() : null);
    var database = getDatabaseName();
    BeginTransactionResponse beginTransactionResponse;
    try {
      // Debug
      if (debugRest) {
        logDebug(
          'beginTransactionRequest: ${jsonPretty(beginTransactionRequest.toJson())}',
        );
      }
      beginTransactionResponse = await firestoreApi.projects.databases.documents
          .beginTransaction(beginTransactionRequest, database);

      // devPrint(jsonPretty(response.toJson()));
      if (debugRest) {
        logDebug(
          'beginTransaction ${jsonPretty(beginTransactionResponse.toJson())}',
        );
      }
      return beginTransactionResponse.transaction;
    } catch (e, st) {
      _throwFirestoreRestException(e, st);
    }
  }

  Future _rollback(String? transactionId) async {
    var database = getDatabaseName();
    try {
      var rollbackRequest = RollbackRequest()..transaction = transactionId;
      // Debug
      // devPrint('rollbackRequest: ${jsonPretty(rollbackRequest.toJson())}');

      // ignore: unused_local_variable
      var response = await firestoreApi.projects.databases.documents.rollback(
        rollbackRequest,
        database,
      );

      // devPrint('rollback ${jsonPretty(response.toJson())}');
    } catch (_) {
      // The original error is reported, not the rollback one.
    }
  }

  Future _commitTransaction(
    String? transactionId, {
    List<Write>? writes,
  }) async {
    var request = CommitRequest()
      ..transaction = transactionId
      ..writes = (writes?.isNotEmpty ?? false) ? writes : null;
    var database = getDatabaseName();
    try {
      // Debug
      if (debugRest) {
        logDebug('commitRequest: ${jsonPretty(request.toJson())}');
      }
      // devPrint('commitRequest: ${jsonPretty(request.toJson())}');

      // ignore: unused_local_variable
      var response = await firestoreApi.projects.databases.documents.commit(
        request,
        database,
      );

      // devPrint(jsonPretty(response.toJson()));
      if (debugRest) {
        logDebug('commit ${jsonPretty(response.toJson())}');
      }
    } catch (e, st) {
      // Like the document operations, surface a FirestoreException (a
      // security rules denial is a permission-denied one).
      _throwFirestoreRestException(e, st);
    }
  }

  /// Commit a batch.
  ///
  /// The operations are sent as the `writes` of the commit request, so that
  /// they are applied atomically and in order (and so that a failing write
  /// fails the whole commit). Writing them as separate document requests
  /// would neither be atomic nor ordered.
  Future commitBatch(WriteBatchRestImpl writeBatchRestImpl) async {
    var writes = <Write>[];
    for (var operation in writeBatchRestImpl.operations) {
      if (operation is WriteBatchOperationDelete) {
        writes.add(writeOperationDelete(operation.docRef!.path));
      } else if (operation is WriteBatchOperationSet) {
        final setOperation = operation;
        writes.add(
          writeOperationSet(
            setOperation.docRef!.path,
            setOperation.documentData.asMap(),
            merge: setOperation.options?.merge,
          ),
        );
      } else if (operation is WriteBatchOperationUpdate) {
        writes.add(
          writeOperationUpdate(
            operation.docRef!.path,
            operation.documentData.asMap(),
          ),
        );
      } else {
        throw UnsupportedError('operation $operation not supported');
      }
    }

    // A transaction was started (and documents possibly read) if we are
    // committing a transaction, in which case it must be committed (or rolled
    // back). A plain write batch is committed on its own.
    var transactionId = writeBatchRestImpl.transactionId;
    if (transactionId == null && writes.isEmpty) {
      return;
    }
    try {
      await _commitTransaction(transactionId, writes: writes);
    } catch (e) {
      if (transactionId != null) {
        await _rollback(transactionId);
      }
      rethrow;
    }
  }

  Future<List<CollectionReference>> _listCollections(String? path) async {
    var request = api.ListCollectionIdsRequest();
    var collections = <CollectionReference>[];
    try {
      while (true) {
        // Debug
        if (debugRest) {
          logDebug('listCollections: ${jsonPretty(request.toJson())}');
        }
        // devPrint('commitRequest: ${jsonPretty(request.toJson())}');

        var parent = path != null
            ? getDocumentName(path)
            : getDocumentRootName();
        // ignore: unused_local_variable
        var response = await firestoreApi.projects.databases.documents
            .listCollectionIds(request, restUrlName(parent));
        if (debugRest) {
          logDebug('response: ${jsonPretty(response.toJson())}');
        }
        var stepCollections = (response.collectionIds ?? <String>[])
            .map((e) => collection(getPathChild(path ?? '', e)))
            .toList();
        if (stepCollections.isEmpty) {
          break;
        }
        collections.addAll(stepCollections);
        if (response.nextPageToken == null) {
          break;
        }
        request.pageToken = response.nextPageToken;
      }
    } catch (e, st) {
      _throwFirestoreRestException(e, st);
    }
    return collections;
  }

  @override
  Future<List<CollectionReference>> listCollections() async {
    return await _listCollections(null);
  }

  /// List document collections.
  Future<List<CollectionReference>> listDocumentCollections(String path) async {
    return _listCollections(path);
  }

  /// List the documents of the collection at [path], including missing
  /// documents (without data but with sub-collections) unless
  /// [FirestoreListDocumentsOptions.showMissing] is `false`.
  ///
  /// Without page size, all the (remaining) documents are returned.
  ///
  /// Showing missing documents requires admin access (see [hasAdminAccess]).
  Future<FirestoreListDocumentsResult> listCollectionDocuments(
    String path, {
    FirestoreListDocumentsOptions? options,
  }) async {
    var parent = _getCollectionParentName(path);
    var collectionId = getPathId(path);
    var pageSize = options?.pageSize;
    var refs = <DocumentReference>[];
    var pageToken = options?.pageToken;
    do {
      if (debugRest) {
        logDebug('listDocuments: $parent $collectionId $pageToken');
      }
      var response = await firestoreApi.projects.databases.documents.list(
        restUrlName(parent),
        restUrlName(collectionId),
        showMissing: options?.showMissing ?? true,
        // Only the document names are needed, avoid reading the data
        mask_fieldPaths: [_listDocumentsNameMask],
        pageSize: pageSize,
        pageToken: pageToken,
      );
      if (debugRest) {
        logDebug('response: ${jsonPretty(response.toJson())}');
      }
      for (var document in response.documents ?? <api.Document>[]) {
        refs.add(doc(getDocumentPath(document.name)));
      }
      pageToken = response.nextPageToken;
      if (pageToken?.isEmpty ?? false) {
        pageToken = null;
      }
      // A single page when paging
    } while (pageSize == null && pageToken != null);
    return FirestoreListDocumentsResult(refs: refs, nextPageToken: pageToken);
  }

  @override
  FirebaseApp get app => appImpl;
}

/// Firestore service rest implementation.
class FirestoreServiceRestImpl
    with FirebaseProductServiceMixin<Firestore>, FirestoreServiceDefaultMixin
    implements FirestoreServiceRest {
  @override
  FirestoreRest firestore(App app) {
    return getInstance(
      app,
      () => FirestoreRestImpl(this, app as FirebaseAppRest),
    );
  }

  @override
  bool get supportsDocumentSnapshotTime => true;

  @override
  // TODO @alex implements?
  bool get supportsFieldValueArray => false;

  @override
  bool get supportsFieldValueIncrement => true;

  @override
  bool get supportsQuerySelect => true;

  @override
  bool get supportsQuerySnapshotCursor => false;

  @override
  bool get supportsTimestamps => true;

  @override
  bool get supportsTimestampsInSnapshots => true;

  @override
  bool get supportsTrackChanges => false;

  @override
  bool get supportsListCollections => true;

  /// Only with admin access, otherwise only existing documents are listed
  /// (as with `showMissing: false`).
  @override
  bool get supportsListMissingDocuments => true;

  @override
  bool get supportsAggregateQueries => true;

  @override
  bool get supportsVectorValue => false; // Not yet

  @override
  bool get supportsBlobs => true;
}

/// Http client wrapper used when talking to the Firestore emulator.
///
/// The emulator requires admin authentication for metadata operations (such
/// as `listCollectionIds`). It accepts `Bearer owner` as the admin/owner
/// credential, so we set it on every request.
class _FirestoreEmulatorClient extends http.BaseClient {
  final http.Client _inner;

  _FirestoreEmulatorClient(this._inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['Authorization'] = 'Bearer owner';
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// Join ignoring null but not both!
String pathJoin(String? path1, String? path2) {
  if (path1 == null) {
    return path2!;
  } else if (path2 == null) {
    return path1;
  } else {
    return getPathChild(path1, path2);
  }
}

/// `true` if [e] is the 404 of a missing document, not the one of an unknown
/// project or database, nor the one of something else than the service.
bool _isDocumentNotFound(api.DetailedApiRequestError e) =>
    e.status == httpStatusCodeNotFound &&
    e.jsonResponse != null &&
    !_databaseNotFoundRegExp.hasMatch(e.message ?? '');

/// `The database (default) does not exist for project...` (the message of a
/// missing document starts with `Document`).
final _databaseNotFoundRegExp = RegExp(
  r'^\W*(the |requested |resource )*(database|project)\b',
  caseSensitive: false,
);

/// Wrap exception
FirestoreExceptionRest wrapFirestoreRestException(Object e) {
  if (e is FirestoreExceptionRest) {
    return e;
  } else {
    if (e is api.DetailedApiRequestError) {
      return FirestoreExceptionRest(apiError: e);
    }
    return FirestoreExceptionRest(
      code: FirestoreErrorCode.internal,
      message: e.toString(),
      details: e,
    );
  }
}
