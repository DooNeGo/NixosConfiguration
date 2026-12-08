# GPU rendering for the emulator on the display-less Rider backend: see docs/rider-remote.md.
final: prev:
let
  compose = prev.androidenv.composeAndroidPackages.override {
    callPackage =
      fn: args:
      let
        drv = final.callPackage fn args;
      in
      if builtins.isPath fn && baseNameOf fn == "emulator.nix" then
        drv.overrideAttrs (old: {
          nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ final.python3 ];
          postFixup = (old.postFixup or "") + ''
            python3 ${./patch-gfxstream.py} $out/libexec/android-sdk/emulator/lib64/libgfxstream_backend.so
            wrapProgram $out/libexec/android-sdk/emulator/emulator \
              --set-default ANDROID_EGL_ON_EGL 1 \
              --suffix LD_LIBRARY_PATH : /run/opengl-driver/lib
          '';
          passthru = (old.passthru or { }) // {
            eglPatched = true;
          };
        })
      else
        drv;
  };
in
{
  androidenv = prev.androidenv // {
    # Fail evaluation when nixpkgs no longer builds the emulator from emulator.nix and the patch is skipped.
    composeAndroidPackages =
      args:
      let
        composition = compose args;
      in
      if composition.emulator.eglPatched or false then
        composition
      else
        throw "android-emulator.nix: the emulator was not patched; nixpkgs changed how androidenv builds it";
  };
}
