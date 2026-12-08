import 'package:cv/cv.dart';
import 'package:googleapis_auth/googleapis_auth.dart';
import 'package:http/http.dart';
import 'package:tekartik_firebase/firebase_admin.dart';
import 'package:tekartik_firebase/src/firebase_mixin.dart'; // ignore: implementation_imports
import 'package:tekartik_firebase_rest/firebase_rest.dart';

import 'firebase_app_rest.dart';
import 'firebase_rest_identity.dart';
import 'firebase_rest_io.dart';

/// Debug flag for firebase rest
bool debugFirebaseRest = false;

/// Compat
bool get debugRest =>
    debugFirebaseRest; // devWarning(true); // false// devWarning(true); // false
@Deprecated('Use debugFirebaseRest')
set debugRest(bool value) {
  debugFirebaseRest = value;
}

/// Default app name
String get firebaseRestDefaultAppName => firebaseAppNameDefault;

/// Rest options.
abstract class AdminAppOptionsRest implements AppOptionsRest {
  /// The http client
  @override
  Client? get client;
}

/// Rest extension.
extension FirebaseAdminRestExtension on FirebaseAdminRest {
  /// Initialize rest with a service account json map.
  Future<FirebaseApp> initializeAppWithServiceAccountMap(
    Map map, {

    /// Overriden options (storage bucket, database url, ...)
    FirebaseAppOptions? options,
    List<String>? scopes,
  }) async {
    var credentials = FirebaseAdminCredentialRest.fromServiceAccountMap(
      map,

      scopes: scopes,
    );
    credential.setApplicationDefault(credentials);

    return await initializeAppAsync(options: options);
  }

  /// Initializes an app of [projectId] whose requests go through [client] as
  /// it is: a client that authorizes them itself (the Google OAuth token of a
  /// user, `firebase login` or `gcloud auth login`), no service account.
  ///
  /// [hasAdminCredentials] (true by default) says the identity is an admin,
  /// as a user owning the project is through the Google APIs: firestore then
  /// lists the missing documents and runs transactions
  /// ([FirebaseApp.hasAdminCredentials]); false for a client that is not
  /// (an api key only). [options] gives the storage bucket and the api key,
  /// [name] the app name (the default one when null).
  ///
  /// The application default credential (a service account set before) is
  /// ignored: the app uses [client]. Delete the app to close its services;
  /// [client] stays open, its owner closes it.
  FirebaseApp initializeAppWithClient(
    Client client, {
    required String projectId,
    FirebaseAppOptions? options,
    String? name,
    bool hasAdminCredentials = true,
  }) => initializeApp(
    options: AppOptionsRestImpl(
      client: client,
      projectId: projectId,
      apiKey: options?.apiKey,
      storageBucket: options?.storageBucket,
      identityServiceAccount: hasAdminCredentials
          ? FirebaseRestIdentifyServiceAccountImpl()
          : null,
    ),
    name: name,
  );

  /// Initialize rest with a service account json string.
  Future<FirebaseApp> initializeAppWithServiceAccountString(
    String serviceAccountString, {

    /// Overriden options (storage bucket, database url, ...)
    FirebaseAppOptions? options,
    List<String>? scopes,
  }) async {
    var credentials = FirebaseAdminCredentialRest.fromServiceAccountJson(
      serviceAccountString,
      scopes: scopes,
    );
    credential.setApplicationDefault(credentials);

    return await initializeAppAsync(options: options);
  }
}

/// Compat
typedef AppOptionsRest = FirebaseAppOptionsRest;

/// The app options to use for REST app initialization.
abstract class FirebaseAppOptionsRest extends AppOptions {
  /// The identity service account if any
  FirebaseRestIdentifyServiceAccount? get identityServiceAccount;

  /// The http client
  @Deprecated('Use client in auth')
  Client? get client;

  /// Create a new options object.
  factory FirebaseAppOptionsRest({
    @Deprecated('Use client') AuthClient? authClient,
    Client? client,
    FirebaseRestIdentifyServiceAccount? identifyServiceAccount,
    String? apiKey,
    String? storageBucket,
  }) => AppOptionsRestImpl(
    // ignore: deprecated_member_use_from_same_package
    authClient: authClient,
    client: client,
    apiKey: apiKey,
    storageBucket: storageBucket,
    identityServiceAccount: identifyServiceAccount,
  );

  /// Create a copy with modified values.
  FirebaseAppOptionsRest copyWith({String? apiKey, String? storageBucket});
}

/// firebase rest instance.
var firebaseRest = FirebaseRestImpl();

// const String googleApisAuthDatastoreScope =
//    'https://www.googleapis.com/auth/datastore';
/// Auth scope
const String googleApisAuthCloudPlatformScope =
    'https://www.googleapis.com/auth/cloud-platform';

/// Firebase rest implementation.
class AppOptionsRestImpl extends FirebaseAppOptions implements AppOptionsRest {
  @override
  final FirebaseRestIdentifyServiceAccount? identityServiceAccount;
  @Deprecated('Use client')
  /// Compat
  AuthClient? get authClient =>
      (client is AuthClient) ? (client as AuthClient?) : null;
  @override
  final Client? client;

