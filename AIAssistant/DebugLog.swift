/// 生产日志只在 Debug 构建输出；@autoclosure 避免 Release 计算插值内容。
nonisolated func debugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    Swift.print(message())
    #endif
}
