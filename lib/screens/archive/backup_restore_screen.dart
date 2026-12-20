import 'package:billit/services/backup_service.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../services/auth_service.dart';
import '../../services/drive_backup_service.dart';
import '../../services/backup_integrity.dart';
import '../../utils/theme_colors.dart';
import '../../data/database.dart';

class BackupRestoreScreen extends StatelessWidget {
  const BackupRestoreScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text(
          'Backup & Restore',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        backgroundColor: Theme.of(context).primaryColor,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: const BackupRestoreTab(),
    );
  }
}

class BackupRestoreTab extends StatefulWidget {
  const BackupRestoreTab({super.key});

  @override
  State<BackupRestoreTab> createState() => _BackupRestoreTabState();
}

class _BackupRestoreTabState extends State<BackupRestoreTab>
    with TickerProviderStateMixin {
  bool _isBackingUp = false;
  bool _isRestoring = false;
  bool _isSigningIn = false;
  List<DriveFileEntry> _driveBackups = [];
  int _autoBackupDays = 0;
  late AnimationController _slideController;
  late Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();
    _slideController = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );
    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.2),
      end: Offset.zero,
    ).animate(CurvedAnimation(
      parent: _slideController,
      curve: Curves.easeOutCubic,
    ));

    _loadAutoBackupPreference();
    _initializeGoogleDrive();
    _slideController.forward();
  }

  Future<void> _initializeGoogleDrive() async {
    // Try silent sign-in first. Network or account problems here must not
    // surface as an unhandled error; the user can still sign in manually.
    try {
      final account = await DriveBackupService.instance.signIn(interactive: false);
      if (account != null && mounted) {
        await _refreshDriveBackups();
        await _maybeRunAutoBackup();
      }
    } catch (e) {
      debugPrint('Google Drive auto sign-in skipped: $e');
    }
  }

  @override
  void dispose() {
    _slideController.dispose();
    super.dispose();
  }

  Future<void> _loadAutoBackupPreference() async {
    final session = Db.session;
    setState(() {
      _autoBackupDays = (session.get('autoBackupDays') as int?) ?? 0;
    });
  }

  Future<bool> _backupNow({String? filenamePrefix}) async {
    if (_isBackingUp || _isRestoring || _isSigningIn) return false;
    setState(() => _isBackingUp = true);
    try {
      final payload = BackupIntegrity.seal(await BackupService.exportData());
      final timestamp = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
      final filename = '${filenamePrefix ?? 'billit_backup_'}$timestamp.json';
      await DriveBackupService.instance
          .uploadJson(filename: filename, json: payload);

      await BackupService.recordSuccess();
      if (!mounted) return true;
      try {
        await _refreshDriveBackups();
      } catch (_) {
        // The upload was already verified; a failed list refresh must not
        // report the completed backup as failed.
      }
      _showSuccessSnackbar('Backup uploaded and verified on Google Drive');
      return true;
    } catch (e) {
      if (!mounted) return false;
      _showErrorSnackbar('Backup failed: $e');
      return false;
    } finally {
      if (mounted) setState(() => _isBackingUp = false);
    }
  }

  Future<void> _restoreFromDrive(DriveFileEntry entry) async {
    final confirmed = await _showRestoreConfirmationDialog(entry.name);
    if (!confirmed || !mounted) return;

    if (_isRestoring || _isBackingUp || _isSigningIn) return;
    final auth = context.read<AuthService>();
    if (!auth.isAdmin) return;
    if (BackupService.instance.busy) {
      _showErrorSnackbar('A backup is running. Try again when it finishes.');
      return;
    }
    BackupService.instance.restoring = true;
    final revision = Db.instance.revision;
    setState(() => _isRestoring = true);
    try {
      // Preserve the current database before replacing it. Abort if this safety
      // upload fails so a failed restore cannot leave the user without a copy.
      final safetyPayload =
          BackupIntegrity.seal(await BackupService.exportData());
      final safetyTimestamp =
          DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
      await DriveBackupService.instance.uploadJson(
        filename: 'billit_pre_restore_$safetyTimestamp.json',
        json: safetyPayload,
      );

      final data = await DriveBackupService.instance.downloadJson(entry.id);
      BackupIntegrity.validate(data);
      if (!mounted || !auth.isAdmin) return;
      try {
        await BackupService.restoreData(data, revision);
      } on PersistenceFailure catch (error) {
        // SQLite already committed. Never allow the previous session to continue.
        auth.logout();
        if (!mounted) return;
        _showErrorSnackbar('Restored in memory. $error');
        Navigator.of(context).popUntil((route) => route.isFirst);
        return;
      }
      auth.logout();
      if (!mounted) return;
      _showSuccessSnackbar(
        'Data restored. A pre-restore safety backup was saved to Google Drive. Sign in again to continue.',
      );
      Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (e) {
      if (!mounted) return;
      _showErrorSnackbar('Restore failed: $e');
    } finally {
      BackupService.instance.restoring = false;
      if (mounted) setState(() => _isRestoring = false);
    }
  }

  Future<bool> _showRestoreConfirmationDialog(String fileName) async {
    return await showDialog<bool>(
          context: context,
          builder: (BuildContext context) {
            return AlertDialog(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              title: const Text(
                'Restore Data',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('This will replace all current data with:'),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                          color: Colors.orange.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.insert_drive_file,
                            color: Colors.orange),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            fileName,
                            style: const TextStyle(fontWeight: FontWeight.w500),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Billit will save a safety backup before restoring. If that backup cannot be verified, the restore will be cancelled.',
                    style: TextStyle(color: Colors.red, fontSize: 13),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.of(context).pop(true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Restore'),
                ),
              ],
            );
          },
        ) ??
        false;
  }

  void _showSuccessSnackbar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.check_circle, color: Colors.white),
            const SizedBox(width: 12),
            Expanded(child: Text(message)),
          ],
        ),
        backgroundColor: Colors.green,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  void _showErrorSnackbar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.error, color: Colors.white),
            const SizedBox(width: 12),
            Expanded(child: Text(message)),
          ],
        ),
        backgroundColor: Colors.red,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Future<void> _initGoogle() async {
    setState(() => _isSigningIn = true);
    try {
      final account = await DriveBackupService.instance.signIn();
      if (account == null || !mounted) return;
      await _maybeRunAutoBackup();
      await _refreshDriveBackups();
    } catch (e) {
      if (mounted) {
        _showErrorSnackbar(
            'Google Drive sign-in failed: ${e is StateError ? e.message : e}');
      }
    } finally {
      if (mounted) setState(() => _isSigningIn = false);
    }
  }

  Future<void> _signOutGoogleDrive() async {
    if (_isSigningIn || _isBackingUp || _isRestoring) return;

    final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Change Google account?'),
            content: const Text(
              'This will disconnect the current Google account from Billit. '
              'Your existing backups in Google Drive will not be deleted. '
              'You can connect another account afterwards.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Sign out'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    setState(() => _isSigningIn = true);
    try {
      await DriveBackupService.instance.signOut();
      if (!mounted) return;
      setState(() {
        _driveBackups = [];
      });
      _showSuccessSnackbar(
        'Google Drive account signed out. You can connect another account.',
      );
    } catch (e) {
      if (mounted) _showErrorSnackbar('Could not sign out: $e');
    } finally {
      if (mounted) setState(() => _isSigningIn = false);
    }
  }

  Future<void> _refreshDriveBackups() async {
    final items = await DriveBackupService.instance.listBackups(pageSize: 100);
    if (!mounted) return;
    setState(() {
      _driveBackups = items;
    });
  }

  DriveFileEntry? get _latestRegular => _driveBackups.where((f) =>
      f.name.startsWith('billit_backup_') || f.name.startsWith('floral_backup_')).firstOrNull;

  Future<void> _maybeRunAutoBackup() async {
    if (await BackupService.instance.checkDue() && mounted) {
      await _refreshDriveBackups();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screenWidth = MediaQuery.of(context).size.width;
    final isTablet = screenWidth > 600;

    return SlideTransition(
      position: _slideAnimation,
      child: RefreshIndicator(
        onRefresh: () async {
          await _refreshDriveBackups();
        },
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(isTablet ? 24.0 : 16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Google Drive Section
              _buildGoogleDriveCard(theme, isTablet),
              const SizedBox(height: 24),

              // Quick Actions and Auto Backup in responsive layout
              if (isTablet)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                        flex: 2,
                        child: _buildQuickActionsCard(theme, isTablet)),
                    const SizedBox(width: 24),
                    Expanded(child: _buildAutoBackupCard(theme)),
                  ],
                )
              else ...[
                _buildQuickActionsCard(theme, isTablet),
                const SizedBox(height: 24),
                _buildAutoBackupCard(theme),
              ],

              const SizedBox(height: 24),

              // Drive Backups List
              _buildBackupsCard(theme, isTablet),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGoogleDriveCard(ThemeData theme, bool isTablet) {
    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Colors.teal.shade600,
              Colors.teal.shade700,
            ],
          ),
        ),
        child: Padding(
          padding: EdgeInsets.all(isTablet ? 32.0 : 24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Icon(
                      Icons.cloud,
                      color: Colors.white,
                      size: 32,
                    ),
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Google Drive Sync',
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Cloud backup for business data',
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.white.withValues(alpha: 0.9),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              _buildUserStatus(isTablet),
              const SizedBox(height: 24),
              _buildAuthButton(theme, isTablet),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUserStatus(bool isTablet) {
    final user = DriveBackupService.instance.currentUser;
    if (user == null) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.all(isTablet ? 20 : 16),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Icon(
              Icons.info_outline,
              color: Colors.white.withValues(alpha: 0.9),
              size: 24,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Connect to Google Drive',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Sign in to connect Google Drive.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final name = user.displayName ?? user.email ?? 'Unknown User';
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(isTablet ? 20 : 16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: context.panelColor,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Icon(
              Icons.person,
              color: Colors.teal.shade600,
              size: 24,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Connected as:',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.check_circle,
              color: Colors.white,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAuthButton(ThemeData theme, bool isTablet) {
    final isSignedIn = DriveBackupService.instance.currentUser != null;

    if (isSignedIn) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: null,
              style: ElevatedButton.styleFrom(
                backgroundColor: context.panelColor,
                foregroundColor: Colors.teal.shade700.adaptive(context),
                padding: EdgeInsets.symmetric(vertical: isTablet ? 20 : 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                elevation: 0,
                shadowColor: Colors.transparent,
              ),
              icon: const Icon(Icons.check_circle, size: 24),
              label: const Text(
                'Connected to Google Drive',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
              ),
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _isSigningIn ? null : _signOutGoogleDrive,
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: BorderSide(color: Colors.white.withValues(alpha: 0.65)),
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            icon: _isSigningIn
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.logout_rounded, size: 20),
            label: Text(_isSigningIn ? 'Signing out...' : 'Change Google account'),
          ),
        ],
      );
    }

    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: _isSigningIn ? null : _initGoogle,
        style: ElevatedButton.styleFrom(
          backgroundColor: context.panelColor,
          foregroundColor: Colors.teal.shade700.adaptive(context),
          padding: EdgeInsets.symmetric(vertical: isTablet ? 20 : 16),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          elevation: 0,
          shadowColor: Colors.transparent,
        ),
        icon: _isSigningIn
            ? SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor:
                      AlwaysStoppedAnimation<Color>(Colors.teal.shade700),
                ),
              )
            : const Icon(Icons.login, size: 24),
        label: Text(
          _isSigningIn ? 'Connecting...' : 'Connect to Google Drive',
          style: const TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 16,
          ),
        ),
      ),
    );
  }

  Widget _buildQuickActionsCard(ThemeData theme, bool isTablet) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: EdgeInsets.all(isTablet ? 24.0 : 20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.flash_on,
                    color: theme.primaryColor,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  'Quick Actions',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),

            // Backup and Restore Buttons
            isTablet
                ? Row(
                    children: [
                      Expanded(
                        child: _buildActionButton(
                          onPressed: _isBackingUp ? null : _backupNow,
                          icon: _isBackingUp ? null : Icons.cloud_upload,
                          label: _isBackingUp
                              ? 'Creating Backup...'
                              : 'Create Backup',
                          isLoading: _isBackingUp,
                          color: Colors.blue,
                          height: 100,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: _buildActionButton(
                          onPressed: _isRestoring || _latestRegular == null
                              ? null
                              : () => _restoreFromDrive(_latestRegular!),
                          icon: _isRestoring ? null : Icons.restore,
                          label:
                              _isRestoring ? 'Restoring...' : 'Restore Latest',
                          isLoading: _isRestoring,
                          color: Colors.orange,
                          height: 100,
                        ),
                      ),
                    ],
                  )
                : Column(
                    children: [
                      _buildActionButton(
                        onPressed: _isBackingUp ? null : _backupNow,
                        icon: _isBackingUp ? null : Icons.cloud_upload,
                        label: _isBackingUp
                            ? 'Creating Backup...'
                            : 'Create Backup',
                        isLoading: _isBackingUp,
                        color: Colors.blue,
                        height: 60,
                      ),
                      const SizedBox(height: 16),
                      _buildActionButton(
                        onPressed: _isRestoring || _latestRegular == null
                            ? null
                            : () => _restoreFromDrive(_latestRegular!),
                        icon: _isRestoring ? null : Icons.restore,
                        label: _isRestoring ? 'Restoring...' : 'Restore Latest',
                        isLoading: _isRestoring,
                        color: Colors.orange,
                        height: 60,
                      ),
                    ],
                  ),
          ],
        ),
      ),
    );
  }

  Widget _buildActionButton({
    required VoidCallback? onPressed,
    required IconData? icon,
    required String label,
    required bool isLoading,
    required Color color,
    required double height,
  }) {
    return SizedBox(
      width: double.infinity,
      height: height,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: color.withValues(alpha: 0.1),
          foregroundColor: color,
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          side: BorderSide(color: color.withValues(alpha: 0.2)),
        ),
        child: isLoading
            ? Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(color),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      label,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              )
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 24),
                  const SizedBox(width: 12),
                  Flexible(
                    child: Text(
                      label,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildAutoBackupCard(ThemeData theme) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.schedule,
                    color: Colors.green,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Automatic Backup',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              'Set an automatic backup schedule.',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 20),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.grey.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Theme.of(context).colorScheme.outline.withValues(alpha: 0.2)),
              ),
              child: DropdownButton<int>(
                value: _autoBackupDays,
                isExpanded: true,
                underline: const SizedBox(),
                icon: const Icon(Icons.keyboard_arrow_down),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Disabled')),
                  DropdownMenuItem(value: 1, child: Text('Every 1 day')),
                  DropdownMenuItem(value: 3, child: Text('Every 3 days')),
                  DropdownMenuItem(value: 7, child: Text('Every 7 days')),
                  DropdownMenuItem(value: 14, child: Text('Every 14 days')),
                ],
                onChanged: (v) async {
                  if (v == null) return;
                  setState(() => _autoBackupDays = v);
                  final session = Db.session;
                  await session.put('autoBackupDays', v);
                  if (v == 0) return;
                  await _maybeRunAutoBackup();
                },
              ),
            ),
            if (_autoBackupDays > 0) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(8),
                  border:
                      Border.all(color: Colors.green.withValues(alpha: 0.2)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.info_outline,
                        color: Colors.green, size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Every $_autoBackupDays day(s) while connected. '
                        'Last success: ${BackupService.last == null ? "never" : DateFormat.yMd().add_jm().format(BackupService.last!.toLocal())}'
                        '${BackupService.due(_autoBackupDays, BackupService.last, DateTime.now()) ? " · Due" : ""}',
                        style: const TextStyle(
                          color: Colors.green,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBackupsCard(ThemeData theme, bool isTablet) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: EdgeInsets.all(isTablet ? 24.0 : 20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.purple.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.history,
                    color: Colors.purple,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Available Backups',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Container(
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: IconButton(
                    onPressed: _refreshDriveBackups,
                    icon: Icon(Icons.refresh, color: theme.primaryColor),
                    tooltip: 'Refresh',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_driveBackups.isEmpty)
              _buildEmptyBackupsState()
            else
              _buildBackupsList(isTablet),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyBackupsState() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          Icon(
            Icons.cloud_outlined,
            size: 64,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 16),
          Text(
            'No backups found',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Create your first backup to get started',
            style: TextStyle(
              fontSize: 14,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBackupsList(bool isTablet) {
    return ListView.separated(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _driveBackups.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final backup = _driveBackups[index];
        final isLatest = index == 0;

        return AnimatedContainer(
          duration: Duration(milliseconds: 100 + (index * 50)),
          decoration: BoxDecoration(
            color: isLatest
                ? Colors.green.withValues(alpha: 0.05)
                : context.subtleFill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isLatest
                  ? Colors.green.withValues(alpha: 0.3)
                  : Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
          child: ListTile(
            contentPadding: EdgeInsets.symmetric(
              horizontal: isTablet ? 20 : 16,
              vertical: isTablet ? 12 : 8,
            ),
            leading: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: isLatest
                    ? Colors.green.withValues(alpha: 0.1)
                    : Colors.grey.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                Icons.insert_drive_file,
                color: isLatest ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            title: Row(
              children: [
                Expanded(
                  child: Text(
                    backup.name
                        .replaceAll('floral_backup_', '')
                        .replaceAll('.json', ''),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (isLatest)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.green,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      'Latest',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
              ],
            ),
            subtitle: Text(_buildBackupSubtitle(backup)),
            trailing: Container(
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: IconButton(
                icon: const Icon(Icons.restore, color: Colors.orange),
                onPressed:
                    _isRestoring ? null : () => _restoreFromDrive(backup),
                tooltip: 'Restore this backup',
              ),
            ),
          ),
        );
      },
    );
  }

  String _buildBackupSubtitle(DriveFileEntry backup) {
    final parts = <String>[];
    if (backup.name.startsWith('billit_pre_restore_')) parts.add('Safety copy');
    if (backup.modifiedTime != null) {
      parts.add(DateFormat('MMM dd, yyyy HH:mm').format(backup.modifiedTime!));
    }
    if (backup.sizeBytes != null) {
      parts.add(_formatSizeBytes(backup.sizeBytes!));
    }
    return parts.join(' • ');
  }

  String _formatSizeBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

}
