// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/session/session_controller.dart';
import 'settings_hub.dart';

/// Settings entry point. The flat list was replaced by the categorized hub (search, categories, per-section reset);
/// every earlier setting (voice, alert leads, plate consent, automation, privacy export/delete, diagnostics) lives there.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.controller});
  final SessionController controller;
  @override
  Widget build(BuildContext context) => SettingsHubScreen(controller: controller);
}
