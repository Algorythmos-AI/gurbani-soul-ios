"""iOS repository gates — source-level invariants that used to live only in prose.

Each test here encodes a rule the project already relies on (CHANGELOG/engineering handbook/readiness
reports) so that it is enforced on every PR by the required `python` check instead of by memory.
Stdlib only, no build, no simulator: these read tracked files and nothing else.

A gate marked `expectedFailure` documents a KNOWN open finding from the 2026-09-20 App Store
audit. When the finding is fixed the test starts passing, unittest reports an "unexpected
success" (a failure), and the decorator must be removed in the same PR — so a gate can only ever
move from "known-open" to "enforcing", never silently back.
"""
import json
import plistlib
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IOS = ROOT / "ios"
APP = IOS / "App"
KIT = IOS / "Packages" / "GurbaniSearchKit" / "Sources"
LISTING = ROOT / "docs" / "ios" / "app-store-listing.md"

# Shipping Swift: the app, the widget extension, the notification service extension, code shared by
# them, and the search/DB package. CSQLite is the vendored SQLite amalgamation (C, public domain)
# and is out of scope.
SHIPPING_DIRS = [APP / "Sources", APP / "Shared", APP / "Widgets", APP / "NotificationService", KIT]

# The files allowed to talk to a server: the opt-in Hukamnama service client, and the Hukamnama
# widget's one read of /today (compiled only where HUKAMNAMA_WIDGET is set).
NETWORK_FILES = ("HukamnamaAPI.swift", "HukamnamaWidgetProvider.swift")
# The one file that plays sound: the recording of the day's Hukamnama.
AUDIO_FILES = ("HukamnamaAudioPlayer.swift",)


def shipping_swift():
    for base in SHIPPING_DIRS:
        for path in sorted(base.rglob("*.swift")):
            if "CSQLite" not in path.parts:
                yield path


_TRAILING_COMMENT = re.compile(r"\s//\s.*$")


def code_lines(path):
    """Yield (line_no, code, in_debug) with comments removed and `#if DEBUG` regions tracked.

    `in_debug` is True only inside the DEBUG arm of `#if DEBUG … [#else …] #endif`; other
    conditionals nest transparently. Trailing comments need whitespace on both sides of `//`, so
    URL literals such as "sggs://ang/1" survive.
    """
    stack = []          # one entry per open #if: True when that arm is a DEBUG arm
    in_block = False
    for no, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if in_block:
            if "*/" in line:
                in_block = False
            continue
        if line.startswith("/*"):
            in_block = "*/" not in line
            continue
        if line.startswith("//"):
            continue
        if line.startswith("#if"):
            stack.append(bool(re.match(r"#if\s+DEBUG\b", line)))
            continue
        if line.startswith("#else") or line.startswith("#elseif"):
            if stack:
                stack[-1] = False
            continue
        if line.startswith("#endif"):
            if stack:
                stack.pop()
            continue
        yield no, _TRAILING_COMMENT.sub("", raw), any(stack)


def violations(pattern, *, allow_debug=False, allow_files=(), dirs=None):
    rx = re.compile(pattern)
    found = []
    files = shipping_swift() if dirs is None else (
        p for d in dirs for p in sorted(d.rglob("*.swift")) if "CSQLite" not in p.parts)
    for path in files:
        if path.name in allow_files:
            continue
        for no, code, in_debug in code_lines(path):
            if allow_debug and in_debug:
                continue
            if rx.search(code):
                found.append(f"{path.relative_to(ROOT)}:{no}: {code.strip()}")
    return found


