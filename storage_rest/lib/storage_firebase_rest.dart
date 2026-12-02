/// Firebase Storage over its v0 REST endpoint, signed in as a user (the
/// user's ID token in each request, the security rules apply), for the
/// platforms without a Firebase Storage SDK (desktop, the Dart VM):
/// [firebaseStorageServiceFirebaseRest] then `storage(app)`.
///
/// The admin access (a service account, no rules) is in `storage_rest.dart`.
library;

export 'package:tekartik_firebase_storage/storage.dart';

export 'src/storage_firebase_rest_impl.dart'
    show
        FirebaseStorageServiceFirebaseRest,
        firebaseStorageServiceFirebaseRest,
        FirebaseStorageFirebaseRest,
        firebaseStorageFirebaseRestRootUrl;
