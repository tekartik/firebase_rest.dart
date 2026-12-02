import 'dart:async';

import 'package:googleapis/identitytoolkit/v1.dart' as identitytoolkit_v1;
import 'package:googleapis/identitytoolkit/v3.dart' as identitytoolkit_v3;
import 'package:path/path.dart';
import 'package:tekartik_firebase_auth_rest/auth_rest_io.dart';

import 'anonymous_auth_rest.dart';
import 'auth_rest.dart';
import 'auth_rest_persistence.dart';
import 'auth_rest_provider.dart';
import 'auth_rest_token.dart';
import 'email_password_auth_rest.dart';

/// The provider id of Google, the default of
/// [BuiltInAuthProviderRest.signInWithIdp].
const googleIdpProviderId = 'google.com';

/// The credential an identity provider gave, its [idToken] and/or
/// [accessToken], to link to the current user
/// ([FirebaseUser.linkWithCredential]), see
/// [BuiltInAuthProviderRest.signInWithIdp].
class AuthCredentialIdpRest implements AuthCredential {
  @override
  final String providerId;

  /// The id token of the identity provider.
  final String? idToken;

  /// The access token of the identity provider.
  final String? accessToken;

  /// Credential of [providerId] (`google.com` by default).
  AuthCredentialIdpRest({
    this.providerId = googleIdpProviderId,
    this.idToken,
    this.accessToken,
  }) {
    if (idToken == null && accessToken == null) {
      throw ArgumentError('idToken or accessToken needed');
    }
  }

  @override
  String toString() => 'AuthCredentialIdpRest($providerId)';
}

/// The `postBody` of an identity toolkit `accounts:signInWithIdp` request.
String _idpPostBody({
  required String providerId,
  String? idToken,
  String? accessToken,
}) => Uri(
  queryParameters: {
    'id_token': ?idToken,
    'access_token': ?accessToken,
    'providerId': providerId,
  },
).query;

/// The firebase error codes of the identity toolkit errors of a link.
const _identityToolkitLinkErrorCodes = {
  'EMAIL_EXISTS': 'email-already-in-use',
  'FEDERATED_USER_ID_ALREADY_LINKED': 'credential-already-in-use',
  'CREDENTIAL_TOO_OLD_LOGIN_AGAIN': 'requires-recent-login',
  'WEAK_PASSWORD': 'weak-password',
  'INVALID_EMAIL': 'invalid-email',
  'OPERATION_NOT_ALLOWED': 'operation-not-allowed',
  'USER_NOT_FOUND': 'user-not-found',
  'USER_DISABLED': 'user-disabled',
};

/// The firebase error code of an identity toolkit error [message]
/// (`WEAK_PASSWORD : Password should be...`), null when unknown.
String? _identityToolkitLinkErrorCode(String? message) {
  if (message == null) {
    return null;
  }
  return _identityToolkitLinkErrorCodes[message.split(' ').first];
}

/// One instance
class BuiltInAuthProviderRest extends AuthProviderRestBase {
  /// Provider ID
  static String emailPasswordProviderId = 'password';

  /// Create built-in auth provider
  BuiltInAuthProviderRest();

  /// How long a restore waits for the token renewal before starting with the
  /// persisted token anyway (renewed at the first request instead).
  static const restoreRefreshTimeout = Duration(seconds: 20);

  /// Restore user credential.
  ///
  /// The persisted id token lives an hour: when it is expiring it is renewed
  /// with the persisted refresh token before the user is restored. A session
  /// the api refuses to renew is dropped (the user signs in again), a renewal
  /// that fails otherwise (offline) keeps the user, renewed at the first
  /// request. A session persisted without refresh token is only restored
  /// while its id token is valid.
  @override
  Future<UserCredentialRest?> restore() async {
    var persistence = this.persistence;
    if (persistence == null) {
      return null;
    }
    var credentials = await persistence.get(projectId);
    if (credentials == null || credentials.providerId != providerId) {
      return null;
    }
    var credential = await _initWithAccessCredentials(
      credentials as FirebaseRestAuthPersistenceAccessCredentialsMap,
    );
    var tokens = credential?.tokens;
    if (credential == null || tokens == null) {
      return credential;
    }
    if (!tokens.canRefresh) {
      if (tokens.isExpired()) {
        await persistence.remove(projectId);
        return null;
      }
      return credential;
    }
    if (tokens.isExpiring()) {
      try {
        await refreshIdToken(
          credential: credential,
        ).timeout(restoreRefreshTimeout);
        await saveUser(credential);
      } on RestAuthTokenRefreshException catch (e) {
        if (e.isSessionExpired) {
          await persistence.remove(projectId);
          return null;
        }
      } catch (_) {
        // Offline, timeout: renewed at the first request.
      }
    }
    return credential;
  }