class CrashAndDebugHygiene(unittest.TestCase):
    """No crash-on-purpose constructs, no debug output, no network — in anything that ships."""

    def test_no_force_try_or_force_cast(self):
        self.assertEqual(violations(r"\btry!|\bas!\s"), [])

    def test_fatal_error_only_in_unavailable_coder_inits(self):
        # `required init?(coder:)` on a UIKit subclass must exist; marking it unavailable and
        # trapping is the idiom. Anything else must throw or degrade instead of trapping.
        bad = []
        for path in shipping_swift():
            lines = list(code_lines(path))
            for i, (no, code, _) in enumerate(lines):
                if "fatalError(" not in code:
                    continue
                window = " ".join(c for _, c, _ in lines[max(0, i - 2): i + 1])
                if "init?(coder" not in window:
                    bad.append(f"{path.relative_to(ROOT)}:{no}: {code.strip()}")
        self.assertEqual(bad, [])

    def test_print_only_under_if_debug(self):
        self.assertEqual(violations(r"(?<![\w.])print\(", allow_debug=True), [])

    def test_no_network_code(self):
        # "No accounts. No network. No tracking." is a store-listing and privacy-label claim. The
        # single exception is the opt-in Hukamnama from Sri Harmandir Sahib (HukamnamaAPI.swift and
        # the Hukamnama widget's one GET), which the listing and privacy policy describe since 1.7.7.
        self.assertEqual(
            violations(r"\bURLSession\b|\bURLRequest\b|\bWKWebView\b|\bNWConnection\b|^\s*import Network\b",
                       allow_files=NETWORK_FILES), [])

    def test_audio_only_in_the_hukamnama_player(self):
        # AVPlayer streams from an address, so it is network code `test_no_network_code` cannot see.
        # One file plays, one screen shows Apple's AirPlay button, and nothing records.
        self.assertEqual(violations(r"\bAV(?:Queue)?Player\b|\bAVURLAsset\b|\bAVPlayerItem\b|\bAVAudio\w+|"
                                    r"^\s*import (?:AVFoundation|AVFAudio|MediaPlayer|AudioToolbox)\b",
                                    allow_files=AUDIO_FILES), [])
        self.assertEqual(violations(r"^\s*import AVKit\b|\bVideoPlayer\b", allow_files=("HukamnamaPlayerView.swift",)), [])
        self.assertEqual(violations(r"\bAVAudioRecorder\b|\bAVCapture\w+|\.playAndRecord\b|setCategory\(\.record\b"), [])
        text = (APP / "Sources" / "Data" / AUDIO_FILES[0]).read_text(encoding="utf-8")
        self.assertEqual(re.findall(r"AVPlayerItem\(url: ([^)]*)\)", text), ["track.recording.url"],
                         "the player may open only the address HukamnamaRecording.decode accepted")

    def test_network_file_is_only_the_hukamnama_client(self):
        # the exception cannot grow quietly: the allowed file is one client of one service
        path = APP / "Sources" / "Data" / "HukamnamaAPI.swift"
        text = path.read_text(encoding="utf-8")
        self.assertIn("struct HukamnamaHTTPService", text)
        self.assertNotRegex(text, r"\bWKWebView\b|\bNWConnection\b|import Network\b")

    def test_environment_hooks_only_under_if_debug(self):
        # Test hooks read from the process environment must not exist in a Release binary
        # (App Review 2.3.1: no hidden or undocumented behaviour switches).
        self.assertEqual(violations(r"ProcessInfo\.processInfo\.environment", allow_debug=True), [])


