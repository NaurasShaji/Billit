import 'package:billit/data/schema.dart';
import 'package:billit/screens/tabs/billing_tab.dart';
import 'package:billit/services/invoice_template_service.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:billit/data/database.dart';
import 'package:billit/models/models.dart';
import 'package:billit/services/auth_service.dart';
import 'package:billit/services/backup_integrity.dart';
import 'package:billit/services/backup_service.dart';
import 'package:billit/services/cart_service.dart';
import 'package:billit/services/payroll.dart';
import 'package:billit/services/pdf_service.dart';
import 'package:billit/services/sale_logic.dart';
import 'package:billit/services/thermal_printer_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'support/test_database.dart';

SaleItem line({double qty = 1, double price = 100}) => SaleItem()
  ..productId = 'p'
  ..qty = qty
  ..sellingPrice = price
  ..costPrice = 60
  ..subtotal = qty * price;

SaleTotals totals(List<SaleItem> lines, double discount, {bool gst = false,
    bool inclusive = false, bool interstate = false}) =>
    SaleTotals(lines, discount, gst: gst, inclusive: inclusive,
        interstate: interstate, defaultRate: 18, strict: true);

Sale invoice(SaleTotals calculation) {
  final sale = Sale()
    ..id = 's'
    ..date = DateTime(2026, 12, 20);
  calculation.apply(sale);
  return sale;
}

