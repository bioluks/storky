import 'dart:io' show Platform;

import 'package:flutter_zxing/scanner.dart';
import 'package:material_ui/material_ui.dart';

import '../ui/format.dart';
import '../ui/widgets.dart';

/// True where a camera scanner is likely available (phones/tablets).
bool get canScanMac => Platform.isAndroid || Platform.isIOS;

/// Opens the camera scanner and returns a normalized MAC address
/// (`aa:bb:cc:dd:ee:ff`) read from a device label barcode, or null when the
/// user cancels or the code holds no MAC.
Future<String?> scanMac(BuildContext context) async {
  final Barcode? barcode = await scanBarcode(
    context,
    formats: {...BarcodeFormat.linear, ...BarcodeFormat.matrix},
    hint: 'Point at the MAC barcode',
  );
  if (barcode == null) return null;
  final mac = Fmt.findMac(barcode.text);
  if (mac == null && context.mounted) {
    showInfo(context, 'No MAC address found in: ${barcode.text}');
  }
  return mac;
}