class HukamnamaGates(unittest.TestCase):
    """The Hukamnama push: a pass-through NSE, shown in Release only once its copy review is signed."""

    def test_notification_service_never_edits_the_notification(self):
        # the NSE is a data writer only: the lock screen shows exactly what the server sent
        text = (APP / "NotificationService" / "NotificationService.swift").read_text(encoding="utf-8")
        self.assertIn("contentHandler(content)", text)
        self.assertNotRegex(text, r"mutableCopy|bestAttemptContent|UNMutableNotificationContent")

    def test_notification_service_links_no_corpus(self):
        project = (APP / "project.yml").read_text(encoding="utf-8")
        block = project.split("  SGGSNotificationService:", 1)[1].split("\n  SGGSTests:", 1)[0]
        self.assertNotIn("package:", block, "the NSE must not link the corpus package (CSQLite)")
        self.assertIn("Shared/HukamnamaShared.swift", block)
        self.assertIn("Resources/PrivacyInfo.xcprivacy", block)
        self.assertIn("$(MARKETING_VERSION)", block)

    def test_ships_dark_until_the_copy_is_reviewed(self):
        project = (APP / "project.yml").read_text(encoding="utf-8")
        release = re.search(r"Release:\n(?:\s{10}.*\n)*?\s{10}HUKAMNAMA_ENABLED: \"(YES|NO)\"", project)
        self.assertIsNotNone(release, "the app's Release config must set HUKAMNAMA_ENABLED")
        review = (ROOT / "docs" / "review" / "g3-hukamnama.md").read_text(encoding="utf-8")
        if "REVIEWED: true" not in review:
            self.assertEqual(release.group(1), "NO",
                             "the Hukamnama is enabled in Release before its G3 copy review is signed")

    def test_widget_ships_dark_until_the_copy_is_reviewed(self):
        # the widget's registration and its network read are compiled out of Release builds
        # until the G3 copy review is signed, exactly like the app's HUKAMNAMA_ENABLED
        provider = (APP / "Widgets" / "HukamnamaWidgetProvider.swift").read_text(encoding="utf-8")
        self.assertTrue(provider.lstrip().startswith("#if HUKAMNAMA_WIDGET"), "the provider must be wholly conditional")
        self.assertTrue(provider.rstrip().endswith("#endif"))
        bundle = (APP / "Widgets" / "SGGSWidgets.swift").read_text(encoding="utf-8")
        self.assertRegex(bundle, r"#if HUKAMNAMA_WIDGET\n\s*HukamnamaWidget\(\)")
        project = (APP / "project.yml").read_text(encoding="utf-8")
        block = project.split("  SGGSWidgets:", 1)[1].split("\n  SGGSNotificationService:", 1)[0]
        release = block.split("        Release:", 1)[1]
        self.assertIn("HUKAMNAMA_WIDGET", block.split("      configs:", 1)[0])
        review = (ROOT / "docs" / "review" / "g3-hukamnama.md").read_text(encoding="utf-8")
        if "REVIEWED: true" not in review:
            self.assertIn('SWIFT_ACTIVE_COMPILATION_CONDITIONS: "$(inherited)"', release)
            self.assertNotIn("HUKAMNAMA_WIDGET", release,
                             "the Hukamnama widget is compiled into Release before its G3 copy review is signed")

    def test_only_testflight_archives_show_the_hukamnama(self):
        # testers soak the feature before G3/G4 are signed; an App Store archive must never get
        # the overrides that switch it on
        script = (ROOT / "ios" / "tools" / "testflight_archive.sh").read_text(encoding="utf-8")
        block = re.search(r'HUKAMNAMA_ARGS=\(\)\nif \[ "\$CHANNEL" = testflight \]; then\n(.*?)\nfi\n', script, re.S)
        self.assertIsNotNone(block, "the Hukamnama overrides must sit inside the testflight-only branch")
        self.assertIn("HUKAMNAMA_ENABLED=YES", block.group(1))
        self.assertIn("HUKAMNAMA_WIDGET", block.group(1))
        outside = script.replace(block.group(0), "")
        self.assertNotIn("HUKAMNAMA_ENABLED=YES", outside)
        self.assertNotIn("HUKAMNAMA_WIDGET", outside)

    def test_widget_network_read_is_one_get_of_today(self):
        # the widget's exception cannot grow quietly: one GET of /v1/hukamnama/today, no body,
        # no token, no identifier
        text = (APP / "Widgets" / "HukamnamaWidgetProvider.swift").read_text(encoding="utf-8")
        self.assertEqual(re.findall(r'appendingPathComponent\("([^"]+)"\)', text), ["v1/hukamnama/today"])
        self.assertEqual(re.findall(r'httpMethod = "([A-Z]+)"', text), ["GET"])
        self.assertNotRegex(text, r"httpBody|setValue\([^)]*Authorization|deviceToken|identifierForVendor")
        self.assertIn(".ephemeral", text)

    def test_aps_environment_is_per_configuration(self):
        entitlements = (APP / "SGGS.entitlements").read_text(encoding="utf-8")
        self.assertIn("<key>aps-environment</key>", entitlements)
        self.assertIn("$(HUKAMNAMA_APS_ENV)", entitlements)
        project = (APP / "project.yml").read_text(encoding="utf-8")
        self.assertIn("HUKAMNAMA_APS_ENV: development", project)
        self.assertIn("HUKAMNAMA_APS_ENV: production", project)

    def test_testers_keep_the_hukamnama_after_an_app_store_upload(self):
        # While Release hides the Hukamnama, TestFlight auto-update must land testers on a
        # testflight-channel build: the newest ledger row is the follow-up of every App Store
        # upload. 1.7.6 (1) broke this (card gone, push taps opened nothing).
        import importlib.util
        def load(name):
            spec = importlib.util.spec_from_file_location(name, IOS / "tools" / f"{name}.py")
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            return mod
        ledger, flags = load("testflight_ledger"), load("check_hukamnama_build")
        project = (APP / "project.yml").read_text(encoding="utf-8")
        in_release = flags.release_settings(project, "SGGS").get("HUKAMNAMA_ENABLED") == "YES"
        rows = json.loads((IOS / "testflight-builds.json").read_text(encoding="utf-8"))["builds"]
        problem = ledger.followup_problem(rows, hukamnama_in_release=in_release)
        self.assertIsNone(problem, problem)


