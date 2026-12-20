import 'package:billit/services/cart_service.dart';
import 'package:flutter/foundation.dart';
import '../models/models.dart';
import '../data/database.dart';

class AuthService extends ChangeNotifier {
  User? currentUser;

  // Simple in-memory brute-force protection for the password prompts.
  int _loginFailures = 0;
  DateTime? _loginLockedUntil;
  int _resetFailures = 0;
  DateTime? _resetLockedUntil;
  static const int _maxAttempts = 5;

  /// Seconds left before sign-in can be tried again (0 when not locked).
  int get loginLockSeconds => _secondsLeft(_loginLockedUntil);

  static int _secondsLeft(DateTime? until) {
    if (until == null) return 0;
    final left = until.difference(DateTime.now()).inSeconds + 1;
    return left > 0 ? left : 0;
  }
  static const String _sessionUserIdKey = 'user_id';

  User? _account(UserType type) =>
      Db.users.values.where((u) => u.userType == type).firstOrNull;

  bool get firstLaunch => _account(UserType.admin) == null;
  bool get hasNoAccounts => Db.users.values.isEmpty;

  Future<bool> takeSetupPrompt() async {
    const key = 'account_setup_prompt_shown';
    if (!hasNoAccounts || Db.meta.containsKey(key)) return false;
    await Db.meta.put(key, true);
    return true;
  }
  bool get needsAdmin => firstLaunch ||
      User.verifyPassword('admin123', _account(UserType.admin)!.password);
  bool get needsWorker => _account(UserType.worker) == null ||
      User.verifyPassword('worker123', _account(UserType.worker)!.password);
  bool get needsSetup => needsAdmin || needsWorker;

  static bool validNewPassword(String value) =>
      RegExp(r'^[a-zA-Z0-9]{6,}$').hasMatch(value) &&
      !const ['admin123', 'worker123'].contains(value.toLowerCase());

  Future<void> configureAccounts(String admin, String worker) async {
    if (!firstLaunch && !isAdmin) throw StateError('Sign in as administrator first.');
    final createAdmin = needsAdmin;
    final createWorker = needsWorker;
    if ((createAdmin && !validNewPassword(admin)) ||
        (createWorker && !validNewPassword(worker)) ||
        (createAdmin && createWorker && admin == worker)) {
      throw const FormatException('Use different passwords with at least six letters or digits. Avoid old defaults.');
    }
    await Db.transaction(() async {
      for (final type in UserType.values) {
        if (!(type == UserType.admin ? createAdmin : createWorker)) continue;
        final old = _account(type);
        final user = User()
          ..id = old?.id ?? type.name
          ..username = old?.username ?? type.name
          ..userType = type
          ..securityAnswer = old?.securityAnswer ?? ''
          ..password = User.hashPassword(type == UserType.admin ? admin : worker);
        if (old != null) user.securityQuestion = old.securityQuestion;
        await user.save();
      }
      await Db.session.delete(_sessionUserIdKey);
    });
    logout();
  }

  /// Re-saves a password kept in the old weak format using salted SHA-256,
  /// right after the user proved they know it.
  Future<void> _upgradeLegacyHash(User user, String password) async {
    if (!User.isLegacyHash(user.password)) return;
    try {
      user.password = User.hashPassword(password);
      await user.save();
    } catch (_) {
      // Signing in must not fail because the upgrade could not be saved.
    }
  }

  Future<void> restoreSessionIfAny() async {
    if (hasNoAccounts) {
      // Local access only. Never persist a default password or session.
      currentUser = User()
        ..id = 'admin'
        ..username = 'admin'
        ..userType = UserType.admin
        ..password = '';
      notifyListeners();
      return;
    }
    final session = Db.session;
    final userId = session.get(_sessionUserIdKey) as String?;
    if (userId == null) return;
    final usersBox = Db.users;
    final user = usersBox.get(userId);
    if (user != null && !needsSetup) {
      currentUser = user;
      notifyListeners();
    }
  }

