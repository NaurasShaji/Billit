import 'dart:io';

import 'package:billit/data/database.dart';
import 'package:billit/services/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_database.dart';

void main() {
  test('optional password prompt appears once across restarts', () async {
    final dir = Directory.systemTemp.createTempSync();
    final path = '${dir.path}/shop.db';
    addTearDown(() {
      Db.close();
      dir.deleteSync(recursive: true);
    });
    openDatabaseFile(path);
    final first = AuthService();
    await first.restoreSessionIfAny();
    expect(first.isAdmin, isTrue);
    expect(await first.takeSetupPrompt(), isTrue);
    expect(Db.users.values, isEmpty);

    openDatabaseFile(path);
    final next = AuthService();
    await next.restoreSessionIfAny();
    expect(next.isAdmin, isTrue);
    expect(await next.takeSetupPrompt(), isFalse);
    await next.configureAccounts('ShopOwner42', 'Counter42');
    expect(next.isLoggedIn, isFalse);

    openDatabaseFile(path);
    final secured = AuthService();
    await secured.restoreSessionIfAny();
    expect(secured.isLoggedIn, isFalse);
    expect(await secured.takeSetupPrompt(), isFalse);
  });
}
