import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'car_convoys.dart';
import 'theme.dart';

Future<void> openAddCar(BuildContext context, {String? code}) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => AddCarPage(initialCode: code)));

/// Scan the QR on the car screen (or type its code). The scan flow then asks who can see it.
class AddCarPage extends StatefulWidget {
  const AddCarPage({super.key, this.initialCode});
  final String? initialCode;
  @override
  State<AddCarPage> createState() => _AddCarPageState();
}

class _AddCarPageState extends State<AddCarPage> {
  final _code = TextEditingController();
  final _name = TextEditingController();
  late bool _scanning = widget.initialCode == null && !kIsWeb;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialCode != null) _code.text = _pretty(widget.initialCode!);
  }

  static String _pretty(String c) => c.length == 8 ? '${c.substring(0, 4)}-${c.substring(4)}' : c;

  /// Accepts the full QR URL (https://host/c/ABCD2345) or a bare code.
  static String? _extract(String raw) {
    final m = RegExp(r'/c/([A-Za-z0-9-]{8,9})').firstMatch(raw);
    final c = (m?.group(1) ?? raw).replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
    return c.length == 8 ? c : null;
  }

  void _claim() {
    final code = _extract(_code.text);
    if (code == null) {
      setState(() => _error = 'Enter the 8-character code shown on the car.');
      return;
    }
    final name = _name.text.trim();
    Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => CarScanPage(code: code, name: name.isEmpty ? null : name)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Add a car')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        const Text('On the car screen, open Convoy and tap +. A code appears. Use this for a new car, or to change who can see one of yours.'),
        const SizedBox(height: 16),
        if (_scanning)
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.md),
            child: SizedBox(
              height: 280,
              child: MobileScanner(
                onDetect: (capture) {
                  for (final b in capture.barcodes) {
                    final c = b.rawValue == null ? null : _extract(b.rawValue!);
                    if (c != null) {
                      setState(() {
                        _code.text = _pretty(c);
                        _scanning = false;
                      });
                      break;
                    }
                  }
                },
              ),
            ),
          ),
        if (_scanning)
          TextButton(onPressed: () => setState(() => _scanning = false), child: const Text('Type the code instead')),
        if (!_scanning) ...[
          TextField(
            controller: _code,
            textCapitalization: TextCapitalization.characters,
            style: codeStyle(context),
            decoration: const InputDecoration(labelText: 'Code on the car', hintText: 'ABCD-EFGH', border: OutlineInputBorder()),
          ),
          if (!kIsWeb)
            TextButton.icon(onPressed: () => setState(() => _scanning = true), icon: const Icon(Icons.qr_code_scanner), label: const Text('Scan instead')),
          const SizedBox(height: 12),
          TextField(
            controller: _name,
            maxLength: 40,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name (optional)', hintText: "e.g. Mike's Blazer", border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _claim,
            child: const Padding(padding: EdgeInsets.all(14), child: Text('Continue')),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ]),
    );
  }
}
