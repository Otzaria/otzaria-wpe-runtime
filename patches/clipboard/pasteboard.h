#pragma once

#include <string>

bool installPasteboard(const char* backend);
std::string pasteboardText();
void setPasteboardText(const std::string&);
void clearPasteboard();
