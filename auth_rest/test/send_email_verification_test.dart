@TestOn('vm')
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_auth_rest/auth_rest.dart';
import 'package:tekartik_firebase_rest/firebase_rest.dart';
import 'package:test/test.dart';

/// A fake identity toolkit (no network): password sign in and the oob
/// codes, each request recorded in [requests].
MockClient _fakeIdentityToolkit(List<http.Request> requests) {
  http.Response json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
  return MockClient((request) async {
    requests.add(request);
    var path = request.url.path;
    if (path.endsWith('/verifyPassword')) {
      return json({
        'localId': 'uid1',
        'email': 'user@example.com',
        'idToken': 'id_token1',
        'refreshToken': 'refresh_token1',
        'expiresIn': '3600',
      });
    }
    if (path.endsWith('accounts:sendOobCode')) {
      return json({'email': 'user@example.com'});
    }
    return http.Response('unexpected $path', 404);
  });
}

void main() {
  var options = FirebaseAppOptions(
    projectId: 'send_email_verification_test',
    apiKey: 'fake_api_key',
  );

  test('sendEmailVerification', () async {
    var requests = <http.Request>[];
    var authService = FirebaseAuthServiceRest(
      persistence: FirebaseRestAuthPersistenceMemory(),
    );
    await http.runWithClient(() async {
      var app = firebaseRest.initializeApp(
        options: options,
        name: 'send_email_verification',
      );
      try {
        var auth = authService.auth(app);
        await expectLater(
          auth.sendEmailVerification(),
          throwsA(isA<StateError>()),
        );
        await auth.signInWithEmailAndPassword(
          email: 'user@example.com',
          password: 'password1',
        );
        requests.clear();
        await auth.sendEmailVerification();
        var request = requests.single;
        expect(request.method, 'POST');
        expect(request.url.path, endsWith('/v1/accounts:sendOobCode'));
        expect(request.url.queryParameters['key'], 'fake_api_key');
        expect(jsonDecode(request.body), {
          'requestType': 'VERIFY_EMAIL',
          'idToken': 'id_token1',
        });
      } finally {
        await app.delete();
      }
    }, () => _fakeIdentityToolkit(requests));
  });
}
