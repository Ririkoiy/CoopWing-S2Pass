import 'package:flutter/material.dart';

import '../design/concentric.dart';

import '../models/doctor_report.dart';
import '../services/backend_client.dart';
import '../services/localization.dart';
import '../widgets/content_column_page.dart';
import '../widgets/desktop.dart';
import '../widgets/desktop_dialog.dart';
import '../widgets/status_chip.dart';

class NetworkDoctorScreen extends StatefulWidget {
  const NetworkDoctorScreen({super.key, required this.client});

  final BackendClient client;

  @override
  State<NetworkDoctorScreen> createState() => _NetworkDoctorScreenState();
}

class _NetworkDoctorScreenState extends State<NetworkDoctorScreen> {
  DoctorStatus _status = DoctorStatus.idle;
  Object? _error;
  DoctorReport? _report;
  List<DoctorReport> _reports = const [];

  @override
  void initState() {
    super.initState();
    _loadReports();
  }

  Future<void> _loadReports() async {
    try {
      final status = _doctorStatusFromBackendValue(
        await widget.client.getDoctorStatus(),
      );
      final reports = await widget.client.getDoctorReports();
      if (!mounted) {
        return;
      }
      setState(() {
        _status = status;
        _reports = reports;
        _report = reports.isEmpty ? null : reports.first;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  DoctorStatus _doctorStatusFromBackendValue(String value) {
    return DoctorStatus.values.firstWhere(
      (status) => status.label == value,
      orElse: () => DoctorStatus.idle,
    );
  }

  Future<void> _run() async {
    setState(() {
      _error = null;
      _status = DoctorStatus.running;
    });
    try {
      final report = await widget.client.runDoctor();
      final reports = await widget.client.getDoctorReports();
      if (!mounted) return;
      setState(() {
        _report = report;
        _reports = reports;
        _status = DoctorStatus.completed;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _status = DoctorStatus.failed;
        _error = error;
      });
    }
  }

  void _viewReport() {
    final report = _report;
    if (report == null) {
      return;
    }
    showDialog<void>(
      context: context,
      builder: (context) => _ReportDialog(report: report),
    );
  }

  void _placeholder(String action) {
    final msg = Localization().format('noticeUnavailable', {'action': action});
    showSystemNotice(context, msg);
  }

  @override
  Widget build(BuildContext context) {
    return ContentColumnPage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DesktopPageHeader(
            title: Localization().get('doctor'),
            subtitle:
                '${Localization().get('disclaimer_5')} ${Localization().get('disclaimer_3')}',
            trailing: StatusChip.doctor(_status),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 12,
            children: [
              FilledButton.icon(
                onPressed: _status == DoctorStatus.running ? null : _run,
                icon: const Icon(Icons.play_arrow),
                label: Text(Localization().get('run_diagnostics')),
              ),
              OutlinedButton.icon(
                onPressed: _report == null ? null : _viewReport,
                icon: const Icon(Icons.article_outlined),
                label: Text(Localization().get('view_report')),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    _placeholder(Localization().get('export_report')),
                icon: const Icon(Icons.ios_share),
                label: Text(Localization().get('export_report')),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    _placeholder(Localization().get('open_diagnostics_folder')),
                icon: const Icon(Icons.folder_open),
                label: Text(Localization().get('open_diagnostics_folder')),
              ),
            ],
          ),
          if (_error != null || _status == DoctorStatus.failed) ...[
            const SizedBox(height: 16),
            DesktopNotice(
              _error == null
                  ? Localization().get('diagnostics_failed_desc')
                  : systemMessage(_error!),
            ),
          ],
          const Divider(height: 48),
          DesktopSectionHeading(
            Localization().get('last_report'),
            icon: Icons.description_outlined,
          ),
          const SizedBox(height: 12),
          Text(_report?.summary ?? Localization().get('no_diagnostics_report')),
          if (_report != null) ...[
            const SizedBox(height: 8),
            Text(
              '${Localization().get('reportCreated')}: ${_report!.createdAt}',
              style: const TextStyle(
                fontFamily: Concentric.mono,
                fontFamilyFallback: const ['Consolas', ...Concentric.fallbacks],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${Localization().get('reportType')}: ${_report!.reportType.backendValue}  ${Localization().get('reportFile')}: ${_report!.filename}',
              style: const TextStyle(
                fontFamily: Concentric.mono,
                fontFamilyFallback: const ['Consolas', ...Concentric.fallbacks],
              ),
            ),
            if (_report!.zipPath == null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(Localization().get('no_zippath')),
              ),
          ],
          const SizedBox(height: 8),
          Text(
            Localization().get('diagnostics_help'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: Concentric.sectionGap),
          if (_reports.isNotEmpty)
            _ReportsList(
              reports: _reports,
              onOpen: (report) {
                setState(() => _report = report);
                _viewReport();
              },
            ),
          const SizedBox(height: 16),
          const _PrivacyNotice(),
        ],
      ),
    );
  }
}

String _reportSize(DoctorReport report) => report.sizeBytes == null
    ? Localization().get('nicSafetyUnknown')
    : Localization().format('reportBytes', {
        'size': report.sizeBytes.toString(),
      });

class _ReportDialog extends StatelessWidget {
  const _ReportDialog({required this.report});

  final DoctorReport report;

  @override
  Widget build(BuildContext context) {
    final loc = Localization();
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 720),
        child: Padding(
          padding: Concentric.dialogPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DesktopDialogHeader(Localization().get('diagnostics_report')),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ReportSection(
                        title: Localization().get('report_metadata'),
                        items: [
                          '${loc.get('reportFile')}: ${report.filename}',
                          '${loc.get('reportCreated')}: ${report.createdAt.toLocal()}',
                          '${loc.get('reportSize')}: ${_reportSize(report)}',
                          '${loc.get('reportType')}: ${report.reportType.backendValue}',
                          '${loc.get('reportSummaryPath')}: ${report.summaryPath}',
                          if (report.zipPath != null)
                            '${loc.get('reportZipPath')}: ${report.zipPath}',
                        ],
                      ),
                      _ReportSection(
                        title: Localization().get('system_info'),
                        items: report.systemInfo,
                      ),
                      _ReportSection(
                        title: Localization().get('network_interfaces'),
                        items: report.networkInterfaces,
                      ),
                      _ReportSection(
                        title: Localization().get('server_connectivity'),
                        items: report.serverConnectivity,
                      ),
                      _ReportSection(
                        title: Localization().get('nat_reachability'),
                        items: report.natReachability,
                      ),
                      _ReportSection(
                        title: Localization().get('recommendations'),
                        items: report.recommendations,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReportsList extends StatelessWidget {
  const _ReportsList({required this.reports, required this.onOpen});

  final List<DoctorReport> reports;
  final ValueChanged<DoctorReport> onOpen;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DesktopSectionHeading(
          Localization().get('report_history'),
          icon: Icons.history_rounded,
        ),
        const SizedBox(height: 12),
        DesktopGroup(
          children: [
            for (final report in reports.take(3))
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                leading: Icon(
                  report.reportType == ReportType.zip
                      ? Icons.folder_zip
                      : Icons.folder_outlined,
                ),
                title: Text(report.filename),
                subtitle: Text(
                  '${report.reportType.backendValue} - ${_reportSize(report)}',
                ),
                trailing: TextButton(
                  onPressed: () => onOpen(report),
                  child: Text(Localization().get('view_report')),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _ReportSection extends StatelessWidget {
  const _ReportSection({required this.title, required this.items});

  final String title;
  final List<String> items;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Text(item),
            ),
        ],
      ),
    );
  }
}

class _PrivacyNotice extends StatelessWidget {
  const _PrivacyNotice();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Icon(
          Icons.privacy_tip_outlined,
          size: 16,
          color: Concentric.muted,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            Localization().get('disclaimer_4'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}
