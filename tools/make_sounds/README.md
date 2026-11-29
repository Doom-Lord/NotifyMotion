# make_sounds
Synthesises the 7 built-in alert tones (PRD §5.1) into `Resources/Sounds/` as 48 kHz mono 16-bit CAF.
Deterministic (byte-identical between runs). Output is own work, CC0.

    swift tools/make_sounds/make_sounds.swift Resources/Sounds

Spoken alerts ("Person detected", "Zone one", "Zone two") are deliberately not generated here:
Apple's system-voice licence forbids redistributing their output, so the app renders them on the
user's Mac with AVSpeechSynthesizer at first use and caches them in its container.
