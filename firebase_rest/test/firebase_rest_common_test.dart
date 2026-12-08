// ignore_for_file: avoid_print

library;

import 'package:googleapis_auth/googleapis_auth.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:tekartik_firebase/firebase_admin.dart';
import 'package:tekartik_firebase_rest/firebase_rest.dart';
import 'package:test/test.dart';

Future main() async {
  test('isLocal', () {
    expect(firebaseRest.isLocal, isFalse);
  });
  test('setup', () async {
    var serviceAccountMap = {
      'type': 'service_account',
      'project_id': 'xxx',
      'private_key_id': 'yyy',
      'private_key': 'zzz',
      'client_email': 'aaa',
      'client_id': 'bbbb',
      'auth_uri': 'ccc',
      'token_uri': 'ddd',
      'auth_provider_x509_cert_url': 'eee',
      'client_x509_cert_url': 'fff',
    };
    var firebaseAdmin = firebaseRest;
    try {
      firebaseAdmin.credential.setApplicationDefault(
        FirebaseAdminCredentialRest.fromServiceAccountMap(
          serviceAccountMap,
          //    scopes: scopes
        ),
      );
      print(firebaseAdmin.credential.applicationDefault());
      await firebaseAdmin.credential.applicationDefault()?.getAccessToken();
    } catch (_) {}
  });
  group('initializeAppWithClient', () {
    late Client client;
    late Client serviceAccountClient;
    setUp(() {
      client = MockClient((_) async => Response('{}', 200));
      serviceAccountClient = MockClient((_) async => Response('{}', 200));
    });
    tearDown(() {
      firebaseRest.credential.setApplicationDefault(null);
    });

    test('the app uses the client, an admin by default', () async {
      var app = firebaseRest.initializeAppWithClient(
        client,
        projectId: 'my-project',
        options: FirebaseAppOptions(storageBucket: 'my-bucket'),
        name: 'with_client',
      );
      try {
        expect(app.options.projectId, 'my-project');
        expect(app.options.storageBucket, 'my-bucket');
        expect((app as FirebaseAppRest).client, same(client));
        expect(app.hasAdminCredentials, isTrue);
      } finally {
        await app.delete();
      }
      app = firebaseRest.initializeAppWithClient(
        client,
        projectId: 'my-project',
        name: 'with_client_not_admin',
        hasAdminCredentials: false,
      );
      try {
        expect(app.hasAdminCredentials, isFalse);
      } finally {
        await app.delete();
      }
    });

    test('a service account set before does not replace the client', () async {
      // A service account once its client is ready (initAuthClient).
      firebaseRest.credential.setApplicationDefault(
        _ServiceAccountCredential(
          FirebaseAppOptionsRest(client: serviceAccountClient)
            ..projectId = 'service-account-project',
        ),
      );

      var app = firebaseRest.initializeAppWithClient(
        client,
        projectId: 'my-project',
        name: 'with_client_after_service_account',
      );
      try {
        expect(app.options.projectId, 'my-project');
        expect((app as FirebaseAppRest).client, same(client));
      } finally {
        await app.delete();
      }

      // Options without a client still take the service account.
      app = firebaseRest.initializeApp(
        options: FirebaseAppOptions(storageBucket: 'my-bucket'),
        name: 'service_account_options',
      );
      try {
        expect(app.options.projectId, 'service-account-project');
        expect(app.options.storageBucket, 'my-bucket');
        expect((app as FirebaseAppRest).client, same(serviceAccountClient));
      } finally {
        await app.delete();
      }
    });
  });
}

/// A service account credential whose client is ready, without a key.
class _ServiceAccountCredential implements FirebaseAdminCredentialRest {
  @override
  final AppOptionsRest appOptions;

  _ServiceAccountCredential(this.appOptions);

  @override
  String get projectId => appOptions.projectId!;

  @override
  AuthClient? get authClient => null;

  @override
  Future<AuthClient> initAuthClient() => throw UnimplementedError();

  @override
  Future<FirebaseAdminAccessToken> getAccessToken() =>
      throw UnimplementedError();
}