  /// authClient will be deprecated.
  AppOptionsRestImpl({
    @Deprecated('Use client') AuthClient? authClient,
    Client? client,
    super.projectId,
    super.apiKey,
    super.storageBucket,
    this.identityServiceAccount,
  }) : client = client ?? authClient {
    if (client != null) {
      assert(authClient == null);
    }
    // assert(this.client != null);
  }

  @override
  AppOptionsRestImpl copyWith({String? apiKey, String? storageBucket}) {
    return AppOptionsRestImpl(
      client: client,
      projectId: projectId,
      apiKey: apiKey ?? this.apiKey,
      storageBucket: storageBucket ?? this.storageBucket,

      identityServiceAccount: identityServiceAccount,
    );
  }
}

/// Rest implementation.
class FirebaseRestImpl
    with FirebaseWithAppsMixin, FirebaseMixin
    implements FirebaseAdminRest {
  @override
  App initializeApp({AppOptions? options, String? name}) {
    name ??= firebaseRestDefaultAppName;

    checkAppNameUninitialized(name);
    AppRestImpl app;
    var credentialsRest = credential
        .applicationDefault()
        ?.anyAs<FirebaseAdminCredentialRest?>();
    var restOptions = credentialsRest?.appOptions;
    if (options == null) {
      if (restOptions == null) {
        throw StateError(
          'No app options specified and no application default credential set. '
          'Either pass options, or register a credential first using '
          'credential.setApplicationDefault(...), '
          'initializeAppWithServiceAccountMap(...) or '
          'initializeAppWithServiceAccountString(...).',
        );
      }
      app = AppRestImpl(name: name, firebaseRest: this, options: restOptions);
    } else {
      // Options carrying their own client (initializeAppWithClient) are used
      // as they are: the application default credential (a service account
      // set before) does not replace their client.
      var ownClient = options is AppOptionsRestImpl && options.client != null;
      if (restOptions != null && !ownClient) {
        options = restOptions.copyWith(
          apiKey: options.apiKey,
          storageBucket: options.storageBucket,
        );
      }
      app = AppRestImpl(name: name, firebaseRest: this, options: options);
    }

    return addApp(app);
  }

  @override
  Future<App> initializeAppAsync({AppOptions? options, String? name}) async {
    var credentials = credential.applicationDefault();
    if (credentials is FirebaseAdminCredentialRestImpl) {
      await credentials.initAuthClient();
    }
    // old
    // initialize client
    //        await credential.applicationDefault()?.getAccessToken();
    var app = initializeApp(options: options, name: name);
    return app;
  }

  FirebaseAdminCredentialServiceRest? _credentialServiceRest;

  @override
  FirebaseAdminCredentialService get credential =>
      _credentialServiceRest ??= FirebaseAdminCredentialServiceRest(this);

  @override
  String toString() {
    return 'FirebaseRest($_credentialServiceRest)';
  }
}

FirebaseRestImpl? _impl;

/// Firebase rest instance.
FirebaseRestImpl get impl => _impl ??= FirebaseRestImpl();

/// Rest implementation.
class FirebaseAdminAccessTokenRest implements FirebaseAdminAccessToken {
  @override
  final String data;

  /// Rest implementation.
  FirebaseAdminAccessTokenRest({required this.data});

  @override
  int get expiresIn => 0;
}

/// Rest implementation.
class FirebaseAdminCredentialServiceRest
    implements FirebaseAdminCredentialService {
  /// Firebase rest implementation
  final FirebaseRestImpl firebaseRest;

  /// Rest implementation.
  FirebaseAdminCredentialServiceRest(this.firebaseRest);

  FirebaseAdminCredentialRest? _applicationDefault;

  @override
  FirebaseAdminCredential? applicationDefault() => _applicationDefault;

  // Must be called on setup
  @override
  void setApplicationDefault(FirebaseAdminCredential? credential) {
    _applicationDefault = credential as FirebaseAdminCredentialRest?;
  }

  @override
  String toString() =>
      'FirebaseAdminCredentialServiceRest($_applicationDefault)';
}

/// Compat
typedef FirebaseAdminCredentialRest = FirebaseAdminCredentialsRest;

/// Rest credentials implementation
abstract class FirebaseAdminCredentialsRest implements FirebaseAdminCredential {
  /// Initialize the auth client (service account only)
  Future<AuthClient> initAuthClient();

  /// Get the project Id (if available)
  String get projectId;

  /// App options
  AppOptionsRest? get appOptions;

  /// Auth client
  AuthClient? get authClient;

  /// from service account json string
  factory FirebaseAdminCredentialsRest.fromServiceAccountJson(
    String serviceAccountJson, {
    List<String>? scopes,
  }) {
    return firebaseAdminCredentialsFromServiceAccountJson(
      serviceAccountJson,
      scopes: scopes,
    );
  }

  /// from service account map
  factory FirebaseAdminCredentialsRest.fromServiceAccountMap(
    Map serviceAccountMap, {
    List<String>? scopes,
  }) {
    return firebaseAdminCredentialsFromServiceAccountMap(
      serviceAccountMap,
      scopes: scopes,
    );
  }
}
