List<int> receiptWidths(List<String> configuredColumns, int lineWidth) {
  const preferredWidths = {
    'serial': 3,
    'product': 20,
    'hsn': 7,
    'quantity': 5,
    'unit': 4,
    'rate': 9,
    'discount': 7,
    'gst_rate': 5,
    'tax': 8,
    'amount': 10
  };
  final widths = <int>[];
  for (final id in configuredColumns) {
    widths.add(preferredWidths[id] ?? 6);
  }
  final budget = lineWidth - configuredColumns.length - 1;
  final preferredTotal = widths.fold<int>(0, (sum, width) => sum + width);
  if (preferredTotal > budget) {
    for (var i = 0; i < widths.length; i++) {
      widths[i] = (widths[i] * budget / preferredTotal).floor().clamp(1, budget);
    }
  }
  if (widths.isNotEmpty) {
    final index = configuredColumns.indexOf('product');
    widths[index < 0 ? widths.length - 1 : index] +=
        budget - widths.fold<int>(0, (sum, width) => sum + width);
  }
  return widths;
}

/// Keep a number intact when a custom column is too narrow.
List<String> receiptRows(List<String> columns, List<String> cells, List<int> widths) {
  final extra = <String>[];
  final row = <String>[];
  for (var i = 0; i < columns.length; i++) {
    final value = cells[i];
    final width = widths[i];
    if (value.length > width) {
      row.add(''.padRight(width));
      extra.add('${columns[i]}: $value');
    } else {
      row.add(columns[i] == 'product' ? value.padRight(width) : value.padLeft(width));
    }
  }
  return ['|${row.join('|')}|', ...extra];
}