void main() {
  late AuthService auth;
  setUp(() async {
    openInMemoryDatabase();
    auth = AuthService();
    await auth.configureAccounts('ShopOwner42', 'Counter42');
    await auth.loginAsRole('ShopOwner42', userType: UserType.admin);
    await (Product()
      ..id = 'p'
      ..name = 'Soap'
      ..hsnCode = '123'
      ..stock = 5).save();
  });
  tearDown(() {
    CartService().clearCart();
    Db.close();
  });

  Future<void> showBilling(WidgetTester tester, {double width = 420}) async {
    await tester.binding.setSurfaceSize(Size(width, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(ChangeNotifierProvider<AuthService>.value(
      value: auth,
      child: const MaterialApp(home: BillingTab()),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('overstock text and a blank price prevent checkout', (tester) async {
    CartService().addItem(line());
    await showBilling(tester);
    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(2));
    await tester.ensureVisible(fields.last);
    await tester.enterText(fields.last, '10');
    await tester.pump();
    expect(tester.state<FormState>(find.byType(Form)).validate(), isFalse);
    expect(CartService().items.single.qty, 1);
    await tester.enterText(fields.last, '2');
    await tester.pump();
    expect(tester.state<FormState>(find.byType(Form)).validate(), isTrue);
    await tester.enterText(fields.first, '');
    await tester.pump();
    expect(tester.state<FormState>(find.byType(Form)).validate(), isFalse);
    expect(CartService().items.single.sellingPrice, 100);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a deleted product stays visible in a mounted cart', (tester) async {
    CartService().addItem(line());
    await showBilling(tester);
    await Db.products.delete('p');
    await tester.pumpAndSettle();
    expect(find.text('Unavailable. Remove before checkout.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('turning GST off removes tax on a retained billing tab', (tester) async {
    await Db.settings.put('gst_enabled', true);
    await Db.settings.put('gst_rate', 18.0);
    CartService().addItem(line());
    await showBilling(tester, width: 1350);
    final toggle = find.text('Apply GST');
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('CGST'), findsOneWidget);
    await Db.settings.put('gst_enabled', false);
    await tester.pumpAndSettle();
    expect(toggle, findsNothing);
    expect(find.text('CGST'), findsNothing);
    await tester.tap(find.text('Complete Sale  (Ctrl+Enter)'));
    await tester.pumpAndSettle();
    expect(find.text('GST was switched off'), findsOneWidget);
    await tester.tap(find.text('Review cart'));
    await tester.pumpAndSettle();
    expect(Db.sales.isEmpty, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('worker billing hides margin and invoice changes', (tester) async {
    await saveInvoice(auth, invoice(totals([line()], 0)));
    auth.logout();
    await auth.loginAsRole('Counter42', userType: UserType.worker);
    CartService().addItem(line());
    await showBilling(tester, width: 1350);
    expect(find.text('Estimated profit'), findsNothing);
    expect(find.byTooltip('Delete invoice'), findsNothing);
    expect(find.byTooltip('Edit invoice'), findsNothing);
    expect(find.byTooltip('Print invoice'), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('a v1 shop upgrades exactly once without rewriting historic sales', () async {
    await saveInvoice(auth, invoice(totals([line()], 0)));
    final db = Db.instance.db;
    db.execute('DROP INDEX payroll_payment');
    db.execute('ALTER TABLE expenses DROP COLUMN employee_id');
    db.execute('ALTER TABLE expenses DROP COLUMN pay_period');
    db.execute('ALTER TABLE sale_items DROP COLUMN product_name');
    db.execute('PRAGMA user_version = 1');
    migrateSchema(db);
    db.execute("UPDATE products SET name = 'Tea'");
    migrateSchema(db);
    expect(db.select('SELECT product_name FROM sale_items').single['product_name'], 'Soap');
    expect(db.select('SELECT total_amount FROM sales').single['total_amount'], 100);
    expect(db.select('PRAGMA user_version').single.values.first, schemaVersion);
    expect(db.select('PRAGMA foreign_key_check'), isEmpty);
  });

  test('every paper size renders tax and normal copies without changing the sale', () async {
    final sale = invoice(totals([line(qty: 0.125, price: 1234.56)], 1, gst: true))
      ..gstEnabled = true;
    final before = sale.toJson();
    for (final size in InvoiceTemplateService.paperSizes) {
      for (final tax in [false, true]) {
        final result = await PdfService.buildInvoicePdf(sale,
          includeGST: tax, templateOverride: InvoiceTemplateService.defaults(size));
        expect(String.fromCharCodes(result.bytes.take(5)), '%PDF-', reason: size);
        expect(sale.toJson(), before);
      }
    }
  });

  test('upgraded passwords must be personalised before worker access', () async {
    auth.logout();
    for (final user in Db.users.values.toList()) {
      user.password = User.hashPassword('${user.userType.name}123');
      await user.save();
    }
    expect(auth.needsSetup, isTrue);
    expect(await auth.loginAsRole('worker123', userType: UserType.worker), isFalse);
    expect(await auth.loginAsRole('admin123', userType: UserType.admin), isTrue);
    await auth.configureAccounts('Welcome87', 'Sales19');
    expect(auth.needsSetup, isFalse);
    expect(auth.isLoggedIn, isFalse);
    expect(await auth.loginAsRole('Sales19', userType: UserType.worker), isTrue);
  });

  test('invalid edits cannot bypass validation by directly saving a sale', () async {
    final sale = invoice(totals([line()], 0));
    await saveInvoice(auth, sale);
    final invalid = Sale.fromJson(sale.toJson())..discount = 101;
    await expectLater(saveInvoice(auth, invalid, original: sale), throwsStateError);
    invalid.discount = 0;
    invalid.items.single.sellingPrice = -1;
    await expectLater(saveInvoice(auth, invalid, original: sale), throwsStateError);
    expect(Db.products.get('p')!.stock, 4);
    expect(Db.sales.get('s')!.totalAmount, 100);
  });

  test('ambiguous legacy wages stay unlinked and monthly wages follow employee ID', () async {
    for (final id in ['a', 'b']) {
      await Employee(id: id, name: 'Sam', type: 'daily', wage: 10).save();
    }
    final employee = Employee(id: 'm', name: 'Pat', type: 'monthly', wage: 200);
    await employee.save();
    final day = DateTime(2026, 12, 20);
    await Expense(id: 'e', date: day, category: 'Salary-Daily', amount: 10,
        description: 'Daily wage paid to Sam').save();
    await Expense(id: 'm1', date: day, category: 'Salary-Monthly', amount: 200,
        description: 'Monthly salary paid to Pat').save();
    await linkLegacyPayroll();
    expect(Db.expenses.get('e')!.employeeId, isNull);
    employee.name = 'New name';
    expect(matchesPayment(Db.expenses.get('m1')!, employee), isTrue);
    expect(Db.expenses.get('m1')!.payPeriod, '2026-12');
  });

  test('default recovery is disabled and custom recovery survives sign out', () async {
    await expectLater(auth.resetAdminPassword('Buddy', 'Changed42'), throwsException);
    await auth.updateAdminSecurityQuestion(currentPassword: 'ShopOwner42',
        question: 'Pet?', answer: 'Grey cat');
    auth.logout();
    await auth.resetAdminPassword('grey CAT', 'Changed42');
    expect(await auth.loginAsRole('Changed42', userType: UserType.admin), isTrue);
  });

  test('logout discards every draft field', () {
    final cart = CartService()
      ..addItem(line())
      ..updateCustomerInfo('Customer', '1234')
      ..updateDiscount(10)
      ..updatePaymentMethod(PaymentMethod.upi);
    auth.logout();
    expect(cart.items, isEmpty);
    expect(cart.customerName, isEmpty);
    expect(cart.customerPhone, isEmpty);
    expect(cart.discount, 0);
    expect(cart.paymentMethod, PaymentMethod.cash);
  });

  test('worker cannot void or edit a saved invoice', () async {
    final sale = invoice(totals([line()], 0));
    await saveInvoice(auth, sale);
    auth.logout();
    expect(await auth.loginAsRole('Counter42', userType: UserType.worker), isTrue);
    await expectLater(voidInvoice(auth, sale.id), throwsStateError);
    await expectLater(saveInvoice(auth, sale, original: sale), throwsStateError);
    expect(Db.products.get('p')!.stock, 4);
    expect(Db.sales.length, 1);
  });

  test('void restores stock once only', () async {
    await saveInvoice(auth, invoice(totals([line(qty: 3)], 0)));
    await voidInvoice(auth, 's');
    await voidInvoice(auth, 's');
    expect(Db.products.get('p')!.stock, 5);
  });

  test('missing and inactive products cannot be charged', () async {
    final sale = invoice(totals([line()], 0));
    await (Db.products.get('p')!..active = false).save();
    await expectLater(saveInvoice(auth, sale), throwsStateError);
    await Db.products.delete('p');
    await expectLater(saveInvoice(auth, sale), throwsStateError);
    expect(Db.sales.isEmpty, isTrue);
  });

  test('combined quantities cannot exceed stock', () async {
    final sale = invoice(totals([line(qty: 3), line(qty: 3)], 0));
    await expectLater(saveInvoice(auth, sale, next: 3), throwsStateError);
    expect(Db.products.get('p')!.stock, 5);
    expect(Db.settings.get('next_invoice_number'), isNull);
  });

  test('rejected edit followed by retry deducts the correct difference', () async {
    final original = invoice(totals([line()], 0));
    await saveInvoice(auth, original);
    final edit = invoice(totals([line(qty: 3)], 0));
    Db.instance.db.execute("CREATE TRIGGER reject_edit BEFORE UPDATE ON sales "
        "BEGIN SELECT RAISE(ABORT, 'failure'); END");
    await expectLater(saveInvoice(auth, edit, original: original), throwsA(anything));
    expect(Db.products.get('p')!.stock, 4);
    expect(Db.sales.get('s')!.items.single.qty, 1);
    Db.instance.db.execute('DROP TRIGGER reject_edit');
    await saveInvoice(auth, edit, original: original);
    expect(Db.products.get('p')!.stock, 2);
  });

  test('reject empty lines, negative price, invalid discount and non-finite amount', () {
    expect(() => totals([], 0), throwsFormatException);
    expect(() => totals([line(price: -1)], 0), throwsFormatException);
    expect(() => totals([line(price: 40)], 80), throwsFormatException);
    expect(() => totals([line(price: double.nan)], 0), throwsFormatException);
    expect(() => totals([line(qty: 0)], 0), throwsFormatException);
    expect(priceError(''), isNotNull);
    expect(priceError('0'), isNull);
    expect(finiteNumber('1e999'), isNull);
  });

  test('900 allocations preserve the discount down to the last paisa', () {
    for (var count = 2; count <= 10; count++) {
      for (var discount = 1; discount <= 100; discount++) {
        final result = totals(List.generate(count, (_) => line()), discount / 100, gst: true);
        final shown = lineDiscounts(invoice(result));
        expect(shown.fold<int>(0, (sum, value) => sum + paise(value)), discount);
        expect(paise(result.taxable), count * 10000 - discount);
        expect(paise(result.total), paise(result.taxable + result.cgst + result.sgst));
      }
    }
  });

  test('full discounts, mixed rates and interstate tax reconcile', () {
    final lines = [line()..gstRate = 5, line()..gstRate = 18];
    expect(totals(lines, 200, gst: true).total, 0);
    final result = totals(lines, 0, gst: true, interstate: true);
    expect(result.igst, 23);
    expect(result.cgst + result.sgst, 0);
    expect(result.total, 223);
  });

  test('discounted and tax-inclusive product profit match invoices', () {
    final sale = invoice(totals([line()], 20));
    expect(reportedLines(sale).single.profit, 20);
    expect(reportedLines(sale).single.totalAmount, 80);
    final inc = invoice(totals([line(price: 118)], 0, gst: true, inclusive: true));
    expect(reportedLines(inc).single.profit, 40);
    expect(inc.totalAmount, 118);
  });

  test('normal PDF reconciles without changing the saved tax invoice', () {
    final sale = invoice(totals([line()], 0, gst: true))..gstEnabled = true;
    final copy = normalInvoice(sale);
    expect(copy.gstEnabled, isFalse);
    expect(copy.items.single.subtotal, 118);
    expect(sale.items.single.subtotal, 100);
    expect(sale.gstEnabled, isTrue);
  });

  test('preview skips an occupied ID', () async {
    final time = DateTime(2026, 12, 20);
    final number = nextInvoice(time);
    await (invoice(totals([line()], 0))..id = number.id).save();
    expect(nextInvoice(time).id, 'INV-202612-00002');
  });

  test('sales keep their original item names across backup and restore', () async {
    await saveInvoice(auth, invoice(totals([line()], 0)));
    await (Db.products.get('p')!..name = 'Tea').save();
    final backup = BackupIntegrity.seal(await BackupService.exportData());
    await BackupService.restoreData(backup, Db.instance.revision);
    expect(Db.session.get('user_id'), isNull);
    await Db.products.delete('p');
    expect(Db.sales.get('s')!.items.first.productName, 'Soap');
  });

  test('new local writes abort a delayed restore', () async {
    final revision = Db.instance.revision;
    final backup = BackupIntegrity.seal(await BackupService.exportData());
    await saveInvoice(auth, invoice(totals([line()], 0)));
    expect(() => BackupService.restoreData(backup, revision), throwsStateError);
    expect(Db.sales.length, 1);
    expect(Db.products.get('p')!.stock, 4);
  });

  test('versioned backup with no integrity cannot pose as legacy', () async {
    final backup = BackupIntegrity.seal(await BackupService.exportData());
    backup.remove('integrity');
    expect(() => BackupIntegrity.validate(backup), throwsFormatException);
  });

  test('schedule starts when due and honors disabled intervals', () {
    final day = DateTime(2026, 10, 11);
    expect(BackupService.due(0, null, day), isFalse);
    expect(BackupService.due(1, null, day), isTrue);
    expect(BackupService.due(1, day, day), isFalse);
    expect(BackupService.due(1, day, day.add(const Duration(days: 1))), isTrue);
  });

  test('same-name employees have separate salary status after rename', () async {
    final a = Employee(id: 'a', name: 'Sam', type: 'daily', wage: 10);
    final b = Employee(id: 'b', name: 'Sam', type: 'daily', wage: 10);
    final paid = Expense(id: 'e', date: DateTime(2026, 12, 20),
        amount: 10, category: 'Salary-Daily', description: 'Daily wage paid to Sam',
        employeeId: a.id, payPeriod: '2026-12-20');
    await paid.save();
    a.name = 'Samuel';
    expect(matchesPayment(paid, a), isTrue);
    expect(matchesPayment(paid, b), isFalse);
    await expectLater((Expense.fromJson(paid.toJson())..id = 'duplicate').save(), throwsA(anything));
  });

  test('ambiguous Excel values are rejected', () {
    expect(spreadsheetNumber('1,5'), isNull);
    expect(spreadsheetNumber('12,34'), isNull);
    expect(spreadsheetNumber('1,23,456.25'), 123456.25);
    expect(spreadsheetNumber('12,345.50'), 12345.50);
  });

  test('last fractional quantity and display precision', () {
    final item = Db.products.get('p')!..unit = UnitType.kg;
    expect(initialQuantity(item, 0.25), 0.25);
    expect(quantityText(0.125), '0.125');
    expect(quantityText(2.5), '2.5');
    expect(quantityText(100), '100');
    expect(stockRound(0.3 - 0.1), 0.2);
  });

  test('thermal prices overflow to a separate row without losing digits', () {
    final columns = ['product', 'rate', 'quantity', 'amount'];
    final widths = receiptWidths(columns, 48);
    final ticket = receiptRows(columns, ['Soap', 'Rs.1234.56', '0.125', 'Rs.154.32'], widths);
    expect(ticket.first.length, 48);
    expect(ticket.join(), contains('Rs.1234.56'));
    expect(ticket.join(), contains('0.125'));
    expect(ticket.join(), contains('Rs.154.32'));
    final rows = receiptRows(['rate', 'amount'], ['Rs.1234.56', 'Rs.12345678'], [9, 10]);
    expect(rows.join(), contains('Rs.1234.56'));
    expect(rows.join(), contains('Rs.12345678'));
  });

  test('storage failure after COMMIT can be retried without duplicating sale', () async {
    var fail = true;
    Db.openWith(SqliteConnection(sqlite3.openInMemory(), flush: () async {
      if (fail) throw StateError('disk failure');
    }));
    await expectLater(Db.transaction(() async {
      await invoice(totals([line()], 0)).save();
    }), throwsA(isA<PersistenceFailure>()));
    expect(Db.sales.length, 1);
    expect(Db.instance.durabilityPending, isTrue);
    fail = false;
    await Db.instance.retryFlush();
    expect(Db.instance.durabilityPending, isFalse);
    expect(Db.sales.length, 1);
  });
}
