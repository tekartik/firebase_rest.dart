import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tekartik_firebase_local/firebase_local.dart';
import 'package:tekartik_firebase_storage_rest/storage_firebase_rest.dart';
import 'package:tekartik_firebase_storage_rest/storage_rest.dart'
    show FirebaseStorageRest;
import 'package:test/test.dart';

/// One answer of the mock server: a status and a body.
typedef _Answer = ({int status, Object body});

void main() {
  group('storage_firebase_rest', () {
    late List<http.Request> requests;
    late List<_Answer> answers;
    String? token;
    late FirebaseStorage storage;

    setUp(() {
      requests = [];
      answers = [];
      token = 'token1';
      var client = MockClient((request) async {
        requests.add(request);
        var answer = answers.isEmpty
            ? (status: 200, body: <String, Object?>{})
            : answers.removeAt(0);
        var body = answer.body;
        if (body is Uint8List) {
          return http.Response.bytes(body, answer.status);
        }
        return http.Response(
          body is String ? body : jsonEncode(body),
          answer.status,
        );
      });
      var app = FirebaseLocal().initializeApp(
        options: AppOptions(projectId: 'p', storageBucket: 'b'),
        name: 'storage_firebase_rest_${DateTime.now().microsecondsSinceEpoch}',
      );
      storage = firebaseStorageServiceFirebaseRest(
        idToken: () async => token,
        client: client,
      ).storage(app);
    });

    test('upload', () async {
      var bytes = Uint8List.fromList([1, 2, 3]);
      await storage
          .bucket('b')
          .file('app/a/user_prv/u/job/j/source.mp3')
          .upload(
            bytes,
            options: StorageUploadFileOptions(contentType: 'audio/mpeg'),
          );
      expect(requests.single.method, 'POST');
      expect(
        requests.single.url.toString(),
        'https://firebasestorage.googleapis.com/v0/b/b/o'
        '?name=app%2Fa%2Fuser_prv%2Fu%2Fjob%2Fj%2Fsource.mp3'
        '&uploadType=media',
      );
      expect(requests.single.headers['authorization'], 'Firebase token1');
      expect(requests.single.headers['content-type'], 'audio/mpeg');
      expect(requests.single.bodyBytes, bytes);
      expect(
        requests.single.url.queryParameters.containsKey('predefinedAcl'),
        isFalse,
      );
    });

    test('upload with metadata, then a patch', () async {
      await storage
          .bucket()
          .file('dir/a.txt')
          .upload(
            Uint8List.fromList(utf8.encode('hi')),
            options: StorageUploadFileOptions(
              contentType: 'text/plain',
              cacheControl: 'no-cache',
              contentDisposition: 'attachment',
              metadata: {'k': 'v'},
            ),
          );
      expect(requests.map((r) => r.method), ['POST', 'PATCH']);
      var patch = requests[1];
      expect(
        patch.url.toString(),
        'https://firebasestorage.googleapis.com/v0/b/b/o/dir%2Fa.txt',
      );
      expect(patch.headers['authorization'], 'Firebase token1');
      expect(patch.headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(patch.body), {
        'cacheControl': 'no-cache',
        'contentDisposition': 'attachment',
        'metadata': {'k': 'v'},
      });
    });

    test('upload content type from the file name', () async {
      await storage.bucket().file('dir/a.mp3').writeAsBytes(Uint8List(1));
      expect(requests.single.headers['content-type'], 'audio/mpeg');
    });

    test('odd names encoded once', () async {
      var name = "dir/L'air du vent (été).mp3";
      var file = storage.bucket().file(name);
      answers.add((status: 200, body: Uint8List.fromList([4])));
      await file.readAsBytes();
      expect(
        requests.single.url.toString(),
        'https://firebasestorage.googleapis.com/v0/b/b/o/'
        "dir%2FL'air%20du%20vent%20(%C3%A9t%C3%A9).mp3?alt=media",
      );
      requests.clear();
      await file.upload(Uint8List(1));
      expect(requests.single.url.queryParameters['name'], name);
      expect(requests.single.url.toString(), isNot(contains('%25')));
    });

    test('read, metadata, exists, delete, list', () async {
      var file = storage.bucket().file('dir/a.mp3');

      answers.add((status: 200, body: Uint8List.fromList([7, 8])));
      expect(await file.readAsBytes(), [7, 8]);
      expect(requests.single.method, 'GET');
      expect(requests.single.url.queryParameters, {'alt': 'media'});

      requests.clear();
      answers.add((
        status: 200,
        body: {
          'name': 'dir/a.mp3',
          'bucket': 'b',
          'size': '12',
          'contentType': 'audio/mpeg',
          'md5Hash': 'aGFzaA==',
          'updated': '2026-12-02T10:00:00.000Z',
          'cacheControl': 'no-cache',
        },
      ));
      var metadata = await file.getMetadata();
      expect(requests.single.method, 'GET');
      expect(requests.single.url.queryParameters, isEmpty);
      expect(metadata.size, 12);
      expect(metadata.contentType, 'audio/mpeg');
      expect(metadata.md5Hash, 'aGFzaA==');
      expect(metadata.dateUpdated, DateTime.utc(2026, 12, 2, 10));
      expect(metadata.cacheControl, 'no-cache');

      answers.add((status: 200, body: {'name': 'dir/a.mp3', 'size': '1'}));
      expect(await file.exists(), isTrue);
      answers.add((status: 404, body: {'error': 'not found'}));
      expect(await file.exists(), isFalse);

      requests.clear();
      await file.delete();
      expect(requests.single.method, 'DELETE');
      expect(
        requests.single.url.toString(),
        'https://firebasestorage.googleapis.com/v0/b/b/o/dir%2Fa.mp3',
      );

      requests.clear();
      answers.add((
        status: 200,
        body: {
          'prefixes': <String>[],
          'items': [
            {'name': 'dir/a.mp3', 'bucket': 'b'},
            {'name': 'dir/sub/b.mp3', 'bucket': 'b'},
          ],
          'nextPageToken': 'next',
        },
      ));
      answers.add((
        status: 200,
        body: {
          'items': [
            {'name': 'dir/c.mp3', 'bucket': 'b'},
          ],
        },
      ));
      var response = await storage.bucket().getFiles(
        GetFilesOptions(prefix: 'dir/'),
      );
      expect(response.files.map((file) => file.name), [
        'dir/a.mp3',
        'dir/sub/b.mp3',
        'dir/c.mp3',
      ]);
      expect(response.files.first.bucket.name, 'b');
      expect(response.nextQuery, isNull);
      expect(requests.map((r) => r.url.queryParameters), [
        {'prefix': 'dir/'},
        {'prefix': 'dir/', 'pageToken': 'next'},
      ]);

      requests.clear();
      answers.add((
        status: 200,
        body: {
          'items': [
            {'name': 'dir/a.mp3', 'bucket': 'b'},
          ],
          'nextPageToken': 'next',
        },
      ));
      response = await storage.bucket().getFiles(
        GetFilesOptions(prefix: 'dir/', maxResults: 1, autoPaginate: false),
      );
      expect(requests.single.url.queryParameters, {
        'prefix': 'dir/',
        'maxResults': '1',
      });
      expect(response.files, hasLength(1));
      expect(response.nextQuery?.pageToken, 'next');
    });

    test('read not found', () async {
      answers.add((status: 404, body: {'error': 'not found'}));
      await expectLater(
        storage.bucket().file('none').readAsBytes(),
        throwsA(predicate((e) => e.toString().contains('notFound'))),
      );
    });

    test('no token, no header', () async {
      token = null;
      answers.add((status: 200, body: Uint8List(0)));
      await storage.bucket().file('a').readAsBytes();
      expect(requests.single.headers.containsKey('authorization'), isFalse);
    });

    test('403 is a permission error', () async {
      answers.add((status: 403, body: {'error': 'denied'}));
      await expectLater(
        storage.bucket().file('a').upload(Uint8List(1)),
        throwsA(
          predicate((e) => e.toString().toLowerCase().contains('permission')),
        ),
      );
    });

    test('bucket, ref', () async {
      expect(storage.bucket().name, 'b');
      expect(await storage.bucket().exists(), isTrue);
      expect(
        () => storage.ref('a').getDownloadUrl(),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('emulator', () async {
      expect(storage, isA<FirebaseStorageRest>());
      await (storage as FirebaseStorageFirebaseRest).useStorageEmulator(
        'localhost',
        9199,
      );
      answers.add((status: 200, body: Uint8List(0)));
      await storage.bucket().file('a b').readAsBytes();
      expect(
        requests.single.url.toString(),
        'http://localhost:9199/v0/b/b/o/a%20b?alt=media',
      );
    });
  });
}