  /// Sign in anonymously
  Future<UserCredential> signInAnonymously() async {
    /// wait for restore if needed
    await authReady;

    var client = _newApiKeyClient();
    // Anonymous sign-in is a signUp with no email/password.
    identitytoolkit_v3.SignupNewUserResponse response;
    if (_useEmulator) {
      // The auth emulator only serves the v1 api (v3 answers 404).
      var v1Response = await _apiV1(client).accounts.signUp(
        identitytoolkit_v1.GoogleCloudIdentitytoolkitV1SignUpRequest(),
      );
      response = identitytoolkit_v3.SignupNewUserResponse(
        idToken: v1Response.idToken,
        localId: v1Response.localId,
        refreshToken: v1Response.refreshToken,
        expiresIn: v1Response.expiresIn,
      );
    } else {
      // The '$fields' or custom query params can be used to pass the key
      response = await _apiV3(client).relyingparty.signupNewUser(
        identitytoolkit_v3.IdentitytoolkitRelyingpartySignupNewUserRequest(),
      );
    }

    // devPrint('signInWithPassword response: ${jsonEncode(response.toJson())}');
    var userCredential = UserCredentialAnonymousRestImpl(
      response,
      AuthCredentialRestImpl(),
      FirebaseUserRestImpl(
        auth: authRest.impl,
        client: client,
        emailVerified: false,
        provider: this,
        uid: response.localId!,
        isAnonymous: true,
      ),
    );
    // Here we set the global client to be used for requests
    // ignore: deprecated_member_use

    await setCurrentUserCredential(userCredential);
    return userCredential;
  }

  /// Reload the current rest user
  Future<FirebaseUserRest> reloadCurrentUser() async {
    await authReady;
    var client = _newApiKeyClient();
    var apiV3 = _apiV3(client);
    var response = await apiV3.relyingparty.getAccountInfo(
      identitytoolkit_v3.IdentitytoolkitRelyingpartyGetAccountInfoRequest()
        ..localId = [currentUserCredential!.user.uid],
    );
    if (response.users?.isNotEmpty ?? false) {
      var restUserInfo = response.users!.first;
      var userRest = FirebaseUserRestImpl(
        auth: authRest.impl,
        emailVerified: restUserInfo.emailVerified ?? false,
        client: client,
        email: restUserInfo.email,
        isAnonymous: restUserInfo.email == null,
        uid: restUserInfo.localId!,
        provider: this,
      );
      // The reloaded user becomes the current one (same tokens): the
      // listeners see the change (email verified) and it is persisted.
      var current = currentUserCredential;
      if (current != null && current.user.uid == userRest.uid) {
        var previousUser = current.user;
        userRest.displayName =
            restUserInfo.displayName ?? previousUser.displayName;
        if (previousUser is UserInfoRest) {
          userRest.accessCredentials = previousUser.accessCredentials;
        }
        await setCurrentUserCredential(
          _UserCredentialRestReloaded(current, userRest),
        );
      }
      return userRest;
    }
    throw StateError('no account found');
  }

  ApiKeyClient _newApiKeyClient() {
    var appRest = authRest.impl.appRest;
    return ApiKeyClient(apiKey: appRest.options.apiKey!);
  }

  bool get _useEmulator => authRest.impl.useEmulator;

  String get _projectId => authRest.app.projectId;

