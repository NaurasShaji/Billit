import 'package:printing/printing.dart';

import '../models/sale.dart';
import 'pdf_service.dart';

/// Browsers use the system print dialog with the selected Billit PDF layout.
class PrinterConnection {
  Future<bool> printReceipt(Sale sale) async {
    final pdf = await PdfService.buildInvoicePdf(sale);
    return Printing.layoutPdf(
      name: pdf.filename,
      onLayout: (_) async => pdf.bytes,
    );
  }
}
