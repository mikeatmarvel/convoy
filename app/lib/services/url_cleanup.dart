// Clears the /c/CODE path from the browser's address bar once a car is claimed, so a refresh
// doesn't try to claim it again. No-op off the web.
export 'url_cleanup_stub.dart' if (dart.library.js_interop) 'url_cleanup_web.dart';
