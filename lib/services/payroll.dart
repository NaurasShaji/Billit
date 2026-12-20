import '../data/database.dart';
import '../models/models.dart';

String payPeriod(DateTime date, bool monthly) =>
    date.toLocal().toIso8601String().substring(0, monthly ? 7 : 10);

bool matchesPayment(Expense payment, Employee employee) {
  if (payment.employeeId != null) return payment.employeeId == employee.id;
  return false;
}

/// Link only uniquely attributable legacy payments, once per import.
/// Ambiguous rows remain expenses and require manual review.
Future<void> linkLegacyPayroll() async {
  final candidates = <String, List<Employee>>{};
  for (final employee in Db.employees.values) {
    final monthly = employee.type == 'monthly';
    final label = monthly ? 'Monthly salary' : 'Daily wage';
    candidates.putIfAbsent('$label paid to ${employee.name}', () => []).add(employee);
  }
  final used = {for (final e in Db.expenses.values)
    if (e.employeeId != null) (e.employeeId, e.category, e.payPeriod)};
  for (final expense in Db.expenses.values.toList()) {
    if (expense.employeeId != null) continue;
    final monthly = expense.category == 'Salary-Monthly';
    if (!monthly && expense.category != 'Salary-Daily') continue;
    final match = candidates[expense.description];
    if (match == null || match.length != 1) continue;
    final id = match.single.id;
    final period = payPeriod(expense.date, monthly);
    if (!used.add((id, expense.category, period))) continue;
    await (Expense.fromJson(expense.toJson())
      ..employeeId = id
      ..payPeriod = period).save();
  }
}
