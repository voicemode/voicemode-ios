# VoiceMode for iPhone

This is the source of the [VoiceMode](https://voicemode.dev) app: Delta Chat's iOS app, changed by VoiceMode since December 2026.
Delta Chat is (c) merlinux GmbH and contributors. It and our changes are under the licence in [LICENSE.md](../LICENSE.md).

What makes it ours is in `scripts/fm-variant.py`, and the lines marked `fm:` in the code. To build it, follow [Delta
Chat's README](../README.md), and before you open Xcode run:

    FM_NOTIFIER_KEY=scripts/fm/notifier-openpgp.pubkey python3 scripts/fm-variant.py

That puts our notifier's public key into the core (`src/push.rs`), the one constant of the core we change.

That is enough for the simulator. Apple gives an app's id to one team, so to run it on an iPhone, first put your own
team and your own id in place of `L54C96YAYH` and `dev.voicemode.app` everywhere in the tree. Questions:
hello@voicemode.dev.