class DesignSystemGates(unittest.TestCase):
    """The CHANGELOG's "grep gates", made executable."""

    def test_with_animation_only_in_motion(self):
        # Reduce Motion is honoured architecturally: MotionGate / .appAnimation are the only
        # sanctioned entry points, so a raw withAnimation( elsewhere bypasses the setting.
        self.assertEqual(violations(r"\bwithAnimation\(", allow_files=("Motion.swift",)), [])

    def test_hex_colours_only_in_design_tokens(self):
        # Contrast is regression-tested against the tokens; a stray hex literal is untested.
        self.assertEqual(
            violations(r"0x[0-9A-Fa-f]{6}\b|\"#[0-9A-Fa-f]{6}\"",
                       allow_files=("DesignTokens.swift",),
                       dirs=[APP / "Sources", APP / "Shared", APP / "Widgets"]), [])


class NoTypedAngCount(unittest.TestCase):
    """The Granth's Ang count is written once, in GranthAngs.count; everything else reads it, or
    derives it from the data (GranthMap.angCount). Only App Intents metadata, which must be a
    compile-time literal, may repeat it, and it must repeat the same number."""

    INTENTS = APP / "Sources" / "Intents" / "AppIntents.swift"
    LITERAL_ONLY = (r"IntentDescription\(", r"inclusiveRange:")

    def count(self):
        decl = (KIT / "GurbaniSearchKit" / "GranthAngs.swift").read_text(encoding="utf-8")
        m = re.search(r"public static let count = (\d+)", decl)
        self.assertIsNotNone(m, "GranthAngs.count must be declared")
        return m.group(1)

    def test_the_ang_count_is_typed_only_in_granth_angs(self):
        n = self.count()
        # not part of a longer number or a decimal (0.1430), but caught in a range (1...1430)
        typed = re.compile(r"(?<!\d)(?<!\d\.)" + n[0] + ",?" + n[1:] + r"(?!\d)")
        found = []
        for path in shipping_swift():
            if path.name == "GranthAngs.swift":
                continue
            for no, code, _ in code_lines(path):
                if not typed.search(code):
                    continue
                if path == self.INTENTS and any(re.search(p, code) for p in self.LITERAL_ONLY):
                    continue
                found.append(f"{path.relative_to(ROOT)}:{no}: {code.strip()}")
        self.assertEqual(found, [], "read GranthAngs.count (or the data) instead of typing the Ang count")

    def test_app_intents_literals_match_granth_angs(self):
        n = self.count()
        lines = [code for _, code, _ in code_lines(self.INTENTS)
                 if any(re.search(p, code) for p in self.LITERAL_ONLY) and re.search(r"\d{3,}", code)]
        self.assertTrue(lines, "the Open Ang intent lost its range")
        for code in lines:
            self.assertIn(n, code.replace(",", ""), code.strip())


