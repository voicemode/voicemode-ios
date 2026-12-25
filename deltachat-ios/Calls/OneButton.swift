import AVFoundation
import CallKit
import DcCore
import MediaPlayer
import UIKit

/// One-button calling: while nothing else plays, the headset's
/// play button calls the chat that OneButtonTarget names.
///
/// iOS sends a play press to the Now Playing app: the last app that played
/// audio with a non-mixable session and set `MPNowPlayingInfoCenter`.
/// `claim` makes VoiceMode that app by playing a moment of silence; another app
/// that plays takes the button away until the next claim. AudioController's
/// play and toggle targets call `press` when no voice message is loaded.
final class OneButton: NSObject, AVAudioPlayerDelegate {
    static let shared = OneButton()

    typealias Target = (accountId: Int, chatId: Int, name: String)

    private var silencePlayer: AVAudioPlayer?

    /// The saved target, if its account and chat still exist and the chat
    /// can still be written to.
    func target() -> Target? {
        guard let saved = OneButtonTarget.load() else { return nil }
        let accounts = DcAccounts.shared
        guard accounts.getAll().contains(saved.accountId) else { return nil }
        let chat = accounts.get(id: saved.accountId).getChat(chatId: saved.chatId)
        guard chat.isValid, chat.canSend else { return nil }
        return (saved.accountId, saved.chatId, chat.name)
    }

    /// Makes VoiceMode the Now Playing app, so the next play press comes here.
    /// Does nothing during a call, while a voice message is loaded, or while
    /// another app plays: claiming would stop its audio.
    func claim(_ reason: String) {
        guard let target = target() else {
            return log("claim (\(reason)) skipped: no target")
        }
        guard !CallManager.shared.isCalling() else {
            return log("claim (\(reason)) skipped: in a call")
        }
        guard !AudioController.hasBackgroundPlayback else {
            return log("claim (\(reason)) skipped: a voice message is loaded")
        }
        let session = AVAudioSession.sharedInstance()
        guard !session.isOtherAudioPlaying else {
            return log("claim (\(reason)) skipped: other audio is playing")
        }
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            let player = try AVAudioPlayer(data: OneButton.silence(seconds: 0.3))
            player.delegate = self
            silencePlayer = player
            AudioController.configureRemoteCommands()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = [
                MPMediaItemPropertyTitle: "Call \(target.name)",
                MPMediaItemPropertyArtist: "VoiceMode",
                MPNowPlayingInfoPropertyPlaybackRate: 0.0,
            ]
            guard player.play() else {
                silencePlayer = nil
                return log("claim (\(reason)) failed: the silence did not play")
            }
            log("claim (\(reason)): playing silence, target \(target.name) \(target.accountId):\(target.chatId)")
        } catch {
            silencePlayer = nil
            log("claim (\(reason)) failed: \(error)")
        }
    }

    /// A play or toggle press with no voice message loaded: ring the target.
    func press(_ command: String) -> MPRemoteCommandHandlerStatus {
        let app = UIApplication.shared
        log("press \(command): app state \(app.applicationState.rawValue), protected data \(app.isProtectedDataAvailable)")
        guard !CallManager.shared.isCalling() else {
            log("press ignored: already calling")
            return .commandFailed
        }
        guard let target = target() else {
            log("press ignored: no target")
            return .noActionableNowPlayingItem
        }
        // held while the call starts, so iOS does not suspend the app with
        // core's database locked mid-ring (0xdead10cc)
        var task = UIBackgroundTaskIdentifier.invalid
        let endTask = { [weak self] (why: String) in
            guard task != .invalid else { return }
            self?.log("ring task ends: \(why)")
            app.endBackgroundTask(task)
            task = .invalid
        }
        task = app.beginBackgroundTask(withName: "one-button ring") { endTask("expired") }
        guard ring(target) else {
            endTask("not placed")
            return .commandFailed
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { endTask("20 s") }
        return .success
    }

    /// CallManager's call observer: logs each change; a call that ended
    /// claims the button again, since CallKit's session took it.
    func callChanged(_ call: CXCall) {
        log("call changed: outgoing \(call.isOutgoing), connected \(call.hasConnected), ended \(call.hasEnded)")
        guard call.hasEnded else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.claim("call ended")
        }
    }

    private func ring(_ target: Target) -> Bool {
        let accounts = DcAccounts.shared
        if accounts.getSelected().id != target.accountId {
            guard accounts.select(id: target.accountId) else {
                log("ring refused: unknown account \(target.accountId)")
                return false
            }
            (UIApplication.shared.delegate as? AppDelegate)?.reloadDcContext()
        }
        let dcContext = accounts.getSelected()
        let dcChat = dcContext.getChat(chatId: target.chatId)
        guard dcChat.isValid else {
            log("ring refused: unknown chat \(target.chatId)")
            return false
        }
        if UIApplication.shared.applicationState == .active {
            log("ring: placing a call to \(dcChat.name)")
            CallManager.shared.placeOutgoingCall(dcContext: dcContext, dcChat: dcChat, hasVideoInitially: false)
        } else {
            // iOS refuses a background start (CallKit 6): ring this phone, a press answers
            log("ring: in the background, ringing this phone for \(dcChat.name)")
            CallManager.shared.ringSelf(dcContext: dcContext, dcChat: dcChat) { [weak self] error in
                self?.log(error.map { "self-ring refused: \($0)" } ?? "self-ring shown")
            }
        }
        return true
    }

    // MARK: - AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        silencePlayer = nil
        do {
            // a claim right after a call may have taken the session from audio
            // the call interrupted (a podcast): tell it that it may resume
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            log("silence done (\(flag)): session inactive, Now Playing kept")
        } catch {
            log("silence done (\(flag)): deactivating failed: \(error)")
        }
    }

    // MARK: - Log

    /// Each line goes to os_log. Debug builds also print it (devicectl's
    /// console) and append it to Library/Caches/onebutton.log, which
    /// `devicectl device copy from` reads off a phone over Wi-Fi.
    func log(_ line: String) {
        logger.info("🔘 \(line)")
        #if DEBUG
        let stamped = "\(OneButton.stamp.string(from: Date())) \(line)"
        print("🔘 \(stamped)")
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("onebutton.log")
        let data = Data((stamped + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            try? data.write(to: url)
        }
        #endif
    }

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    /// A mono 16-bit WAV of zeros.
    static func silence(seconds: Double) -> Data {
        let sampleRate: UInt32 = 44100
        let dataSize = UInt32(Double(sampleRate) * seconds) * 2
        var wav = Data()
        func put(_ text: String) { wav.append(contentsOf: Array(text.utf8)) }
        func put32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        func put16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        put("RIFF"); put32(36 + dataSize); put("WAVE")
        put("fmt "); put32(16); put16(1); put16(1); put32(sampleRate); put32(sampleRate * 2); put16(2); put16(16)
        put("data"); put32(dataSize)
        wav.append(Data(count: Int(dataSize)))
        return wav
    }
}
