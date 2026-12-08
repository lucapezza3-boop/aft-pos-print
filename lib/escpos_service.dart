import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'models.dart';

class EscPosService {
  static const int lineChars = 48; // 80mm paper standard Font A

  // Comandi base ESC/POS
  static List<int> get init => [0x1B, 0x40];
  static List<int> get alignLeft => [0x1B, 0x61, 0x00];
  static List<int> get alignCenter => [0x1B, 0x61, 0x01];
  static List<int> get alignRight => [0x1B, 0x61, 0x02];
  static List<int> get boldOn => [0x1B, 0x45, 0x01];
  static List<int> get boldOff => [0x1B, 0x45, 0x00];
  static List<int> get sizeNormal => [0x1D, 0x21, 0x00];
  static List<int> get sizeDouble => [0x1D, 0x21, 0x11];
  static List<int> get sizeTall => [0x1D, 0x21, 0x01];
  static List<int> get cutPaper => [0x0A, 0x0A, 0x0A, 0x1D, 0x56, 0x41, 0x03];
  static List<int> get beep => [0x1B, 0x42, 0x02, 0x02];

  static String _sanitize(String text) {
    return text
        .replaceAll('€', 'EUR ')
        .replaceAll('à', 'a\'')
        .replaceAll('è', 'e\'')
        .replaceAll('é', 'e\'')
        .replaceAll('ì', 'i\'')
        .replaceAll('ò', 'o\'')
        .replaceAll('ù', 'u\'')
        .replaceAll('À', 'A\'')
        .replaceAll('È', 'E\'')
        .replaceAll('É', 'E\'')
        .replaceAll('Ì', 'I\'')
        .replaceAll('Ò', 'O\'')
        .replaceAll('Ù', 'U\'');
  }

  static List<int> _txt(String text) => latin1.encode(_sanitize(text));

  static String _row(String left, String right, {int width = 48}) {
    final l = _sanitize(left);
    final r = _sanitize(right);
    final space = width - l.length - r.length;
    if (space <= 1) {
      return '$l $r\n';
    }
    return '$l${' ' * space}$r\n';
  }

  static String _divider([String char = '-']) => '${char * lineChars}\n';

  /// Invio diretto byte via TCP Socket porta 9100
  static Future<void> sendBytes(String ip, int port, List<int> bytes) async {
    final socket = await Socket.connect(ip, port, timeout: const Duration(seconds: 4));
    socket.add(Uint8List.fromList(bytes));
    await socket.flush();
    await socket.close();
  }

  /// Test rapido stampa + beep
  static Future<void> printTest(String ip, int port, String label) async {
    final bytes = <int>[
      ...init,
      ...alignCenter,
      ...boldOn,
      ...sizeDouble,
      ..._txt('AFT POS-PRINT\n'),
      ...sizeNormal,
      ...boldOff,
      ..._txt('Test connessione rete OK\n'),
      ..._txt('Stampante: $label\n'),
      ..._txt('IP: $ip:$port\n'),
      ..._txt(_divider('=')),
      ...beep,
      ...cutPaper,
    ];
    await sendBytes(ip, port, bytes);
  }

  /// Cambio IP hardware Xprinter (comando 1F 1B 1F 91 00 49 50 + 4 byte IP)
  static Future<void> changeXprinterIp(String currentIp, int port, String newIp) async {
    final parts = newIp.split('.').map((e) => int.parse(e.trim())).toList();
    if (parts.length != 4 || parts.any((p) => p < 0 || p > 255)) {
      throw Exception('Indirizzo IP non valido');
    }
    final cmd = <int>[0x1F, 0x1B, 0x1F, 0x91, 0x00, 0x49, 0x50, ...parts];
    await sendBytes(currentIp, port, cmd);
  }

