extends RefCounted
# Copy and paste that also work in a web export.
# Desktop and Android use the engine clipboard. In a browser the engine clipboard is unreliable (the page may
# refuse it outside a user gesture, or give an empty paste), so the browser API is used, with the old
# textarea + execCommand route as a fallback for pages that are not served over https.

const JS_COPY := """
(function(t) {
  function fallback() {
    var a = document.createElement('textarea');
    a.value = t; a.setAttribute('readonly', '');
    a.style.position = 'fixed'; a.style.opacity = '0'; a.style.left = '-1000px';
    document.body.appendChild(a); a.focus(); a.select();
    try { document.execCommand('copy'); } catch (e) {}
    document.body.removeChild(a);
    var c = document.querySelector('canvas'); if (c) c.focus();
  }
  if (navigator.clipboard && window.isSecureContext) {
    navigator.clipboard.writeText(t).catch(fallback);
  } else { fallback(); }
})(%s);
"""

const JS_PASTE := """
(function() {
  function done(t) { if (window.cgPasteDone) window.cgPasteDone(t); }
  if (navigator.clipboard && navigator.clipboard.readText && window.isSecureContext) {
    navigator.clipboard.readText().then(function(t) { done(t); }).catch(function() { done(null); });
  } else { done(null); }
})();
"""

static var _cb = null          # kept alive while a web paste is pending
static var _pending: Callable

static func copy(text: String) -> void:
	if OS.has_feature("web"):
		JavaScriptBridge.eval(JS_COPY % JSON.stringify(text))
	else:
		DisplayServer.clipboard_set(text)

# on_text(text: String, ok: bool). ok is false when the browser did not allow reading the clipboard; the player
# can still press Ctrl+V in the box, which the browser always allows.
static func paste(on_text: Callable) -> void:
	if not OS.has_feature("web"):
		on_text.call(DisplayServer.clipboard_get(), true)
		return
	_pending = on_text
	_cb = JavaScriptBridge.create_callback(func(args):
		var t = args[0] if args.size() > 0 else null
		var cb := _pending
		_pending = Callable()
		if cb.is_valid():
			cb.call(str(t) if t != null else "", t != null))
	JavaScriptBridge.get_interface("window").cgPasteDone = _cb
	JavaScriptBridge.eval(JS_PASTE)
