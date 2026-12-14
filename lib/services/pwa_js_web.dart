import 'dart:js_interop';

/// Web build: bindings to the PWA install helpers defined in web/index.html.

@JS('window.fareennCanPrompt')
external bool? get _fareennCanPrompt;

@JS('window.fareennPromptInstall')
external JSPromise<JSBoolean> _promptInstall();

@JS('window.fareennIsIOSSafari')
external JSBoolean _isIOSSafari();

@JS('window.fareennIsStandalone')
external JSBoolean _isStandalone();

bool pwaCanPrompt() => _fareennCanPrompt == true;

Future<bool> pwaPromptInstall() async => (await _promptInstall().toDart).toDart;

bool pwaIsIOSSafari() => _isIOSSafari().toDart;

bool pwaIsStandalone() => _isStandalone().toDart;
