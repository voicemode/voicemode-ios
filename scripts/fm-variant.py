#!/usr/bin/env python3
"""Turn upstream deltachat-ios into our variant VoiceMode (dev.voicemode.app, team L54C96YAYH),
which installs beside upstream's Delta Chat. Idempotent: run it again after merging upstream."""
import plistlib, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ID, GROUP, DEEPLINK = "dev.voicemode.app", "group.dev.voicemode.app", "dev.voicemode.app.deeplink"
TEAM = __import__("os").environ.get("FM_TEAM", "L54C96YAYH")
# extension ids drop upstream's Dc prefix; tests keep theirs
SUFFIX = {".DcNotificationService": ".NotificationService", ".DcShare": ".Share", ".DcWidget": ".Widget"}
# the name on the home screen; Siri also knows it as "Voice Mode" (3.)
NAME = "VoiceMode"
# the version the store knows the app by. It is ours and only rises; to raise it, change it here and run this.
# Upstream writes Delta Chat's own version into the project at each release: that one is the core's, and
# Settings reads it from the core for its credit.
VERSION = "1.0"
RESTRICTED = ("com.apple.developer.usernotifications.filtering",          # needs Apple's approval
              "com.apple.developer.avfoundation.multitasking-camera-access",  # needs Apple's approval
              "com.apple.developer.associated-domains",                   # upstream's AASA names only their app; ours is below
              "com.apple.developer.icloud-container-identifiers",         # iCloud unused
              "com.apple.developer.ubiquity-kvstore-identifier")
changed = []

def text(path, pairs, regex=False):
    p = ROOT / path
    s = old = p.read_text()
    for a, b in pairs:
        s = re.sub(a, b, s, flags=re.S) if regex else s.replace(a, b)
    if s != old:
        p.write_text(s); changed.append(path)

def plist(path, fn):
    p = ROOT / path
    old = p.read_bytes()
    d = plistlib.loads(old)
    fn(d)
    new = plistlib.dumps(d, sort_keys=False)
    if new != old:
        p.write_bytes(new); changed.append(path)

# 1. the project: our bundle ids; no team (given at build time); the App Clip not built or embedded
text("deltachat-ios.xcodeproj/project.pbxproj", [
    (r"PRODUCT_BUNDLE_IDENTIFIER = chat\.delta(\.[A-Za-z]+)?;",
     lambda m: f"PRODUCT_BUNDLE_IDENTIFIER = {ID}{SUFFIX.get(m.group(1) or '', m.group(1) or '')};"),
    (r"DEVELOPMENT_TEAM = (?:8Y86453UA8|\"\");", f"DEVELOPMENT_TEAM = {TEAM};"),
    (r"\n\t+648BA1D12F9A320E007B1FDE /\* PBXTargetDependency \*/,", ""),
    (r"\n\t+(648BA1CF2F9A320E007B1FDE|DCA0000D2CF72AA1009AF551) /\* DcAppClip\.app in Embed App Clips \*/,", ""),
    # the files are ours by name too: Xcode's Organizer, the .ipa and a crash log show them. The Swift module keeps
    # upstream's name, which the storyboards, the tests and the bridging header use.
    (r"(PRODUCT_BUNDLE_IDENTIFIER = " + re.escape(ID) + r";\n(\t+))PRODUCT_NAME = \"\$\(TARGET_NAME\)\";",
     rf"\1PRODUCT_MODULE_NAME = deltachat_ios;\n\2PRODUCT_NAME = {NAME};"),
    (r"/deltachat-ios\.app/\$\(BUNDLE_EXECUTABLE_FOLDER_PATH\)/deltachat-ios\"",
     f"/{NAME}.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/{NAME}\""),
    (r"path = \"deltachat-ios\.app\"", f"path = {NAME}.app"), (r"/\* deltachat-ios\.app", f"/* {NAME}.app"),
    (r"PRODUCT_NAME = \"Delta Chat\"", f"PRODUCT_NAME = {NAME}Share"),
    (r"path = \"Delta Chat\.appex\"", f"path = {NAME}Share.appex"), (r"/\* Delta Chat\.appex", f"/* {NAME}Share.appex"),
    (r"MARKETING_VERSION = [0-9.]+;", f"MARKETING_VERSION = {VERSION};"),
], regex=True)
for scheme in ("deltachat-ios", "DcNotificationService", "DcWidgetExtension"):
    text(f"deltachat-ios.xcodeproj/xcshareddata/xcschemes/{scheme}.xcscheme", [
        ('BuildableName = "deltachat-ios.app"', f'BuildableName = "{NAME}.app"')])
