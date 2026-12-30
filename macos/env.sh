# Source this on macOS: adds Blood to PATH and selects Xcode when installed.
export PATH="$HOME/.blood/bin:$PATH"
if [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
