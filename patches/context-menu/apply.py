"""Restore WebKitWebView::context-menu dispatch in the pinned WPE 2.48 tree."""

import sys
from pathlib import Path


source = Path(sys.argv[1]) / "Source/WebKit"


def edit(relative, old, new):
    path = source / relative
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"The WPE context-menu implementation changed in {path}")
    path.write_text(text.replace(old, new))


# The base implementation invokes the GLib context-menu client with the
# originating page's items. The GLib client completes the listener even when
# an embedder suppresses the menu, which clears the mouse-event wait state.
# Upstream made the same change in https://bugs.webkit.org/show_bug.cgi?id=272354.
edit("UIProcess/wpe/WebContextMenuProxyWPE.h", "    void show() final { };\n", "")

# A page that cancels contextmenu leaves no menu, but the hit test of the last
# native menu remains because WPE never reports a dismissal. Without this check
# the stale hit test requests another menu and discards queued mouse events.
edit("WebProcess/WebPage/WebContextMenu.cpp",
     "    ContextMenuController& controller = m_page->corePage()->contextMenuController();\n"
     "    RefPtr frame = controller.hitTestResult().innerNodeFrame();\n",
     "    ContextMenuController& controller = m_page->corePage()->contextMenuController();\n"
     "    if (!controller.contextMenu())\n"
     "        return;\n"
     "    RefPtr frame = controller.hitTestResult().innerNodeFrame();\n")