text("scripts/install-with-airdrop-to-trollstore.sh", [("deltachat-ios.app", f"{NAME}.app"), ("deltachat-ios.ipa", f"{NAME}.ipa")])

# 2. entitlements: our app group; drop what our team can't sign
def ents(d):
    for k in RESTRICTED:
        d.pop(k, None)
    for k in ("com.apple.security.application-groups", "keychain-access-groups"):
        if k in d:
            d[k] = [v.replace("group.chat.delta.ios", GROUP) for v in d[k]]
for e in ("deltachat-ios/DcWidget.entitlements",
          "DcShare/DcShare.entitlements",
          "DcNotificationService/DcNotificationService.entitlements"):
    plist(e, ents)
# a tap on an invite at our address opens the app (FmInvite.swift); the App ID needs Associated Domains
def app_ents(d):
    ents(d)
    # a call's notice names the caller (CallKit.swift). Time Sensitive is ticked on the App ID too, and not
    # used: the notice must not be louder than a call, which a Focus silences
    d["com.apple.developer.usernotifications.communication"] = True
    # last: ents() took upstream's out, so this one is written at the end each time
    d["com.apple.developer.associated-domains"] = ["applinks:i.voicemode.dev"]
plist("deltachat-ios/deltachat-ios.entitlements", app_ents)

# 2b. the App Clip: its parent and group are ours. Its appclips:i.delta.chat domain and whether it ships
#     are undecided: left as they are.
def clip_ents(d):
    if "com.apple.developer.parent-application-identifiers" in d:
        d["com.apple.developer.parent-application-identifiers"] = ["$(AppIdentifierPrefix)" + ID]
    if "com.apple.security.application-groups" in d:
        d["com.apple.security.application-groups"] = [GROUP if v == "group.chat.delta.ios" else v
                                                      for v in d["com.apple.security.application-groups"]]
plist("DcAppClip/DcAppClip.entitlements", clip_ents)
text("DcAppClip/AppClipApp.swift", [('"group.chat.delta.ios"', f'"{GROUP}"')])

# 3. Info.plist: our name; leave openpgp4fpr/dcaccount/dclogin/chat.delta to upstream's app; our deeplink
def info(d):
    d["CFBundleDisplayName"] = NAME
    # Ink & Seal is a dark look: the app is always dark (7.)
    d["UIUserInterfaceStyle"] = "Dark"
    # Siri also hears the name said as two words
    d["INAlternativeAppNames"] = [{"INAlternativeAppName": "Voice Mode",
                                   "INAlternativeAppNamePronunciationHint": "voice mode"}]
    # SiriKit asks the app delegate for an intent handler (application(_:handlerFor:))
    # only in an app that supports multiple scenes: without this, Siri says the app
    # "hasn't added support for that". On iPhone the app still shows one scene.
    d.setdefault("UIApplicationSceneManifest", {})["UIApplicationSupportsMultipleScenes"] = True
    types = []
    for t in d.get("CFBundleURLTypes", []):
        schemes = [s for s in t.get("CFBundleURLSchemes", [])
                   if s not in ("chat.delta", "openpgp4fpr", "dcaccount", "dclogin")]
        schemes = [DEEPLINK if s == "chat.delta.deeplink" else s for s in schemes]
        if not schemes:
            continue
        t["CFBundleURLSchemes"] = schemes
        if t.get("CFBundleURLName") == "chat.delta.deeplink":
            t["CFBundleURLName"] = DEEPLINK
        if t.get("CFBundleURLName") == "chat.delta.mailto":  # a label only; the scheme is mailto
            t["CFBundleURLName"] = f"{ID}.mailto"
        types.append(t)
    d["CFBundleURLTypes"] = types
    # which build this is, shown beside the version: a dev build passes FM_BUILD_STAMP to xcodebuild; a store build passes none, so it is empty
    d["FMBuildStamp"] = "$(FM_BUILD_STAMP)"
plist("deltachat-ios/Info.plist", info)

# 3b. the share sheet: our share extension shows as our name, not as a second "Delta Chat" beside upstream's.
#     This is the name a person reads; the file's own name is with the project, above.
def share_name(d):
    d["CFBundleDisplayName"] = NAME
plist("DcShare/Info.plist", share_name)