  /// Get user by email
  Future<UserRecord?> getUserByEmail(String email) async {
    await authReady;
    var client = _newApiKeyClient();

    try {
      if (_useEmulator) {
        var apiV1 = _apiV1(client);
        late identitytoolkit_v1.GoogleCloudIdentitytoolkitV1GetAccountInfoResponse
        response;
        try {
          response = await apiV1.accounts.lookup(
            identitytoolkit_v1.GoogleCloudIdentitytoolkitV1GetAccountInfoRequest(
              email: [email],
              targetProjectId: _projectId,
              // Registering as admin
              delegatedProjectNumber: _projectId,
            ),
          );
        } on identitytoolkit_v1.DetailedApiRequestError catch (e) {
          if (e.status == 404) {
            return null;
          }
          rethrow;
        }
        var users =
            (response.users ??
            <identitytoolkit_v1.GoogleCloudIdentitytoolkitV1UserInfo>[]);
        return users.map((restUserInfo) {
          return UserRecordRestImpl(
              auth: authRest.impl,
              disabled: false,
              emailVerified: false,
              isAnonymous: false,
            )
            ..displayName = restUserInfo.displayName
            ..email = restUserInfo.email
            ..uid = restUserInfo.localId!;
        }).firstOrNull;
      } else {
        var apiV3 = identitytoolkit_v3.IdentityToolkitApi(client);
        var response = await apiV3.relyingparty.getAccountInfo(
          identitytoolkit_v3.IdentitytoolkitRelyingpartyGetAccountInfoRequest()
            ..email = [email],
        );
        if (response.users?.isNotEmpty ?? false) {
          return toUserRecord(authRest.impl, response.users!.first);
        }
      }

      return null;
    } finally {
      client.close();
    }
  }

