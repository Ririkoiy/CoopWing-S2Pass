import 'package:flutter/material.dart';

import '../models/doctor_report.dart';
import '../models/room_connection_prefill.dart';
import '../services/backend_client.dart';
import '../services/localization.dart';
import '../widgets/backend_bridge_panel.dart';
import '../widgets/content_column_page.dart';
import '../widgets/desktop.dart';

class RoomConnectionScreen extends StatelessWidget {
  const RoomConnectionScreen({
    super.key,
    required this.backendClient,
    required this.defaultServerHost,
    required this.backendApiPort,
    required this.onRunDiagnostics,
    this.initialMode,
    this.modeRequestId = 0,
    this.onSummaryChanged,
    this.prefill,
  });

  final BackendClient backendClient;
  final String defaultServerHost;
  final int backendApiPort;
  final Future<DoctorReport> Function() onRunDiagnostics;
  final String? initialMode;
  final int modeRequestId;
  final ValueChanged<RoomSummary>? onSummaryChanged;
  final RoomConnectionPrefill? prefill;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    return ContentColumnPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DesktopPageHeader(
            title: loc.get('room_connection'),
            subtitle: loc.get('room_connection_desc'),
          ),
          BackendBridgePanel(
            client: backendClient,
            defaultServerHost: defaultServerHost,
            backendApiPort: backendApiPort,
            onRunDiagnostics: onRunDiagnostics,
            initialMode: initialMode,
            modeRequestId: modeRequestId,
            onSummaryChanged: onSummaryChanged,
            prefill: prefill,
          ),
        ],
      ),
    );
  }
}
