#include "Core.h"
#include "RemoteClient.h"
#include "RemoteServer.h"

#include <gtest/gtest.h>

#include <atomic>
#include <chrono>
#include <thread>
#include <vector>

using namespace std::chrono;

namespace DFHack {

class CoreSuspenderTest : public testing::Test {
protected:
    struct MainSuspend : CoreSuspenderBase {};

    Core core;
    std::atomic<bool> stop{false};
    std::atomic<int> updates{0};
    std::thread game;

    void SetUp() override
    {
        // no CoreSuspender is made on the render thread, so all of them are made on other threads here
        core.df_render_thread = std::this_thread::get_id();
        core.State = nullptr;
        Core::active_instance = &core;

        game = std::thread([&] {
            MainSuspend main_suspend;
            main_suspend.lock();
            while (!stop) {
                std::this_thread::sleep_for(milliseconds(1));
                core.runWaitingTools(main_suspend);
                ++updates;
            }
            main_suspend.unlock();
        });
        // the game must have the core before the first tool asks for it
        while (updates == 0)
            std::this_thread::sleep_for(milliseconds(1));
    }

    void TearDown() override
    {
        stop = true;
        game.join();
        Core::active_instance = nullptr;
    }
};

// Threads that ask for the core again and again must not keep the game from its next update.
TEST_F(CoreSuspenderTest, BusyToolsDoNotStopTheGame) {
    std::vector<std::atomic<int>> turns(4);
    std::vector<std::thread> tools;

    const auto use_core = [](std::atomic<int>& count) {
        ++count;
        std::this_thread::sleep_for(milliseconds(5));
        CoreSuspender nested;    // must not wait for the game, because the game waits for this thread
    };
    for (int i = 0; i < 4; i += 2) {
        tools.emplace_back([&, i] {
            while (!stop) {
                CoreSuspender suspend;
                use_core(turns[i]);
            }
        });
        tools.emplace_back([&, i] {
            while (!stop) {
                ConditionalCoreSuspender suspend;
                if (suspend)
                    use_core(turns[i + 1]);
            }
        });
    }

    const auto deadline = steady_clock::now() + seconds(30);
    const auto wait_until = [&](auto done) {
        while (!done() && steady_clock::now() < deadline)
            std::this_thread::sleep_for(milliseconds(1));
        return done();
    };
    for (auto& count : turns)
        EXPECT_TRUE(wait_until([&] { return count > 0; }));
    const int updates_before = updates;
    EXPECT_TRUE(wait_until([&] { return updates >= updates_before + 20; }));

    stop = true;
    for (auto& tool : tools)
        tool.join();
}

// A thread that asks too late for an update must be woken when that update ends, also if no other thread asks.
TEST_F(CoreSuspenderTest, LateToolGetsItsTurn) {
    std::atomic<bool> is_asking{false};
    std::thread late;
    std::thread early([&] {
        CoreSuspender suspend;
        late = std::thread([&] {
            std::this_thread::sleep_for(milliseconds(20));
            is_asking = true;
            CoreSuspender suspend;
        });
        while (!is_asking)
            std::this_thread::sleep_for(milliseconds(1));
        std::this_thread::sleep_for(milliseconds(20));
    });
    early.join();
    late.join();
}

// A conditional tool that is refused must not keep the game waiting.
TEST_F(CoreSuspenderTest, RefusedToolDoesNotStopTheGame) {
    std::thread([&] {
        CoreSuspender suspend;
        // the first one asks in time, the second one is too late
        for (int i = 0; i < 2; ++i)
            std::thread([] {
                const auto start = steady_clock::now();
                EXPECT_FALSE(ConditionalCoreSuspender{});
                EXPECT_GE(steady_clock::now() - start, milliseconds(500));
            }).join();
    }).join();
    const int updates_before = updates;
    const auto deadline = steady_clock::now() + seconds(10);
    while (updates < updates_before + 2 && steady_clock::now() < deadline)
        std::this_thread::sleep_for(milliseconds(1));
    EXPECT_GE(updates, updates_before + 2);
}

// A client that has the game suspended can resume it, also while the request of another client waits for the core.
TEST_F(CoreSuspenderTest, ClientsDoNotWaitForEachOther) {
    constexpr int port = 5137;
    ASSERT_TRUE(ServerMain::listen(port).get());
    RemoteClient first, second;
    ASSERT_TRUE(first.connect(port));
    ASSERT_TRUE(second.connect(port));

    ASSERT_EQ(first.suspend_game(), 1);
    std::atomic<bool> second_has_core{false};
    std::thread waiting([&] {
        EXPECT_EQ(second.suspend_game(), 1);
        second_has_core = true;
        EXPECT_EQ(second.resume_game(), 0);
    });
    std::this_thread::sleep_for(milliseconds(200));    // its request waits for the core now
    EXPECT_FALSE(second_has_core);
    EXPECT_EQ(first.resume_game(), 0);
    waiting.join();
}

// When the game quits, block() waits for the request of the second client, which waits until the first one gives the
// core back. Keep this test last: nothing unblocks the server.
TEST_F(CoreSuspenderTest, QuittingEndsAllClients) {
    constexpr int port = 5138;
    ASSERT_TRUE(ServerMain::listen(port).get());
    RemoteClient first, second;
    ASSERT_TRUE(first.connect(port));
    ASSERT_TRUE(second.connect(port));

    ASSERT_EQ(first.suspend_game(), 1);
    std::thread waiting([&] { second.suspend_game(); });
    std::this_thread::sleep_for(milliseconds(200));    // its request waits for the core now
    ServerMain::block();
    waiting.join();
    std::thread([] { CoreSuspender suspend; }).join();    // both clients have given the core back
}

}
