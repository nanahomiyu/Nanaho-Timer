#if os(iOS)
import UIKit
#else
import AppKit
#endif

/**
 * Her start call in battle practice:
 * audio and a subtitle only, never her figure (the practice field is the
 * player's whole screen, and her body over the cards would cover the calls
 * the round is about). The one practice event with a battle trigger is the
 * round's start (`MascotVoiceRules.PracticeEvent`): the call plays at that
 * instant, after the countdown, picked by the round's seed and passed through
 * `callAllowed` when it is due. Only her manifest is read (no figure, no
 * texture); a build without her stays silent.
 */
@MainActor
final class MascotPracticeVoice {
    private let stage: PracticeStage
    private let voice = MascotAudioVoice()
    private let elapsed: () -> Int64
    private let schedule: MascotCallAlarm.Schedule
    private var pending: (allowed: () -> Bool, speak: () -> Void)?
    private var cancelWake: (() -> Void)?
    private var pages: [DispatchWorkItem] = []

    init(stage: PracticeStage, schedule: MascotCallAlarm.Schedule? = nil, elapsed: @escaping () -> Int64) {
        self.stage = stage
        self.schedule = schedule ?? MascotCallAlarm.mainQueue
        self.elapsed = elapsed
    }

    func armStart(seed: Int64, locale: String, allowed: @escaping () -> Bool) {
        stop()
        guard MascotAssets.bundled, let folder = MascotAssets.folder, let manifest = MascotAssets.manifest,
              let moment = MascotVoiceRules.PracticeEvent.roundStart.moment,
              let id = MascotVoiceRules.call(manifest.clips, moment: moment, seed: seed),
              let clip = manifest.clipById[id] else { return }
        let url = folder.appendingPathComponent(clip.file)
        armStart(allowed: allowed) { [weak self] in
            self?.play(clip, url: url, locale: locale)
        }
    }

    func armStart(allowed: @escaping () -> Bool, speak: @escaping () -> Void) {
        pending = (allowed, speak)
        realign()
    }

    /// Setup consumes some countdown time. A sync step can move Go in
    /// either direction, and a delayed wake can miss it altogether.
    func realign() {
        guard let pending else { return }
        cancelWake?()
        let ms = elapsed()
        if ms < 0 {
            cancelWake = schedule(-ms) { [weak self] in self?.realign() }
            return
        }
        cancelWake = nil
        self.pending = nil
        guard pending.allowed(), stage.scene.banner(elapsed()) == PracticeScene.bannerGo else { return }
        pending.speak()
    }

    private func play(_ clip: MascotClipMeta, url: URL, locale: String) {
        let text = clip.pages[locale] ?? clip.pages["en"] ?? []
        guard voice.play(url, from: 0, ended: { [weak self] in self?.ended() }) else { return }
        MascotMeasure.said(url.deletingPathExtension().lastPathComponent, "practice")
        for (i, line) in text.enumerated() {
            // Japanese and Chinese break between phrases only.
            let page = Phrases.phrased(line, tag: locale)
            let at = i == 0 ? 0 : (i - 1 < clip.turns.count ? clip.turns[i - 1] : 0)
            let item = DispatchWorkItem { [weak self] in self?.show(page) }
            pages.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + at, execute: item)
        }
    }

    func show(_ page: String) {
        stage.say(page, fade: 0.16)
        #if os(iOS)
        UIAccessibility.post(notification: .announcement, argument: Phrases.plain(page))
        #else
        stage.announce(Phrases.plain(page))
        #endif
    }

    private func ended() {
        let item = DispatchWorkItem { [weak self] in self?.stage.say(nil, fade: 0.16) }
        pages.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }

    /// Ends a call in flight or armed (a round ends, the app leaves the foreground).
    func stop() {
        cancelWake?()
        cancelWake = nil
        pending = nil
        for p in pages { p.cancel() }
        pages.removeAll()
        voice.stop()
        stage.say(nil, fade: 0)
    }
}