  /// Sign in with email and password
  Future<UserCredential> signInWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    await authReady;
    var client = _newApiKeyClient();
    try {
      identitytoolkit_v3.VerifyPasswordResponse response;
      if (_useEmulator) {
        var apiV1 = _apiV1(client);
        var v1Response = await apiV1.accounts.signInWithPassword(
          identitytoolkit_v1.GoogleCloudIdentitytoolkitV1SignInWithPasswordRequest(
            email: email,
            password: password,
            returnSecureToken: true,
          ),
        );
        response = identitytoolkit_v3.VerifyPasswordResponse(
          email: v1Response.email,
          idToken: v1Response.idToken,
          localId: v1Response.localId,
          refreshToken: v1Response.refreshToken,
          expiresIn: v1Response.expiresIn,
        );
      } else {
        var apiV3 = _apiV3(client);

        response = await apiV3.relyingparty.verifyPassword(
          identitytoolkit_v3.IdentitytoolkitRelyingpartyVerifyPasswordRequest()
            ..email = email
            ..password = password
            ..returnSecureToken = true,
        );
      }

      var userCredential = UserCredentialEmailPasswordRestImpl(
        response,
        AuthCredentialRestImpl(),
        FirebaseUserRestImpl(
          auth: authRest.impl,
          client: client,
          email: response.email,
          // Not in the response, a claim of the id token.
          emailVerified:
              idTokenClaims(response.idToken ?? '')?['email_verified'] == true,
          provider: this,
          uid: response.localId!,
          isAnonymous: false,
        ),
      );

      await setCurrentUserCredential(userCredential);
      return userCredential;
    } finally {
      client.close();
    }
  }

  /// Sign in (up on first use) with the credential an identity provider
  /// gave: its [idToken] and/or [accessToken], the identity toolkit
  /// `accounts:signInWithIdp`.
  ///
  /// A firebase user, the one flutterfire's
  /// `signInWithCredential(GoogleAuthProvider.credential(...))` signs in: same
  /// uid on every platform, security rules applied, renewable tokens
  /// persisted like an email/password session. [providerId] is `google.com`
  /// by default; a Google id token is accepted when it was issued to an OAuth
  /// client of the firebase project, or of a project allow listed in the
  /// Google provider of the firebase console.
  ///
  /// [requestUri] is only checked by the identity toolkit for a redirect
  /// flow, any http(s) url does here.
  Future<UserCredential> signInWithIdp({
    String providerId = googleIdpProviderId,
    String? idToken,
    String? accessToken,
    String requestUri = 'http://localhost',
  }) async {
    if (idToken == null && accessToken == null) {
      throw ArgumentError('idToken or accessToken needed');
    }
    await authReady;
    var client = _newApiKeyClient();
    try {
      var apiV1 = _apiV1(client);
      var response = await apiV1.accounts.signInWithIdp(
        identitytoolkit_v1.GoogleCloudIdentitytoolkitV1SignInWithIdpRequest(
          postBody: _idpPostBody(
            providerId: providerId,
            idToken: idToken,
            accessToken: accessToken,
          ),
          requestUri: requestUri,
          returnSecureToken: true,
        ),
      );
      var firebaseIdToken = response.idToken;
      var localId = response.localId;
      if (firebaseIdToken == null || localId == null) {
        // An account with the same email and another provider
        // (needConfirmation), or a refused credential.
        throw StateError(
          'signInWithIdp($providerId) failed: '
          '${response.errorMessage ?? (response.needConfirmation == true ? 'needConfirmation' : 'no id token')}',
        );
      }

      var userCredential = UserCredentialEmailPasswordRestImpl(
        identitytoolkit_v3.VerifyPasswordResponse(
          email: response.email,
          idToken: firebaseIdToken,
          localId: localId,
          refreshToken: response.refreshToken,
          expiresIn: response.expiresIn,
        ),
        AuthCredentialRestImpl(providerId: providerId),
        FirebaseUserRestImpl(
          auth: authRest.impl,
          client: client,
          email: response.email,
          emailVerified: response.emailVerified ?? false,
          provider: this,
          uid: localId,
          isAnonymous: false,
        )..displayName = response.displayName,
      );

      await setCurrentUserCredential(userCredential);
      return userCredential;
    } finally {
      client.close();
    }
  }

  /// Links [credential] to [user], the current user, see
  /// [FirebaseUser.linkWithCredential].
  ///
  /// With the id token of the user: `accounts:update` for a
  /// [FirebaseAuthEmailPasswordCredential], `accounts:signInWithIdp` for an
  /// [AuthCredentialIdpRest]. The new tokens make the linked user current.
  /// The errors are a [StateError] whose message is the firebase error code.
  Future<UserCredential> linkWithCredential(
    FirebaseUserRest user,
    AuthCredential credential,
  ) async {
    if (credential is! FirebaseAuthEmailPasswordCredential &&
        credential is! AuthCredentialIdpRest) {
      throw UnsupportedError(
        'linkWithCredential: unsupported ${credential.providerId} credential',
      );
    }
    await authReady;
    var current = currentUserCredential;
    if (current == null || current.user.uid != user.uid) {
      throw StateError(
        'linkWithCredential: ${user.uid} is not the current user',
      );
    }
    await refreshIdToken(credential: current);
    var idToken = current.idToken;
    var client = _newApiKeyClient();
    try {
      var apiV1 = _apiV1(client);
      // Like the js sdk, a provider is linked once.
      var lookup = await apiV1.accounts.lookup(
        identitytoolkit_v1.GoogleCloudIdentitytoolkitV1GetAccountInfoRequest(
          idToken: idToken,
        ),
      );
      var providerIds =
          lookup.users?.firstOrNull?.providerUserInfo
              ?.map((info) => info.providerId)
              .nonNulls ??
          const <String>[];
      if (providerIds.contains(credential.providerId)) {
        throw StateError('provider-already-linked');
      }

      String? email;
      String? linkedIdToken;
      String? localId;
      String? refreshToken;
      String? expiresIn;
      String? displayName;
      bool? emailVerified;
      if (credential is FirebaseAuthEmailPasswordCredential) {
        var response = await apiV1.accounts.update(
          identitytoolkit_v1.GoogleCloudIdentitytoolkitV1SetAccountInfoRequest(
            idToken: idToken,
            email: credential.email,
            password: credential.password,
            returnSecureToken: true,
          ),
        );
        // The response email and display name are deprecated.
        email = credential.email;
        linkedIdToken = response.idToken;
        localId = response.localId;
        refreshToken = response.refreshToken;
        expiresIn = response.expiresIn;
        emailVerified = response.emailVerified;
      } else if (credential is AuthCredentialIdpRest) {
        var response = await apiV1.accounts.signInWithIdp(
          identitytoolkit_v1.GoogleCloudIdentitytoolkitV1SignInWithIdpRequest(
            idToken: idToken,
            postBody: _idpPostBody(
              providerId: credential.providerId,
              idToken: credential.idToken,
              accessToken: credential.accessToken,
            ),
            requestUri: 'http://localhost',
            returnSecureToken: true,
          ),
        );
        if (response.idToken == null) {
          throw StateError(
            _identityToolkitLinkErrorCode(response.errorMessage) ??
                'linkWithCredential(${credential.providerId}) failed: '
                    '${response.errorMessage ?? 'no id token'}',
          );
        }
        email = response.email;
        linkedIdToken = response.idToken;
        localId = response.localId;
        refreshToken = response.refreshToken;
        expiresIn = response.expiresIn;
        displayName = response.displayName;
        emailVerified = response.emailVerified;
      }
      if (linkedIdToken == null) {
        throw StateError('linkWithCredential: no id token');
      }

      var userCredential = UserCredentialEmailPasswordRestImpl(
        identitytoolkit_v3.VerifyPasswordResponse(
          email: email,
          idToken: linkedIdToken,
          localId: localId ?? user.uid,
          refreshToken: refreshToken,
          expiresIn: expiresIn,
        ),
        AuthCredentialRestImpl(providerId: credential.providerId),
        FirebaseUserRestImpl(
          auth: authRest.impl,
          client: client,
          email: email,
          emailVerified: emailVerified ?? false,
          provider: this,
          uid: localId ?? user.uid,
          isAnonymous: false,
        )..displayName = displayName ?? user.displayName,
      );

      await setCurrentUserCredential(userCredential);
      return userCredential;
    } on identitytoolkit_v1.DetailedApiRequestError catch (e) {
      var code = _identityToolkitLinkErrorCode(e.message);
      if (code != null) {
        throw StateError(code);
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  /// Send a password reset email (v1 `accounts:sendOobCode`).
  Future<void> sendPasswordResetEmail({required String email}) async {
    await authReady;
    var client = _newApiKeyClient();
    try {
      var apiV1 = _apiV1(client);
      await apiV1.accounts.sendOobCode(
        identitytoolkit_v1.GoogleCloudIdentitytoolkitV1GetOobCodeRequest(
          requestType: 'PASSWORD_RESET',
          email: email,
        ),
      );
    } finally {
      client.close();
    }
  }

  /// Send a verification email to the signed in user (v1
  /// `accounts:sendOobCode`, `VERIFY_EMAIL` with the user's ID token).
  ///
  /// Throws a [StateError] when nobody is signed in.
  Future<void> sendEmailVerification() async {
    await authReady;
    if (currentUserCredential == null) {
      throw StateError('sendEmailVerification: no signed in user');
    }
    var idToken = await getIdToken();
    var client = _newApiKeyClient();
    try {
      var apiV1 = _apiV1(client);
      await apiV1.accounts.sendOobCode(
        identitytoolkit_v1.GoogleCloudIdentitytoolkitV1GetOobCodeRequest(
          requestType: 'VERIFY_EMAIL',
          idToken: idToken,
        ),
      );
    } finally {
      client.close();
    }
  }

  /// Initialize with access credentials
  Future<UserCredentialRest?> _initWithAccessCredentials(
    FirebaseRestAuthPersistenceAccessCredentialsMap credentials,
  ) async {
    // var appRest = authRest.impl.appRest;
    // var client = ApiKeyClient(apiKey: appRest.options.apiKey!);

    // devPrint('signInWithPassword response: ${jsonEncode(response.toJson())}');
    var userCredential = credentials.getCredential(this);
    return userCredential;
  }

  /// Provider ID.
  @override
  String get providerId => emailPasswordProviderId;

  identitytoolkit_v1.IdentityToolkitApi _apiV1(ApiKeyClient client) {
    var rootUrl = authRest.impl.rootUrl;
    if (rootUrl == null) {
      return identitytoolkit_v1.IdentityToolkitApi(client);
    }
    var apiV1 = identitytoolkit_v1.IdentityToolkitApi(
      client,
      rootUrl: url.join(rootUrl, 'identitytoolkit.googleapis.com/'),
    );
    return apiV1;
  }

  identitytoolkit_v3.IdentityToolkitApi _apiV3(ApiKeyClient client) {
    var rootUrl = authRest.impl.rootUrl;
    if (rootUrl == null) {
      return identitytoolkit_v3.IdentityToolkitApi(client);
    } else {
      var apiV3 = identitytoolkit_v3.IdentityToolkitApi(
        client,
        rootUrl: rootUrl,
      );
      return apiV3;
    }
  }

  /// Create user with email and password
  Future<UserCredential> createUserWithEmailAndPassword({
    required String email,
    required String password,
  }) async {
    await authReady;
    var client = _newApiKeyClient();

    try {
      identitytoolkit_v3.SignupNewUserResponse response;
      if (authRest.impl.useEmulator) {
        var apiV1 = _apiV1(client);

        var v1Response = await apiV1.accounts.signUp(
          identitytoolkit_v1.GoogleCloudIdentitytoolkitV1SignUpRequest(
            email: email,
            password: password,
          ),
        );
        response = identitytoolkit_v3.SignupNewUserResponse(
          email: v1Response.email,
          idToken: v1Response.idToken,
          localId: v1Response.localId,
          refreshToken: v1Response.refreshToken,
          expiresIn: v1Response.expiresIn,
        );
      } else {
        var apiV3 = _apiV3(client);

        response = await apiV3.relyingparty.signupNewUser(
          identitytoolkit_v3.IdentitytoolkitRelyingpartySignupNewUserRequest()
            ..email = email
            ..password = password,
          //..returnSecureToken = true,
        );
      }

      var userCredential = UserCredentialEmailPasswordRestImpl(
        identitytoolkit_v3.VerifyPasswordResponse(
          email: response.email,
          idToken: response.idToken,
          localId: response.localId,
          refreshToken: response.refreshToken,
          expiresIn: response.expiresIn,
        ),
        AuthCredentialRestImpl(),
        FirebaseUserRestImpl(
          auth: authRest.impl,
          client: client,
          email: response.email,
          emailVerified: false,
          provider: this,
          uid: response.localId!,
          isAnonymous: false,
        ),
      );

      await setCurrentUserCredential(userCredential);
      return userCredential;
    } finally {
      client.close();
    }
  }

  /// Delete current user
  Future<void> delete() async {
    await authReady;
    var userCredential = currentUserCredential;
    if (userCredential != null) {
      var client = _newApiKeyClient();

      try {
        if (authRest.impl.useEmulator) {
          var apiV1 = _apiV1(client);

          // ignore: unused_local_variable
          var v1Response = await apiV1.accounts.delete(
            identitytoolkit_v1.GoogleCloudIdentitytoolkitV1DeleteAccountRequest(
              idToken: userCredential.idToken,
              localId: userCredential.user.uid,
            ),
          );
          // v1Response: {
          //   "kind": "identitytoolkit#DeleteAccountResponse"
          // }
        } else {
          var apiV3 = _apiV3(client);

          // ignore: unused_local_variable
          var v3Response = await apiV3.relyingparty.deleteAccount(
            identitytoolkit_v3.IdentitytoolkitRelyingpartyDeleteAccountRequest(
              idToken: userCredential.idToken,
              localId: userCredential.user.uid,
            ),
          );
          // v3Response: {
          //   "kind": "identitytoolkit#DeleteAccountResponse"
          // }
        }

        await setCurrentUserCredential(null);
      } finally {
        client.close();
      }
    }
  }
}

/// The current user credential (tokens, credential) with the reloaded user.
class _UserCredentialRestReloaded implements UserCredentialRest {
  final UserCredentialRest _signedIn;

  @override
  final FirebaseUserRest user;

  _UserCredentialRestReloaded(UserCredentialRest current, this.user)
    : _signedIn = current is _UserCredentialRestReloaded
          ? current._signedIn
          : current;

  @override
  AuthCredential get credential => _signedIn.credential;

  @override
  RestAuthTokens? get tokens => _signedIn.tokens;

  @override
  String get idToken => _signedIn.idToken;

  @override
  String toString() => '$user $credential';
}
