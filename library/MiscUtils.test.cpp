
#include "MiscUtils.h"
#include <gtest/gtest.h>
#include <string>

TEST(MiscUtils, wordwrap) {
    std::vector<std::string> result;

    word_wrap(&result, "123", 3);
    ASSERT_EQ(result.size(), 1);

    result.clear();
    word_wrap(&result, "123456", 3);
    ASSERT_EQ(result.size(), 2);

    result.clear();
    word_wrap(&result, "1234567", 3);
    ASSERT_EQ(result.size(), 3);
}

TEST(MiscUtils, wide_strings) {
    ASSERT_EQ(WIDE2DF(L""), "");
    ASSERT_EQ(WIDE2DF(L"caf\u00e9 \u263A"), "caf\x82 \x01");
    ASSERT_EQ(WIDE2DF(L"\u4e2dA"), "?A");

    // one character outside the BMP is one '?', whatever the size of wchar_t
    std::wstring astral;
    if constexpr (sizeof(wchar_t) == 2)
        astral = {wchar_t(0xD83D), wchar_t(0xDE00), L'A'};
    else
        astral = {wchar_t(0x1F600), L'A'};
    ASSERT_EQ(WIDE2DF(astral), "?A");

    ASSERT_EQ(DF2WIDE("caf\x82 \x01"), L"caf\u00e9 \u263A");

    // tabs and line breaks are not CP437 symbols in wide strings
    ASSERT_EQ(DF2WIDE("a\tb\r\nc"), L"a\tb\r\nc");
    ASSERT_EQ(WIDE2DF(L"a\tb\r\nc"), "a\tb\r\nc");
    ASSERT_EQ(WIDE2DF(L"\u25D9"), "\n");

    std::string all;
    for (int i = 0; i < 256; i++)
        all += char(i);
    ASSERT_EQ(WIDE2DF(DF2WIDE(all)), all);
}
