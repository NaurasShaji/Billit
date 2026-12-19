import 'package:billit/models/user.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('User password hashing', () {
    test('new hashes are salted and verify', () {
      final a = User.hashPassword('s3cret');
      final b = User.hashPassword('s3cret');
      expect(a, isNot(b), reason: 'each hash uses its own random salt');
      expect(a.startsWith('sha256\$'), isTrue);
      expect(User.verifyPassword('s3cret', a), isTrue);
      expect(User.verifyPassword('wrong', a), isFalse);
      expect(User.isLegacyHash(a), isFalse);
    });

    test('legacy hashes still verify and are flagged for upgrade', () {
      final legacy = User.hash('s3cret');
      expect(User.isLegacyHash(legacy), isTrue);
      expect(User.verifyPassword('s3cret', legacy), isTrue);
      expect(User.verifyPassword('nope', legacy), isFalse);
    });

    test('malformed stored values never verify', () {
      expect(User.verifyPassword('x', 'sha256\$onlytwo'), isFalse);
      expect(User.verifyPassword('x', ''), isFalse);
    });
  });
}
