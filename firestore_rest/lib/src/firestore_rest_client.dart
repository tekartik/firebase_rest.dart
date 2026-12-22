import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:tekartik_firebase_firestore_rest/src/firestore/v1.dart' as api;
import 'package:tekartik_firebase_firestore_rest/src/firestore_exeption.dart';

/// Encodes a resource [name] (or a single collection id), to give to the
/// googleapis firestore methods that write it in the url of the request, each
/// segment on its own: an id is any text (`a#b`, `a?b`, `a:b`, `100%`).
///
/// googleapis encodes the whole name again (`Uri.encodeFull`, that keeps `#`,
/// `?` and `:` as is, so that `users/a#b` alone would be read as `users/a`)
/// which only adds a `25` after each `%`: [FirestoreRestClient] removes it.
///
/// Throws for an id that the service refuses and that the url would lose
/// (empty, `.` or `..`), another document would be reached.
String restUrlName(String name) =>
    name.split('/').map(_restUrlSegment).join('/');

String _restUrlSegment(String segment) {
  if (segment.isEmpty || segment == '.' || segment == '..') {
    throw FirestoreExceptionRest(
      code: 'invalid-argument',
      message: 'Invalid document or collection id "$segment"',
    );
  }
  return Uri.encodeComponent(segment);
}

/// A double value in a json answer that json has no number for: `NaN`,
/// `Infinity`, `-Infinity` are sent as a string.
final _nonFiniteDoubleRegExp = RegExp(r'"doubleValue"\s*:\s*"');

/// Http client of the firestore api, fixing what googleapis does not handle:
/// the names in the urls (see [restUrlName]) and the doubles json has no
/// number for (see [restNonFiniteDouble]).
class FirestoreRestClient extends http.BaseClient {
  final http.Client _inner;

  /// Client sending its requests with an inner client.
  FirestoreRestClient(this._inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    var path = request.url.path;
    if (path.contains('%25')) {
      request = _UrlRequest(
        request,
        request.url.replace(path: path.replaceAll('%25', '%')),
      );
    }
    var response = await _inner.send(request);
    if (!(response.headers['content-type']?.contains('json') ?? false)) {
      return response;
    }
    var bytes = await response.stream.toBytes();
    var text = utf8.decode(bytes, allowMalformed: true);
    if (_nonFiniteDoubleRegExp.hasMatch(text)) {
      bytes = utf8.encode(
        jsonEncode(jsonDecode(text, reviver: _nonFiniteDoubleReviver)),
      );
    }
    return http.StreamedResponse(
      http.ByteStream.fromBytes(bytes),
      response.statusCode,
      contentLength: bytes.length,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}

/// `{"doubleValue": "NaN"}` as `{"integerValue": "NaN"}`: googleapis reads a
/// double as a number only and an integer as a text, see
/// [restNonFiniteDouble].
Object? _nonFiniteDoubleReviver(Object? key, Object? value) {
  if (value is Map && value['doubleValue'] is String) {
    return {'integerValue': value['doubleValue']};
  }
  return value;
}

/// The value of an integer text that is not one, a `NaN` or an infinity (see
/// [FirestoreRestClient]).
double? restNonFiniteDouble(String integerValue) =>
    double.tryParse(integerValue);

/// A double value that json has no number for (`NaN`, `Infinity`,
/// `-Infinity`), sent as a string.
class NonFiniteDoubleValue extends api.Value {
  /// Value of [value].
  NonFiniteDoubleValue(double value) : super(doubleValue: value);

  @override
  Map<String, dynamic> toJson() => {'doubleValue': doubleValue.toString()};
}

/// [_source] sent to another [url].
class _UrlRequest extends http.BaseRequest {
  final http.BaseRequest _source;

  _UrlRequest(this._source, Uri url) : super(_source.method, url) {
    headers.addAll(_source.headers);
    contentLength = _source.contentLength;
    followRedirects = _source.followRedirects;
    maxRedirects = _source.maxRedirects;
    persistentConnection = _source.persistentConnection;
  }

  @override
  http.ByteStream finalize() {
    super.finalize();
    return _source.finalize();
  }
}
