#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
dir=build-voice/commands
mkdir -p "$dir"
say -v Samantha -o "$dir/open.aiff" "Open Outlook."
say -v Samantha -o "$dir/filter.aiff" "Filter by unread messages."
swiftc voice/Shared/VoiceAudio.swift voice/Shared/SpokenCommand.swift native/voice/test-voice-pipe.swift -o "$dir/test-voice-pipe"
"$dir/test-voice-pipe" "${1:-Anees.app}" "$dir/open.aiff" "$dir/filter.aiff"
