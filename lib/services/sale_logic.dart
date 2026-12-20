import 'dart:convert';
import 'dart:math' as math;
import 'package:intl/intl.dart';
import '../data/database.dart';
import '../models/models.dart';
import 'auth_service.dart';

double? finiteNumber(String? raw) {
  final value = double.tryParse(raw?.trim() ?? '');
  return value != null && value.isFinite ? value : null;
}

double? spreadsheetNumber(String raw) {
  final text = raw.trim();
  if (text.contains(',') &&
      !RegExp(r'^[-+]?(?:\d{1,3}(?:,\d{3})+|\d{1,2}(?:,\d{2})+,\d{3})(?:\.\d+)?$').hasMatch(text)) {
    return null;
  }
  return finiteNumber(text.replaceAll(',', ''));
}

String? priceError(String? text) {
  final price = finiteNumber(text);
  return price == null || price < 0 || price > 90071992547409
      ? 'Invalid price' : null;
}

String quantityText(double value) => value.toStringAsFixed(3)
    .replaceFirst(RegExp(r'\.?0+$'), '');

double stockRound(double value) => (value * 1000).roundToDouble() / 1000;
double initialQuantity(Product p, double available) =>
    p.unit == UnitType.pcs ? 1.0 : math.min(0.5, stockRound(available));

int paise(double amount) {
  if (!amount.isFinite || amount.abs() > 90071992547409) {
    throw const FormatException('Amount exceeds the supported range.');
  }
  return (amount * 100).round();
}

/// Round cumulative shares so the last line consumes the exact remainder.
List<int> allocate(int amount, List<int> weights) {
  final sum = weights.fold<int>(0, (a, b) => a + b);
  if (sum <= 0) return List.filled(weights.length, 0);
  var used = 0;
  var running = 0;
  return weights.map((weight) {
    running += weight;
    final target = running == sum ? amount : (amount * (running / sum)).round();
    final share = target - used;
    used = target;
    return share;
  }).toList();
}

List<double> lineDiscounts(Sale sale) =>
    allocate(paise(sale.discount), sale.items.map((item) => paise(item.subtotal)).toList())
        .map((value) => value / 100).toList();

class SaleTotals {
  final List<SaleItem> lines = [];
  int _gross = 0, _discount = 0, _net = 0, _cgst = 0, _sgst = 0, _igst = 0;
  double cost = 0;
  double get subtotal => _gross / 100;
  double get discount => _discount / 100;
  double get taxable => _net / 100;
  double get cgst => _cgst / 100;
  double get sgst => _sgst / 100;
  double get igst => _igst / 100;
  double get total => (_net + _cgst + _sgst + _igst) / 100;
  double get profit => taxable - cost;

  SaleTotals(List<SaleItem> items, double reduction, {
    required bool gst, required bool inclusive, required bool interstate,
    required double defaultRate, bool editing = false, bool strict = false,
  }) {
    if (strict && items.isEmpty) throw const FormatException('Add an item first.');
    final weights = <int>[];
    for (final item in items) {
      final p = Db.products.get(item.productId);
      final valid = item.qty.isFinite && item.qty > 0 &&
          item.sellingPrice.isFinite && item.sellingPrice >= 0 &&
          item.costPrice.isFinite && item.costPrice >= 0 &&
          (item.qty * item.sellingPrice).isFinite &&
          item.qty * item.sellingPrice <= 90071992547409 &&
          (item.qty * item.costPrice).isFinite;
      if (strict && !valid) throw const FormatException('Invalid price or quantity.');
      final line = SaleItem.fromSaleItem(item);
      final gross = valid ? paise(item.qty * item.sellingPrice) : 0;
      weights.add(gross);
      _gross += gross;
      line.subtotal = gross / 100;
      if (!editing || line.nameAtSale == null) {
        line.nameAtSale = p?.name ?? item.nameAtSale;
      }
      if (!editing || item.nameAtSale == null && item.hsnCode.isEmpty) {
        line.hsnCode = p?.hsnCode ?? item.hsnCode;
      }
      final rate = gst ? (item.gstRate ?? p?.gstRate ?? defaultRate) : 0.0;
      if (!rate.isFinite || rate < 0 || rate > 100) {
        if (strict) throw const FormatException('Invalid GST rate.');
        line.gstRate = 0;
      } else {
        line.gstRate = rate;
      }
      if (valid) cost += item.qty * item.costPrice;
      lines.add(line);
    }
    if (strict && (!reduction.isFinite || reduction < 0 || reduction > subtotal ||
        !cost.isFinite || _gross > 9007199254740900)) {
      throw const FormatException('Check the discount and invoice amounts.');
    }
    _discount = paise(reduction.isFinite ? reduction.clamp(0.0, subtotal).toDouble() : 0.0);
    final shares = allocate(_discount, weights);
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final after = weights[i] - shares[i];
      final rate = line.gstRate!;
      final net = inclusive ? (after * 100 / (100 + rate)).round() : after;
      final tax = inclusive ? after - net : (net * rate / 100).round();
      final central = interstate ? 0 : (tax + 1) ~/ 2;
      final state = interstate ? 0 : tax - central;
      _net += net;
      _cgst += central;
      _sgst += state;
      _igst += interstate ? tax : 0;
      line
        ..taxableAmount = net / 100
        ..cgstAmount = central / 100
        ..sgstAmount = state / 100
        ..igstAmount = interstate ? tax / 100 : 0.0;
    }
  }

  void apply(Sale sale) {
    sale
      ..items = lines
      ..discount = discount
      ..totalAmount = total
      ..totalCost = cost
      ..profit = profit
      ..taxableAmount = taxable
      ..cgstAmount = cgst
      ..sgstAmount = sgst
      ..igstAmount = igst;
  }
}