  /// Scanner veloce sottorete locale porta 9100
  static Future<List<String>> scanNetwork({int port = 9100}) async {
    final found = <String>[];
    String subnet = '192.168.1';
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && addr.address.startsWith('192.168.')) {
            final p = addr.address.split('.');
            subnet = '${p[0]}.${p[1]}.${p[2]}';
            break;
          }
        }
      }
    } catch (_) {}

    final futures = <Future<void>>[];
    for (int i = 1; i <= 254; i++) {
      final ip = '$subnet.$i';
      futures.add(() async {
        try {
          final s = await Socket.connect(ip, port, timeout: const Duration(milliseconds: 280));
          s.destroy();
          found.add(ip);
        } catch (_) {}
      }());
    }
    await Future.wait(futures);
    found.sort();
    return found;
  }

  /// Converte immagine in comando raster ESC/POS (GS v 0) largh. max 576px (72mm)
  static List<int> imageToEscPosRaster(Uint8List imageBytes, {int maxWidth = 576, int threshold = 150}) {
    final decoded = img.decodeImage(imageBytes);
    if (decoded == null) return [];

    // Sfondo bianco per PNG trasparenti
    final canvas = img.Image(width: decoded.width, height: decoded.height);
    img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
    img.compositeImage(canvas, decoded);

    final resized = canvas.width > maxWidth
        ? img.copyResize(canvas, width: maxWidth, interpolation: img.Interpolation.average)
        : canvas;

    final w = resized.width;
    final h = resized.height;
    final bytesPerRow = (w + 7) ~/ 8;
    final rasterData = Uint8List(bytesPerRow * h);

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final pixel = resized.getPixel(x, y);
        final lum = (0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b).round();
        if (lum < threshold) {
          final byteIndex = y * bytesPerRow + (x >> 3);
          rasterData[byteIndex] |= (0x80 >> (x & 0x07));
        }
      }
    }

    final xL = bytesPerRow & 0xFF;
    final xH = (bytesPerRow >> 8) & 0xFF;
    final yL = h & 0xFF;
    final yH = (h >> 8) & 0xFF;

    return <int>[
      0x1D, 0x76, 0x30, 0x00,
      xL, xH, yL, yH,
      ...rasterData,
    ];
  }

  /// Stampa Comanda Reparto (Bar / Pizzeria / Cucina) o Annullamento
  static Future<void> printKitchenTicket({
    required PrinterDevice printer,
    required KitchenOrder order,
    required List<OrderItem> deptItems,
    required String deptTitle,
    bool isCancellation = false,
    bool isUpdate = false,
  }) async {
    if (deptItems.isEmpty) return;
    final nowStr = DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now());

    final bytes = <int>[
      ...init,
      ...alignCenter,
      ...boldOn,
      ...sizeDouble,
      if (isCancellation) ..._txt('*** ANNULLAMENTO ***\n'),
      if (isUpdate && !isCancellation) ..._txt('** MODIFICA ORDINE **\n'),
      ..._txt('${deptTitle.toUpperCase()}\n'),
      ...sizeNormal,
      ..._txt(_divider('=')),
      ...alignLeft,
      ...sizeTall,
      ..._txt('TAVOLO / CLIENTE: ${order.tableOrCustomer}\n'),
      if (order.isPreorder && order.pickupTime.isNotEmpty)
        ..._txt('PRENOTO ORE: ${order.pickupTime}\n'),
      ...sizeNormal,
      ...boldOff,
      ..._txt('Data/Ora: $nowStr | ID #${order.id.substring(order.id.length - 4)}\n'),
      if (order.generalNote.isNotEmpty) ...[
        ...boldOn,
        ..._txt('NOTA ORDINE: ${order.generalNote}\n'),
        ...boldOff,
      ],
      ..._txt(_divider('-')),
    ];

    for (final item in deptItems) {
      bytes.addAll(boldOn);
      bytes.addAll(sizeTall);
      bytes.addAll(_txt('${item.qty}x ${item.name}\n'));
      bytes.addAll(sizeNormal);
      bytes.addAll(boldOff);
      if (item.note.isNotEmpty) {
        bytes.addAll(_txt('   >> NOTE: ${item.note}\n'));
      }
    }

    bytes.addAll([
      ..._txt(_divider('=')),
      ...beep,
      ...cutPaper,
    ]);

    await sendBytes(printer.ip, printer.port, bytes);
  }

  /// Stampa Scontrino Personalizzato completo
  static Future<void> printReceipt({
    required PrinterDevice printer,
    required ReceiptConfig config,
    required List<ReceiptItem> items,
    required double discountAmount,
    required String paymentMethod,
    required DateTime dateTime,
    required int docNumber,
  }) async {
    final dtStr = DateFormat('dd/MM/yyyy HH:mm').format(dateTime);
    final bytes = <int>[...init, ...alignCenter];

    if (config.logoBase64.isNotEmpty) {
      try {
        final logoBytes = base64Decode(config.logoBase64);
        bytes.addAll(imageToEscPosRaster(logoBytes, maxWidth: 320));
        bytes.addAll(_txt('\n'));
      } catch (_) {}
    }

    bytes.addAll([
      ...boldOn,
      ...sizeTall,
      ..._txt('${config.businessName}\n'),
      ...sizeNormal,
      ...boldOff,
      if (config.address.isNotEmpty) ..._txt('${config.address}\n'),
      if (config.vatNumber.isNotEmpty) ..._txt('${config.vatNumber}\n'),
      if (config.phone.isNotEmpty) ..._txt('${config.phone}\n'),
      ..._txt(_divider('=')),
      ...alignLeft,
      ..._txt(_row('Doc. N. $docNumber', dtStr)),
      ..._txt(_divider('-')),
    ]);

    double subtotal = 0;
    final Map<int, double> vatBreakdown = {};

    for (final it in items) {
      subtotal += it.total;
      final net = it.total / (1 + it.vatRate / 100.0);
      final vat = it.total - net;
      vatBreakdown[it.vatRate] = (vatBreakdown[it.vatRate] ?? 0) + vat;

      final leftLabel = '${it.qty}x ${it.name} (IVA ${it.vatRate}%)';
      final rightPrice = it.total.toStringAsFixed(2);
      bytes.addAll(_txt(_row(leftLabel, rightPrice)));
    }

    final finalTotal = (subtotal - discountAmount).clamp(0.0, double.infinity);

    bytes.addAll([
      ..._txt(_divider('-')),
      ..._txt(_row('SUBTOTALE', 'EUR ${subtotal.toStringAsFixed(2)}')),
      if (discountAmount > 0)
        ..._txt(_row('BUONO / SCONTO', '-EUR ${discountAmount.toStringAsFixed(2)}')),
      ...boldOn,
      ...sizeTall,
      ..._txt(_row('TOTALE', 'EUR ${finalTotal.toStringAsFixed(2)}', width: 48)),
      ...sizeNormal,
      ...boldOff,
      ..._txt(_row('Pagamento:', paymentMethod)),
      ..._txt(_divider('-')),
      ..._txt('RIEPILOGO IVA:\n'),
    ]);

    vatBreakdown.forEach((rate, amount) {
      bytes.addAll(_txt(_row('Aliquota IVA $rate%', 'EUR ${amount.toStringAsFixed(2)}')));
    });

    bytes.addAll([
      ..._txt(_divider('=')),
      ...alignCenter,
      if (config.returnPolicy.isNotEmpty) ..._txt('${config.returnPolicy}\n\n'),
      if (config.footerNotes.isNotEmpty) ..._txt('${config.footerNotes}\n'),
      ...cutPaper,
    ]);

    await sendBytes(printer.ip, printer.port, bytes);
  }
}