# 4. Swift literals: the app group, the deeplink scheme, and the Darwin notification names (system-wide:
#    with both apps installed, a shared name would let upstream's extension hear our app as running)
for f in sorted(ROOT.glob("**/*.swift")):
    rel = str(f.relative_to(ROOT))
    if rel.startswith(("Pods/", "DcAppClip/", "DcTests/", "DcUITests/")) or "/libraries/" in rel:
        continue
    text(rel, [('group.chat.delta.ios', GROUP),
               ('chat.delta.deeplink', DEEPLINK),
               ('"chat.delta.app_running_', f'"{ID}.app_running_'),
               ('subsystem = "chat.delta"', f'subsystem = "{ID}"'),
               ('DispatchQueue(label: "chat.delta.', f'DispatchQueue(label: "{ID}.'),  # a crash log shows it
               ('"deltachat-log.txt"', '"voicemode-log.txt"')])  # the file a person shares

# 5. the team: KeychainManager hard-codes it as the prefix of the shared keychain group; DcCore's project names it, and its own ID.
#    FM_TEAM overrides the personal team.
team = TEAM
text("DcCore/DcCore.xcodeproj/project.pbxproj", [(r"DEVELOPMENT_TEAM = [A-Z0-9]+;", f"DEVELOPMENT_TEAM = {TEAM};"),
     (r"PRODUCT_BUNDLE_IDENTIFIER = chat\.delta\.DcCore;", f"PRODUCT_BUNDLE_IDENTIFIER = {ID}.DcCore;")], regex=True)
if team:
    text("DcCore/DcCore/Helper/KeychainManager.swift",
         [(r'private static let teamId = "[A-Z0-9]*"', f'private static let teamId = "{team}"')], regex=True)

# 6. our push notifier: core encrypts the device token to the notifier's OpenPGP key (push.rs). FM_NOTIFIER_KEY
#    names an armored public key (rsop extract-cert); it replaces Delta's key in the submodule's working tree.
key_file = __import__("os").environ.get("FM_NOTIFIER_KEY", "")
if key_file:
    key = Path(key_file).expanduser().read_text().strip()
    if not (key.startswith("-----BEGIN PGP PUBLIC KEY BLOCK-----") and key.endswith("-----END PGP PUBLIC KEY BLOCK-----")):
        sys.exit(f"FM_NOTIFIER_KEY: {key_file} is not one armored public key block")
    if '"' in key or "\\" in key:
        sys.exit(f"FM_NOTIFIER_KEY: {key_file} holds a quote or backslash")
    text("deltachat-ios/libraries/deltachat-core-rust/src/push.rs",
         [(r'const NOTIFIERS_PUBLIC_KEY: &str = "-----BEGIN PGP PUBLIC KEY BLOCK-----.*?-----END PGP PUBLIC KEY BLOCK-----";',
           lambda m: f'const NOTIFIERS_PUBLIC_KEY: &str = "{key}";')], regex=True)

# 7. VoiceMode's marks: the icons of the first VoiceMode app (red to the edges, ink corners in dark), and Ink & Seal: gold for the tint and the call, ink for
#    the backgrounds, a gold-tinted bubble for my own messages.
for icon in ("appicon-any.png", "appicon-dark.png", "appicon-tinted.png"):
    src, dst = ROOT / "scripts/fm" / icon, ROOT / "deltachat-ios/Assets.xcassets/AppIcon.appiconset" / icon
    if src.exists() and (not dst.exists() or dst.read_bytes() != src.read_bytes()):
        dst.write_bytes(src.read_bytes()); changed.append(str(dst.relative_to(ROOT)))
text("DcCore/DcCore/Helper/DcColors.swift", [
    ('actionCellBackgroundDark               = #colorLiteral(red: 0.1031623408, green: 0.1083367988, blue: 0.1185036376, alpha: 1)',
     'actionCellBackgroundDark               = UIColor(hexString: "1c2128") // fm: Ink & Seal elev'),
    ('public static let primary = UIColor.systemBlue', 'public static let primary = UIColor(hexString: "E8B90F") // fm: Ink & Seal gold'),
    ('dark: UIColor.systemBlue)', 'dark: UIColor(hexString: "E8B90F"))'),
    ('dark: UIColor.init(hexString: "224508"))', 'dark: UIColor.init(hexString: "2a2410")) // fm: my bubble, gold tint'),
    ('dark: .black)\n    public static let contactCellBackgroundColor',
     'dark: UIColor(hexString: "161b22")) // fm: surface\n    public static let contactCellBackgroundColor'),
])
# pure black: a regex that skips a line already marked, so a second run
# leaves it alone (a plain replace doubled the comment past SwiftLint's 200)
text("DcCore/DcCore/Helper/DcColors.swift", [
    (r"(public static let (?:contactCell|default|chat)BackgroundColor = UIColor\.themeColor\(light: \.white, dark: \.black\))(?! // fm:)",
     r"\1 // fm: pure black for OLED; raised layers stay grey")], regex=True)
