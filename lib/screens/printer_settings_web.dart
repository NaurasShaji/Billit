import 'package:flutter/material.dart';

class PrinterSettingsScreen extends StatelessWidget {
  const PrinterSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Browser printing')),
    body: const Padding(
      padding: EdgeInsets.all(24),
      child: Text(
        'Choose Print invoice at checkout to select a printer in your browser. '
        'Use the same paper size as the invoice template. '
        'An admin can change the layout in Invoice Customisation. '
        'For direct Bluetooth or USB printing, use the installed app.',
      ),
    ),
  );
}