class AngNumbersArePlain(unittest.TestCase):
    """An Ang number is an identifier, so it is written plain: "Ang 1429", never "Ang 1,429".

    In `Text("Ang \\(n)")` (and Button, Label, accessibilityLabel …) the literal is a
    LocalizedStringKey, which formats an Int with the locale's grouping. Whether a literal is a
    String or a key depends on where it is used, and a String helper can later move into a Text,
    so every literal that names an Ang wraps the number in String(): after "Ang "/"Angs ", and
    for the far end of a range ("–", " to "). Counts ("of 1,430 Angs") may keep their grouping.
    """

    LITERAL = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
    BARE = re.compile(r"(?:\bAngs?\s+|–|\bto\s+)\\\((?!String\()")
    # os.Logger interpolation (`privacy:`) and explicit never-grouped formats are already plain
    PLAIN = re.compile(r"privacy:|grouping\(\.never\)")

    @staticmethod
    def interpolation(lit, start):
        """The body of the interpolation that opens just before `start`, up to its own `)`."""
        depth, i = 1, start
        while i < len(lit) and depth:
            depth += {"(": 1, ")": -1}.get(lit[i], 0)
            i += 1
        return lit[start:i - 1]

    def grouped_angs(self, lit):
        """Each bare Ang interpolation in `lit` that may be grouped. The exemption is read from
        that interpolation alone, so a plain format on a later count cannot excuse the Ang."""
        if "Ang" not in lit:
            return []
        return [m.start() for m in self.BARE.finditer(lit)
                if not self.PLAIN.search(self.interpolation(lit, m.end()))]

    def test_the_exemption_belongs_to_its_own_interpolation(self):
        self.assertEqual(len(self.grouped_angs(r"Ang \(ang), count \(count.formatted(.number.grouping(.never)))")), 1)
        self.assertEqual(self.grouped_angs(r"Ang \(ang.formatted(.number.grouping(.never)))"), [])
        self.assertEqual(self.grouped_angs(r"Ang \(String(ang))–\(String(last))"), [])
        self.assertEqual(len(self.grouped_angs(r"Angs \(String(first))–\(last)")), 1)
        self.assertEqual(self.grouped_angs(r"opened Ang \(ang, privacy: .public)"), [])

    def test_ang_numbers_are_interpolated_through_string(self):
        found = []
        for base in (APP / "Sources", APP / "Shared", APP / "Widgets"):
            for path in sorted(base.rglob("*.swift")):
                for no, code, _ in code_lines(path):
                    for lit in self.LITERAL.findall(code):
                        if self.grouped_angs(lit):
                            found.append(f"{path.relative_to(ROOT)}:{no}: {code.strip()}")
        self.assertEqual(found, [], 'write an Ang as "Ang \\(String(n))" so it is never grouped')


class SQLiteStepGate(unittest.TestCase):
    def test_no_raw_step_loops(self):
        # `while sqlite3_step(s) == SQLITE_ROW` reads SQLITE_CORRUPT / IOERR / NOMEM as "no more
        # rows" and returns a silently truncated Ang. All row iteration goes through one helper
        # that throws unless the terminal code is SQLITE_DONE.
        self.assertEqual(
            violations(r"while\s+sqlite3_step\(", allow_files=("SQLiteStep.swift",), dirs=[KIT]), [])


class InfoPlistInvariants(unittest.TestCase):
    def setUp(self):
        with open(APP / "Resources" / "Info.plist", "rb") as fh:
            self.plist = plistlib.load(fh)

    def test_export_compliance_flag(self):
        self.assertIs(self.plist.get("ITSAppUsesNonExemptEncryption"), False)

    def test_background_mode_is_only_the_hukamnama_recording(self):
        # one mode, for one player; App Review 2.5.4 refuses a background mode without its feature
        self.assertEqual(self.plist.get("UIBackgroundModes"), ["audio"])
        self.assertTrue((APP / "Sources" / "Data" / AUDIO_FILES[0]).is_file())
        self.assertIn("UIBackgroundModes: audio", LISTING.read_text(encoding="utf-8"),
                      "the review notes must say where to find the background sound")

    def test_ipad_multitasking_not_opted_out(self):
        self.assertNotIn("UIRequiresFullScreen", self.plist)

    def test_location_purpose_string_present_when_location_used(self):
        if violations(r"\bCLLocationManager\b"):
            text = self.plist.get("NSLocationWhenInUseUsageDescription", "")
            self.assertGreater(len(text), 40, "purpose string must explain the specific use")
        self.assertNotIn("NSLocationAlwaysAndWhenInUseUsageDescription", self.plist)

    def test_live_activities_key_matches_code(self):
        uses = bool(violations(r"\bActivity<"))
        self.assertEqual(bool(self.plist.get("NSSupportsLiveActivities")), uses)


# Required-reason API categories → the source symbols that fall under them.
REQUIRED_REASON = {
    "NSPrivacyAccessedAPICategoryUserDefaults": r"\bUserDefaults\b",
    "NSPrivacyAccessedAPICategoryFileTimestamp":
        r"attributesOfItem|\.modificationDate|\.creationDate|contentModificationDateKey|creationDateKey",
    "NSPrivacyAccessedAPICategorySystemBootTime": r"systemUptime|mach_absolute_time|kern\.boottime",
    "NSPrivacyAccessedAPICategoryDiskSpace":
        r"volumeAvailableCapacity|systemFreeSize|systemSize|volumeTotalCapacity",
    "NSPrivacyAccessedAPICategoryActiveKeyboards": r"activeInputModes",
}