  Future<bool> login(String username, String password,
      {UserType? userType}) async {
    final usersBox = Db.users;
    try {
      final user = usersBox.values.firstWhere(
        (u) =>
            u.username == username &&
            (userType == null || u.userType == userType),
      );
      if (needsSetup && user.userType != UserType.admin) return false;
      if (User.verifyPassword(password, user.password)) {
        await _upgradeLegacyHash(user, password);
        currentUser = user;
        final session = Db.session;
        await session.put(_sessionUserIdKey, user.id);
        notifyListeners();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Signs in using the selected role without requiring a username.
  /// The account is resolved from the stored user records, so customised
  /// usernames continue to work after the username field is removed.
  Future<bool> loginAsRole(String password,
      {required UserType userType}) async {
    try {
      if (loginLockSeconds > 0 || (needsSetup && userType == UserType.worker)) return false;
      final user = Db.users.values.firstWhere(
        (candidate) => candidate.userType == userType,
      );
      if (!User.verifyPassword(password, user.password)) {
        if (++_loginFailures >= _maxAttempts) {
          _loginFailures = 0;
          _loginLockedUntil = DateTime.now().add(const Duration(seconds: 30));
        }
        return false;
      }
      _loginFailures = 0;

      await _upgradeLegacyHash(user, password);
      currentUser = user;
      await Db.session.put(_sessionUserIdKey, user.id);
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  void logout() {
    CartService().clearCart();
    currentUser = null;
    final session = Db.session;
    session.delete(_sessionUserIdKey);
    if (hasNoAccounts) {
      restoreSessionIfAny();
      return;
    }
    notifyListeners();
  }

  bool get isAdmin => currentUser?.userType == UserType.admin;
  bool get isWorker => currentUser?.userType == UserType.worker;
  bool get isLoggedIn => currentUser != null;

  /// Change password - only admins can change passwords for any user
  /// Workers cannot change any passwords
  Future<void> changePassword(String newPassword,
      {String? targetUserId, String? currentPassword}) async {
    if (currentUser == null) {
      throw Exception('User not logged in');
    }

    // Only admins can change passwords
    if (!isAdmin) {
      throw Exception('Permission denied: Only admins can change passwords');
    }

    // Validate password requirements
    if (!validNewPassword(newPassword)) {
      throw Exception('Use at least 6 letters or digits and avoid default passwords.');
    }
    if (!RegExp(r'^[a-zA-Z0-9]+$').hasMatch(newPassword)) {
      throw Exception(
          'Password can only contain letters and numbers (no special characters)');
    }

    final usersBox = Db.users;
    final userToChangeId = targetUserId ?? currentUser!.id;
    final user = usersBox.get(userToChangeId);

    if (user == null) {
      throw Exception('User not found');
    }

    // If changing own password, require current password
    if (targetUserId == null || targetUserId == currentUser!.id) {
      if (currentPassword == null) {
        throw Exception(
            'Current password is required when changing your own password');
      }
      if (!User.verifyPassword(currentPassword, user.password)) {
        throw Exception('Incorrect current password');
      }
    }
    // For changing other users' passwords, no current password needed

    user.password = User.hashPassword(newPassword);
    await user.save();

    // If changing own password, update currentUser in session
    if (userToChangeId == currentUser!.id) {
      currentUser = user;
    }
    notifyListeners();
  }

  /// Get all users for admin password management
  List<User> getAllUsers() {
    if (!isAdmin) {
      return [];
    }

    final usersBox = Db.users;
    return usersBox.values.toList();
  }

  String getAdminSecurityQuestion() {
    final usersBox = Db.users;
    final admin = usersBox.values.firstWhere(
      (user) => user.userType == UserType.admin,
      orElse: () => throw Exception('Admin account not found'),
    );
    if (!isAdmin && (admin.securityAnswer.trim().isEmpty ||
        admin.securityAnswer.trim().toLowerCase() == 'buddy')) {
      throw StateError('Recovery is disabled. Set a personal answer in Settings after admin sign-in.');
    }
    return admin.securityQuestion;
  }

  Future<void> updateAdminSecurityQuestion({
    required String currentPassword,
    required String question,
    required String answer,
  }) async {
    if (!isAdmin || currentUser == null) {
      throw Exception('Only the signed-in administrator can update this setting');
    }
    if (!User.verifyPassword(currentPassword, currentUser!.password)) {
      throw Exception('Current password is incorrect');
    }
    if (question.trim().isEmpty || answer.trim().isEmpty || answer.trim().toLowerCase() == 'buddy') {
      throw Exception('Choose a question and enter its answer');
    }
    currentUser!
      ..securityQuestion = question.trim()
      ..securityAnswer = User.hashPassword(answer.trim().toLowerCase());
    await currentUser!.save();
    notifyListeners();
  }

  /// Reset admin password using security question
  /// This is used for forgot password functionality
  Future<void> resetAdminPassword(
      String securityAnswer, String newPassword) async {
    if (!validNewPassword(newPassword)) {
      throw Exception('Use at least 6 letters or digits and avoid default passwords.');
    }

    final usersBox = Db.users;

    final locked = _secondsLeft(_resetLockedUntil);
    if (locked > 0) {
      throw Exception('Too many wrong answers. Try again in $locked seconds.');
    }

    // Find the admin user by security answer
    final answer = securityAnswer.trim().toLowerCase();
    final matches = usersBox.values.where((u) =>
        u.userType == UserType.admin &&
        answer != 'buddy' &&
        (User.isLegacyHash(u.securityAnswer)
          ? u.securityAnswer.trim().toLowerCase() == answer
          : User.verifyPassword(answer, u.securityAnswer)));
    if (answer.isEmpty || matches.isEmpty) {
      if (++_resetFailures >= _maxAttempts) {
        _resetFailures = 0;
        _resetLockedUntil = DateTime.now().add(const Duration(minutes: 5));
      }
      throw Exception('Incorrect answer to security question');
    }
    _resetFailures = 0;
    final adminUser = matches.first;

    // Update the password
    adminUser.password = User.hashPassword(newPassword);
    await adminUser.save();

    // If this is the current user, update the session
    if (currentUser?.id == adminUser.id) {
      currentUser = adminUser;
      notifyListeners();
    }
  }
}
