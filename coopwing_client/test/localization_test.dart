import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:coopwing_client/services/localization.dart';

void main() {
  test('detects Chinese and non-Chinese system locales', () {
    final loc = Localization();

    loc.resetForTesting(locale: const ui.Locale('zh', 'CN'));
    expect(loc.language, Language.zh);

    loc.resetForTesting(locale: const ui.Locale('en', 'US'));
    expect(loc.language, Language.en);
  });

  test('manual language selection overrides system detection', () {
    final loc = Localization();

    loc.resetForTesting(locale: const ui.Locale('zh', 'CN'));
    expect(loc.language, Language.zh);

    loc.setLanguage(Language.en);
    loc.useSystemLocale(const ui.Locale('zh', 'CN'));
    expect(loc.language, Language.en);
    expect(loc.manualOverride, isTrue);
  });

  test('localization_running_games_keys_test', () {
    final loc = Localization();

    loc.setLanguage(Language.zh);
    expect(loc.get('detectRunningGames'), '检测正在运行的 Steam 游戏/应用');
    expect(loc.get('runningGamesDetected'), '检测到正在运行的 Steam 游戏/应用');
    expect(loc.get('noRunningGamesDetected'), '未检测到正在运行的 Steam 游戏/应用');
    expect(loc.get('useThisGame'), '使用此游戏');
    expect(loc.get('steamAppId'), 'Steam AppID');
    expect(loc.get('runningGameConfidence'), '置信度');
    expect(loc.get('processId'), '进程 ID');
    expect(loc.get('detectRunningGamesHint'), '请先启动游戏，再点击检测。');
    expect(
      loc.get('detectedExecutableMissing'),
      '检测到的可执行文件不存在，请确认游戏仍在运行或手动添加。',
    );
    expect(
      loc.get('mockRunningGamesDisabledHint'),
      '模拟模式下不会显示虚假的运行中游戏，请连接本地后端或手动添加游戏。',
    );
    expect(loc.get('scanPortsDirectly'), '直接扫描端口');
    expect(loc.get('temporaryScanNotSaved'), '临时扫描，尚未保存为游戏。');
    expect(loc.get('usePortInRoomConnection'), '使用此端口进行房间连接');
    expect(loc.get('bestCandidatePort'), '最佳候选端口');
    expect(
      loc.get('portScanTimeoutMessage'),
      '端口扫描超时。游戏可能仍在启动或系统查询较慢，请稍后重试，或重新检测正在运行的游戏。',
    );

    loc.setLanguage(Language.en);
    expect(loc.get('detectRunningGames'), 'Detect running Steam games/apps');
    expect(
      loc.get('runningGamesDetected'),
      'Running Steam games/apps detected',
    );
    expect(
      loc.get('noRunningGamesDetected'),
      'No running Steam games/apps detected',
    );
    expect(loc.get('useThisGame'), 'Use this game');
    expect(loc.get('steamAppId'), 'Steam AppID');
    expect(loc.get('runningGameConfidence'), 'Confidence');
    expect(loc.get('processId'), 'PID');
    expect(
      loc.get('detectRunningGamesHint'),
      'Launch the game first, then click detect.',
    );
    expect(
      loc.get('detectedExecutableMissing'),
      'The detected executable does not exist. Make sure the game is still running or add it manually.',
    );
    expect(
      loc.get('mockRunningGamesDisabledHint'),
      'Mock mode does not show fake running games. Connect the local backend or add a game manually.',
    );
    expect(loc.get('scanPortsDirectly'), 'Scan ports directly');
    expect(
      loc.get('temporaryScanNotSaved'),
      'Temporary scan, not saved as a game.',
    );
    expect(
      loc.get('usePortInRoomConnection'),
      'Use this port in Room Connection',
    );
    expect(loc.get('bestCandidatePort'), 'Best candidate port');
    expect(
      loc.get('portScanTimeoutMessage'),
      'Port scan timed out. The game may still be starting or system queries may be slow. Try again later or re-detect running games.',
    );
  });
}
