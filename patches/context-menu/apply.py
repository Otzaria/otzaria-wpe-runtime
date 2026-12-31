"""Restore WebKitWebView::context-menu dispatch in the pinned WPE 2.48 tree."""

import sys
from pathlib import Path


header = Path(sys.argv[1]) / "Source/WebKit/UIProcess/wpe/WebContextMenuProxyWPE.h"
source = header.read_text()
stub = "    void show() final { };\n"
if source.count(stub) != 1:
    raise SystemExit(f"The WPE context-menu implementation changed in {header}")

# The base implementation invokes the GLib context-menu client with the
# originating page's items. The GLib client completes the listener even when
# an embedder suppresses the menu, which clears the mouse-event wait state.
header.write_text(source.replace(stub, ""))
