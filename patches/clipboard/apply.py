"""Enable native WPE text clipboard while keeping clipboard gesture checks in WebCore."""

import sys
from pathlib import Path


source = Path(sys.argv[1]) / "Source"


def edit(relative, old, new):
    path = source / relative
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"The pinned WPE clipboard source changed in {path}")
    path.write_text(text.replace(old, new))


edit("WebCore/dom/UserGestureIndicator.h",
     "    bool isValidForDocument(const Document&) const;",
     """    bool isValidForDocument(const Document&) const;
    void markAsScriptGenerated() { m_isScriptGenerated = true; }
    bool isScriptGenerated() const { return m_isScriptGenerated; }""")
edit("WebCore/dom/UserGestureIndicator.h",
     "    DOMPasteAccessPolicy m_domPasteAccessPolicy { DOMPasteAccessPolicy::NotRequestedYet };",
     """    DOMPasteAccessPolicy m_domPasteAccessPolicy { DOMPasteAccessPolicy::NotRequestedYet };
    bool m_isScriptGenerated { false };""")
edit("WebCore/bindings/js/ScriptController.cpp",
     "    if (parameters.forceUserGesture == ForceUserGesture::Yes && UserGestureIndicator::currentUserGesture() && parameters.removeTransientActivation",
     """#if PLATFORM(WPE)
    if (parameters.forceUserGesture == ForceUserGesture::Yes) {
        if (RefPtr token = UserGestureIndicator::currentUserGesture())
            token->markAsScriptGenerated();
    }
#endif

    if (parameters.forceUserGesture == ForceUserGesture::Yes && UserGestureIndicator::currentUserGesture() && parameters.removeTransientActivation""")

# Validate the real gesture against the document making the request. Host
# evaluateJavascript may still simulate activation for WebKit's other APIs.
for relative in ("WebCore/Modules/async-clipboard/Clipboard.cpp", "WebCore/editing/EditorCommand.cpp"):
    edit(relative,
         "    case ClipboardAccessPolicy::RequiresUserGesture:\n        return UserGestureIndicator::processingUserGesture();",
         """    case ClipboardAccessPolicy::RequiresUserGesture:
#if PLATFORM(WPE)
        if (RefPtr token = UserGestureIndicator::currentUserGesture()) {
            if (RefPtr document = frame.document())
                return !token->isScriptGenerated() && token->processingUserGesture() && token->isValidForDocument(*document);
        }
        return false;
#else
        return UserGestureIndicator::processingUserGesture();
#endif""")

# WPE 2.48 ships the asynchronous API disabled, so navigator.clipboard would not
# exist. Newer WebKit enables it for WPE. Reading still needs an embedder's opt-in.
async_clipboard = """AsyncClipboardAPIEnabled:
  type: bool
  status: mature
  humanReadableName: "Async clipboard API"
  humanReadableDescription: "Enable the async clipboard API"
  defaultValue:
    WebKitLegacy:
      default: false
    WebKit:
      "PLATFORM(COCOA) || PLATFORM(GTK)" : true
"""
edit("WTF/Scripts/Preferences/UnifiedWebPreferences.yaml", async_clipboard,
     async_clipboard.replace("PLATFORM(GTK)", "PLATFORM(GTK) || PLATFORM(WPE)"))

# This backend holds text only. Reject other items instead of reporting a write
# that never reached the clipboard.
edit("WebCore/Modules/async-clipboard/Clipboard.cpp",
     "    m_pasteboard->writeCustomData(WTFMove(customData));\n",
     """#if PLATFORM(WPE)
    if (customData.size() != 1 || customData.first().readString(textPlainContentTypeAtom()).isNull()) {
        reject();
        return;
    }
#endif

    m_pasteboard->writeCustomData(WTFMove(customData));
""")

edit("WebCore/platform/libwpe/PasteboardLibWPE.cpp",
     '#include "NotImplemented.h"', '#include "NotImplemented.h"\n#include "PasteboardCustomData.h"')
edit("WebCore/platform/libwpe/PasteboardLibWPE.cpp",
     "void Pasteboard::writeCustomData(const Vector<PasteboardCustomData>&)\n{\n}",
     """void Pasteboard::writeCustomData(const Vector<PasteboardCustomData>& data)
{
    if (data.size() != 1)
        return;

    auto text = data.first().readString("text/plain"_s);
    if (!text.isNull())
        writePlainText(text, SmartReplaceOption::CannotSmartReplace);
}""")

edit("WebCore/platform/libwpe/PlatformPasteboardLibWPE.cpp",
     "    String returnValue({ string.data, length });",
     "    auto returnValue = String::fromUTF8WithLatin1Fallback(unsafeMakeSpan(string.data, length));")

# A clipboard with no text must not replace an existing selection with nothing.
edit("WebCore/editing/Editor.cpp",
     "    String text = readPlainTextFromPasteboard(pasteboard);\n",
     """    String text = readPlainTextFromPasteboard(pasteboard);
#if PLATFORM(WPE)
    if (text.isEmpty())
        return;
#endif
""")

# This symbol is a capability flag for embedders deciding whether to expose the
# system clipboard through libwpe. It pairs the backend with the gesture policy.
edit("WebKit/UIProcess/API/glib/WebKitWebView.cpp",
     "void webkitWebViewRunJavascriptWithoutForcedUserGestures(",
     """#if PLATFORM(WPE)
extern "C" __attribute__((visibility("default"))) void webkit_otzaria_wpe_text_clipboard_v1() { }
#endif

void webkitWebViewRunJavascriptWithoutForcedUserGestures(""")
