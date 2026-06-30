# -*- coding: utf-8 -*-
"""Tests for running game detection using fake process enumeration only."""

from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from backend.process_port_detector import CommandResult, FakeCommandRunner
from backend.running_game_detector import RunningGameDetector
from backend.steam_detector import SteamDetector


def _ok_processes(rows):
    return CommandResult(0, json.dumps(rows), "")


def _process(pid, name, exe, ppid=1000):
    return {
        "ProcessId": pid,
        "ParentProcessId": ppid,
        "Name": name,
        "ExecutablePath": exe,
        "CommandLine": exe,
    }


def _write_manifest(steamapps, appid, name, installdir):
    path = os.path.join(steamapps, f"appmanifest_{appid}.acf")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(
            '"AppState"\n'
            "{\n"
            f'  "appid" "{appid}"\n'
            f'  "name" "{name}"\n'
            f'  "installdir" "{installdir}"\n'
            "}\n"
        )
    return path


def _make_steam_root(tmp, secondary=False):
    root = os.path.join(tmp, "Steam")
    root_steamapps = os.path.join(root, "steamapps")
    os.makedirs(os.path.join(root_steamapps, "common"), exist_ok=True)
    if not secondary:
        return root, root_steamapps

    secondary_root = os.path.join(tmp, "SteamLibrary")
    secondary_steamapps = os.path.join(secondary_root, "steamapps")
    os.makedirs(os.path.join(secondary_steamapps, "common"), exist_ok=True)
    with open(
        os.path.join(root_steamapps, "libraryfolders.vdf"),
        "w",
        encoding="utf-8",
    ) as handle:
        escaped = secondary_root.replace("\\", "\\\\")
        handle.write('"libraryfolders"\n{\n  "0"\n  {\n')
        handle.write(f'    "path" "{escaped}"\n')
        handle.write("  }\n}\n")
    return root, secondary_steamapps


class TestRunningGameDetector(unittest.TestCase):
    def _detector(self, rows, steam_root):
        runner = FakeCommandRunner({"Get-CimInstance": _ok_processes(rows)})
        return RunningGameDetector(
            command_runner=runner,
            steam_detector=SteamDetector(steam_root=steam_root),
        )

    def test_detect_running_steam_game_from_appmanifest(self):
        with tempfile.TemporaryDirectory() as tmp:
            steam_root, steamapps = _make_steam_root(tmp)
            game_dir = os.path.join(steamapps, "common", "Resident Evil 6")
            os.makedirs(game_dir)
            exe = os.path.join(game_dir, "BH6.exe")
            _write_manifest(steamapps, "221040", "Resident Evil 6", "Resident Evil 6")

            detector = self._detector([_process(12345, "BH6.exe", exe)], steam_root)
            games = detector.detect_running_games()

        self.assertEqual(len(games), 1)
        self.assertEqual(games[0].platform, "steam")
        self.assertEqual(games[0].steam_appid, "221040")
        self.assertEqual(games[0].display_name, "Resident Evil 6")
        self.assertEqual(games[0].confidence, "high")
        self.assertIn("matched appmanifest installdir", games[0].reasons)

    def test_detect_running_game_from_secondary_steam_library(self):
        with tempfile.TemporaryDirectory() as tmp:
            steam_root, secondary_steamapps = _make_steam_root(tmp, secondary=True)
            game_dir = os.path.join(secondary_steamapps, "common", "Terraria")
            os.makedirs(game_dir)
            exe = os.path.join(game_dir, "Terraria.exe")
            _write_manifest(secondary_steamapps, "105600", "Terraria", "Terraria")

            detector = self._detector([_process(2222, "Terraria.exe", exe)], steam_root)
            games = detector.detect_running_games()

        self.assertEqual(len(games), 1)
        self.assertEqual(games[0].steam_appid, "105600")
        self.assertEqual(games[0].display_name, "Terraria")
        self.assertEqual(games[0].confidence, "high")

    def test_missing_steam_is_graceful(self):
        with tempfile.TemporaryDirectory() as tmp:
            missing = os.path.join(tmp, "MissingSteam")
            exe = os.path.join(tmp, "PlainApp", "PlainApp.exe")
            detector = self._detector([_process(3333, "PlainApp.exe", exe)], missing)
            games = detector.detect_running_games()

        self.assertEqual(games, [])

    def test_process_enumeration_failure_returns_empty(self):
        runner = FakeCommandRunner({
            "Get-CimInstance": CommandResult(1, "", "access denied"),
        })
        detector = RunningGameDetector(
            command_runner=runner,
            steam_detector=SteamDetector(steam_root=None, root_candidates=[]),
        )

        self.assertEqual(detector.detect_running_games(), [])

    def test_filters_steam_helper_processes(self):
        with tempfile.TemporaryDirectory() as tmp:
            steam_root, _ = _make_steam_root(tmp)
            rows = [
                _process(10, "steam.exe", os.path.join(steam_root, "steam.exe")),
                _process(
                    11,
                    "steamwebhelper.exe",
                    os.path.join(steam_root, "bin", "steamwebhelper.exe"),
                ),
                _process(
                    12,
                    "GameOverlayUI.exe",
                    os.path.join(steam_root, "GameOverlayUI.exe"),
                ),
            ]
            games = self._detector(rows, steam_root).detect_running_games()

        self.assertEqual(games, [])

    def test_filters_browser_and_system_processes(self):
        with tempfile.TemporaryDirectory() as tmp:
            steam_root, _ = _make_steam_root(tmp)
            rows = [
                _process(20, "chrome.exe", r"C:\Program Files\Chrome\chrome.exe"),
                _process(21, "svchost.exe", r"C:\Windows\System32\svchost.exe"),
                {
                    "ProcessId": 22,
                    "ParentProcessId": 1,
                    "Name": "NoPath.exe",
                    "ExecutablePath": None,
                },
            ]
            games = self._detector(rows, steam_root).detect_running_games()

        self.assertEqual(games, [])

    def test_steam_appid_txt_auxiliary_evidence(self):
        with tempfile.TemporaryDirectory() as tmp:
            game_dir = os.path.join(tmp, "Games", "AppidOnly")
            os.makedirs(game_dir)
            exe = os.path.join(game_dir, "AppidOnly.exe")
            with open(
                os.path.join(game_dir, "steam_appid.txt"),
                "w",
                encoding="utf-8",
            ) as handle:
                handle.write("480\n")
            detector = self._detector(
                [_process(4444, "AppidOnly.exe", exe)],
                os.path.join(tmp, "MissingSteam"),
            )
            games = detector.detect_running_games()

        self.assertEqual(len(games), 1)
        self.assertEqual(games[0].platform, "steam")
        self.assertEqual(games[0].steam_appid, "480")
        self.assertEqual(games[0].confidence, "medium")
        self.assertIn("steam_appid.txt found near executable", games[0].reasons)

    def test_filters_wallpaper_engine_utility_app(self):
        with tempfile.TemporaryDirectory() as tmp:
            steam_root, steamapps = _make_steam_root(tmp)
            app_dir = os.path.join(steamapps, "common", "wallpaper_engine")
            os.makedirs(app_dir)
            exe = os.path.join(app_dir, "wallpaper64.exe")
            _write_manifest(steamapps, "431960", "Wallpaper Engine", "wallpaper_engine")

            detector = self._detector([_process(431960, "wallpaper64.exe", exe)], steam_root)
            games = detector.detect_running_games()

        self.assertEqual(games, [])


if __name__ == "__main__":
    unittest.main()
