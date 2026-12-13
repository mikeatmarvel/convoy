import 'package:web/web.dart' as web;

void clearCarCodeFromUrl() {
  if (web.window.location.pathname.startsWith('/c/')) {
    web.window.history.replaceState(null, '', '/');
  }
}
