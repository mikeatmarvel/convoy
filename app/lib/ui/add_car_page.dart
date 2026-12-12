import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../state/app_state.dart';

Future<void> openAddCar(BuildContext context, {String? code}) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => AddCarPage(initialCode: code)));

/// Scan the QR on the car screen (or type its code), name the car, and share it with a circle.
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
  bool _shareWithCircle = true;
  bool _busy = false;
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

  Future<void> _claim() async {
    final code = _extract(_code.text);
    if (code == null) {
      setState(() => _error = 'Enter the 8-character code shown on the car.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final s = AppState.instance;
      final res = await s.claimCar(code,
          name: _name.text.trim().isEmpty ? null : _name.text.trim(),
          shareWithCircle: _shareWithCircle ? s.selectedCircleId : null);
      if (!mounted) return;
      final moved = res['movedFromAnotherAccount'] == true;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${res['name']} added${moved ? ' (moved from another account)' : ''}'),
      ));
      Navigator.pop(context);
    } catch (e) {
      setState(() => _error = e.toString().contains('expired')
          ? 'That code expired. Tap "New code" on the car.'
          : "Couldn't add that car. Check the code and try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final circle = AppState.instance.selectedCircle;
    return Scaffold(
      appBar: AppBar(title: const Text('Add a car')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        const Text('On the car screen, open Convoy and tap +. A code appears.'),
        const SizedBox(height: 16),
        if (_scanning)
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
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
            style: const TextStyle(fontSize: 22, letterSpacing: 3, fontFamily: 'monospace'),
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
          if (circle != null)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _shareWithCircle,
              onChanged: (v) => setState(() => _shareWithCircle = v ?? false),
              title: Text('Show this car to ${circle.name}'),
              subtitle: const Text('You can change this per circle later'),
            ),
          const SizedBox(height: 8),
          FilledButton(
            onPressed: _busy ? null : _claim,
            child: const Padding(padding: EdgeInsets.all(14), child: Text('Add car')),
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
