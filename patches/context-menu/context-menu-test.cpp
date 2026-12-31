#include <wpe/headless/wpe-headless.h>
#include <wpe/wpe-platform.h>
#include <wpe/webkit.h>

#include <functional>
#include <iostream>
#include <stdexcept>

namespace {

void check(bool value, const char* message)
{
    if (!value)
        throw std::runtime_error(message);
}

void until(const std::function<bool()>& done, const char* message)
{
    const auto deadline = g_get_monotonic_time() + 6 * G_USEC_PER_SEC;
    while (!done()) {
        check(g_get_monotonic_time() < deadline, message);
        if (!g_main_context_iteration(nullptr, false))
            g_usleep(1000);
    }
}

struct View {
    WebKitWebView* view;
    WPEView* wpe;
    bool loaded = false;
    unsigned menus = 0;

    View(WPEDisplay* display, View* related = nullptr)
        : view(WEBKIT_WEB_VIEW(related
              ? g_object_new(WEBKIT_TYPE_WEB_VIEW, "related-view", related->view, nullptr)
              : g_object_new(WEBKIT_TYPE_WEB_VIEW, "display", display, nullptr)))
        , wpe(webkit_web_view_get_wpe_view(view))
    {
        g_signal_connect(wpe, "buffer-rendered", G_CALLBACK(+[](WPEView* view, WPEBuffer* buffer, gpointer) {
            wpe_view_buffer_released(view, buffer);
        }), nullptr);
        g_signal_connect(view, "load-changed", G_CALLBACK(+[](WebKitWebView*, WebKitLoadEvent event, gpointer userData) {
            if (event == WEBKIT_LOAD_FINISHED)
                static_cast<View*>(userData)->loaded = true;
        }), this);
        g_signal_connect(view, "context-menu", G_CALLBACK(+[](WebKitWebView*, WebKitContextMenu*, WebKitHitTestResult*, gpointer userData) {
            ++static_cast<View*>(userData)->menus;
            return TRUE;
        }), this);
        wpe_toplevel_resize(wpe_view_get_toplevel(wpe), 320, 240);
        wpe_view_map(wpe);
        webkit_web_view_load_html(view, R"HTML(<!doctype html><style>button{display:block;width:150px;height:45px}</style>
<button onclick="document.title = 'clicked'">Click</button>
<button oncontextmenu="event.preventDefault()" onclick="document.title = 'cancelled'">Cancel menu</button>)HTML", "http://probe.test/");
        until([&] { return loaded; }, "page did not load");
    }

    ~View() { g_object_unref(view); }

    void click(unsigned button, double y)
    {
        wpe_view_focus_in(wpe);
        for (auto type : { WPE_EVENT_POINTER_DOWN, WPE_EVENT_POINTER_UP }) {
            auto* event = wpe_event_pointer_button_new(type, wpe, WPE_INPUT_SOURCE_MOUSE,
                static_cast<guint32>(g_get_monotonic_time() / 1000),
                button == 1 ? WPE_MODIFIER_POINTER_BUTTON1 : WPE_MODIFIER_POINTER_BUTTON3,
                button, 30, y, type == WPE_EVENT_POINTER_DOWN ? 1 : 0);
            wpe_view_event(wpe, event);
            wpe_event_unref(event);
        }
    }

    bool titleIs(const char* expected) const
    {
        return g_strcmp0(webkit_web_view_get_title(view), expected) == 0;
    }
};

} // namespace

int main()
{
    auto* display = wpe_display_headless_new();
    try {
        check(wpe_display_connect(display, nullptr), "could not connect the display");
        View parent(display);
        View popup(display, &parent);
        parent.click(3, 30);
        popup.click(3, 30);
        until([&] { return parent.menus == 1 && popup.menus == 1; }, "each native menu must reach its originating view");
        parent.click(1, 30);
        popup.click(1, 30);
        until([&] { return parent.titleIs("clicked") && popup.titleIs("clicked"); }, "mouse input did not resume after the menus");
        popup.click(3, 72);
        popup.click(1, 72);
        until([&] { return popup.titleIs("cancelled"); }, "mouse input did not resume after the page cancelled the menu");
        check(parent.menus == 1 && popup.menus == 1, "a cancelled contextmenu reached native code");
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        g_object_unref(display);
        return 1;
    }
    g_object_unref(display);
    return 0;
}
