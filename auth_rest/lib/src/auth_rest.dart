import 'package:googleapis_auth/googleapis_auth.dart';
import 'package:http/http.dart';
import 'package:tekartik_common_utils/common_utils_import.dart';
import 'package:tekartik_common_utils/stream/stream_join.dart';
import 'package:tekartik_firebase_auth/auth.dart';
import 'package:tekartik_firebase_auth/src/auth_mixin.dart'; // ignore: implementation_imports
import 'package:tekartik_firebase_auth_rest/src/identitytoolkit/v3.dart'
    hide UserInfo;
import 'package:tekartik_firebase_auth_rest/src/identitytoolkit/v3.dart' as api;
import 'package:tekartik_firebase_rest/firebase_rest.dart';

import 'auth_rest_built_in_provider.dart';
import 'auth_rest_provider.dart';
import 'auth_rest_token.dart';
import 'auth_service_rest.dart';
import 'google_auth_rest.dart';
import 'import.dart';

/// Prints the raw identity toolkit requests and responses (the password
/// hashes and salts of [FirebaseAuth.listUsers] included): local debugging
/// only.
var debugFirebaseAuthRest = false; // devWarning(true);
// var debugFirebaseAuthRest = devWarning(true);

void _log(Object? message) {
  // ignore: avoid_print
  print(message);
}

/// Local provider id
const localProviderId = '_local';

/*
class AuthLocalSignInOptions implements AuthSignInOptions {
  final UserRecordRest _userRecordLocal;

  AuthLocalSignInOptions(this._userRecordLocal);
}

 */

/// List users result implementation
class ListUsersResultRest implements ListUsersResult {
  @override
  final String pageToken;

  @override
  final List<UserRecord> users;

  /// Create list users result
  ListUsersResultRest({required this.pageToken, required this.users});
}

/// Sign in result implementation
class AuthSignInResultImpl implements AuthSignInResult {
  @override
  final UserCredential credential;

  /// Create auth sign in result
  AuthSignInResultImpl(this.credential);

  @override
  bool get hasInfo => true;
}

/// Rest provider id
const restProviderId = '_rest';

/// Auth credential rest implementation
abstract class AuthCredentialRest implements AuthCredential {}

/// Auth credential rest implementation
class AuthCredentialRestImpl implements AuthCredentialRest {
  @override
  final String providerId;

  /// Create auth credential
  AuthCredentialRestImpl({this.providerId = restProviderId});

  @override
  String toString() => 'AuthCredentialRest($providerId)';
}

/// compat
typedef UserRecordRest = FirebaseUserRecordRest;

/// User record rest implementation
abstract class FirebaseUserRecordRest implements UserRecord {}

/// User record REST implementation
class UserRecordRestImpl
    with FirebaseUserRecordDefaultMixin
    implements FirebaseUserRecordRest {
  /// Auth
  final FirebaseAuthRestImpl auth;

  /// Create user record
  UserRecordRestImpl({
    required this.auth,
    required this.disabled,
    required this.emailVerified,
    required this.isAnonymous,
  });

  @override
  Object? customClaims;

  @override
  final bool disabled;

  @override
  String? displayName;

  @override
  String? email;

  @override
  final bool emailVerified;

  @override
  final bool isAnonymous;

  @override
  UserMetadata? metadata;

  @override
  String? get passwordHash => null;

  @override
  String? get passwordSalt => null;

  @override
  String? phoneNumber;

  @override
  String? photoURL;

  @override
  List<UserInfo>? get providerData => null;

  @override
  String? tokensValidAfterTime;

  @override
  late String uid;

  /// Convert to user info
  UserInfo toUserInfo() {
    return UserInfoRest(uid: uid, provider: null)
      ..email = email
      ..displayName = displayName;
  }

  /// Convert to user
  User toUser() {
    return FirebaseUserRestImpl(
        auth: auth,
        uid: uid,
        emailVerified: emailVerified,
        provider: null,
        client: null,
        isAnonymous: false,
      )
      ..email = email
      ..displayName = displayName;
  }

  @override
  String toString() {
    return 'email: $email ($emailVerified) $displayName, $uid';
  }
}