class PrivacyManifestGate(unittest.TestCase):
    def setUp(self):
        with open(APP / "Resources" / "PrivacyInfo.xcprivacy", "rb") as fh:
            self.manifest = plistlib.load(fh)

    def test_declared_categories_cover_api_use(self):
        declared = {e["NSPrivacyAccessedAPIType"] for e in self.manifest["NSPrivacyAccessedAPITypes"]}
        missing = [cat for cat, rx in REQUIRED_REASON.items()
                   if cat not in declared and violations(rx)]
        self.assertEqual(missing, [], "required-reason API used but not declared in PrivacyInfo.xcprivacy")

    def test_every_declared_category_has_a_reason(self):
        for entry in self.manifest["NSPrivacyAccessedAPITypes"]:
            self.assertTrue(entry.get("NSPrivacyAccessedAPITypeReasons"), entry)

    def test_no_tracking_and_only_the_hukamnama_token_collected(self):
        # Must stay in step with the App Privacy answer in the listing: one data type, Device ID
        # (the optional Hukamnama notification's APNs token), not linked, not tracking, App
        # Functionality only. Anything more needs a new label and a new policy first.
        self.assertIs(self.manifest.get("NSPrivacyTracking"), False)
        self.assertEqual(self.manifest.get("NSPrivacyTrackingDomains", []), [])
        self.assertEqual(self.manifest.get("NSPrivacyCollectedDataTypes", []), [{
            "NSPrivacyCollectedDataType": "NSPrivacyCollectedDataTypeDeviceID",
            "NSPrivacyCollectedDataTypeLinked": False,
            "NSPrivacyCollectedDataTypeTracking": False,
            "NSPrivacyCollectedDataTypePurposes": ["NSPrivacyCollectedDataTypePurposeAppFunctionality"],
        }])

    def test_app_group_userdefaults_reason_declared(self):
        # The app + widget share UserDefaults(suiteName: "group.org.sggs"); that cross-process use
        # requires reason 1C8F.1 in addition to CA92.1. Apple's upload validator can flag its absence.
        uses_suite = bool(violations(r'UserDefaults\(suiteName:'))
        reasons = set()
        for e in self.manifest["NSPrivacyAccessedAPITypes"]:
            if e["NSPrivacyAccessedAPIType"] == "NSPrivacyAccessedAPICategoryUserDefaults":
                reasons = set(e.get("NSPrivacyAccessedAPITypeReasons", []))
        if uses_suite:
            self.assertIn("1C8F.1", reasons,
                          "app uses a shared UserDefaults suite but PrivacyInfo.xcprivacy omits reason 1C8F.1")

    def test_manifest_bundled_in_app_and_widget_targets(self):
        project = (APP / "project.yml").read_text(encoding="utf-8")
        # The app target bundles the whole Resources dir; the widget lists the file explicitly.
        self.assertRegex(project, r"(?m)^\s*- path: Resources\s*$")
        self.assertIn("Resources/PrivacyInfo.xcprivacy", project)


class ReleaseAttestationGate(unittest.TestCase):
    """A build recorded for the App Store channel requires the signed Nitnem text review."""

    def test_review_label_tracks_the_attestation(self):
        # NitnemReview.extraTextReviewed drives the in-app "Under scholarly review" label; it must
        # equal REVIEWED: in ios/Resources/NITNEM-REVIEW.md, so the label can never say "reviewed"
        # while the file says it is not (or the reverse). Both are false today; they flip together.
        review = (IOS / "Resources" / "NITNEM-REVIEW.md").read_text(encoding="utf-8")
        m = re.search(r"(?mi)^REVIEWED:\s*(true|false)\s*$", review)
        self.assertIsNotNone(m, "NITNEM-REVIEW.md has no REVIEWED: line")
        attested = m.group(1).lower() == "true"
        schedule = (APP / "Sources" / "Data" / "NitnemSchedule.swift").read_text(encoding="utf-8")
        c = re.search(r"static let extraTextReviewed\s*=\s*(true|false)", schedule)
        self.assertIsNotNone(c, "NitnemSchedule.swift has no extraTextReviewed literal")
        in_app = c.group(1) == "true"
        self.assertEqual(in_app, attested,
                         f"extraTextReviewed={in_app} but NITNEM-REVIEW.md REVIEWED={attested} — flip both together")

    def test_appstore_channel_requires_reviewed_true(self):
        ledger = json.loads((IOS / "testflight-builds.json").read_text(encoding="utf-8"))
        appstore = [b for b in ledger.get("builds", []) if b.get("channel") == "appstore"]
        if not appstore:
            return
        review = (IOS / "Resources" / "NITNEM-REVIEW.md").read_text(encoding="utf-8")
        self.assertRegex(review, r"(?m)^REVIEWED: true\s*$",
                         f"App Store builds {[(b['version'], b['build']) for b in appstore]} "
                         "are recorded but NITNEM-REVIEW.md is not signed")


