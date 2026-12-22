when defined(windows):
  proc install*() = discard
else:
  import std/posix

  proc onSignal(sig: cint) {.noconv.} =
    let msg = "diskfull: interrupted\n"
    discard write(cint(2), unsafeAddr msg[0], msg.len)
    exitnow(130)

  proc install*() =
    # `signal` returns the previous handler on some Nim versions, nothing on others.
    template install(sig: cint) =
      when typeof(signal(sig, onSignal)) is void: signal(sig, onSignal)
      else: discard signal(sig, onSignal)
    install(SIGINT)
    install(SIGTERM)
