import Darwin

#if CPP_LOG_AVAILABLE
typealias MacOSCppLogEmit = @convention(c) (
  Int32,
  UnsafePointer<CChar>,
  UnsafePointer<CChar>
) -> Void

let macOSCppLogEmit: MacOSCppLogEmit? = {
  guard
    let library = dlopen("@rpath/cpp_log.framework/cpp_log", RTLD_LAZY | RTLD_LOCAL),
    let symbol = dlsym(library, "cpp_log_emit")
  else {
    return nil
  }
  return unsafeBitCast(symbol, to: MacOSCppLogEmit.self)
}()
#endif