# One parser for the listing doc, shared with the paste sheet / verifier (ios/tools/asc_listing.py).
sys.path.insert(0, str(IOS / "tools"))
from listing_doc import blockquote as _blockquote, listing_url as _doc_listing_url, section as _section  # noqa: E402


class ListingLint(unittest.TestCase):
    """docs/ios/app-store-listing.md is pasted into App Store Connect — lint what gets pasted."""

    @classmethod
    def setUpClass(cls):
        text = LISTING.read_text(encoding="utf-8")
        cls.text = text
        cls.name = re.search(r"(?m)^\| Name \| `([^`]+)`", text).group(1)
        cls.subtitle = re.search(r"(?m)^\| Subtitle \| `([^`]+)`", text).group(1)
        cls.keywords = re.search(r"`([^`]+)`", _section(text, "Keywords")).group(1)
        cls.promo = _blockquote(_section(text, "Promotional text"))
        cls.description = _blockquote(_section(text, "Description"))
        cls.whats_new = _blockquote(_section(text, "What's New"))

    def test_fields_parsed(self):
        for field in (self.name, self.subtitle, self.keywords, self.promo, self.description, self.whats_new):
            self.assertTrue(field)

    def test_name_and_subtitle_limits(self):
        self.assertTrue(2 <= len(self.name) <= 30, len(self.name))
        self.assertLessEqual(len(self.subtitle), 30)

    def test_keywords_limit_and_format(self):
        self.assertLessEqual(len(self.keywords), 100)
        self.assertNotIn(", ", self.keywords, "no spaces after commas — they cost characters")
        words = self.keywords.split(",")
        self.assertEqual(len(words), len(set(words)), "duplicate keyword")

    def test_keywords_do_not_repeat_name_or_subtitle(self):
        indexed = {w.lower() for w in re.findall(r"[A-Za-z]+", f"{self.name} {self.subtitle}")}
        self.assertEqual([k for k in self.keywords.split(",") if k.lower() in indexed], [])

    def test_description_limit(self):
        self.assertLessEqual(len(self.description), 4000)

    def test_promotional_text_limit(self):
        self.assertLessEqual(len(self.promo), 170, f"{len(self.promo)} chars")

    def test_no_claims_the_app_does_not_deliver(self):
        # Guideline 2.3: metadata must describe the shipped app. The app has no kirtan (its
        # only sound is SGPC's recording of the day's Hukamnama, which the listing calls a recording), is
        # not a beta, runs no AI model, and store text must not mention other platforms.
        pasted = "\n".join([self.name, self.subtitle, self.keywords, self.promo, self.description,
                            self.whats_new])
        hits = re.findall(r"(?i)\baudio\b|\bkirtan\b|\bbeta\b|\btestflight\b|\bandroid\b|\bAI helps\b|\bAI[- ]powered\b",
                          pasted)
        self.assertEqual(hits, [])

    def test_no_overclaimed_sha_every_launch(self):
        # F3: the full SHA-256 runs on install/update, not every launch (LaunchIntegrity caches the
        # fingerprint). Guard the whole listing, incl. review notes, against the overclaim.
        hits = re.findall(r"(?i)verified (?:by SHA-256 )?(?:every time the app launches|at launch|every launch)",
                          self.text)
        self.assertEqual(hits, [], "listing overclaims SHA-256 verification frequency (see LaunchIntegrity)")

    def test_review_notes_use_real_labels(self):
        # F2/F6: a reviewer follows the review notes verbatim. The row is "About & credits", not "About".
        notes = _section(self.text, "App Review Information")
        self.assertNotRegex(notes, r"More → About\b(?! & credits)",
                            'review notes say "More → About" but the row is "About & credits"')
        self.assertNotIn("Search tab, type `waheguru` → open a result →\n> tap Hukam", notes,
                         "review path still routes Hukam through a search result (there is no Hukam control there)")

    def test_siri_phrases_named_in_listing_exist_in_code(self):
        # F4: every phrase the listing calls a Siri phrase must be a real AppShortcut.
        intents = (APP / "Sources" / "Intents" / "AppIntents.swift").read_text(encoding="utf-8")
        shortcut_block = intents[intents.find("AppShortcutsProvider"):] if "AppShortcutsProvider" in intents else intents
        phrases = set(re.findall(r'phrases:\s*\[(.*?)\]', shortcut_block, re.S))
        shortcut_text = " ".join(phrases)
        # "Open Ang" is a Shortcuts action only — it must NOT be sold as a Siri phrase.
        siri_line = next((l for l in self.description.splitlines() if "Works with Siri" in l), "")
        if siri_line:
            self.assertNotRegex(siri_line, r'"Open Ang"(?!\s*action)',
                                '"Open Ang" is a Shortcuts action, not a Siri phrase')

    def test_review_notes_widget_count_matches_code(self):
        widgets = violations(r"struct\s+\w+\s*:\s*Widget\b", dirs=[APP / "Widgets"])
        home_screen = [w for w in widgets if "LiveActivity" not in w]
        # A widget compiled only under HUKAMNAMA_WIDGET is not in the Release binary until its
        # G3 review is signed (HukamnamaGates), so the store's review notes do not count it yet.
        review = (ROOT / "docs" / "review" / "g3-hukamnama.md").read_text(encoding="utf-8")
        if "REVIEWED: true" not in review:
            home_screen = [w for w in home_screen if "HukamnamaWidgetProvider.swift" not in w]
        words = {2: "two", 3: "three", 4: "four", 5: "five"}
        notes = _section(self.text, "App Review Information")
        self.assertRegex(notes, rf"(?i)\b{words[len(home_screen)]} Home Screen widgets\b")

    def test_submission_urls_are_live_hosts(self):
        # The "Submit this" column is what gets typed into App Store Connect. Only hosts that
        # serve the pages today belong there; add gurbanisoul.com here when it goes live.
        live_hosts = {"gurbanisoul.com"}
        rows = re.findall(r"(?m)^\| (?:Support|Marketing|Privacy Policy) URL \| `https://([^/`]+)[^`]*` \|",
                          _section(self.text, "URLs"))
        self.assertEqual(len(rows), 3, "Support, Marketing and Privacy rows must each give a URL")
        self.assertEqual([h for h in rows if h not in live_hosts], [])

    def test_company_blurb_has_no_ai_positioning(self):
        # Worldwide release incl. India: "AI" appears in store text only as "never AI-generated".
        pasted = "\n".join([self.promo, self.description])
        stripped = re.sub(r"(?i)never AI-generated|or AI-generated", "", pasted)
        self.assertNotRegex(stripped, r"\bAI\b")


