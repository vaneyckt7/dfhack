#include "modules/Filesystem.h"
#include <gtest/gtest.h>
#include <filesystem>
#include <fstream>
#include <map>

TEST(Filesystem, listdir_recursive_symlink) {
    auto root = std::filesystem::temp_directory_path() / "dfhack_listdir_recursive_test";
    std::filesystem::remove_all(root);
    std::filesystem::create_directories(root / "list");
    std::ofstream(root / "target.lua") << "x";
    std::filesystem::create_symlink(root / "target.lua", root / "list" / "link.lua");

    std::map<std::filesystem::path, bool> files;
    int err = DFHack::Filesystem::listdir_recursive(root / "list", files, 10, false);
    std::filesystem::remove_all(root);

    EXPECT_EQ(err, 0);
    ASSERT_EQ(files.size(), 1);
    // the link's own name, not the path of its target
    EXPECT_EQ(files.begin()->first.string(), "link.lua");
    EXPECT_FALSE(files.begin()->second);
}
