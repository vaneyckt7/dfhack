#include "ColorText.h"
#include <gtest/gtest.h>

using namespace DFHack;

namespace {
struct fake_console : public buffered_color_ostream {
    bool is_console() override { return true; }
};

uint32_t errors_counted(color_ostream &out)
{
    uint32_t before = color_ostream::console_error_count;
    out.printerr("error\n");
    return color_ostream::console_error_count - before;
}
}

TEST(ColorText, console_error_count) {
    fake_console console;
    EXPECT_EQ(errors_counted(console), 1);
    color_ostream_proxy proxy(console);
    EXPECT_EQ(errors_counted(proxy), 1);
    // ERR(category, out) wraps the proxy that Core::Update passes to plugins in another one
    color_ostream_proxy nested(static_cast<color_ostream &>(proxy));
    EXPECT_EQ(errors_counted(nested), 1);

    buffered_color_ostream buffer;
    EXPECT_EQ(errors_counted(buffer), 0);
    color_ostream_proxy buffer_proxy(buffer);
    EXPECT_EQ(errors_counted(buffer_proxy), 0);
}