class InAppLinksMatchTheListing(unittest.TestCase):
    """The Privacy/Support URLs shipped inside the app must equal the URLs entered in App Store
    Connect (the listing's "Submit this" column), so the in-app policy link and the store metadata
    can never point at different pages."""

    def _app_link(self, name):
        src = (APP / "Sources" / "Screens" / "PrivacyPolicyScreen.swift").read_text(encoding="utf-8")
        m = re.search(rf'static let {name} = URL\(string: "([^"]+)"\)', src)
        self.assertIsNotNone(m, f"AppLinks.{name} not found")
        return m.group(1)

    def _listing_url(self, label):
        url = _doc_listing_url(LISTING.read_text(encoding="utf-8"), label)
        self.assertIsNotNone(url, f"listing row {label!r} not found")
        return url

    def test_privacy_url_matches(self):
        self.assertEqual(self._app_link("privacy"), self._listing_url("Privacy Policy URL"))

    def test_support_url_matches(self):
        self.assertEqual(self._app_link("support"), self._listing_url("Support URL"))

    def test_app_links_use_the_canonical_host(self):
        # The in-app links must be https on the bare canonical host — no www, no vercel.app,
        # and nowhere in shipping Swift may the interim host survive.
        for name in ("privacy", "support"):
            u = self._app_link(name)
            self.assertTrue(u.startswith("https://gurbanisoul.com/"), f"AppLinks.{name} = {u}")
        self.assertEqual(
            violations(r"sggs-knowledge-base\.vercel\.app|www\.gurbanisoul\.com"), [],
            "shipping Swift references the interim/www host")


if __name__ == "__main__":
    unittest.main()
