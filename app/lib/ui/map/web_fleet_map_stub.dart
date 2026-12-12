// Non-web stand-in for web_fleet_map.dart, so iOS/Android builds never compile JS interop.
import 'package:flutter/widgets.dart';

import 'fleet_map.dart';

class WebFleetMap extends StatelessWidget {
  const WebFleetMap({super.key, required this.config});
  final FleetMap config;

  @override
  Widget build(BuildContext context) => throw UnsupportedError('WebFleetMap is web-only');
}
