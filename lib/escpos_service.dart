import 'package:flutter/foundation.dart';
import 'cloud_sync_service.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'models.dart';

class EscPosService {
  static const int lineChars = 48; // 80mm Font A

  // Comandi base ESC/POS
  static List<int> get init => [0x1B, 0x40];
  static List<int> get alignLeft => [0x1B, 0x61, 0x00];
  static List<int> get alignCenter => [0x1B, 0x61, 0x01];
  static List<int> get alignRight => [0x1B, 0x61, 0x02];
  static List<int> get fontA => [0x1B, 0x4D, 0x00]; // 48 col
  static List<int> get fontB => [0x1B, 0x4D, 0x01]; // 64 col (micro-testo legale)
  static List<int> get boldOn => [0x1B, 0x45, 0x01];
  static List<int> get boldOff => [0x1B, 0x45, 0x00];
  static List<int> get sizeNormal => [0x1D, 0x21, 0x00];
  static List<int> get sizeDouble => [0x1D, 0x21, 0x11];
  static List<int> get sizeTall => [0x1D, 0x21, 0x01];
  static List<int> get cutPaper => [0x0A, 0x0A, 0x0A, 0x0A, 0x1D, 0x56, 0x41, 0x03];
  static List<int> get beep => [0x1B, 0x42, 0x02, 0x02];

