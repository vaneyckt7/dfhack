#include "Core.h"

#include <gtest/gtest.h>

#include <atomic>
#include <chrono>
#include <memory>
#include <thread>
#include <vector>

using namespace std::chrono;

namespace DFHack {

class CoreSuspenderTest : public testing::Test {
protected:
    struct MainSuspend : CoreSuspenderBase {
        MainSuspend() = default;
    };

    std::unique_ptr<Core> core = std::make_unique<Core>();
    std::atomic<bool> stop{false};
    std::atomic<int> updates{0};
    std::thread game;

    void SetUp() override
    {
        // no CoreSuspender is made on the render thread, so all of them are made on other threads here
        core->df_render_thread = std::this_thread::get_id();
        core->State = nullptr;
        Core::active_instance = core.get();

        game = std::thread([&] {
            MainSuspend main_suspend;
            main_suspend.lock();
            while (!stop) {
                std::this_thread::sleep_for(milliseconds(1));
                core->runWaitingTools(main_suspend);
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

}
