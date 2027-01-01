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
    for (auto& count : turns)
        tools.emplace_back([&] {
            while (!stop) {
                CoreSuspender suspend;
                ++count;
                std::this_thread::sleep_for(milliseconds(5));
            }
        });

    const auto deadline = steady_clock::now() + seconds(30);
    while (updates < 20 && steady_clock::now() < deadline)
        std::this_thread::sleep_for(milliseconds(1));
    EXPECT_GE(updates, 20);
    for (auto& count : turns)
        EXPECT_GT(count, 0);

    stop = true;
    for (auto& tool : tools)
        tool.join();
    game.join();
}

}
