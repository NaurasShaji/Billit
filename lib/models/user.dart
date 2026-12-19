import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../data/database.dart';

enum UserType {
  admin,
  worker,
}

class User {
  /// Writes this record to the database.
  Future<void> save() => Db.users.put(id, this);

  /// Removes this record from the database.
  Future<void> delete() => Db.users.delete(id);

  late String id;
  late String username;
  late String password; // hashed simple
  late UserType userType;
  String securityAnswer = 'Buddy'; // Default security answer
  String securityQuestion = 'What is the name of your favourite pet?';

  /// The original 32-bit hash. It is trivially brute-forced and collides
  /// easily, so it is only kept to verify passwords saved by older versions
  /// (and by old backups). New passwords use [hashPassword].
  static String hash(String input) {
    return input.codeUnits
        .fold<int>(0, (a, b) => (a * 31 + b) & 0xFFFFFFFF)
        .toRadixString(16);
  }

  static const String _scheme = 'sha256';

  /// Salted SHA-256, stored as `sha256$<salt>$<digest>`.
  static String hashPassword(String input, {String? salt}) {
    final s = salt ?? _newSalt();
    final digest = sha256.convert(utf8.encode('$s:$input')).toString();
    return '$_scheme\$$s\$$digest';
  }

  /// Checks [input] against a stored password, whichever format it uses.
  static bool verifyPassword(String input, String stored) {
    if (!isLegacyHash(stored)) {
      final parts = stored.split('\$');
      if (parts.length != 3) return false;
      return _constantTimeEquals(hashPassword(input, salt: parts[1]), stored);
    }
    return _constantTimeEquals(hash(input), stored);
  }

  /// True for a password saved with the old 32-bit [hash].
  static bool isLegacyHash(String stored) => !stored.startsWith('$_scheme\$');

  static String _newSalt() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
