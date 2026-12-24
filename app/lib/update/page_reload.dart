// Reloads the browser tab so it picks up a newly deployed web build. A no-op
// everywhere else.
export 'page_reload_stub.dart'
    if (dart.library.js_interop) 'page_reload_web.dart';
