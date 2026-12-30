#include "Console.h"

#include <gtest/gtest.h>

#include <string>
#include <sys/ioctl.h>
#include <thread>
#include <unistd.h>

using DFHack::Console;

TEST(Console, reads_piped_input) {
    int input[2];
    ASSERT_EQ(pipe(input), 0);
    ASSERT_EQ(write(input[1], "ls\nhelp", 7), 7); // the last line has no newline
    const int old_stdin = dup(STDIN_FILENO);
    dup2(input[0], STDIN_FILENO);
    close(input[0]);

    Console con;
    DFHack::CommandHistory history;
    std::string line;
    EXPECT_TRUE(con.init(true));
    EXPECT_EQ(con.lineedit("", line, history), 2);
    EXPECT_EQ(line, "ls");

    std::thread reader([&] { EXPECT_EQ(con.lineedit("", line, history), 4); });
    int unread;
    while (ioctl(STDIN_FILENO, FIONREAD, &unread) == 0 && unread > 0)
        std::this_thread::yield();
    con.print("x"); // hangs if the reader holds the lock while it waits for the rest of the line
    close(input[1]);
    reader.join();
    EXPECT_EQ(line, "help");
    // must not be an empty line, which would be read forever
    EXPECT_EQ(con.lineedit("", line, history), int(Console::SHUTDOWN));
    con.shutdown();

    dup2(old_stdin, STDIN_FILENO);
    close(old_stdin);
}
