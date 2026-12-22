// Offline tests against a fake service (a mock http client), reading the
// requests like the real one.
import 'dart:convert';

import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:tekartik_firebase_firestore_rest/firestore_rest.dart';
import 'package:tekartik_firebase_firestore_rest/src/firestore_rest_impl.dart';
import 'package:tekartik_firebase_rest/firebase_rest.dart';
import 'package:test/test.dart';

const _root = 'projects/p/databases/(default)/documents';
const _time = '2024-01-02T03:04:05.000006Z';

/// An error answer.
class _Error implements Exception {
  final int code;
  final String status;
  final String message;

  _Error(this.code, this.status, this.message);
}

/// A minimal Firestore service: the documents by full name.
class _FakeService {
  /// Encoded documents.
  final documents = <String, Map<String, Object?>>{};

  /// Method and url path of the requests, as sent.
  final requests = <String>[];

  /// The body of the last request.
  Object? lastBody;

  /// The errors to answer to the next commits.
  final commitErrors = <_Error>[];

  Future<Response> handle(Request request) async {
    requests.add('${request.method} ${request.url.path}');
    var body = lastBody = request.body.isEmpty
        ? null
        : jsonDecode(request.body) as Map;
    // A query or a fragment is not part of the name.
    expect(request.url.hasFragment, isFalse);
    // An unencoded `:` starts the custom method.
    var parts = request.url.path.substring('/v1/'.length).split(':');
    expect(parts.length, lessThan(3));
    var path = parts.first.split('/').map(Uri.decodeComponent).join('/');
    var method = parts.length == 1 ? '' : parts.last;
    int status;
    Object? result;
    try {
      status = 200;
      result = _handle('${request.method} $method'.trim(), path, body);
    } on _Error catch (e) {
      status = e.code;
      result = {
        'error': {'code': e.code, 'message': e.message, 'status': e.status},
      };
    }
    return Response.bytes(
      utf8.encode(jsonEncode(result)),
      status,
      headers: {'content-type': 'application/json; charset=UTF-8'},
    );
  }

  Object? _handle(String method, String name, Map? body) {
    switch (method) {
      case 'GET':
        // A document or a collection.
        if (name.substring(_root.length + 1).split('/').length.isOdd) {
          return {'documents': _collectionDocuments(name)};
        }
        return documents[name] ??
            (throw _Error(404, 'NOT_FOUND', 'Document "$name" not found.'));
      case 'DELETE':
        documents.remove(name);
        return <String, Object?>{};
      case 'POST':
        // Create document.
        return _put('$name/new', body!['fields']);
      case 'POST beginTransaction':
        return {
          'transaction': base64.encode(utf8.encode('t${requests.length}')),
        };
      case 'POST rollback':
        return <String, Object?>{};
      case 'POST commit':
        if (commitErrors.isNotEmpty) {
          throw commitErrors.removeAt(0);
        }
        for (var write in (body!['writes'] as List? ?? const [])) {
          var delete = (write as Map)['delete'];
          if (delete != null) {
            documents.remove(delete);
          } else {
            var document = (write['update'] as Map).cast<String, Object?>();
            _put(document['name'] as String, document['fields']);
          }
        }
        return <String, Object?>{'writeResults': <Object?>[]};
      case 'POST runQuery':
        return [
          for (var document in _queryDocuments(name, body!['structuredQuery']))
            {'document': document, 'readTime': _time},
        ];
      case 'POST runAggregationQuery':
        var query = (body!['structuredAggregationQuery'] as Map);
        return [
          {
            'result': {
              'aggregateFields': {
                'field_0': {
                  'integerValue':
                      '${_queryDocuments(name, query['structuredQuery']).length}',
                },
              },
            },
          },
        ];
      case 'POST listCollectionIds':
        return {
          'collectionIds': {
            for (var key in documents.keys)
              if (key.startsWith('$name/'))
                key.substring(name.length + 1).split('/').first,
          }.toList(),
        };
    }
    throw _Error(404, 'NOT_FOUND', 'Unknown method $method');
  }

  Map<String, Object?> _put(String name, Object? fields) =>
      documents[name] = <String, Object?>{
        'name': name,
        'fields': ?fields,
        'createTime': _time,
        'updateTime': _time,
      };

