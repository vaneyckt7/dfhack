#include "MemAccess.h"
#include <gtest/gtest.h>
#include <cstdio>
#include <fstream>
#include <string>
#include <vector>

TEST(Process, getMemRanges) {
    std::string path = testing::TempDir() + "dfhack-test-maps";
    std::ofstream(path)
        // box64 before v0.4.5-2: the name is on the line after the range
        << "1000-2000 r-xp 00000000 00:00 0 \n        /df/libg_src_lib.so\n"
        << "2000-3000 rw-p 00000000 00:00 0 \n        /df/libg_src_lib.so\n"
        // does not fit in the read buffer
        << "3000-4000 r--p 00000000 103:02 7        /" << std::string(1100, 'z') << "\n"
        << "4000-5000 rw-p 00000000 00:00 0 \n";

    std::vector<DFHack::t_memrange> ranges;
    DFHack::Process::getMemRanges(ranges, path.c_str());
    std::remove(path.c_str());

    ASSERT_EQ(ranges.size(), 4);
    EXPECT_STREQ(ranges[0].name, "/df/libg_src_lib.so");
    EXPECT_STREQ(ranges[1].name, "/df/libg_src_lib.so");
    EXPECT_EQ(ranges[1].base, ranges[0].start);
    EXPECT_EQ(ranges[2].name[0], '/'); // not replaced by the rest of its line
    EXPECT_STREQ(ranges[3].name, "");
    EXPECT_EQ(ranges[3].base, ranges[3].start);
}
