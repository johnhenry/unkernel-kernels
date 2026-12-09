# Recipe of release vad23026-poll32-kbd

The build recipe exactly as used for release `vad23026-poll32-kbd`, kept as its record. It is `build-ad23026-poll32/` plus
`patches/linux-kwinput/` (kwinput's keyboard keeps 2048 events per evdev reader instead of 64, so a burst of up to 511 key presses
reaching the guest at once is not dropped) and the `cgdev` variant (`fragments/cgdev.config`). Paths in the scripts are those of the
project it was copied from: run `./build.sh net` (or `netfilter`) from this directory, output goes to `spike/altkernels/kbuild-out/`
under the directory above it. `patches/sdk/` is a change to the SDK's JavaScript, not to the kernel; it is here because the same
recipe builds the SDK package.