  List<Object?> _queryDocuments(String parent, Object? query) {
    var from = (query as Map)['from'] as List;
    return _collectionDocuments(
      '$parent/${(from.single as Map)['collectionId']}',
    );
  }

  List<Object?> _collectionDocuments(String name) => [
    for (var entry in documents.entries)
      if (entry.key.startsWith('$name/') &&
          !entry.key.substring(name.length + 1).contains('/'))
        entry.value,
  ];
}

void main() {
  var appIndex = 0;
  late _FakeService service;
  late FirestoreRestImpl firestore;

  setUp(() {
    service = _FakeService();
    var app = firebaseRest.initializeApp(
      options: AppOptionsRest(client: MockClient(service.handle))
        ..projectId = 'p',
      name: 'fake_server_${++appIndex}',
    );
    firestore = firestoreServiceRest.firestore(app) as FirestoreRestImpl;
  });

  /// The names of the documents, without the root.
  Set<String> documentPaths() => {
    for (var name in service.documents.keys) name.substring(_root.length + 1),
  };

  group('any text as an id', () {
    // `users/a` is what is left of `users/a#b` or `users/a?b` in a url.
    for (var id in [
      'a:b',
      'a#b',
      'a?b',
      'a%b',
      'a%23b',
      'a%25',
      'a b',
      'a+b',
      'a&b=c;d',
      'é:1',
      'https:',
      'a:runQuery',
      'a@b.c',
      '...',
    ]) {
      test(id, () async {
        await firestore.doc('users/a').set({'id': 'a'});
        var ref = firestore.collection('users').doc(id);
        expect(ref.path, 'users/$id');
        expect((await ref.get()).exists, isFalse);

        // Deleting it when missing does not delete another one.
        await ref.delete();
        expect(documentPaths(), {'users/a'});

        await ref.set({'id': id});
        expect(documentPaths(), {'users/a', 'users/$id'});
        var snapshot = await ref.get();
        expect(snapshot.data, {'id': id});
        expect(snapshot.ref.path, 'users/$id');
        expect(snapshot.ref.id, id);

        // The one of a query.
        var docs = (await firestore.collection('users').get()).docs;
        var doc = docs.firstWhere((doc) => doc.data['id'] == id);
        expect(doc.ref.path, 'users/$id');

        // Below it, the id being the one of a collection too.
        var collection = doc.ref.collection(id);
        expect(collection.path, 'users/$id/$id');
        await collection.doc(id).set({'sub': 1});
        var added = await collection.add({'sub': 2});
        expect(added.path, 'users/$id/$id/new');
        expect((await collection.doc(id).get()).data, {'sub': 1});
        expect((await collection.get()).ids, [id, 'new']);
        expect((await collection.count()), 2);
        expect(
          (await collection.listDocuments(
            options: const FirestoreListDocumentsOptions(showMissing: false),
          )).refs.map((ref) => ref.path),
          ['users/$id/$id/$id', 'users/$id/$id/new'],
        );
        expect((await ref.listCollections()).map((ref) => ref.path), [
          'users/$id/$id',
        ]);

        await collection.doc(id).delete();
        await added.delete();
        await ref.delete();
        expect(documentPaths(), {'users/a'});
      });
    }

    test('simple id sent as is', () async {
      await firestore.doc('users/a-B_1.2~').get();
      expect(service.requests, ['GET /v1/$_root/users/a-B_1.2~']);
    });

    test('dots', () async {
      // Refused by the service, `users/a/../b` is `users/b` in a url.
      await firestore.doc('users/b').set({'id': 'b'});
      service.requests.clear();
      for (var path in ['users/a/../b', 'users/..', 'users/.', 'x/a/./b']) {
        for (var action in <Future<Object?> Function()>[
          () => firestore.doc(path).get(),
          () async => await firestore.doc(path).delete(),
        ]) {
          await expectLater(
            action(),
            throwsA(
              isA<FirestoreException>().having(
                (e) => e.code,
                'code',
                'invalid-argument',
              ),
            ),
            reason: path,
          );
        }
      }
      expect(service.requests, isEmpty);
    });
  });

  test('leading slash', () async {
    var ref = firestore.doc('/users/a');
    expect(ref.path, 'users/a');
    expect(firestore.collection('/users/').path, 'users');
    await ref.set({'v': 1});
    expect(documentPaths(), {'users/a'});
    expect((await ref.get()).exists, isTrue);
    await ref.delete();
    expect(documentPaths(), isEmpty);
  });

  test('document id filter and cursor', () async {
    var collection = firestore.collection('users');
    var ref = collection.doc('a:b');
    Object? reference(String id) => {'referenceValue': '$_root/users/$id'};
    Object? sentFilterValue() {
      var query = (service.lastBody as Map)['structuredQuery'] as Map;
      return ((query['where'] as Map)['fieldFilter'] as Map)['value'];
    }

    for (var value in ['a:b', 'users/a:b', ref]) {
      await collection.where(firestoreNameFieldPath, isEqualTo: value).get();
      expect(sentFilterValue(), reference('a:b'), reason: '$value');
    }
    await collection.where(firestoreNameFieldPath, whereIn: ['1', '2']).get();
    expect(sentFilterValue(), {
      'arrayValue': {
        'values': [reference('1'), reference('2')],
      },
    });
    await collection
        .orderBy(firestoreNameFieldPath)
        .startAfter(values: ['a:b'])
        .get();
    var query = (service.lastBody as Map)['structuredQuery'] as Map;
    expect((query['startAt'] as Map)['values'], [reference('a:b')]);
  });

  group('values', () {
    test('GeoPoint with an omitted 0', () async {
      service._put('$_root/t/a', {
        'both': {'geoPointValue': <String, Object?>{}},
        'longitude': {
          'geoPointValue': {'longitude': 1.5},
        },
      });
      expect((await firestore.doc('t/a').get()).data, {
        'both': const GeoPoint(0, 0),
        'longitude': const GeoPoint(0, 1.5),
      });
    });

    test('NaN and infinities', () async {
      var values = [double.nan, double.infinity, double.negativeInfinity, 1.5];
      // A text is kept.
      var data = {'values': values, 'text': 'NaN', 'doubleValue': 'Infinity'};
      await firestore.doc('t/a').set(data);
      expect(
        (((service.documents['$_root/t/a']!['fields'] as Map)['values']
                as Map)['arrayValue']
            as Map)['values'],
        [
          {'doubleValue': 'NaN'},
          {'doubleValue': 'Infinity'},
          {'doubleValue': '-Infinity'},
          {'doubleValue': 1.5},
        ],
      );
      void check(Map<String, Object?> read) {
        expect(read, {
          'values': [isNaN, ...values.skip(1)],
          'text': 'NaN',
          'doubleValue': 'Infinity',
        });
      }

      check((await firestore.doc('t/a').get()).data);
      check((await firestore.collection('t').get()).docs.single.data);
    });
  });

  test('times of a missing document', () async {
    var snapshot = await firestore.doc('t/a').get();
    expect(snapshot.exists, isFalse);
    expect(snapshot.createTime, isNull);
    expect(snapshot.updateTime, isNull);
  });

  test('FieldValue.delete without merge', () async {
    var ref = firestore.doc('t/a');
    await ref.set({'a': 1});
    for (var action in <Future<Object?> Function()>[
      () async => await ref.set({'a': FieldValue.delete}),
      () async => await ref.set({
        'a': {'b': FieldValue.delete},
      }),
      () async => await ref.update({
        'a': {'b': FieldValue.delete},
      }),
      () => ref.parent.add({'a': FieldValue.delete}),
    ]) {
      await expectLater(action(), throwsArgumentError);
    }
    expect((await ref.get()).data, {'a': 1});
    // Allowed.
    await ref.set({
      'a': {'b': FieldValue.delete},
    }, SetOptions(merge: true));
    await ref.update({'a': FieldValue.delete, 'b.c': FieldValue.delete});
  });

  group('errors', () {
    FirestoreRestImpl failing(int code, Map<String, Object?>? error) =>
        firestoreServiceRest.firestore(
              firebaseRest.initializeApp(
                options: AppOptionsRest(
                  client: MockClient(
                    (request) async => Response(
                      error == null
                          ? 'Not found'
                          : jsonEncode({'error': error}),
                      code,
                      headers: {
                        if (error != null) 'content-type': 'application/json',
                      },
                    ),
                  ),
                )..projectId = 'p',
                name: 'fake_server_${++appIndex}',
              ),
            )
            as FirestoreRestImpl;
    Matcher throwsCode(String code) =>
        throwsA(isA<FirestoreException>().having((e) => e.code, 'code', code));

    test('unknown database', () async {
      for (var firestore in [
        failing(404, {
          'code': 404,
          'message':
              'The database (default) does not exist for project p Please '
              'visit the console to add a Cloud Firestore database.',
          'status': 'NOT_FOUND',
        }),
        // Not the service.
        failing(404, null),
      ]) {
        var ref = firestore.doc('project/database');
        await expectLater(ref.get(), throwsCode('not-found'));
        await expectLater(ref.delete(), throwsCode('not-found'));
      }
    });

    test('missing document', () async {
      // Whatever its path.
      for (var path in ['project/database', 'a/the project does not exist']) {
        var ref = failing(404, {
          'code': 404,
          'message': 'Document "$_root/$path" not found.',
          'status': 'NOT_FOUND',
        }).doc(path);
        expect((await ref.get()).exists, isFalse);
        await ref.delete();
      }
    });

    test('codes', () async {
      Future<void> check(int status, String? text, String code) => expectLater(
        failing(status, {
          'code': status,
          'message': 'failed',
          'status': ?text,
        }).collection('t').get(),
        throwsCode(code),
      );
      await check(400, 'INVALID_ARGUMENT', 'invalid-argument');
      await check(400, 'FAILED_PRECONDITION', 'failed-precondition');
      await check(400, null, 'invalid-argument');
      await check(409, 'ABORTED', 'aborted');
      await check(409, 'ALREADY_EXISTS', 'already-exists');
      await check(429, 'RESOURCE_EXHAUSTED', 'resource-exhausted');
      await check(503, 'UNAVAILABLE', 'unavailable');
      await check(503, null, 'unavailable');
      await check(418, null, FirestoreErrorCode.unknown);
    });
  });

  group('transaction', () {
    test('run again when aborted', () async {
      var ref = firestore.doc('t/a');
      await ref.set({'v': 1});
      service.commitErrors.add(_Error(409, 'ABORTED', 'Contention'));
      var runs = 0;
      var result = await firestore.runTransaction((transaction) async {
        var value = (await transaction.get(ref)).data['v'] as int;
        if (++runs == 1) {
          // Written by another client.
          service._put('$_root/t/a', {
            'v': {'integerValue': '10'},
          });
        }
        transaction.set(ref, {'v': value + 1});
        return value + 1;
      });
      expect(runs, 2);
      // From the value read by the second run, only its writes being sent.
      expect(result, 11);
      expect((await ref.get()).data, {'v': 11});
      expect(
        service.requests.where((request) => request.endsWith(':commit')),
        hasLength(3),
      );
    });

    test('a read after a write is refused', () async {
      var ref = firestore.doc('t/a');
      await ref.set({'v': 1});
      await expectLater(
        firestore.runTransaction((transaction) async {
          transaction.set(ref, {'v': 2});
          await transaction.get(ref);
        }),
        throwsA(
          isA<FirestoreException>().having(
            (e) => e.code,
            'code',
            FirestoreErrorCode.failedPrecondition,
          ),
        ),
      );
      expect((await ref.get()).data, {'v': 1});
    });

    test('other errors and limit', () async {
      var ref = firestore.doc('t/a');
      Future<int> run() async {
        var runs = 0;
        await expectLater(
          firestore.runTransaction((transaction) async {
            runs++;
            transaction.set(ref, {'v': 1});
          }),
          throwsA(isA<FirestoreException>()),
        );
        return runs;
      }

      service.commitErrors.add(_Error(403, 'PERMISSION_DENIED', 'Denied'));
      expect(await run(), 1);
      service.commitErrors.addAll([
        for (var i = 0; i < 10; i++) _Error(409, 'ABORTED', 'Contention'),
      ]);
      expect(await run(), 5);
      // Not for the errors of the update function.
      var runs = 0;
      await expectLater(
        firestore.runTransaction((transaction) async {
          runs++;
          throw StateError('no');
        }),
        throwsStateError,
      );
      expect(runs, 1);
    });
  });
}
