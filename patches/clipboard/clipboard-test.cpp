#include "pasteboard.h"

#include <dlfcn.h>
#include <wpe/headless/wpe-headless.h>
#include <wpe/webkit.h>
#include <wpe/wpe-platform.h>

#include <functional>
#include <iostream>
#include <stdexcept>
#include <string>

namespace {

constexpr auto page = R"HTML(<!doctype html><meta charset="utf-8">
<style>body{margin:0} button{display:block;width:150px;height:40px;margin:0}</style>
<button onclick="report('writeText', navigator.clipboard.writeText('לחיצה'))">writeText</button>
<button onclick="report('write', navigator.clipboard.write([new ClipboardItem({'text/plain': 'פריט'})]))">write</button>
<button onclick="report('html', navigator.clipboard.write([new ClipboardItem({'text/html': '<b>x</b>'})]))">html</button>
<button onclick="select(); document.title = 'command ' + document.execCommand('copy')">execCommand</button>
<button onclick="report('readText', navigator.clipboard.readText())">readText</button>
<div id="sample">דוגמה</div><textarea id="field"></textarea>
<script>
function select() { getSelection().selectAllChildren(document.getElementById('sample')); }
function report(name, promise) {
    promise.then(() => document.title = name + ' done', error => document.title = name + ' ' + error.name);
}
</script>)HTML";

void check(bool value, const std::string& message)
{
    if (!value)
        throw std::runtime_error(message);
}

struct View {
    WebKitWebView* view;
    WPEView* wpe;
    bool loaded = false;

    explicit View(WPEDisplay* display)
        : view(WEBKIT_WEB_VIEW(g_object_new(WEBKIT_TYPE_WEB_VIEW, "display", display, nullptr)))
        , wpe(webkit_web_view_get_wpe_view(view))
    {
        g_signal_connect(wpe, "buffer-rendered", G_CALLBACK(+[](WPEView* view, WPEBuffer* buffer, gpointer) {
            wpe_view_buffer_released(view, buffer);
        }), nullptr);
        g_signal_connect(view, "load-changed", G_CALLBACK(+[](WebKitWebView*, WebKitLoadEvent event, gpointer userData) {
            if (event == WEBKIT_LOAD_FINISHED)
                static_cast<View*>(userData)->loaded = true;
        }), this);
        wpe_toplevel_resize(wpe_view_get_toplevel(wpe), 320, 320);
        wpe_view_map(wpe);
        wpe_view_focus_in(wpe);
        webkit_web_view_load_html(view, page, "https://clipboard.test/");
        until([&] { return loaded; }, "page did not load");
    }

    ~View() { g_object_unref(view); }

    std::string title() const
    {
        const auto* title = webkit_web_view_get_title(view);
        return title ? title : "";
    }

    void until(const std::function<bool()>& done, const std::string& message) const
    {
        const auto deadline = g_get_monotonic_time() + 6 * G_USEC_PER_SEC;
        while (!done()) {
            check(g_get_monotonic_time() < deadline, message + " (title: " + title() + ", clipboard: " + pasteboardText() + ")");
            if (!g_main_context_iteration(nullptr, false))
                g_usleep(1000);
        }
    }

    void click(int button) const
    {
        for (auto type : { WPE_EVENT_POINTER_DOWN, WPE_EVENT_POINTER_UP }) {
            auto* event = wpe_event_pointer_button_new(type, wpe, WPE_INPUT_SOURCE_MOUSE,
                static_cast<guint32>(g_get_monotonic_time() / 1000), WPE_MODIFIER_POINTER_BUTTON1,
                1, 30, button * 40 + 20, type == WPE_EVENT_POINTER_DOWN ? 1 : 0);
            wpe_view_event(wpe, event);
            wpe_event_unref(event);
        }
    }

    void clickReports(int button, const std::string& expected) const
    {
        click(button);
        until([&] { return title() == expected; }, "a click did not report '" + expected + "'");
    }

    std::string run(const char* body) const
    {
        struct Result {
            bool done = false;
            std::string value;
        } output;
        webkit_web_view_call_async_javascript_function(view, body, -1, nullptr, nullptr, nullptr, nullptr,
            +[](GObject* source, GAsyncResult* result, gpointer userData) {
                auto& output = *static_cast<Result*>(userData);
                GError* error = nullptr;
                if (auto* value = webkit_web_view_call_async_javascript_function_finish(WEBKIT_WEB_VIEW(source), result, &error)) {
                    auto* text = jsc_value_to_string(value);
                    output.value = text;
                    g_free(text);
                    g_object_unref(value);
                } else {
                    output.value = error->message;
                    g_error_free(error);
                }
                output.done = true;
            }, &output);
        until([&] { return output.done; }, "JavaScript did not return");
        return output.value;
    }

    void paste() const
    {
        run("document.getElementById('field').focus(); document.getElementById('field').select();");
        webkit_web_view_execute_editing_command(view, WEBKIT_EDITING_COMMAND_PASTE_AS_PLAIN_TEXT);
    }

    std::string field() const { return run("return document.getElementById('field').value;"); }
};

void testClipboard(WPEDisplay* display)
{
    check(dlsym(RTLD_DEFAULT, "webkit_otzaria_wpe_text_clipboard_v1"), "the clipboard capability is not exported");

    View view(display);
    view.clickReports(0, "writeText done");
    view.until([] { return pasteboardText() == "לחיצה"; }, "writeText did not reach the clipboard");
    view.clickReports(1, "write done");
    view.until([] { return pasteboardText() == "פריט"; }, "a text item did not reach the clipboard");
    view.clickReports(2, "html NotAllowedError");
    check(pasteboardText() == "פריט", "an unsupported item changed the clipboard");
    view.clickReports(3, "command true");
    view.until([] { return pasteboardText() == "דוגמה"; }, "execCommand did not reach the clipboard");
    view.clickReports(4, "readText NotAllowedError");

    setPasteboardText("sentinel");
    const auto forcedWrite = view.run("try { await navigator.clipboard.writeText('forced'); return 'wrote'; } catch (error) { return error.name; }");
    check(forcedWrite == "NotAllowedError", "host evaluation authorized writeText: " + forcedWrite);
    const auto forcedCommand = view.run("select(); return document.execCommand('copy');");
    check(forcedCommand == "false", "host evaluation authorized execCommand: " + forcedCommand);
    check(pasteboardText() == "sentinel", "host evaluation changed the clipboard");

    setPasteboardText("הדבקה\nשורה");
    view.paste();
    check(view.field() == "הדבקה\nשורה", "native paste changed the text: " + view.field());
    clearPasteboard();
    view.paste();
    check(view.field() == "הדבקה\nשורה", "an empty clipboard replaced the selection: " + view.field());
}

} // namespace

int main(int argc, char** argv)
{
    if (argc != 2 || !installPasteboard(argv[1])) {
        std::cerr << "could not install the test pasteboard\n";
        return 1;
    }
    auto* display = wpe_display_headless_new();
    int result = 0;
    try {
        check(wpe_display_connect(display, nullptr), "could not connect the display");
        testClipboard(display);
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        result = 1;
    }
    g_object_unref(display);
    return result;
}
