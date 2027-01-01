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

    void SetUp() override
    {
        // no CoreSuspender is made on the render thread, so all of them are made on other threads here
        core->df_render_thread = std::this_thread::get_id();
        core->State = nullptr;
        Core::active_instance = core.get();
    }

    void TearDown() override
    {
        Core::active_instance = nullptr;
    }

    void runWaitingTools(CoreSuspenderBase& main_suspend)
    {
        core->runWaitingTools(main_suspend);
    }
};

// Threads that ask for the core again and again must not keep the game from its next update.
TEST_F(CoreSuspenderTest, BusyToolsDoNotStopTheGame) {
    std::atomic<bool> stop{false};
    std::vector<std::atomic<int>> turns(4);
    std::vector<std::thread> tools;
    std::atomic<int> updates{0};

    std::thread game([&] {
        MainSuspend main_suspend;
        main_suspend.lock();
        while (!stop) {
            std::this_thread::sleep_for(milliseconds(1));
            runWaitingTools(main_suspend);
            ++updates;
        }
        main_suspend.unlock();
    });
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
    game.join();
}

// A thread that asks too late for an update must be woken when that update ends, also if no other thread asks.
TEST_F(CoreSuspenderTest, LateToolGetsItsTurn) {
    std::atomic<bool> is_done{false};
    std::thread game([&] {
        MainSuspend main_suspend;
        main_suspend.lock();
        while (!is_done) {
            runWaitingTools(main_suspend);
            std::this_thread::sleep_for(milliseconds(1));
        }
        main_suspend.unlock();
    });

    // without the wake-up, `late` can still get its turn by luck
    for (int i = 0; i < 10; ++i) {
        std::atomic<bool> early_has_core{false};
        std::thread early([&] {
            CoreSuspender suspend;
            early_has_core = true;
            std::this_thread::sleep_for(milliseconds(40));
        });
        std::thread late([&] {
            while (!early_has_core)
                std::this_thread::sleep_for(milliseconds(1));
            std::this_thread::sleep_for(milliseconds(20));
            CoreSuspender suspend;
        });
        early.join();
        late.join();
    }
    is_done = true;
    game.join();
}

}
