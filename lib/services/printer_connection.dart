import 'package:flutter/foundation.dart' show debugPrint;
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import '../models/sale.dart';
import 'thermal_printer_service.dart';

class PrinterConnection {
  final ThermalPrinterService _thermalPrinter = ThermalPrinterService();

  // Check if thermal printer is connected
  Future<bool> isThermalPrinterConnected() async {
    try {
      return await _thermalPrinter.isConnected;
    } catch (e) {
      debugPrint('Error checking printer connection: $e');
      return false;
    }
  }

  // Get list of available thermal printers
  Future<List<BluetoothInfo>> getAvailablePrinters() async {
    try {
      return await _thermalPrinter.getBondedDevices();
    } catch (e) {
      debugPrint('Error getting printers: $e');
      return [];
    }
  }

  // Connect to a thermal printer
  Future<void> connectPrinter(BluetoothInfo device) async {
    await _thermalPrinter.connect(device);
  }

  // Disconnect from thermal printer
  Future<void> disconnectPrinter() async {
    await _thermalPrinter.disconnect();
  }

  Future<bool> printReceipt(Sale sale) => _thermalPrinter.printInvoice(sale);
}
