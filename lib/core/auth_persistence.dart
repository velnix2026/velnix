/// Keeps a signed-in employee signed in across restarts and visits, until they
/// explicitly sign out.
///
/// On the web the Firebase JS SDK initialises with a fallback list
/// (`IndexedDB` → `localStorage` → per-tab session). When IndexedDB is
/// unavailable (some privacy extensions, hardened/enterprise policies, private
/// windows) it silently falls back to a per-tab store and the session is lost
/// the moment the tab closes. Pinning `Persistence.LOCAL` (`localStorage`)
/// removes that fallback so a valid session survives a browser restart.
///
/// Android/iOS already persist the session on disk by default, so the native
/// call is a deliberate no-op. A failure here must never block app launch: the
/// SDK default is still durable, so the error is swallowed.
class AuthPersistence {
  AuthPersistence({required this.isWeb, required this.setLocal});

  /// Whether the running platform is the web (the only platform that needs an
  /// explicit, durable persistence choice).
  final bool isWeb;

  /// Applies `Persistence.LOCAL` to the Firebase Auth instance.
  final Future<void> Function() setLocal;

  Future<void> ensure() async {
    if (!isWeb) return;
    try {
      await setLocal();
    } catch (_) {
      // Keep the SDK default persistence rather than failing the launch.
    }
  }
}