/// User metadata rest implementation
class UserMetadataRest implements UserMetadata {
  @override
  final String creationTime;

  @override
  final String lastSignInTime;

  @override
  final String? lastRefreshTime;

  /// Create user metadata, the times as iso8601 utc strings, empty
  /// ([lastSignInTime]) or null ([lastRefreshTime]) when unknown.
  UserMetadataRest({
    required this.creationTime,
    required this.lastSignInTime,
    this.lastRefreshTime,
  });

  @override
  String toString() =>
      'created $creationTime, signed in $lastSignInTime'
      '${lastRefreshTime != null ? ', refreshed $lastRefreshTime' : ''}';
}

/// User info rest implementation
class UserInfoRest
    with FirebaseUserMixin
    implements UserInfo, UserInfoWithIdToken {
  /// Access credentials
  AccessCredentials? accessCredentials; // For current user only
  /// Provider
  final AuthProviderRest? provider;
  @override
  String? displayName;

  @override
  String? email;

  /// Create user info
  UserInfoRest({required this.uid, this.provider, this.email});

  @override
  String? get phoneNumber => null;

  @override
  String? get photoURL => null;

  @override
  String get providerId => provider?.providerId ?? localProviderId;

  @override
  final String uid;

  @override
  String toString() => '$uid $email $displayName';

  @override
  Future<String> getIdToken({bool? forceRefresh}) async {
    if (provider != null) {
      return provider!.getIdToken(forceRefresh: forceRefresh);
    }
    throw UnsupportedError('message');
  }
}

/// User credential rest implementation
abstract class UserCredentialRest implements UserCredential {
  /// The id token
  String get idToken;

  /// The tokens (refresh token, expiration) when the id token can be renewed,
  /// null otherwise.
  RestAuthTokens? get tokens;

  /// Create user credential.
  ///
  /// [refreshToken] and [expiresAt] let the id token be renewed (see
  /// [RestAuthTokens]).
  factory UserCredentialRest({
    required AuthCredential credential,
    required FirebaseUser user,
    required String idToken,
    String? refreshToken,
    DateTime? expiresAt,
  }) {
    return _UserCredentialRestLive(
      credential: credential,
      user: user,
      tokens: RestAuthTokens(
        idToken: idToken,
        refreshToken: refreshToken,
        expiresAt: expiresAt,
      ),
    );
  }
}

class _UserCredentialRestLive implements UserCredentialRest {
  @override
  final AuthCredential credential;

  @override
  final User user;

  @override
  final RestAuthTokens tokens;

  @override
  String get idToken => tokens.idToken;

  _UserCredentialRestLive({
    required this.credential,
    required this.user,
    required this.tokens,
  });
}

/// Compat
typedef UserRest = FirebaseUserRest;

/// Top level class
abstract class FirebaseUserRest implements User {}

/// User rest implementation
class FirebaseUserRestImpl extends UserInfoRest implements FirebaseUserRest {
  /// Auth
  final FirebaseAuthRest auth;
  @override
  /// Whether the email is verified
  final bool emailVerified;

  /// The client
  final Client? client;

  @override
  final bool isAnonymous;

  /// Create firebase user
  FirebaseUserRestImpl({
    required this.auth,
    required this.emailVerified,
    this.client,
    super.email,
    required this.isAnonymous,
    required super.uid,
    required super.provider,
  });

  @override
  String toString() {
    return '${super.toString()}, emailVerified: $emailVerified${isAnonymous ? ', anonymous' : ''}';
  }

  @override
  Future<void> delete() async {
    await auth.impl.builtInProvider.delete();
  }

  /// Links an email and password or an identity provider credential, see
  /// [BuiltInAuthProviderRest.linkWithCredential].
  @override
  Future<UserCredential> linkWithCredential(AuthCredential credential) =>
      auth.impl.builtInProvider.linkWithCredential(this, credential);
}