  static String _sanitize(String text) {
    return text
        .replaceAll('€', 'EUR')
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

  static String _fmtEur(double val) => val.toStringAsFixed(2).replaceAll('.', ',');

  static String _row(String left, String right, {int width = 48}) {
    final l = _sanitize(left);
    final r = _sanitize(right);
    final space = width - l.length - r.length;
    if (space <= 1) {
      return '$l $r\n';
    }
    return '$l${' ' * space}$r\n';
  }

  /// Due colonne affiancate a sinistra (es. Negozio: 9455 | Cassa: 2)
  static String _twoCols(String col1, String col2, {int col2Start = 24}) {
    final c1 = _sanitize(col1);
    final c2 = _sanitize(col2);
    final pad = (col2Start - c1.length).clamp(2, 40);
    return '$c1${' ' * pad}$c2\n';
  }

  /// Spezza testo su più righe pulite per colonna stretta
  static List<String> _wrapText(String text, int maxLen) {
    final clean = _sanitize(text).trim();
    if (clean.isEmpty) return [''];
    final words = clean.split(RegExp(r'\s+'));
    final lines = <String>[];
    var current = '';
    for (final w in words) {
      if (current.isEmpty) {
        current = w;
      } else if (current.length + 1 + w.length <= maxLen) {
        current += ' $w';
      } else {
        lines.add(current);
        current = w;
      }
    }
    if (current.isNotEmpty) lines.add(current);
    return lines;
  }

  static String _divider([String char = '-']) => '${char * lineChars}\n';

  /// Barcode nativo ESC/POS Code128 (GS k 73) con testo HRI sotto
  static List<int> _barcode128(String data) {
    final clean = _sanitize(data).replaceAll(RegExp(r'[^A-Za-z0-9\-]'), '');
    if (clean.isEmpty) return [];
    // Prefisso Code B: {B
    final payload = latin1.encode('{B$clean');
    return <int>[
      0x1D, 0x48, 0x02, // HRI sotto il barcode
      0x1D, 0x66, 0x01, // Font B per HRI
      0x1D, 0x68, 0x46, // Altezza barcode 70 dots
      0x1D, 0x77, 0x02, // Larghezza barra 2
      0x1D, 0x6B, 0x49, payload.length,
      ...payload,
    ];
  }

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
      ..._txt('\nTest connessione rete OK\n'),
      ..._txt('Stampante: $label\n'),
      ..._txt('IP: $ip:$port\n'),
      ...beep,
      ...cutPaper,
    ];
    await sendBytes(ip, port, bytes);
  }

  /// Cambio IP hardware Xprinter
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

  /// Converte immagine in comando raster ESC/POS (GS v 0)
  static List<int> imageToEscPosRaster(Uint8List imageBytes, {int maxWidth = 576, int threshold = 150}) {
    final decoded = img.decodeImage(imageBytes);
    if (decoded == null) return [];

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

  /// Stampa Comanda Reparto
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
      ..._txt('Data/Ora: $nowStr | ID #${(order.id.length >= 4 ? order.id.substring(order.id.length - 4) : order.id)}\n'),
      if (order.waiterName.trim().isNotEmpty)
        ..._txt('Cameriere: ${order.waiterName.trim()}\n'),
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

    if (order.generalNote.trim().isNotEmpty) {
      bytes.addAll([
        ..._txt(_divider('-')),
        ...boldOn,
        ...sizeTall,
        ..._txt('NOTE FINALI: ${order.generalNote.trim()}\n'),
        ...sizeNormal,
        ...boldOff,
      ]);
    }

    bytes.addAll([
      ..._txt(_divider('=')),
      ...beep,
      ...cutPaper,
    ]);

    if (kIsWeb) {
      await CloudSyncService.enqueuePrintJob({
        'type': 'kitchen',
        'role': printer.role,
        'deptTitle': deptTitle,
        'isUpdate': isUpdate,
        'order': {
          'id': order.id,
          'tableOrCustomer': order.tableOrCustomer,
          'pickupTime': order.pickupTime,
          'isPreorder': order.isPreorder,
          'waiterName': order.waiterName,
          'generalNote': order.generalNote,
        },
        'items': deptItems
            .map((i) => {
                  'id': i.id,
                  'name': i.name,
                  'qty': i.qty,
                  'department': i.department,
                  'note': i.note,
                })
            .toList(),
      });
      return;
    }
    await sendBytes(printer.ip, printer.port, bytes);
  }

  /// Stampa Scontrino Commerciale ad alta fedeltà (layout pulito a colonne + doppia altezza + Code128)
  static Future<void> printReceipt({
    required PrinterDevice printer,
    required ReceiptConfig config,
    required List<ReceiptItem> items,
    required double discountAmount,
    required String paymentMethod,
    required DateTime dateTime,
    required int docNumber,
    double? tenderedAmount,
  }) async {
    final dateOnly = DateFormat('dd-MM-yyyy').format(dateTime);
    final dateShort = DateFormat('d/MM/yy').format(dateTime);
    final timeOnly = DateFormat('HH:mm').format(dateTime);
    final docFormatted = '1066-${docNumber.toString().padLeft(4, '0')}';

    final bytes = <int>[...init, ...fontA, ...alignCenter];

    // 1. Logo raster (se presente)
    if (config.logoBase64.isNotEmpty) {
      try {
        final logoBytes = base64Decode(config.logoBase64);
        bytes.addAll(imageToEscPosRaster(logoBytes, maxWidth: 360));
        bytes.addAll(_txt('\n'));
      } catch (_) {}
    }

    // 2. Intestazione società e dati fiscali
    bytes.addAll([
      ...boldOn,
      ..._txt('${config.businessName}\n'),
      ...boldOff,
    ]);

    if (config.legalSubtitle.isNotEmpty) {
      bytes.addAll(fontB);
      for (final line in _wrapText(config.legalSubtitle, 58)) {
        bytes.addAll(_txt('$line\n'));
      }
      bytes.addAll(fontA);
    }

    if (config.address.isNotEmpty) {
      for (final line in _wrapText(config.address, 42)) {
        bytes.addAll(_txt('$line\n'));
      }
    }
    if (config.vatNumber.isNotEmpty) bytes.addAll(_txt('${config.vatNumber}\n'));
    if (config.phone.isNotEmpty) bytes.addAll(_txt('${config.phone}\n'));

    bytes.addAll([
      ..._txt('\n'),
      ...boldOn,
      ..._txt('DOCUMENTO COMMERCIALE\n'),
      ...boldOff,
      ..._txt('di vendita o prestazione\n\n'),
    ]);

    // 3. Intestazione tabella 3 colonne: DESCRIZIONE (26) | IVA (10) | Prezzo(€) (12) = 48
    bytes.addAll([
      ...alignLeft,
      ..._txt('DESCRIZIONE                  IVA      Prezzo(EUR)\n\n'),
    ]);

    double subtotal = 0;
    double totalVat = 0;

    for (final it in items) {
      subtotal += it.total;
      final net = it.total / (1 + it.vatRate / 100.0);
      totalVat += (it.total - net);

      final prefix = it.qty > 1 ? '${it.qty}x ' : '';
      final descLines = _wrapText('$prefix${it.name}', 25);
      final vatStr = '${it.vatRate},00%';
      final priceStr = _fmtEur(it.total);

      for (int i = 0; i < descLines.length; i++) {
        final descCol = descLines[i].padRight(26);
        if (i == descLines.length - 1) {
          final vatCol = vatStr.padLeft(8).padRight(10);
          final priceCol = priceStr.padLeft(12);
          bytes.addAll(_txt('$descCol$vatCol$priceCol\n'));
        } else {
          bytes.addAll(_txt('$descCol\n'));
        }
      }
    }

    if (discountAmount > 0) {
      bytes.addAll(_txt(_row('BUONO / SCONTO', '-${_fmtEur(discountAmount)}')));
    }

    final finalTotal = (subtotal - discountAmount).clamp(0.0, double.infinity);
    final paid = (tenderedAmount != null && tenderedAmount >= finalTotal) ? tenderedAmount : finalTotal;
    final change = (paid - finalTotal).clamp(0.0, double.infinity);

    // 4. Blocco Totali a Doppia Altezza (sizeTall)
    bytes.addAll([
      ..._txt('\n'),
      ...boldOn,
      ...sizeTall,
      ..._txt(_row('TOTALE COMPLESSIVO', _fmtEur(finalTotal))),
      ...boldOff,
      ..._txt(_row('di cui IVA', _fmtEur(totalVat))),
      ...sizeNormal,
      ..._txt('\n'),
    ]);

    // 5. Dettaglio incasso e resto
    final payLabel = paymentMethod.toLowerCase().contains('contant')
        ? 'Pagamento contante'
        : 'Pagamento $paymentMethod';
    bytes.addAll([
      ..._txt(_row(payLabel, _fmtEur(paid))),
      ..._txt(_row('Resto', _fmtEur(change))),
      ..._txt(_row('Importo pagato', _fmtEur(finalTotal))),
      ..._txt('\n'),
    ]);

    // 6. Blocco centrale data, numero documento e matricola RT
    bytes.addAll([
      ...alignCenter,
      ..._txt('$dateOnly $timeOnly\n'),
      ..._txt('DOCUMENTO N. $docFormatted\n\n'),
      if (config.rtCode.isNotEmpty) ..._txt('${config.rtCode}\n\n'),
      ..._txt('DETTAGLIO FORME di PAGAMENTO\n'),
      ...alignLeft,
      ..._txt(_row(paymentMethod.toLowerCase().contains('contant') ? 'Euro' : paymentMethod, _fmtEur(paid))),
      ..._txt('\n'),
    ]);

    // 7. Metadati punto vendita a 2 colonne + operatore/cliente
    bytes.addAll([
      ..._txt(_twoCols('Negozio: ${config.storeCode}', 'Cassa: ${config.registerNumber}')),
      ..._txt(_twoCols('Data: $dateShort', 'Ora: $timeOnly')),
      ..._txt('Scontrino: ${2074260 + docNumber}\n'),
      if (config.sellerName.isNotEmpty) ...[
        ..._txt('Venditore:\n'),
        ..._txt('${config.sellerName}\n'),
      ],
      if (config.cashierName.isNotEmpty) ..._txt('Cassiere: ${config.cashierName}\n'),
      if (config.customerName.isNotEmpty) ..._txt('Cliente: ${config.customerName}\n'),
      ..._txt('\n'),
    ]);

    // 8. Footer + Barcode Code128
    bytes.addAll([
      ...alignCenter,
      if (config.returnPolicy.isNotEmpty) ..._txt('${config.returnPolicy}\n\n'),
      if (config.footerNotes.isNotEmpty) ..._txt('${config.footerNotes}\n\n'),
      ...alignLeft,
      ..._txt('NUMERO CASSA    999\n\n'),
      ...alignCenter,
      ..._barcode128('T11F1IVN1141117J1GG4C1XG0'),
      ...cutPaper,
    ]);

    if (kIsWeb) {
      throw Exception('La stampa scontrino fiscale diretto richiede la Cassa locale');
    }
    await sendBytes(printer.ip, printer.port, bytes);
  }

  /// Stampa Nota Libera Istantanea in reparto (senza articoli obbligatori)
  static Future<void> printStandaloneNote({
    required PrinterDevice printer,
    required String deptTitle,
    required String tableOrCustomer,
    required String noteText,
    String waiterName = "",
  }) async {
    if (noteText.trim().isEmpty) return;
    final nowStr = DateFormat("dd/MM/yyyy HH:mm").format(DateTime.now());
    final bytes = <int>[
      ...init,
      ...alignCenter,
      ...boldOn,
      ...sizeDouble,
      ..._txt("** NOTA RAPIDA **\n"),
      ..._txt("${deptTitle.toUpperCase()}\n"),
      ...sizeNormal,
      ..._txt(_divider("=")),
      ...alignLeft,
      ...sizeTall,
      ..._txt("TAVOLO / CLIENTE: $tableOrCustomer\n"),
      ...sizeNormal,
      ...boldOff,
      if (waiterName.isNotEmpty) ..._txt("Cameriere: $waiterName\n"),
      ..._txt("Ora: $nowStr\n"),
      ..._txt(_divider("-")),
      ...boldOn,
      ...sizeTall,
      ..._txt("${noteText.trim()}\n"),
      ...sizeNormal,
      ...boldOff,
      ..._txt(_divider("=")),
      ...beep,
      ...cutPaper,
    ];
    if (kIsWeb) {
      await CloudSyncService.enqueuePrintJob({
        'type': 'note',
        'role': printer.role,
        'deptTitle': deptTitle,
        'tableOrCustomer': tableOrCustomer,
        'noteText': noteText,
        'waiterName': waiterName,
      });
      return;
    }
    await sendBytes(printer.ip, printer.port, bytes);
  }

  /// Stampa Preconto Tavolo (riepilogo non fiscale con coperti, totale e divisione opzionale)
  static Future<void> printPreconto({
    required PrinterDevice printer,
    required String restaurantName,
    required String tableName,
    required String roomName,
    required int covers,
    required double coverPrice,
    required List<Map<String, dynamic>> lines,
    String waiterName = "",
    int splitCount = 1,
  }) async {
    final nowStr = DateFormat("dd/MM/yyyy HH:mm").format(DateTime.now());
    final bytes = <int>[
      ...init,
      ...alignCenter,
      ...boldOn,
      ...sizeTall,
      ..._txt("$restaurantName\n"),
      ...sizeNormal,
      ..._txt("PRECONTO - NON FISCALE\n\n"),
      ...boldOff,
      ...alignLeft,
      ..._txt(_row("Tavolo: $tableName ($roomName)", "Coperti: $covers")),
      if (waiterName.isNotEmpty) ..._txt("Operatore: $waiterName\n"),
      ..._txt("Data/Ora: $nowStr\n\n"),
      ..._txt("Q.TA DESCRIZIONE                     IMPORTO\n"),
      ..._txt(_divider("-")),
    ];

    double grandTotal = 0;
    if (covers > 0 && coverPrice > 0) {
      final cTot = covers * coverPrice;
      grandTotal += cTot;
      bytes.addAll(_txt(_row("${covers}x Coperto", _fmtEur(cTot))));
    }

    for (final l in lines) {
      final qty = l["qty"] as int;
      final name = l["name"] as String;
      final tot = (l["total"] as num).toDouble();
      grandTotal += tot;
      bytes.addAll(_txt(_row("${qty}x$name", _fmtEur(tot))));
    }

    bytes.addAll([
      ..._txt(_divider("-")),
      ...boldOn,
      ...sizeTall,
      ..._txt(_row("TOTALE PRECONTO", "EUR ${_fmtEur(grandTotal)}")),
      if (splitCount > 1) ...[
        ..._txt(_divider("-")),
        ..._txt(_row("DIVISO $splitCount PERSONE", "")),
        ..._txt(_row("QUOTA A PERSONA", "EUR ${_fmtEur(grandTotal / splitCount)}")),
      ],
      ...sizeNormal,
      ...boldOff,
      ..._txt("\n"),
      ...alignCenter,
      ..._txt("Documento pro-forma non valido ai fini fiscali\n"),
      ...cutPaper,
    ]);

    if (kIsWeb) {
      await CloudSyncService.enqueuePrintJob({
        'type': 'preconto',
        'role': printer.role,
        'restaurantName': restaurantName,
        'tableName': tableName,
        'roomName': roomName,
        'covers': covers,
        'coverPrice': coverPrice,
        'lines': lines,
        'waiterName': waiterName,
        'splitCount': splitCount,
      });
      return;
    }
    await sendBytes(printer.ip, printer.port, bytes);
  }

  static List<int> _escposQrCode(String data, {int moduleSize = 6}) {
    final payload = utf8.encode(data);
    final len = payload.length + 3;
    final pL = len & 0xFF;
    final pH = (len >> 8) & 0xFF;
    return [
      0x1D, 0x28, 0x6B, 0x04, 0x00, 0x31, 0x41, 0x32, 0x00, // Model 2
      0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x43, moduleSize.clamp(3, 10), // Size
      0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x45, 0x31, // Error correction M
      0x1D, 0x28, 0x6B, pL, pH, 0x31, 0x50, 0x30, // Store data
      ...payload,
      0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x51, 0x30, // Print QR
    ];
  }

  static Future<void> printClientQrSheet({
    required PrinterDevice printer,
    required String venueName,
    required String venueId,
    required String webQrUrl,
    required String androidApkUrl,
  }) async {
    final bytes = <int>[
      ...init,
      ...alignCenter,
      ...boldOn,
      ...sizeDouble,
      ..._txt('${venueName.toUpperCase()}\n'),
      ...sizeNormal,
      ..._txt('ACCESSO PALMARI & COMANDE\n'),
      ..._txt(_divider('=')),
      ..._txt('1. IPHONE / WEB APP (INQUADRA QR)\n'),
      ...boldOff,
      ..._escposQrCode(webQrUrl, moduleSize: 6),
      ..._txt('\nID Locale: $venueId\n'),
      ..._txt('Richiede PIN Cameriere per entrare\n'),
      ..._txt(_divider('-')),
      if (androidApkUrl.trim().isNotEmpty) ...[
        ...boldOn,
        ..._txt('2. SCARICA APP ANDROID (APK)\n'),
        ...boldOff,
        ..._escposQrCode(androidApkUrl.trim(), moduleSize: 6),
        ..._txt('\n'),
      ],
      ..._txt(_divider('=')),
      ..._txt('AFT Pos-Print Cloud System\n'),
      ...cutPaper,
    ];
    await sendBytes(printer.ip, printer.port, bytes);
  }
}
