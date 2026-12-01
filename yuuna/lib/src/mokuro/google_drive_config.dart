/// OAuth configuration for Google Drive sync with reader.mokuro.app.
///
/// On Android, Drive access is authorised through Google Play services by
/// the app's *Android* OAuth client, which Google matches by package name
/// (`app.arianneorpilla.yuuna`) and signing-certificate SHA-1; it has no id
/// to put here. The *Web* client id below is only needed for the optional
/// "Sign in with Google" step (Credential Manager), which gives the account
/// name and lets the session be restored without UI. Without it the app
/// still works: it asks for Drive access directly and reads the account's
/// email from the Drive API.
class GoogleDriveConfig {
  GoogleDriveConfig._();

  /// Client id of a "Web application" OAuth client in the same Google Cloud
  /// project as the Android client, e.g.
  /// `1234567890-abc...xyz.apps.googleusercontent.com`. Leave empty to skip
  /// Credential Manager sign-in.
  static const String serverClientId =
      '925781362798-7rcs1rrflj4po8cl2r2tmb26ou3vqh36.apps.googleusercontent.com';

  /// Full Drive access: reader.mokuro.app creates its files with its own
  /// OAuth client under the `drive.file` scope, so only the full scope lets
  /// this app see and update them.
  static const List<String> scopes = [
    'https://www.googleapis.com/auth/drive',
  ];

  /// Whether [serverClientId] has been filled in.
  static bool get hasServerClientId => serverClientId.isNotEmpty;
}
