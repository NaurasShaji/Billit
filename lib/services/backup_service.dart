import 'package:billit/services/payroll.dart';
import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';
import '../data/database.dart';
import '../models/models.dart';
import 'drive_backup_service.dart';
import 'backup_integrity.dart';

class BackupService with WidgetsBindingObserver {
  static final instance = BackupService._();
  BackupService._();
  Timer? _timer;
  bool _busy = false;
  bool restoring = false;
  bool get busy => _busy || restoring;

  void start() {
    if (_timer != null) return;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(hours: 1), (_) => checkDue());
    unawaited(checkDue());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(checkDue());
  }

  static DateTime? get last => DateTime.tryParse(
      Db.session.get('lastAutoBackupAt', defaultValue: '').toString());

  static bool due(int days, DateTime? previous, DateTime now) =>
      days > 0 && (previous == null || !now.isBefore(previous.add(Duration(days: days))));

  Future<bool> checkDue() async {
    if (_busy || restoring || !Db.isOpen || Db.users.isEmpty) return false;
    _busy = true;
    try {
      final days = Db.session.get('autoBackupDays', defaultValue: 0) as int;
      if (!due(days, last, DateTime.now())) return false;
      final service = DriveBackupService.instance;
      if (!await service.isSignedIn() || restoring) return false;
      final snapshot = BackupIntegrity.seal(await exportData());
      final timestamp = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
      await service.uploadJson(filename: 'billit_backup_$timestamp.json',
          json: snapshot, interactive: false);
      await recordSuccess();
      return true;
    } catch (e) {
      debugPrint('Scheduled backup could not complete: $e');
      return false;
    } finally {
      _busy = false;
    }
  }

  static Future<void> recordSuccess() =>
      Db.session.put('lastAutoBackupAt', DateTime.now().toIso8601String());

  static Future<Map<String, dynamic>> exportData() async {
    final usersBox = Db.users;
    final productsBox = Db.products;
    final salesBox = Db.sales;
    final expensesBox = Db.expenses;
    final employeesBox = Db.employees;
    final appSettingsBox = Db.settings;

    return {
      'meta': {
        'app': 'billit',
        'version': '0.2.1',
        'exportedAt': DateTime.now().toIso8601String(),
      },
      'users': usersBox.values
          .map((u) => {
                'id': u.id,
                'username': u.username,
                'password': u.password,
                'userType': u.userType.name,
                'securityQuestion': u.securityQuestion,
                'securityAnswer': u.securityAnswer,
              })
          .toList(),
      // Preserve DateTime, byte arrays and non-finite doubles across JSON.
      'appSettingsEncoding': 'billit-tagged-json-v1',
      'appSettings': appSettingsBox.toMap().map(
        (key, value) => MapEntry(key.toString(), encodeStoredValue(value)),
      ),
      'products': productsBox.values
          .map((p) => {
                'id': p.id,
                'name': p.name,
                'sellingPrice': p.sellingPrice,
                'costPrice': p.costPrice,
                'stock': p.stock,
                'unit': p.unit.name,
                'category': p.category,
                'subCategory': p.subCategory,
                'active': p.active,
                'barcode': p.barcode,
                'hsnCode': p.hsnCode,
                'gstRate': p.gstRate,
              })
          .toList(),
      'sales': salesBox.values
          .map((s) => {
                'id': s.id,
                'date': s.date.toIso8601String(),
                'items': s.items
                    .map((it) => {
                          'productId': it.productId,
                          'productName': it.nameAtSale,
                          'qty': it.qty,
                          'sellingPrice': it.sellingPrice,
                          'costPrice': it.costPrice,
                          'subtotal': it.subtotal,
                          'unitLabel': it.unitLabel,
                          'hsnCode': it.hsnCode,
                          'gstRate': it.gstRate,
                          'taxableAmount': it.taxableAmount,
                          'cgstAmount': it.cgstAmount,
                          'sgstAmount': it.sgstAmount,
                          'igstAmount': it.igstAmount,
                        })
                    .toList(),
                'totalAmount': s.totalAmount,
                'totalCost': s.totalCost,
                'profit': s.profit,
                'payment': s.payment.name,
                'customerName': s.customerName,
                'customerPhone': s.customerPhone,
                'userId': s.userId,
                'discount': s.discount,
                'gstEnabled': s.gstEnabled,
                'gstRate': s.gstRate,
                'taxableAmount': s.taxableAmount,
                'cgstAmount': s.cgstAmount,
                'sgstAmount': s.sgstAmount,
                'igstAmount': s.igstAmount,
                'customerGstin': s.customerGstin,
                'interstateSale': s.interstateSale,
                'gstInclusive': s.gstInclusive,
              })
          .toList(),
      'expenses': expensesBox.values
          .map((e) => {
                'id': e.id,
                'date': e.date.toIso8601String(),
                'category': e.category,
                'amount': e.amount,
                'description': e.description,
                'employeeId': e.employeeId,
                'payPeriod': e.payPeriod,
              })
          .toList(),
      'employees': employeesBox.values
          .map((e) => {
                'id': e.id,
                'name': e.name,
                'type': e.type,
                'wage': e.wage,
                'attendance': e.attendance,
                'salaryPaid': e.salaryPaid,
              })
          .toList(),
    };
  }

  /// Replaces all data with the backup's. Runs in one transaction, so a
  /// backup that fails to import leaves the current data as it was.
  static Future<void> restoreData(Map<String, dynamic> data, int revision) {
    BackupIntegrity.validate(data);
    if (Db.instance.revision != revision) {
      throw StateError('Data changed during restore. No records were replaced. Please retry.');
    }
    if (!(data['users'] as List).any((u) => u['userType'] == 'admin')) {
      throw const FormatException('The backup has no administrator.');
    }
    return Db.transaction(() async {
      await _replaceAllData(data);
      await linkLegacyPayroll();
      await Db.session.delete('user_id');
      await Db.session.delete('lastAutoBackupAt');
    });
  }

  static Future<void> _replaceAllData(Map<String, dynamic> data) async {
    final usersBox = Db.users;
    final productsBox = Db.products;
    final salesBox = Db.sales;
    final expensesBox = Db.expenses;
    final employeesBox = Db.employees;
    final appSettingsBox = Db.settings;
    // Legacy backups did not contain security-question fields. Preserve the
    // current values for matching accounts when restoring those old files.
    final existingUsers = usersBox.toMap();

    await usersBox.clear();
    await productsBox.clear();
    await salesBox.clear();
    await expensesBox.clear();
    await employeesBox.clear();
    await appSettingsBox.clear();

    for (final u in (data['users'] as List? ?? const [])) {
      final user = User()
        ..id = u['id'] as String
        ..username = u['username'] as String
        ..password = u['password'] as String
        ..userType = (u['userType'] as String) == 'admin'
            ? UserType.admin
            : UserType.worker
        ..securityQuestion = u['securityQuestion'] as String? ??
            existingUsers[u['id']]?.securityQuestion ??
            'What is the name of your favourite pet?'
        ..securityAnswer = u['securityAnswer'] as String? ??
            existingUsers[u['id']]?.securityAnswer ?? '';
      await usersBox.put(user.id, user);
    }

    for (final p in (data['products'] as List? ?? const [])) {
      final product = Product()
        ..id = p['id'] as String
        ..name = p['name'] as String
        ..sellingPrice = (p['sellingPrice'] as num).toDouble()
        ..costPrice = (p['costPrice'] as num).toDouble()
        ..stock = (p['stock'] as num).toDouble()
        ..unit = UnitType.values.firstWhere(
          (unit) => unit.name == (p['unit'] as String? ?? 'pcs'),
          orElse: () => UnitType.pcs,
        )
        ..category = p['category'] as String? ?? 'General'
        ..subCategory = p['subCategory'] as String? ?? ''
        ..active = p['active'] as bool? ?? true
        ..barcode = p['barcode'] as String?
        ..hsnCode = p['hsnCode'] as String? ?? ''
        ..gstRate = (p['gstRate'] as num?)?.toDouble();
      await productsBox.put(product.id, product);
    }

    for (final s in (data['sales'] as List? ?? const [])) {
      final sale = Sale()
        ..id = s['id'] as String
        ..date = DateTime.parse(s['date'] as String)
        ..items = ((s['items'] as List?) ?? const [])
            .map((it) => SaleItem()
              ..productId = it['productId'] as String
              ..nameAtSale = it['productName'] as String? ??
                  productsBox.get(it['productId'])?.name
              ..qty = (it['qty'] as num).toDouble()
              ..sellingPrice = (it['sellingPrice'] as num).toDouble()
              ..costPrice = (it['costPrice'] as num).toDouble()
              ..subtotal = (it['subtotal'] as num).toDouble()
              ..unitLabel = it['unitLabel'] as String? ?? 'pcs'
              ..hsnCode = it['hsnCode'] as String? ?? ''
              ..gstRate = (it['gstRate'] as num?)?.toDouble()
              ..taxableAmount = (it['taxableAmount'] as num?)?.toDouble() ?? 0.0
              ..cgstAmount = (it['cgstAmount'] as num?)?.toDouble() ?? 0.0
              ..sgstAmount = (it['sgstAmount'] as num?)?.toDouble() ?? 0.0
              ..igstAmount = (it['igstAmount'] as num?)?.toDouble() ?? 0.0)
            .toList()
        ..totalAmount = (s['totalAmount'] as num).toDouble()
        ..totalCost = (s['totalCost'] as num).toDouble()
        ..profit = (s['profit'] as num).toDouble()
        ..payment = switch (s['payment'] as String) {
          'card' => PaymentMethod.card,
          'upi' => PaymentMethod.upi,
          _ => PaymentMethod.cash,
        }
        ..customerName = s['customerName'] as String? ?? ''
        ..customerPhone = s['customerPhone'] as String? ?? ''
        ..userId = s['userId'] as String? ?? ''
        ..discount = (s['discount'] as num?)?.toDouble() ?? 0.0
        ..gstEnabled = s['gstEnabled'] as bool? ?? false
        ..gstRate = (s['gstRate'] as num?)?.toDouble() ?? 0.0
        ..taxableAmount = (s['taxableAmount'] as num?)?.toDouble() ?? 0.0
        ..cgstAmount = (s['cgstAmount'] as num?)?.toDouble() ?? 0.0
        ..sgstAmount = (s['sgstAmount'] as num?)?.toDouble() ?? 0.0
        ..igstAmount = (s['igstAmount'] as num?)?.toDouble() ?? 0.0
        ..customerGstin = s['customerGstin'] as String? ?? ''
        ..interstateSale = s['interstateSale'] as bool? ?? false
        ..gstInclusive = s['gstInclusive'] as bool? ?? false;
      await salesBox.put(sale.id, sale);
    }

    for (final e in (data['expenses'] as List? ?? const [])) {
      final expense = Expense(
        id: e['id'] as String,
        date: DateTime.parse(e['date'] as String),
        category: e['category'] as String,
        amount: (e['amount'] as num).toDouble(),
        description: e['description'] as String? ?? '',
        employeeId: e['employeeId'] as String?,
        payPeriod: e['payPeriod'] as String?,
      );
      await expensesBox.put(expense.id, expense);
    }

    for (final emp in (data['employees'] as List? ?? const [])) {
      final employee = Employee(
        id: emp['id'] as String,
        name: emp['name'] as String,
        type: emp['type'] as String,
        wage: (emp['wage'] as num).toDouble(),
        attendance: (emp['attendance'] as num?)?.toInt() ?? 0,
        salaryPaid: emp['salaryPaid'] as bool? ?? false,
      );
      await employeesBox.put(employee.id, employee);
    }

    final savedSettings = data['appSettings'];
    if (savedSettings is Map) {
      final values = Map<String, dynamic>.from(savedSettings);
      if (data['appSettingsEncoding'] == 'billit-tagged-json-v1') {
        await appSettingsBox.putAll({
          for (final entry in values.entries)
            entry.key: decodeStoredValue(entry.value as String),
        });
      } else {
        // Backward compatibility with older untagged JSON backups.
        await appSettingsBox.putAll(values);
      }
    }
  }
}