/// Compat
typedef AuthRest = FirebaseAuthRest;

/// Custom auth rest
abstract class FirebaseAuthRest implements FirebaseAuth {
  /// Custom AuthRest
  factory FirebaseAuthRest({
    required FirebaseAuthServiceRest authService,
    required FirebaseAppRest appRest,
    String? rootUrl,
    String? servicePathBase,
  }) {
    return FirebaseAuthRestImpl(
      authService,
      appRest,
      rootUrl: rootUrl,
      servicePathBase: servicePathBase,
    );
  }

  /// Changes this instance to point to an Auth emulator running locally.
  ///
  /// Set the [host] and [port] of the local emulator, such as "localhost"
  /// with port 9099
  ///
  /// Note: Must be called immediately, prior to accessing auth methods.
  /// Do not use with production credentials as emulator traffic is not encrypted.
  Future<void> useAuthEmulator(String host, int port);
}

/// Rest specific helper for adding a provider.
extension FirebaseAuthRestExt on FirebaseAuth {
  /// Add a provider
  void addProvider(AuthProviderRest authProviderRest) =>
      impl.addProviderImpl(authProviderRest);

  /// Get the list of providers
  List<AuthProviderRest> get providers => impl.providers;

  /// Sign in (up on first use) with the [idToken] and/or [accessToken] an
  /// identity provider gave, see [BuiltInAuthProviderRest.signInWithIdp].
  Future<UserCredential> signInWithIdp({
    String providerId = googleIdpProviderId,
    String? idToken,
    String? accessToken,
  }) => impl.builtInProvider.signInWithIdp(
    providerId: providerId,
    idToken: idToken,
    accessToken: accessToken,
  );
}

/// Private extension
extension FirebaseAuthRestPrvExt on FirebaseAuth {
  /// Service rest
  FirebaseAuthServiceRest get serviceRest => service as FirebaseAuthServiceRest;

  /// Impl access
  FirebaseAuthRestImpl get impl => this as FirebaseAuthRestImpl;
}

/// Common management
mixin FirebaseAuthRestMixin implements FirebaseAuthRest {
  /// Add a provider
  void addProviderImpl(AuthProviderRest authProviderRest) {
    impl.providers.add(authProviderRest);
  }
}

class _ProviderUser {
  final AuthProviderRest provider;
  final UserRest? user;
  @override
  String toString() =>
      'ProviderUser(provider: ${provider.providerId}, user: $user)';

  _ProviderUser(this.provider, this.user);
}

