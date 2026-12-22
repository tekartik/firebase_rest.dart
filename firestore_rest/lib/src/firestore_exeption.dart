import 'package:tekartik_firebase_firestore/firestore.dart';
import 'package:tekartik_firebase_firestore_rest/src/firestore/v1.dart' as api;
import 'package:tekartik_http/http.dart';

/// Rest exception
class FirestoreExceptionRest implements FirestoreException {
  /// Error code
  @override
  late final String code;

  /// Message
  @override
  late final String message;

  /// Details
  @override
  late final Object? details;

  /// Api error
  api.DetailedApiRequestError? apiError;

  /// Constructor
  FirestoreExceptionRest({
    String? code,
    String? message,
    Object? details,
    this.apiError,
  }) {
    if (apiError != null) {
      var foundCode = _codeFromError(apiError!);
      this.code = code ?? foundCode ?? FirestoreErrorCode.unknown;
      message ??= apiError?.message ?? 'Unknown error';

      if (foundCode == null) {
        message = '$message (${apiError?.status})';
      }
      this.details = details ?? apiError?.errors;
    } else {
      this.code = code ?? FirestoreErrorCode.unknown;
      message = message ?? 'Unknown error';
      this.details = details;
    }
    this.message = message;
  }
  @override
  String toString() {
    return 'FirestoreExeptionRest{code: $code, message: $message, details: $details, apiError: $apiError}';
  }
}

/// The code of [error]: from the status the service gives (`ABORTED`), else
/// from the http status.
String? _codeFromError(api.DetailedApiRequestError error) {
  var body = error.jsonResponse?['error'];
  var status = body is Map ? body['status'] : null;
  if (status is String) {
    var code = status.toLowerCase().replaceAll('_', '-');
    if (_codes.contains(code)) {
      return code;
    }
  }
  return _map[error.status];
}

/// The codes of the official SDKs.
const _codes = {
  'aborted',
  'already-exists',
  'cancelled',
  'data-loss',
  'deadline-exceeded',
  'failed-precondition',
  FirestoreErrorCode.internal,
  'invalid-argument',
  FirestoreErrorCode.notFound,
  'out-of-range',
  FirestoreErrorCode.permissionDenied,
  'resource-exhausted',
  FirestoreErrorCode.unauthenticated,
  'unavailable',
  'unimplemented',
};

const _map = {
  httpStatusCodeBadRequest: 'invalid-argument',
  httpStatusCodeNotFound: FirestoreErrorCode.notFound,
  httpStatusCodeUnauthorized: FirestoreErrorCode.unauthenticated,
  httpStatusCodeForbidden: FirestoreErrorCode.permissionDenied,
  409: 'aborted',
  429: 'resource-exhausted',
  httpStatusCodeInternalServerError: FirestoreErrorCode.internal,
  501: 'unimplemented',
  httpStatusCodeServiceUnavailable: 'unavailable',
  504: 'deadline-exceeded',
};
