# source this: Blood, and one Xcode for its compiler and linker (the SDK of the command line tools is newer than Xcode's linker).
export PATH="$HOME/.blood/bin:$PATH"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