/// Auth rest implementation
class FirebaseAuthRestImpl
    with FirebaseAppProductMixin<FirebaseAuth>, AuthMixin, FirebaseAuthRestMixin
    implements FirebaseAuthRest {
  /// Service
  final FirebaseAuthServiceRest serviceRest;

  /// Providers
  late final providers = () {
    var providers = serviceRest.prv.providersCallback();
    for (var provider in providers) {
      provider.mixin.init(this);
    }
    return providers;
  }();

  /// Built-in provider
  late final builtInProvider = providers
      .whereType<BuiltInAuthProviderRest>()
      .first;

  StreamSubscription? _providerCurrentUserChangesSubscription;
  final _authReadyCompleter = Completer<bool>();

  /// Auth ready future to use before signIn,out,currentUser...
  late final authReady = () {
    _trackCurrentUserChanges();
    return _authReadyCompleter.future;
  }();

  void _trackCurrentUserChanges() {
    _providerCurrentUserChangesSubscription ??= () {
      var providers = this.providers.toList();
      var streams = providers.map((p) => p.onCurrentUser).toList();
      _providerCurrentUserChangesSubscription = streamJoinAll(streams).listen((
        users,
      ) {
        try {
          var index = users.indexWhere((user) => user != null);
          if (index >= 0) {
            var provider = providers[index];
            var user = users[index]!;
            _setCurrentProviderUser(_ProviderUser(provider, user));
            return;
          }

          /// Take first non null user
          _setCurrentProviderUser(null);
        } finally {
          _authReadyCompleter.safeComplete(true);
        }
      });
    }();
  }

  _ProviderUser? _currentProviderUser;
  final _providerUserController = StreamController<_ProviderUser?>.broadcast(
    sync: true,
  );

  /// Sign in result
  @Deprecated('do no use')
  AuthSignInResultRest? signInResultRest;

  /// App rest
  final FirebaseAppRest appRest;

  IdentityToolkitApi? _identityToolkitApi;

  /// Root url
  String? rootUrl;

  /// Use emulator
  bool useEmulator = false;

  /// Service path base
  String? servicePathBase;

  @override
  User? get currentUser => _currentProviderUser?.user;

  /// Changes this instance to point to an Auth emulator running locally.
  ///
  /// Set the [host] and [port] of the local emulator, such as "localhost"
  /// with port 9099
  ///
  /// Note: Must be called immediately, prior to accessing auth methods.
  /// Do not use with production credentials as emulator traffic is not encrypted.
  @override
  Future<void> useAuthEmulator(String host, int port) async {
    useEmulator = true;
    rootUrl = 'http://$host:$port/';
    servicePathBase = null;
  }

  /// Identity toolkit api compat
  @Deprecated('Use identityToolkitApi instead')
  IdentityToolkitApi get identitytoolkitApi => identityToolkitApi;

  /// Identity toolkit api
  IdentityToolkitApi get identityToolkitApi =>
      _identityToolkitApi ??= _newIdentityToolkitApi(_identityToolkitClient);

  /// The client of the identity toolkit api, chosen on its first use like
  /// [identityToolkitApi].
  late final Client _identityToolkitClient =
      (rootUrl != null || servicePathBase != null)
      ? appRest.client!
      : appRest.apiClient;

  IdentityToolkitApi _newIdentityToolkitApi(Client client) {
    if (rootUrl != null || servicePathBase != null) {
      var defaultRootUrl = 'https://www.googleapis.com/';

      var defaultServicePath = 'identitytoolkit/v3/relyingparty/';
      return IdentityToolkitApi(
        client,
        servicePath: servicePathBase == null
            ? defaultServicePath
            : '$servicePathBase/$defaultServicePath',
        rootUrl: rootUrl ?? defaultRootUrl,
      );
    } else {
      return IdentityToolkitApi(client);
    }
  }

  /// Runs [call] on the identity toolkit api, also returning the
  /// `lastRefreshAt` of the users of the response by uid, a field the typed
  /// v3 api drops.
  Future<(T, Map<String, String>)> _identityToolkitUsersCall<T>(
    Future<T> Function(IdentityToolkitApi api) call,
  ) async {
    var client = _UsersLastRefreshAtClient(_identityToolkitClient);
    var result = await call(_newIdentityToolkitApi(client));
    return (result, client.usersLastRefreshAt);
  }

  void _setCurrentProviderUser(_ProviderUser? providerUser) {
    _currentProviderUser = providerUser;
    _providerUserController.sink.add(providerUser);

    // The requests of the app go as the signed in user, as the app did
    // before otherwise.
    var client = _appClient;
    if (providerUser != null && providerUser.user != null) {
      client = providerUser.provider.currentAuthClient;
    }
    // ignore: invalid_use_of_protected_member
    appRest.client = client;
  }

  /// The client of the app when this auth was created: a service account
  /// client for an app initialized with admin credentials, null for an api
  /// key app. The app client again when no user is signed in.
  final Client? _appClient;

  /// Create auth rest
  FirebaseAuthRestImpl(
    this.serviceRest,
    this.appRest, {
    this.rootUrl,
    this.servicePathBase,
  }) : _appClient = appRest.client;

  @override
  void dispose() {
    _providerCurrentUserChangesSubscription?.cancel();
    _providerUserController.close();
    _currentProviderUser = null;
    super.dispose();
  }

  //String get localPath => _appLocal?.localPath;

  // Take first provider
  @override
  Stream<User?> get onCurrentUser async* {
    await authReady;
    yield _currentProviderUser?.user;

    await for (var providerUser in _providerUserController.stream) {
      yield providerUser?.user;
    }
  }

  /// Lists the users with the admin api of the identity toolkit
  /// (`downloadAccount`), which needs admin credentials: an app initialized
  /// with a service account, see [FirebaseAuthServiceRest.new] `isAdmin`.
  @override
  Future<ListUsersResult> listUsers({
    int? maxResults,
    String? pageToken,
  }) async {
    var request = IdentitytoolkitRelyingpartyDownloadAccountRequest()
      ..targetProjectId = app.projectId
      ..maxResults = maxResults
      ..nextPageToken = pageToken;
    if (debugFirebaseAuthRest) {
      _log('downloadAccountRequest: ${jsonPretty(request.toJson())}');
    }
    var (result, lastRefreshAts) = await _identityToolkitUsersCall(
      (api) => api.relyingparty.downloadAccount(request),
    );
    if (debugFirebaseAuthRest) {
      _log('downloadAccount: ${jsonPretty(result.toJson())}');
    }
    var nextPageToken = result.nextPageToken;
    return ListUsersResult(
      pageToken: (nextPageToken?.isEmpty ?? true) ? null : nextPageToken,
      users: [
        for (var restUserInfo in result.users ?? <api.UserInfo>[])
          toUserRecord(
            this,
            restUserInfo,
            lastRefreshAt: lastRefreshAts[restUserInfo.localId],
          ),
      ],
    );
  }

  @override
  Future<UserRecord?> getUser(String uid) async {
    var request = IdentitytoolkitRelyingpartyGetAccountInfoRequest()
      ..localId = [uid];
    if (debugFirebaseAuthRest) {
      _log('getAccountInfoRequest: ${jsonPretty(request.toJson())}');
    }
    var (result, lastRefreshAts) = await _identityToolkitUsersCall(
      (api) => api.relyingparty.getAccountInfo(request),
    );
    if (debugFirebaseAuthRest) {
      _log('getAccountInfo: ${jsonPretty(result.toJson())}');
    }
    if (result.users?.isNotEmpty ?? false) {
      var restUserInfo = result.users!.first;
      return toUserRecord(
        this,
        restUserInfo,
        lastRefreshAt: lastRefreshAts[restUserInfo.localId],
      );
    }
    return null;
  }

  @override
  Future<List<UserRecord>> getUsers(List<String> uids) async {
    var request = IdentitytoolkitRelyingpartyGetAccountInfoRequest()
      ..localId = uids;
    if (debugFirebaseAuthRest) {
      _log('getAccountInfoRequest: ${jsonPretty(request.toJson())}');
    }
    var (result, lastRefreshAts) = await _identityToolkitUsersCall(
      (api) => api.relyingparty.getAccountInfo(request),
    );
    if (debugFirebaseAuthRest) {
      _log('getAccountInfo: ${jsonPretty(result.toJson())}');
    }
    var users = (result.users ?? <api.UserInfo>[]);
    return users
        .map(
          (restUserInfo) => toUserRecord(
            this,
            restUserInfo,
            lastRefreshAt: lastRefreshAts[restUserInfo.localId],
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<UserCredential> createUserWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    await authReady;
    return builtInProvider.createUserWithEmailAndPassword(
      email: email,
      password: password,
    );
  }

  /// Looks the user up with the admin api of the identity toolkit, which
  /// needs admin credentials, see [listUsers].
  @override
  Future<UserRecord?> getUserByEmail(String email) async {
    var request = IdentitytoolkitRelyingpartyGetAccountInfoRequest()
      ..email = [email];
    if (debugFirebaseAuthRest) {
      _log('getAccountInfoRequest: ${jsonPretty(request.toJson())}');
    }
    var (result, lastRefreshAts) = await _identityToolkitUsersCall(
      (api) => api.relyingparty.getAccountInfo(request),
    );
    if (debugFirebaseAuthRest) {
      _log('getAccountInfo: ${jsonPretty(result.toJson())}');
    }
    var users = result.users;
    if (users != null && users.isNotEmpty) {
      var restUserInfo = users.first;
      return toUserRecord(
        this,
        restUserInfo,
        lastRefreshAt: lastRefreshAts[restUserInfo.localId],
      );
    }
    return null;
  }

  @override
  Future<AuthSignInResult> signIn(
    AuthProvider authProvider, {
    AuthSignInOptions? options,
  }) async {
    if (authProvider is AuthProviderRest) {
      /// Needed, initialize providers!
      // ignore: unnecessary_statements
      providers;
      var result = await authProvider.signIn();
      if (result is AuthSignInResultRest) {
        /*
        var credential = result.credential;
        var client = result.client;
        // Set in global too.
        // ignore: deprecated_member_use
        appRest.client = client;
        // ignore: deprecated_member_use
        signInResultRest = result;*/
      }
      return result;
    } else {
      throw UnsupportedError('signIn');
    }
  }

  @override
  Future signOut() async {
    await authReady;
    await _currentProviderUser?.provider.mixin.signOut();
    // ignore: invalid_use_of_protected_member
    appRest.client = _appClient;
  }

  @override
  String toString() => appRest.name;

  @override
  Future<DecodedIdToken> verifyIdToken(
    String idToken, {
    bool? checkRevoked,
  }) async {
    throw UnsupportedError('verifyIdToken');
  }

  @override
  Future<User> reloadCurrentUser() async {
    await authReady;
    var currentUser = this.currentUser! as FirebaseUserRest;
    if (currentUser.providerId == builtInProvider.providerId) {
      return builtInProvider.reloadCurrentUser();
    } else {
      throw UnsupportedError('reloadCurrentUser');
    }
  }

  @override
  Future<UserCredential> signInAnonymously() async {
    await authReady;
    return builtInProvider.signInAnonymously();
  }

  @override
  Future<UserCredential> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    await authReady;
    return builtInProvider.signInWithEmailAndPassword(
      email: email,
      password: password,
    );
  }

  @override
  Future<void> sendPasswordResetEmail({required String email}) async {
    await authReady;
    return builtInProvider.sendPasswordResetEmail(email: email);
  }

  /// Sends a verification email to the [currentUser] (signed in with the
  /// built-in provider: email and password).
  ///
  /// Throws a [StateError] when nobody is signed in.
  @override
  Future<void> sendEmailVerification() async {
    await authReady;
    var currentUser = this.currentUser as FirebaseUserRest?;
    if (currentUser == null) {
      throw StateError('sendEmailVerification: no signed in user');
    }
    if (currentUser.providerId == builtInProvider.providerId) {
      return builtInProvider.sendEmailVerification();
    }
    throw UnsupportedError(
      'sendEmailVerification: provider ${currentUser.providerId}',
    );
  }

  @override
  FirebaseApp get app => appRest;

  @override
  FirebaseAuthService get service => serviceRest;
}

/// Decoded ID token local implementation
class DecodedIdTokenLocal implements DecodedIdToken {
  @override
  final String uid;

  @override
  final String? signInProvider;

  /// Create decoded id token local
  DecodedIdTokenLocal({required this.uid, this.signInProvider});
}

//FirebaseAuthServiceRest get authService => authServiceLocal;

/// Rest account api
class AuthAccountApi {
  /// The api key
  final String apiKey;

  /// The client
  var client = Client();

  /// Create auth account api
  AuthAccountApi({required this.apiKey});

  //  Future signInWithIdp() {}
  /// Dispose
  void dispose() {
    client.close();
  }
}

/// Client reading, in the json responses of the identity toolkit, the
/// `lastRefreshAt` of the users by uid (`localId`): the typed v3 api drops
/// this field the backend sends.
class _UsersLastRefreshAtClient extends BaseClient {
  final Client _inner;

  /// The `lastRefreshAt` of the users of the responses, by uid.
  final usersLastRefreshAt = <String, String>{};

  _UsersLastRefreshAtClient(this._inner);

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    var response = await _inner.send(request);
    var bytes = await response.stream.toBytes();
    _readUsersLastRefreshAt(bytes);
    return StreamedResponse(
      Stream.value(bytes),
      response.statusCode,
      contentLength: bytes.length,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  void _readUsersLastRefreshAt(List<int> bytes) {
    Object? users;
    try {
      var json = jsonDecode(utf8.decode(bytes));
      users = json is Map ? json['users'] : null;
    } on FormatException catch (_) {
      // Not a json response.
      return;
    }
    if (users is List) {
      for (var user in users) {
        if (user is Map) {
          var localId = user['localId'];
          var lastRefreshAt = user['lastRefreshAt'];
          if (localId is String && lastRefreshAt is String) {
            usersLastRefreshAt[localId] = lastRefreshAt;
          }
        }
      }
    }
  }

  /// The inner client is shared, it is not closed.
  @override
  void close() {}
}

/// An iso8601 utc string from a count of [unit]s since epoch as the identity
/// toolkit gives it, null when there is none.
String? _utcStringFromEpoch(String? count, {required Duration unit}) {
  var value = int.tryParse(count ?? '');
  if (value == null) {
    return null;
  }
  return DateTime.fromMicrosecondsSinceEpoch(
    value * unit.inMicroseconds,
    isUtc: true,
  ).toIso8601String();
}

/// The custom claims of an account, set as a json object.
Object? _customClaims(String? customAttributes) {
  if (customAttributes == null || customAttributes.isEmpty) {
    return null;
  }
  try {
    return jsonDecode(customAttributes);
  } on FormatException catch (_) {
    return null;
  }
}

/// Convert [api.UserInfo] to [UserRecord].
///
/// [lastRefreshAt] is the `lastRefreshAt` of the user (an RFC 3339 time) in
/// the json response, dropped by the typed v3 api, see
/// [UserMetadata.lastRefreshTime].
UserRecord toUserRecord(
  FirebaseAuthRestImpl auth,
  api.UserInfo restUserInfo, {
  String? lastRefreshAt,
}) {
  var creationTime = _utcStringFromEpoch(
    restUserInfo.createdAt,
    unit: const Duration(milliseconds: 1),
  );
  var userRecord = UserRecordRestImpl(
    auth: auth,
    emailVerified: restUserInfo.emailVerified ?? false,
    disabled: restUserInfo.disabled ?? false,
    // An anonymous account has no provider, nor an email or phone to sign in
    // with.
    isAnonymous:
        (restUserInfo.providerUserInfo?.isEmpty ?? true) &&
        restUserInfo.email == null &&
        restUserInfo.phoneNumber == null,
  );
  userRecord.email = restUserInfo.email;
  userRecord.displayName = restUserInfo.displayName;
  userRecord.uid = restUserInfo.localId!;
  userRecord.photoURL = restUserInfo.photoUrl;
  userRecord.phoneNumber = restUserInfo.phoneNumber;
  userRecord.customClaims = _customClaims(restUserInfo.customAttributes);
  userRecord.tokensValidAfterTime = _utcStringFromEpoch(
    restUserInfo.validSince,
    unit: const Duration(seconds: 1),
  );
  if (creationTime != null) {
    userRecord.metadata = UserMetadataRest(
      creationTime: creationTime,
      lastSignInTime:
          _utcStringFromEpoch(
            restUserInfo.lastLoginAt,
            unit: const Duration(milliseconds: 1),
          ) ??
          '',
      lastRefreshTime: DateTime.tryParse(
        lastRefreshAt ?? '',
      )?.toUtc().toIso8601String(),
    );
  }
  return userRecord;
}

/// Prompt user for consent callback
typedef PromptUserForConsentRest = void Function(String uri);
