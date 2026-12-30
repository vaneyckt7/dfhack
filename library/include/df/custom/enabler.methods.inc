void zoom_display(df::zoom_commands command) {
    std::lock_guard<std::mutex> lock(async_zoom.mtx);
    async_zoom.vals.push_back(command);
    async_zoom.cv.notify_one();
}
