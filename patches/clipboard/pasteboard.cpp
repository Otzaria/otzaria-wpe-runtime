#include "pasteboard.h"

#include <wpe/wpe.h>

namespace {

const std::string textType = "text/plain;charset=utf-8";

}

bool installPasteboard(const char* backend)
{
    return wpe_loader_init(backend);
}

std::string pasteboardText()
{
    wpe_pasteboard_string string { nullptr, 0 };
    wpe_pasteboard_get_string(wpe_pasteboard_get_singleton(), textType.c_str(), &string);
    std::string text(string.data ? string.data : "", string.length);
    wpe_pasteboard_string_free(&string);
    return text;
}

void setPasteboardText(const std::string& text)
{
    wpe_pasteboard_string_pair pair { { nullptr, 0 }, { nullptr, 0 } };
    wpe_pasteboard_string_initialize(&pair.type, textType.data(), textType.size());
    wpe_pasteboard_string_initialize(&pair.string, text.data(), text.size());
    wpe_pasteboard_string_map contents { &pair, 1 };
    wpe_pasteboard_write(wpe_pasteboard_get_singleton(), &contents);
    wpe_pasteboard_string_free(&pair.type);
    wpe_pasteboard_string_free(&pair.string);
}

void clearPasteboard()
{
    wpe_pasteboard_string_map contents { nullptr, 0 };
    wpe_pasteboard_write(wpe_pasteboard_get_singleton(), &contents);
}
