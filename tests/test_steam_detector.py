# -*- coding: utf-8 -*-
"""Tests for backend.steam_detector and backend.steam_profiles.

v0.6-M2: all tests use temporary fake Steam directories.  No real Steam
installation, no PowerShell/netstat, no network.
"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.steam_detector import (
    SteamAppManifest,
    SteamDetectionResult,
    SteamDetector,
    SteamLibrary,
)
from backend.steam_profiles import (
    get_steam_port_presets,
    load_curated_game_profiles,
    match_steam_port,
)


_LIBRARYFOLDERS_VDF = """\
"libraryfolders"
{
\t"0"
\t{
\t\t"path"\t\t"__ROOT__"
\t}
\t"1"
\t{
\t\t"path"\t\t"__LIB2__"
\t}
}
"""

_APPMANIFEST_RE6 = """\
"AppState"
{
\t"appid"\t\t"221040"
\t"name"\t\t"Resident Evil 6"
\t"installdir"\t\t"Resident Evil 6"
}
"""

_MALFORMED_VDF = '"libraryfolders" { "0" { "path"  '  # truncated / broken


def _make_steamapps(root: str) -> str:
    steamapps = os.path.join(root, "steamapps")
    os.makedirs(os.path.join(steamapps, "common"), exist_ok=True)
    return steamapps


def _write(path: str, text: str) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def _libraryfolders_vdf(root: str, lib2: str) -> str:
    return _LIBRARYFOLDERS_VDF.replace("__ROOT__", root).replace("__LIB2__", lib2)


class TestSteamDetectorGraceful(unittest.TestCase):
    def test_missing_steam_is_graceful(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            missing = os.path.join(tmp, "no_steam_here")
            detector = SteamDetector(steam_root=missing, root_candidates=[])
            self.assertIsNone(detector.detect_steam_root())

            result = detector.find_app_by_exe_path(os.path.join(missing, "game.exe"))
            self.assertIsInstance(result, SteamDetectionResult)
            self.assertIsNone(result.appid)
            self.assertIsNone(result.steam_root)
            self.assertEqual(result.libraries, [])
            self.assertTrue(result.warnings)

            # Parsing missing files must not raise.
            self.assertEqual(detector.parse_libraryfolders(os.path.join(tmp, "x.vdf")), [])
            self.assertIsNone(detector.parse_appmanifest(os.path.join(tmp, "x.acf")))


class TestSteamLibraryFolders(unittest.TestCase):
    def test_detect_steam_libraryfolders(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.join(tmp, "Steam")
            lib2 = os.path.join(tmp, "SteamLibrary")
            os.makedirs(root)
            os.makedirs(lib2)
            vdf_path = os.path.join(root, "steamapps", "libraryfolders.vdf")
            _write(vdf_path, _libraryfolders_vdf(root, lib2))

            detector = SteamDetector(steam_root=root)
            libraries = detector.parse_libraryfolders(vdf_path)

            self.assertEqual(len(libraries), 2)
            paths = {lib.path for lib in libraries}
            self.assertIn(os.path.normpath(root), paths)
            self.assertIn(os.path.normpath(lib2), paths)
            for lib in libraries:
                self.assertIsInstance(lib, SteamLibrary)
                self.assertEqual(
                    lib.steamapps_path, os.path.join(lib.path, "steamapps")
                )


class TestAppManifestMatching(unittest.TestCase):
    def _build_re6(self, root: str) -> str:
        steamapps = _make_steamapps(root)
        game_dir = os.path.join(steamapps, "common", "Resident Evil 6")
        exe = os.path.join(game_dir, "re6.exe")
        _write(exe, "binary")
        _write(os.path.join(steamapps, "appmanifest_221040.acf"), _APPMANIFEST_RE6)
        return exe

    def test_detect_appmanifest_by_game_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.join(tmp, "Steam")
            os.makedirs(root)
            self._build_re6(root)

            detector = SteamDetector(steam_root=root)
            manifest = detector.parse_appmanifest(
                os.path.join(root, "steamapps", "appmanifest_221040.acf")
            )
            self.assertIsInstance(manifest, SteamAppManifest)
            self.assertEqual(manifest.appid, "221040")
            self.assertEqual(manifest.name, "Resident Evil 6")
            self.assertEqual(manifest.installdir, "Resident Evil 6")

    def test_detect_appid_from_exe_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.join(tmp, "Steam")
            os.makedirs(root)
            exe = self._build_re6(root)

            detector = SteamDetector(steam_root=root)
            result = detector.find_app_by_exe_path(exe)

            self.assertEqual(result.appid, "221040")
            self.assertEqual(result.app_name, "Resident Evil 6")
            self.assertEqual(result.install_dir, "Resident Evil 6")
            self.assertIsNotNone(result.matched_manifest)
            self.assertEqual(result.steam_root, root)

    def test_detect_appid_from_secondary_library(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.join(tmp, "Steam")
            lib2 = os.path.join(tmp, "SteamLibrary")
            os.makedirs(root)
            os.makedirs(lib2)
            _write(
                os.path.join(root, "steamapps", "libraryfolders.vdf"),
                _libraryfolders_vdf(root, lib2),
            )
            exe = self._build_re6(lib2)

            detector = SteamDetector(steam_root=root)
            result = detector.find_app_by_exe_path(exe)
            self.assertEqual(result.appid, "221040")


class TestMalformedTolerance(unittest.TestCase):
    def test_parse_malformed_vdf_is_graceful(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            vdf_path = os.path.join(tmp, "libraryfolders.vdf")
            _write(vdf_path, _MALFORMED_VDF)
            acf_path = os.path.join(tmp, "appmanifest_bad.acf")
            _write(acf_path, "this is not a valid acf { { { ")

            detector = SteamDetector()
            # Must not raise; broken path entry has no closing quote so 0 libs.
            self.assertEqual(detector.parse_libraryfolders(vdf_path), [])
            # No appid present -> None.
            self.assertIsNone(detector.parse_appmanifest(acf_path))


class TestProcessClassification(unittest.TestCase):
    def test_classify_steam_processes(self) -> None:
        detector = SteamDetector()
        self.assertEqual(detector.classify_steam_process("steam.exe"), "steam_client")
        self.assertEqual(detector.classify_steam_process("Steam"), "steam_client")
        self.assertEqual(detector.classify_steam_process("steamservice"), "steam_client")
        self.assertEqual(
            detector.classify_steam_process("steamwebhelper.exe"), "steam_helper"
        )
        self.assertEqual(
            detector.classify_steam_process("GameOverlayUI.exe"), "steam_helper"
        )
        self.assertIsNone(detector.classify_steam_process("re6"))
        self.assertIsNone(detector.classify_steam_process(""))


class TestSteamProfiles(unittest.TestCase):
    def test_steam_common_port_presets_present(self) -> None:
        presets = get_steam_port_presets()
        labels = {p.label for p in presets}
        self.assertIn("steam_game_udp", labels)
        self.assertIn("steam_p2p_nat", labels)
        self.assertIn("steam_remote_play_udp", labels)
        self.assertIn("steam_remote_play_tcp", labels)

        # Range membership sanity checks.
        game_matches = match_steam_port("udp", 27015)
        self.assertTrue(any(p.label == "steam_game_udp" for p in game_matches))

        p2p_matches = match_steam_port("udp", 4380)
        self.assertTrue(any(p.label == "steam_p2p_nat" for p in p2p_matches))

        tcp_matches = match_steam_port("tcp", 27036)
        self.assertTrue(any(p.label == "steam_remote_play_tcp" for p in tcp_matches))

        # A clearly unrelated port matches nothing.
        self.assertEqual(match_steam_port("udp", 53), [])

    def test_curated_profiles_load_re6_and_ck3(self) -> None:
        profiles = load_curated_game_profiles()
        self.assertIn("Resident Evil 6", profiles)
        self.assertIn("Crusader Kings III", profiles)

        re6 = profiles["Resident Evil 6"]
        self.assertEqual(re6["platform"], "steam")
        self.assertEqual(re6["mode_guess"], "steamworks_p2p")
        self.assertTrue(re6["warnings"])

        ck3 = profiles["Crusader Kings III"]
        self.assertEqual(ck3["platform"], "steam")
        self.assertEqual(ck3["mode_guess"], "game_udp_session")
        self.assertIn(47584, ck3["preferred_udp"])
        self.assertIn(47585, ck3["fallback_udp"])
        self.assertIn(27036, ck3["diagnostic_udp"])
        self.assertIn(31313, ck3["diagnostic_udp"])


if __name__ == "__main__":
    unittest.main()
