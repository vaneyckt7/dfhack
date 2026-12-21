dfhack_plugin(smooth-scroll smooth-scroll.cpp)
target_include_directories(smooth-scroll PRIVATE ${SDL2_INCLUDE_DIRS})
dfhack_test(smooth-scroll-test test_glide.cpp)
