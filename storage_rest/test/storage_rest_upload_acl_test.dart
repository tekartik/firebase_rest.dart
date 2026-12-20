import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_storage_rest/storage_rest.dart';
import 'package:test/test.dart';

/// A fake storage json api (no network) answering an upload, [requests]
/// getting each request url.
MockClient _fakeUploadApi(List<Uri> requests) {
  return MockClient((request) async {
    requests.add(request.url);
    return http.Response(
      jsonEncode({'name': 'a.txt', 'bucket': 'b', 'size': '2'}),
      200,
      headers: {'content-type': 'application/json'},
    );
  });
}

void main() {
  group('upload acl', () {
    Future<Uri> upload(
      FirebaseStorageRest Function(http.Client) storage,
    ) async {
      var requests = <Uri>[];
      await storage(
        _fakeUploadApi(requests),
      ).bucket('b').file('a.txt').upload(Uint8List.fromList([1, 2]));
      return requests.single;
    }

    test('world readable by default', () async {
      var uri = await upload(
        (client) => FirebaseStorageRest.fromAuthClient(authClient: client),
      );
      expect(uri.queryParameters['predefinedAcl'], 'publicRead');
    });

    test('none: the default acl of the bucket', () async {
      var uri = await upload(
        (client) => FirebaseStorageRest.fromAuthClient(
          authClient: client,
          predefinedAcl: null,
        ),
      );
      expect(uri.queryParameters.containsKey('predefinedAcl'), isFalse);
      expect(uri.queryParameters['name'], 'a.txt');
    });
  });
}
