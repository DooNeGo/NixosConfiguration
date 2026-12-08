# Rider Remote Development

The backend runs on `openclaw-npm` (Rider from `overlays/rider.nix`), the client is Gateway (`mathew`, `DooNeGo`). Both come from the same pin and must be the same release.

## How Gateway finds the backend

- `programs.jetbrains-remote` (`home-config/shared/rider.nix`) runs `<ide>/bin/<mainProgram>-remote-dev-server registerBackendLocationForGateway` on activation. That puts a symlink to the IDE root into `~/.cache/JetBrains/RemoteDev/userProvidedDist/`, and Gateway starts `bin/remote-dev-server.sh` from there.
- The package in `ides` therefore has to be `pkgs.jetbrains.rider`: the `riderFHS` wrapper has only `bin/rider`, so the activation fails on the missing `rider-remote-dev-server`, and the FHS root is not an IDE root.
- When Gateway offers to download an IDE instead of using the registered one, it unpacks a plain JetBrains tarball into `~/.local/share/JetBrains/Toolbox/apps/`. That copy has no nix wrapping; its `Rider.BackendHost` (self-contained .NET) exits with code 134 and "Couldn't find a valid ICU package". Pick the registered path (`/nix/store/…-rider-<version>/rider`) and delete the Toolbox copy and its symlink in `userProvidedDist`.

## Where the logs are

- Backend, on the host: `~/.cache/JetBrains/Rider<version>/log/` (`backend.*-err.log` holds the host process error, `idea.log` the IDE).
- Running sessions: `~/.cache/JetBrains/RemoteDev/recent/` (`idePath` says which IDE was started; a Toolbox path means the download above).
- Connections: `journalctl -u sshd`. An accepted login with no new Rider log means the client stopped before starting the IDE.
- Client, on the Mac: `~/Library/Logs/JetBrains/JetBrainsGateway<version>/idea.log`; the "error in the connection provider" message comes from there.

## Android emulator on the backend

The backend has no X display, so the emulator started from Rider cannot use GLX and falls back to software rendering (lavapipe and SwiftShader): about 5 fps and roughly 19 times the CPU of hardware rendering. `home-config/openclaw-npm/android-emulator.nix` patches the emulator of this user only:

- `ANDROID_EGL_ON_EGL=1` in the `emulator` wrapper makes gfxstream render through ANGLE on the NVIDIA Vulkan driver, which needs no display. `/run/opengl-driver/lib` is appended to `LD_LIBRARY_PATH` so the NVIDIA libraries load without a session environment.
- In that mode gfxstream still compiles its host shaders as desktop GLSL (`#version 330 core`); they fail on the GLES context and the screen stays black. `patch-gfxstream.py` rewrites the directive in `lib64/libgfxstream_backend.so` to `#version 300 es`, same length.
- Rider's Running Devices view streams frames over gRPC as RGB888 (fixed in the plugin's `EmulatorView`). `ColorBufferGl::readPixelsScaled` reads RGBA and converts to RGB only for the software renderers; for `host` it calls `glReadPixels(GL_RGB)`, which GLES rejects, and the view stays black while the emulator itself renders fine. The script replaces that renderer check (a `jne`) with NOPs so the conversion always runs. Both patches find their bytes by pattern; the build fails when a pattern is missing or matches more than once, so an emulator update cannot silently bring the black screen back.
- An AVD must have `hw.gpu.mode=host` in `~/.android/avd/<name>.avd/config.ini`: in `auto` mode the emulator decides the GPU is unusable and picks software rendering. An AVD created later starts with `auto`.

Check a running emulator: `adb shell dumpsys SurfaceFlinger | grep GLES:` names the NVIDIA GPU through ANGLE, not SwiftShader. A `-read-only` emulator keeps its disk overlay in `/tmp/android-<user>/` until it exits cleanly; stop it with `adb emu kill`, not `kill -9`, or the overlays (over 1 GB each) fill the `/tmp` tmpfs.

To tell the two black screens apart: `adb emu screenrecord screenshot /tmp/s.png` shows what the emulator renders, while the gRPC `getScreenshot` with `"format":"RGB888"` (`grpcurl` with `emulator/lib/emulator_controller.proto`, port and token from `$XDG_RUNTIME_DIR/avd/running/pid_<pid>.ini`) shows what Rider receives.
