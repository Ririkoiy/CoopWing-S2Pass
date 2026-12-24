import 'package:flutter/material.dart';

import '../design/concentric.dart';

import '../models/doctor_report.dart';
import '../models/game_profile.dart';

import '../services/localization.dart';

class StatusChip extends StatelessWidget {
  const StatusChip({
    super.key,
    required this.label,
    required this.color,
    this.icon = Icons.circle,
  });

  factory StatusChip.profile(ProfileStatus status) {
    final color = switch (status) {
      ProfileStatus.ready => Concentric.ok,
      ProfileStatus.running => Concentric.live,
      ProfileStatus.error => Concentric.danger,
    };
    final label = switch (status) {
      ProfileStatus.ready => Localization().get('ready'),
      ProfileStatus.running => Localization().get('running'),
      ProfileStatus.error => Localization().get('status_failed'),
    };
    return StatusChip(label: label, color: color);
  }

  factory StatusChip.doctor(DoctorStatus status) {
    final color = switch (status) {
      DoctorStatus.idle => Concentric.muted,
      DoctorStatus.running => Concentric.live,
      DoctorStatus.completed => Concentric.ok,
      DoctorStatus.failed => Concentric.danger,
    };
    return StatusChip(
      label: Localization().get('doctor_status_${status.label}'),
      color: color,
    );
  }

  final String label;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 8, color: color),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