text("deltachat-ios/SceneDelegate.swift", [
    (r"( +)window\.backgroundColor = UIColor\.systemBackground\n(?! +window\.tintColor)",
     r"\g<0>\1window.tintColor = DcColors.primary // fm: Ink & Seal's gold tint\n")], regex=True)

# 7c. the gold button's words are ink, not white: white on #E8B90F reads 1.9:1, black 11:1
text("DcCore/DcCore/Extensions/UIButton+Extensions.swift", [
    ('let config = UIButton.Configuration.filled()\n        applyStyle(config)',
     'var config = UIButton.Configuration.filled()\n        config.baseForegroundColor = .black // fm: ink on gold, 11:1\n        applyStyle(config)'),
    # the second button's words soft, not white: #b8c0c8, 7.5:1 on its grey.
    # Both buttons already share one font and size (applyStyle: .medium); white on grey only reads heavier.
    ('let config = UIButton.Configuration.bordered()\n        applyStyle(config)',
     'var config = UIButton.Configuration.bordered()\n        config.baseForegroundColor = UIColor(hexString: "b8c0c8") // fm: soft, not white\n        applyStyle(config)'),
])

# 7b. what still said Delta: the welcome shows the seal,
#     our name and what it is for; the chat ground is plain, ink or paper; every avatar is elev with a gold initial;
#     the sent time and ticks on a gold bubble are muted, not green; Settings names the app.
#     The two JPEGs come from scripts/fm/make-icons.sh; the welcome-logo PNGs are copies of
#     the dc_icon files, and make-icons.sh does not draw them.
def copy(src, dst):
    src, dst = ROOT / src, ROOT / dst
    if src.exists() and (not dst.exists() or dst.read_bytes() != src.read_bytes()):
        dst.write_bytes(src.read_bytes()); changed.append(str(dst.relative_to(ROOT)))
for n in (1, 2, 3):
    copy(f"scripts/fm/welcome-logo-{n}x.png", f"deltachat-ios/Assets.xcassets/dc_logo.imageset/dc_icon_{n}x.png")
copy("scripts/fm/background-ink.jpg", "deltachat-ios/Assets.xcassets/background_dark.imageset/background_hd_dark-1.jpg")
copy("scripts/fm/background-paper.jpg", "deltachat-ios/Assets.xcassets/background_light.imageset/background_hd.jpg")
# the welcome's words go in the English strings, not the code: DcUITests reads the same keys (testDeletingProfile)
text("deltachat-ios/en.lproj/Localizable.strings", [
    ('"welcome_desktop" = "Welcome to Delta Chat";', f'"welcome_desktop" = "Welcome to {NAME}";'),
    ('"welcome_chat_over_email" = "Secure Decentralized Chat";', '"welcome_chat_over_email" = "Talk to your agents";'),
])
# the widget gallery's line names the app in every language;
# fa and my spell Delta Chat in their own script
for lp in sorted((ROOT / "deltachat-ios").glob("*.lproj/Localizable.strings")):
    text(str(lp.relative_to(ROOT)), [(r'(?m)^("shortcuts_widget_description" = "[^\n]*?)(?:Delta Chat|دلتاچت|ဒယ်လ်တာချတ်)',
                                     rf"\g<1>{NAME}")], regex=True)
# strings that ask for upstream's donations and statistics, which this app never does. Six no code reads: out.
# Two the code hands to the core, which would else say its own English with Delta's name: kept in the English file
# alone, in our words (String.localized falls back to it from every language).
UNUSED = ("delta_chat_homepage", "send_stats_to_devs", "stats_confirmation_dialog", "stats_device_message",
          "stats_thanks", "update_2_6_end")
OURS = {"donate_device_msg": f"Thank you for using {NAME}.",
        "stats_msg_body": f"The attachment contains anonymous usage statistics of {NAME}."}
for lp in sorted((ROOT / "deltachat-ios").glob("*.lproj/Localizable.strings")):
    english = lp.parent.name == "en.lproj"
    drop = UNUSED if english else UNUSED + tuple(OURS)
    text(str(lp.relative_to(ROOT)), [(rf'(?m)^"(?:{"|".join(drop)})" = "[^\n]*";\n', "")]
         + ([(rf'(?m)^"{k}" = "[^\n]*";$', f'"{k}" = "{v}";') for k, v in OURS.items()] if english else []), regex=True)