/// Old records can lack line allocations. Preserve recorded invoice totals.
List<SaleItem> reportedLines(Sale sale) {
  final weights = sale.items.map((i) => paise(i.subtotal)).toList();
  final taxes = sale.items.map((i) =>
      paise(i.cgstAmount + i.sgstAmount + i.igstAmount)).toList();
  final net = paise(sale.totalAmount) - taxes.fold<int>(0, (a, b) => a + b);
  final recorded = sale.items.map((i) => paise(i.taxableAmount)).toList();
  final amounts = recorded.fold<int>(0, (a, b) => a + b) == net
      ? recorded : allocate(net, recorded.any((v) => v > 0) ? recorded : weights);
  return [for (var i = 0; i < sale.items.length; i++)
    SaleItem.fromSaleItem(sale.items[i])..taxableAmount = amounts[i] / 100];
}

({String id, int next}) nextInvoice(DateTime now) {
  final prefix = Db.settings.get('invoice_prefix', defaultValue: 'INV')
      .toString().trim().toUpperCase();
  final month = DateFormat('yyyyMM').format(now);
  var n = (Db.settings.get('next_invoice_number', defaultValue: 1) as num).toInt();
  while (true) {
    final id = '${prefix.isEmpty ? "INV" : prefix}-$month-${n.toString().padLeft(5, "0")}';
    if (!Db.sales.containsKey(id)) return (id: id, next: n + 1);
    n++;
  }
}

void requireAdmin(AuthService auth) {
  if (!auth.isAdmin) throw StateError('Only an administrator can change a saved invoice.');
}

Future<void> saveInvoice(AuthService auth, Sale sale, {Sale? original, int? next}) =>
    Db.transaction(() async {
      if (original != null) requireAdmin(auth);
      if (!auth.isLoggedIn || jsonEncode(Db.sales.get(sale.id)?.toJson()) != jsonEncode(original?.toJson())) {
        throw StateError('Invoice changed. Reopen it and try again.');
      }
      if (sale.items.isEmpty) throw StateError('Empty invoice.');
      final subtotal = sale.items.fold<double>(0, (sum, item) => sum + item.subtotal);
      if (!subtotal.isFinite || !sale.discount.isFinite || sale.discount < 0 ||
          paise(sale.discount) > paise(subtotal) || !sale.totalAmount.isFinite ||
          sale.totalAmount < 0 || !sale.profit.isFinite || !sale.totalCost.isFinite) {
        throw StateError('Invalid invoice amounts.');
      }
      final delta = <String, double>{};
      for (final item in original?.items ?? <SaleItem>[]) {
        delta.update(item.productId, (v) => v - item.qty, ifAbsent: () => -item.qty);
      }
      for (final item in sale.items) {
        if (item.qty <= 0 || !item.qty.isFinite ||
            !item.sellingPrice.isFinite || item.sellingPrice < 0 ||
            !item.costPrice.isFinite || item.costPrice < 0 ||
            !item.subtotal.isFinite || item.subtotal < 0) {
          throw StateError('Invalid item quantity or price.');
        }
        delta.update(item.productId, (v) => v + item.qty, ifAbsent: () => item.qty);
      }
      await adjustStock(delta);
      if (next != null) await Db.settings.put('next_invoice_number', next);
      await sale.save();
    });

Future<void> adjustStock(Map<String, double> delta) async {
  for (final entry in delta.entries) {
    final p = Db.products.get(entry.key);
    if (p == null || !p.active) {
      if (entry.value <= 0 && p == null) continue;
      if (entry.value > 0) throw StateError('Unavailable product. Remove it from the cart.');
    }
    if (entry.value == 0 || p == null) continue;
    final remaining = stockRound(p.stock - entry.value);
    if (!remaining.isFinite || remaining < 0) {
      throw StateError('Insufficient stock for ${p.name}.');
    }
    await (Product.fromJson(p.toJson())..stock = remaining).save();
  }
}

Future<void> voidInvoice(AuthService auth, String id) => Db.transaction(() async {
  requireAdmin(auth);
  final sale = Db.sales.get(id);
  if (sale == null) return;
  final delta = <String, double>{};
  for (final item in sale.items) {
    delta.update(item.productId, (v) => v - item.qty, ifAbsent: () => -item.qty);
  }
  await adjustStock(delta);
  await sale.delete();
});
