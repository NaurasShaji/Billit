import 'package:flutter/foundation.dart' show kIsWeb;
import '../models/models.dart';
import 'pdf_service.dart';
import 'invoice_template_service.dart';
import 'printer_connection.dart'
    if (dart.library.js_interop) 'printer_connection_web.dart';

class InvoiceService extends PrinterConnection {
  // Generate and print/share invoice
  Future<bool> generateInvoice(
    Sale sale, {
    bool useThermalPrinter = false,
    bool includeHeader = true,
    bool includeFooter = true,
    bool includeGST = true,
    ThermalSize thermalSize = ThermalSize.mm80,
    bool sharePdf = false,
  }) async {
    if (useThermalPrinter && !kIsWeb &&
        (InvoiceTemplateService.selected == 'A4' ||
            InvoiceTemplateService.selected == 'A5')) {
      // Full-page formats are exported through the PDF print/share flow.
      return PdfService.generateInvoice(sale, share: sharePdf);
    } else if (useThermalPrinter) {
      // Thermal formats use the selected 58mm or 80mm ESC/POS layout.
      return printReceipt(sale);
    } else {
      // Generate PDF for sharing
      return PdfService.generateInvoice(
        sale,
        thermalSize: thermalSize,
        includeHeader: includeHeader,
        includeFooter: includeFooter,
        includeGST: includeGST,
        share: sharePdf,
      );
    }
  }

  // Generate thermal printer invoice specifically
  Future<bool> printThermalInvoice(Sale sale) =>
      generateInvoice(sale, useThermalPrinter: true);

  // Generate PDF invoice specifically
  Future<void> generatePdfInvoice(
    Sale sale, {
    ThermalSize thermalSize = ThermalSize.mm80,
    bool includeHeader = true,
    bool includeFooter = true,
    bool includeGST = true,
    bool share = false,
  }) async {
    await PdfService.generateInvoice(
      sale,
      thermalSize: thermalSize,
      includeHeader: includeHeader,
      includeFooter: includeFooter,
      includeGST: includeGST,
      share: share,
    );
  }
}

// Top-level function for generating invoices (used by UI screens)
Future<void> generateInvoice(Sale sale) async {
  final invoiceService = InvoiceService();
  await invoiceService.generateInvoice(sale);
}
