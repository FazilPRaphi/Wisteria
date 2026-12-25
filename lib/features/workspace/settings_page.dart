import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/theme/wisteria_theme.dart';
import '../../core/workspace/workspace_scope.dart';
import '../security/pin_setup_page.dart';
import '../shared/wisteria_back_button.dart';
import '../shared/wisteria_page_route.dart';
import '../sync/sync_account_page.dart';
import 'privacy_policy_viewer_page.dart';

/// Settings page with genuine application preferences.
class SettingsPage extends StatefulWidget {
  final WisteriaDatabase database;

  const SettingsPage({super.key, required this.database});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            // ── Top bar ──
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Row(
                children: [
                  WisteriaBackButton(),
                  const Spacer(),
                  Text(
                    'Settings',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: colors.textMuted,
                      letterSpacing: 0.3,
                    ),
                  ),
                ],
              ),
            ),

            // ── Content ──
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 8,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 700),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // ── Header ──
                        Row(
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Settings',
                                  style: TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w700,
                                    color: colors.textPrimary,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Application preferences',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),

                        const SizedBox(height: 32),

                        // ── Appearance ──
                        _buildSection(
                          colors: colors,
                          title: 'Appearance',
                          icon: Icons.palette_outlined,
                          children: [
                            _buildSettingRow(
                              colors: colors,
                              label: 'Theme',
                              description: 'Application visual theme',
                              trailing: const _ThemeSwitcher(),
                            ),
                          ],
                        ),

                        const SizedBox(height: 20),

                        // ── Security ──
                        _buildSecuritySection(colors),

                        const SizedBox(height: 20),

                        // ── Application ──
                        _buildSection(
                          colors: colors,
                          title: 'Application',
                          icon: Icons.computer_rounded,
                          children: [
                            _buildSettingRow(
                              colors: colors,
                              label: 'Version',
                              description: 'Wisteria Clinical AI Workstation',
                              trailing: Text(
                                '1.0.0',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: colors.textSecondary,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                            Divider(color: colors.border, height: 32),
                            _buildSettingRow(
                              colors: colors,
                              label: 'Runtime',
                              description: 'AI inference engine',
                              trailing: Text(
                                'ONNX Runtime',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: colors.textSecondary,
                                ),
                              ),
                            ),
                            Divider(color: colors.border, height: 32),
                            _buildSettingRow(
                              colors: colors,
                              label: 'Storage',
                              description: 'Local database engine',
                              trailing: Text(
                                'SQLite (Drift)',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: colors.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 20),

                        // ── Privacy & Legal ──
                        _buildSection(
                          colors: colors,
                          title: 'Privacy & Legal',
                          icon: Icons.shield_outlined,
                          children: [
                            _buildNavigationTile(
                              colors: colors,
                              icon: Icons.policy_outlined,
                              title: 'Privacy Policy',
                              subtitle:
                                  'Learn how Wisteria handles and protects your information.',
                              onTap: () => Navigator.of(context).push(
                                WisteriaPageRoute(
                                  page: const PrivacyPolicyViewerPage(),
                                ),
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 48),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSecuritySection(WisteriaColorPalette colors) {
    final scope = WorkspaceScope.maybeOf(context);
    final controller = scope?.controller;
    final workspace = controller?.activeWorkspace ?? scope?.workspace;
    final pinEnabled = controller?.isPinEnabled ?? false;
    final autoLockMinutes = controller?.autoLockMinutes ?? 0;

    return _buildSection(
      colors: colors,
      title: 'Security & Account',
      icon: Icons.lock_outline_rounded,
      children: [
        if (controller != null && workspace != null) ...[
          _buildSettingRow(
            colors: colors,
            label: 'Local PIN Lock',
            description: pinEnabled
                ? 'Enabled for "${workspace.name}" (device-specific, never synced).'
                : 'Protect access to Wisteria on this device with a 4–8 digit PIN.',
            trailing: Wrap(
              spacing: 8,
              children: [
                if (!pinEnabled)
                  FilledButton(
                    key: const Key('settings_enable_pin_btn'),
                    onPressed: () async {
                      await Navigator.of(context).push(
                        WisteriaPageRoute(
                          page: PinSetupPage(
                            controller: controller,
                            mode: PinSetupMode.enable,
                          ),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                    child: const Text('Enable PIN'),
                  )
                else ...[
                  OutlinedButton(
                    key: const Key('settings_change_pin_btn'),
                    style: OutlinedButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.zero,
                      ),
                      side: BorderSide(color: colors.border),
                    ),
                    onPressed: () async {
                      await Navigator.of(context).push(
                        WisteriaPageRoute(
                          page: PinSetupPage(
                            controller: controller,
                            mode: PinSetupMode.change,
                          ),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                    child: const Text('Change'),
                  ),
                  OutlinedButton(
                    key: const Key('settings_disable_pin_btn'),
                    style: OutlinedButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.zero,
                      ),
                      side: BorderSide(
                        color: colors.error.withValues(alpha: 0.6),
                      ),
                      foregroundColor: colors.error,
                    ),
                    onPressed: () async {
                      await Navigator.of(context).push(
                        WisteriaPageRoute(
                          page: PinSetupPage(
                            controller: controller,
                            mode: PinSetupMode.disable,
                          ),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                    child: const Text('Disable'),
                  ),
                ],
              ],
            ),
          ),
          if (pinEnabled) ...[
            Divider(color: colors.border, height: 32),
            _buildSettingRow(
              colors: colors,
              label: 'Auto-Lock Inactivity Timeout',
              description: 'Automatically lock Wisteria after inactivity.',
              trailing: DropdownButton<int>(
                value: const [0, 5, 15, 30, 60].contains(autoLockMinutes)
                    ? autoLockMinutes
                    : 0,
                dropdownColor: colors.surfaceContainer,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Manual only')),
                  DropdownMenuItem(value: 5, child: Text('5 minutes')),
                  DropdownMenuItem(value: 15, child: Text('15 minutes')),
                  DropdownMenuItem(value: 30, child: Text('30 minutes')),
                  DropdownMenuItem(value: 60, child: Text('60 minutes')),
                ],
                onChanged: (val) async {
                  if (val == null) return;
                  await controller.pinService.setAutoLockMinutes(
                    workspace.workspaceId,
                    val,
                  );
                  await controller.refreshPinSettings();
                  if (mounted) setState(() {});
                },
              ),
            ),
            Divider(color: colors.border, height: 32),
            _buildSettingRow(
              colors: colors,
              label: 'Lock Now',
              description: 'Immediately lock this workstation behind your PIN.',
              trailing: FilledButton.icon(
                key: const Key('settings_lock_now_btn'),
                onPressed: () {
                  Navigator.of(context).popUntil((r) => r.isFirst);
                  controller.lockNow();
                },
                icon: const Icon(Icons.lock_rounded, size: 16),
                label: const Text('Lock App'),
              ),
            ),
          ],
          Divider(color: colors.border, height: 32),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceLowest,
              border: Border.all(color: colors.borderSubtle),
            ),
            child: Text(
              'Note: Local PIN locks access to the Wisteria application UI. It does not encrypt the local SQLite database or stored medical files at rest.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.4,
                color: colors.textMuted,
              ),
            ),
          ),
          const SizedBox(height: 16),
        ] else ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surfaceLowest,
              border: Border.all(color: colors.warning.withValues(alpha: 0.45)),
            ),
            child: Text(
              'Workspace security context is unavailable on this route. Return to the dashboard and reopen Settings to configure your local PIN.',
              style: TextStyle(
                fontSize: 12,
                height: 1.4,
                color: colors.textSecondary,
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
        _buildNavigationTile(
          colors: colors,
          icon: Icons.cloud_outlined,
          title: 'Workspace & Cloud Account',
          subtitle: controller?.currentCloudUser != null
              ? 'Signed in as ${controller!.currentCloudUser!.email}'
              : 'Offline workspace — connect an optional Wisteria Cloud account.',
          onTap: () => Navigator.of(context).push(
            WisteriaPageRoute(page: const SyncAccountPage()),
          ),
        ),
      ],
    );
  }

  Widget _buildSection({
    required WisteriaColorPalette colors,
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        borderRadius: BorderRadius.zero,
        border: Border.all(color: colors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: colors.primary.withValues(alpha: 0.7),
                ),
                const SizedBox(width: 12),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: colors.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _buildSettingRow({
    required WisteriaColorPalette colors,
    required String label,
    required String description,
    required Widget trailing,
  }) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: colors.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                description,
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
            ],
          ),
        ),
        trailing,
      ],
    );
  }

  Widget _buildNavigationTile({
    required WisteriaColorPalette colors,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        hoverColor: colors.primary.withValues(alpha: 0.08),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: colors.surfaceLowest,
            border: Border.all(color: colors.borderSubtle),
          ),
          child: Row(
            children: [
              Icon(icon, size: 20, color: colors.primary),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Interactive Dark / Light mode switcher with square corners.
class _ThemeSwitcher extends StatelessWidget {
  const _ThemeSwitcher();

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: WisteriaThemeController.themeModeNotifier,
      builder: (context, currentMode, _) {
        final isDark = currentMode == ThemeMode.dark;

        return Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: colors.surfaceContainer,
            borderRadius: BorderRadius.zero,
            border: Border.all(color: colors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ThemeOption(
                label: 'Dark',
                icon: Icons.dark_mode_rounded,
                isSelected: isDark,
                onTap: () =>
                    WisteriaThemeController.setThemeMode(ThemeMode.dark),
              ),
              const SizedBox(width: 4),
              _ThemeOption(
                label: 'Light',
                icon: Icons.light_mode_rounded,
                isSelected: !isDark,
                onTap: () =>
                    WisteriaThemeController.setThemeMode(ThemeMode.light),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ThemeOption extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _ThemeOption({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: isSelected
                ? colors.primaryMuted.withValues(alpha: 0.9)
                : Colors.transparent,
            borderRadius: BorderRadius.zero,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: isSelected ? colors.textOnPrimary : colors.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                  color: isSelected
                      ? colors.textOnPrimary
                      : colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