text("DcCore/DcCore/Helper/DcColors.swift", [
    ('public static let checkmarkGreen = UIColor.themeColor(light: UIColor.rgb(red: 112, green: 177, blue: 92))',
     'public static let checkmarkGreen = UIColor(hexString: "8b949e") // fm: Ink & Seal muted, on gold'),
])
text("deltachat-ios/View/InitialsBadge.swift", [
    ('label.textColor = UIColor.white', 'label.textColor = DcColors.primary // fm: Ink & Seal: a gold initial'),
    ('public func setColor(_ color: UIColor) {\n        backgroundColor = color\n',
     'public func setColor(_ color: UIColor) {\n        backgroundColor = UIColor(hexString: "1c2128") // fm: Ink & Seal elev, for everyone\n'),
])
# the permission prompts (the microphone's above all) name the app: Info.plist, and its English strings
def usage_names(d):
    for k, v in d.items():
        if k.endswith("UsageDescription") and isinstance(v, str):
            d[k] = v.replace("Delta Chat", NAME)
plist("deltachat-ios/Info.plist", usage_names)
text("deltachat-ios/en.lproj/InfoPlist.strings", [('= "Delta Chat ', f'= "{NAME} ')])
text("deltachat-ios/Controller/Settings/SettingsViewController.swift", [
    ('var appNameAndVersion = "Delta Chat"', f'var appNameAndVersion = "{NAME}" // fm'),
])
# the build stamp after the version in Settings' footer, when the build has one (3.); a regex that skips
# a file already changed, so a second run adds nothing
text("deltachat-ios/Controller/Settings/SettingsViewController.swift", [
    (r'appNameAndVersion \+= " v" \+ appVersion\n( +)\}\n(?! +if let stamp)',
     r'\g<0>\1if let stamp = Bundle.main.infoDictionary?["FMBuildStamp"] as? String, !stamp.isEmpty {\n'
     r'\1    appNameAndVersion += " (" + stamp + ")" // fm: which dev build; a store build has none\n\1}\n')], regex=True)

# 7d. the new-chat "+" (iOS 26's prominent style fills it
#     gold) gets an ink glyph; and one ink per screen: tables sit on ink, so #000 is left only to the call screen.
text("deltachat-ios/Controller/ChatListViewController.swift", [
    ('let button = UIBarButtonItem(image: UIImage(systemName: "plus"), style: style,',
     'let plus = style == .plain ? UIImage(systemName: "plus") // fm: an ink glyph on the gold fill\n'
     '            : UIImage(systemName: "plus")?.withTintColor(UIColor(hexString: "0d1117"), renderingMode: .alwaysOriginal)\n'
     '        let button = UIBarButtonItem(image: plus, style: style,'),
])
text("deltachat-ios/SceneDelegate.swift", [
    (r"( +)window\.tintColor = DcColors\.primary // fm: Ink & Seal's gold tint\n(?! +UITableView\.appearance)",
     r"\g<0>\1UITableView.appearance().backgroundColor = DcColors.defaultBackgroundColor // fm: one ink; #000 is the call's\n")], regex=True)

#     The views that asked for the system black (the chat list's space under its rows, the window behind the
#     bars, the app picker, the onboarding) ask for ink; two files do not import DcCore, so they spell it.
for path, old in (("deltachat-ios/SceneDelegate.swift", "window.backgroundColor = UIColor.systemBackground"),
                  ("deltachat-ios/AppDelegate.swift", "backgroundColor = UIColor.systemBackground"),
                  ("deltachat-ios/Controller/ChatListViewController.swift", "backgroundColor = UIColor.systemBackground"),
                  ("deltachat-ios/Chat/Apps/AppPickerViewController.swift", "backgroundColor = .systemBackground"),
                  ("deltachat-ios/Chat/Apps/RecentWebxdcAppsViewController.swift", "backgroundColor = .systemBackground")):
    text(path, [(old, old.replace("UIColor.systemBackground", "DcColors.defaultBackgroundColor")
                         .replace(".systemBackground", "DcColors.defaultBackgroundColor"))])
for path in ("deltachat-ios/Chat/Apps/WebxdcStoreViewController.swift",
             "deltachat-ios/Controller/ProfileSetup/InstantOnboardingView.swift"):
    text(path, [("backgroundColor = .systemBackground",
                 "backgroundColor = UIColor(red: 13 / 255, green: 17 / 255, blue: 23 / 255, alpha: 1) // fm: ink")])

print("\n".join(changed) if changed else "nothing to change", file=sys.stderr)
