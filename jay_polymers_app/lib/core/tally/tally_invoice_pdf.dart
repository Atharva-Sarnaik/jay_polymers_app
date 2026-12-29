import 'package:flutter/services.dart' show rootBundle;
import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../shared/models/models.dart';
import '../config/app_config.dart';
import '../pricing/money_engine.dart';
import 'invoice_fields.dart';

class InvoiceDisplayModel {
  final int taxablePaise;
  final int cgstPaise;
  final int sgstPaise;
  final int igstPaise;
  final int totalTaxPaise;
  final int roundOffPaise;
  final int payablePaise;
  final bool isInterState;
  final List<List<String>> rows;

  const InvoiceDisplayModel({
    required this.taxablePaise,
    required this.cgstPaise,
    required this.sgstPaise,
    required this.igstPaise,
    required this.totalTaxPaise,
    required this.roundOffPaise,
    required this.payablePaise,
    required this.isInterState,
    required this.rows,
  });
}

class TallyInvoicePdf {
  TallyInvoicePdf._();

  /// Computes the authoritative document display model using immutable order/line snapshots
  /// when present, guaranteeing field-level parity with Tally XML and database totals.
  static InvoiceDisplayModel computeDisplayModel({
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    required String sellerGstin,
    bool roundOffEnabled = true,
  }) {
    if (order.taxRegime == 'AMBIGUOUS') {
      throw StateError(
        'Supply state / tax regime is AMBIGUOUS; resolve before generating invoice PDF.',
      );
    }

    final orderDiscPct = order.orderDiscountPct ?? 0.0;
    final sellerState = RegExp(r'^\d{2}').hasMatch(sellerGstin)
        ? sellerGstin.substring(0, 2)
        : null;
    final buyerGstin = customer.gstin ?? '';
    final buyerState = RegExp(r'^\d{2}').hasMatch(buyerGstin)
        ? buyerGstin.substring(0, 2)
        : (customer.stateCode != null &&
                  RegExp(r'^\d{2}$').hasMatch(customer.stateCode!)
              ? customer.stateCode
              : null);
    final isInterState = order.taxRegime != null
        ? order.taxRegime == 'INTERSTATE'
        : (sellerState != null &&
              buyerState != null &&
              sellerState != buyerState);

    final hasAuthoritativeOrder =
        order.payablePaise != null &&
        order.taxablePaise != null &&
        order.totalTaxPaise != null;

    final quote = MoneyEngine.computeQuote(
      orderDiscountPct: orderDiscPct,
      isInterState: isInterState,
      roundOffEnabled: hasAuthoritativeOrder
          ? (order.roundOffPaise ?? 0) != 0 ||
                ((order.payablePaise! -
                        (order.taxablePaise! + order.totalTaxPaise!)) !=
                    0)
          : roundOffEnabled,
      lines: lineItems.map((item) {
        final variant = variantsById[item.variantId];
        // Prefer immutable line snapshot GST rate over mutable catalog variant
        final gstRate = item.lineTaxablePaise != null
            ? item.gstRatePct
            : (item.gstRatePct != 18.0
                  ? item.gstRatePct
                  : (variant?.gstRatePct ?? item.gstRatePct));
        return MoneyLineInput(
          variantId: item.variantId,
          qty: item.qty,
          mrp: item.mrpSnapshot,
          stdDiscountPct: item.stdDiscountRateSnapshot,
          additionalDiscountPct: item.additionalDiscountRate,
          gstRatePct: gstRate,
        );
      }).toList(),
    );

    final rows = <List<String>>[];
    for (int i = 0; i < lineItems.length; i++) {
      final item = lineItems[i];
      final variant = variantsById[item.variantId];
      final qLine = quote.lines[i];
      final lineTaxableP = item.lineTaxablePaise ?? qLine.taxablePaise;
      final gstRate = item.lineTaxablePaise != null
          ? item.gstRatePct
          : qLine.gstRatePct;
      final unit = item.unitSnapshot ?? variant?.tallyUnit ?? 'Nos';
      final effectiveRate = item.qty > 0
          ? (lineTaxableP / 100.0) / item.qty
          : 0.0;

      rows.add([
        '${i + 1}',
        '${item.brandName ?? ''} ${item.seriesName ?? ''} ${item.variantName ?? ''}\nSKU ${variant?.sku ?? item.variantId}'
            .trim(),
        item.hsnCode ?? variant?.hsnCode ?? '',
        '${item.qty} $unit',
        item.mrpSnapshot.toStringAsFixed(2),
        effectiveRate.toStringAsFixed(4),
        '${gstRate.toStringAsFixed(2).replaceFirst(RegExp(r'\.00$'), '')}%',
        (lineTaxableP / 100.0).toStringAsFixed(2),
      ]);
    }

    return InvoiceDisplayModel(
      taxablePaise: order.taxablePaise ?? quote.taxablePaise,
      cgstPaise: isInterState ? 0 : (order.cgstPaise ?? quote.cgstPaise),
      sgstPaise: isInterState ? 0 : (order.sgstPaise ?? quote.sgstPaise),
      igstPaise: isInterState ? (order.igstPaise ?? quote.igstPaise) : 0,
      totalTaxPaise: order.totalTaxPaise ?? quote.totalTaxPaise,
      roundOffPaise: order.roundOffPaise ?? quote.roundOffPaise,
      payablePaise: order.payablePaise ?? quote.payablePaise,
      isInterState: isInterState,
      rows: rows,
    );
  }

  static Future<Uint8List> build({
    required String invoiceNumber,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    AppSettings? settings,
    DateTime? invoiceDate,
    bool standalone = false,
    Map<String, String> details = const {},
    Map<String, dynamic>? ledgerDay,
  }) async {
    final fonts = await Future.wait(
      ['NotoSans', 'NotoSansDevanagari', 'NotoSansGujarati'].map(
        (name) async =>
            pw.Font.ttf(await rootBundle.load('assets/fonts/$name.ttf')),
      ),
    );
    final doc = pw.Document(
      theme: pw.ThemeData.withFont(
        base: fonts.first,
        bold: fonts.first,
        fontFallback: fonts.skip(1).toList(),
      ),
    );
    final dateStr = DateFormat(
      'dd MMM yyyy',
    ).format(invoiceDate ?? order.invoicedAt ?? DateTime.now());

    final companyName = (settings?.companyName.isNotEmpty ?? false)
        ? settings!.companyName
        : AppConfig.companyName;
    final sellerGstin = (settings?.sellerGstin.isNotEmpty ?? false)
        ? settings!.sellerGstin
        : AppConfig.sellerGstin;
    final sellerAddress = (settings?.sellerAddress.isNotEmpty ?? false)
        ? settings!.sellerAddress
        : AppConfig.sellerAddress;
    final buyerGstin = customer.gstin ?? '';
    final roundOffEnabled = settings?.roundOffEnabled ?? true;
    final footerTerms = settings?.invoiceTerms ?? '';

    final model = computeDisplayModel(
      order: order,
      customer: customer,
      lineItems: lineItems,
      variantsById: variantsById,
      sellerGstin: sellerGstin,
      roundOffEnabled: roundOffEnabled,
    );
    final ink = PdfColor.fromHex('#152C41');
    final teal = PdfColor.fromHex('#00675F');
    final muted = PdfColor.fromHex('#415669');
    final rule = PdfColor.fromHex('#BECED3');
    final tint = PdfColor.fromHex('#F1F6F7');
    final money = NumberFormat('#,##,##0.00', 'en_IN');
    String amount(int p) => money.format(p / 100);
    String field(String key) => details[key]?.trim() ?? '';
    String show(String s) => s.isEmpty ? '-' : s;
    pw.Widget text(
      String s, {
      double size = 8,
      PdfColor? color,
      bool bold = false,
      bool right = false,
    }) => pw.Text(
      s,
      textAlign: right ? pw.TextAlign.right : pw.TextAlign.left,
      style: pw.TextStyle(
        fontSize: size,
        color: color ?? ink,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      ),
    );
    pw.Widget label(String s) => text(s, size: 7, color: teal, bold: true);
    pw.Widget gap(double h) => pw.SizedBox(height: h);
    pw.Widget box(List<pw.Widget> children, {PdfColor? fill}) => pw.Container(
      padding: const pw.EdgeInsets.all(6),
      decoration: pw.BoxDecoration(
        color: fill,
        border: pw.Border.all(color: rule, width: .5),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: children,
      ),
    );
    pw.Widget pair(String k, String v, {bool strong = false}) => pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(flex: 4, child: text(k, color: muted, size: 7.6)),
          pw.Expanded(flex: 6, child: text(show(v), right: true, bold: strong)),
        ],
      ),
    );
    final separate = field('shipName').isNotEmpty;
    pw.Widget party(bool ship) {
      final alt = ship && separate;
      final gst = alt ? field('shipGstin') : buyerGstin;
      return box([
        label(ship ? 'CONSIGNEE  /  SHIP TO' : 'BUYER  /  BILL TO'),
        gap(3),
        text(alt ? field('shipName') : customer.name, size: 10, bold: true),
        text(show(alt ? field('shipAddress') : customer.address ?? '')),
        if (!alt && (customer.phone ?? '').isNotEmpty)
          text('Contact: ' + customer.phone!),
        gap(2),
        text('GSTIN/UIN: ' + show(gst)),
        text(
          stateLine(gst, alt ? field('shipState') : customer.stateCode ?? ''),
        ),
      ]);
    }

    final metadata = <String, String>{
      'Delivery note': field('delivery'),
      'Delivery note date': field('deliveryDate'),
      'Mode / terms of payment': field('payment'),
      'Reference no. & date': field('reference'),
      "Buyer's order no.": field('po'),
      "Buyer's order date": field('poDate'),
      'Dispatch doc no.': field('dispatch'),
      'Dispatched through': field('through'),
      'Destination': field('destination'),
      'Other references': field('other'),
      'Terms of delivery': field('terms'),
    }.entries.toList();
    final grid = pw.Table(
      border: pw.TableBorder.all(color: rule, width: .4),
      children: [
        for (int i = 0; i < metadata.length; i += 3)
          pw.TableRow(
            children: [
              for (final e in metadata.skip(i).take(3))
                pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      text(e.key, size: 6.8, color: muted),
                      text(show(e.value), size: 8, bold: true),
                    ],
                  ),
                ),
              if (i + 2 >= metadata.length)
                pw.Padding(
                  padding: const pw.EdgeInsets.all(5),
                  child: text('Currency: INR', color: teal),
                ),
            ],
          ),
      ],
    );
    const widths = [21, 143, 49, 30, 48, 54, 55, 30, 39, 66];
    pw.TableRow tableRow(List<String> values, int index) {
      final head = index < 0;
      return pw.TableRow(
        repeat: head,
        decoration: pw.BoxDecoration(
          color: head
              ? ink
              : index.isOdd
              ? tint
              : PdfColors.white,
        ),
        children: [
          for (int i = 0; i < values.length; i++)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 3,
                vertical: 2,
              ),
              child: text(
                values[i],
                size: head
                    ? 7.1
                    : i == 1
                    ? 7.6
                    : 7.3,
                bold: head || i == 9,
                right: i != 1 && i != 0,
                color: head ? PdfColors.white : ink,
              ),
            ),
        ],
      );
    }

    final lines = <pw.TableRow>[
      tableRow([
        'Sl.',
        'Description of goods\nand services',
        'HSN/SAC',
        'GST\nrate',
        'Quantity',
        'Rate incl.\nof GST',
        'Rate excl.\nof GST',
        'Per',
        'Disc.\n%',
        'Taxable\namount',
      ], -1),
    ];
    int packing = 0;
    for (int i = 0; i < lineItems.length; i++) {
      final l = lineItems[i], r = model.rows[i];
      final unit =
          l.unitSnapshot ?? variantsById[l.variantId]?.tallyUnit ?? 'Nos';
      final gst = double.parse(r[6].replaceAll('%', ''));
      final rate = l.mrpSnapshot;
      final discount =
          100 *
          (1 -
              (1 - l.stdDiscountRateSnapshot / 100) *
                  (1 - l.additionalDiscountRate / 100) *
                  (1 - (order.orderDiscountPct ?? 0) / 100));
      if (RegExp(
        r'packing\s*(?:&|and)\s*forwarding',
        caseSensitive: false,
      ).hasMatch(l.variantName ?? '')) {
        packing += l.lineTaxablePaise ?? (double.parse(r[7]) * 100).round();
      }
      lines.add(
        tableRow([
          r[0],
          r[1],
          show(r[2]),
          r[6],
          r[3],
          money.format(rate * (1 + gst / 100)),
          money.format(rate),
          unit,
          discount.abs() < .00001 ? '-' : discount.toStringAsFixed(2),
          money.format(double.parse(r[7])),
        ], i),
      );
    }
    final open = ledgerDay == null
        ? balancePaise(field('opening'))
        : ledgerDay['opening'] as int;
    final debit = ledgerDay == null
        ? model.payablePaise
        : ledgerDay['debit'] as int;
    final credit = ledgerDay == null
        ? balancePaise(field('credit'))
        : ledgerDay['credit'] as int;
    if (ledgerDay != null && open! + debit - credit! != ledgerDay['closing']) {
      throw const FormatException('Invalid invoice balance');
    }
    String balance(int p) => '${amount(p.abs())} ${p < 0 ? "Cr" : "Dr"}';
    final upi = field('upi');
    final holder = field('holder');
    final qr = paymentUri(upi, holder, invoiceNumber, model.payablePaise);
    final summary = pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Expanded(
          flex: 55,
          child: box([
            label('AMOUNT CHARGEABLE IN WORDS'),
            gap(3),
            text(rupeeWords(model.payablePaise), size: 9, bold: true),
            gap(6),
            pair('Previous balance', open == null ? '' : balance(open)),
            pair('Today debit (+)', balance(debit)),
            pair('Today credit (-)', credit == null ? '' : amount(credit)),
            pair(
              'Total balance',
              open == null || credit == null
                  ? ''
                  : balance(open + debit - credit),
              strong: true,
            ),
          ]),
        ),
        pw.SizedBox(width: 8),
        pw.Expanded(
          flex: 45,
          child: box([
            if (packing != 0) ...[
              pair('Goods subtotal', amount(model.taxablePaise - packing)),
              pair('Packing & forwarding', amount(packing)),
            ],
            pair('Taxable value', amount(model.taxablePaise), strong: true),
            if (model.isInterState)
              pair('IGST', amount(model.igstPaise))
            else ...[
              pair('CGST', amount(model.cgstPaise)),
              pair('SGST', amount(model.sgstPaise)),
            ],
            pair('Round off', amount(model.roundOffPaise)),
            gap(4),
            pw.Container(
              color: teal,
              padding: const pw.EdgeInsets.all(7),
              child: pw.Row(
                children: [
                  text('TOTAL', size: 9, color: PdfColors.white, bold: true),
                  pw.Expanded(
                    child: text(
                      '₹ ' + amount(model.payablePaise),
                      size: 12,
                      color: PdfColors.white,
                      bold: true,
                      right: true,
                    ),
                  ),
                ],
              ),
            ),
            gap(2),
            text('E. & O.E.', size: 6.8, right: true),
          ], fill: tint),
        ),
      ],
    );
    doc.addPage(
      pw.MultiPage(
        maxPages: 200,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(24, 22, 24, 18),
        header: (c) => pw.Container(
          margin: const pw.EdgeInsets.only(bottom: 7),
          padding: const pw.EdgeInsets.only(bottom: 7),
          decoration: pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(color: teal, width: 1.6)),
          ),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                flex: 64,
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    text(companyName, size: 16, bold: true),
                    gap(2),
                    text(sellerAddress),
                    text(
                      'GSTIN/UIN: ' +
                          sellerGstin +
                          '   |   ' +
                          stateLine(
                            sellerGstin,
                            settings?.sellerStateCode ?? '',
                          ),
                      size: 7.6,
                    ),
                    text('UDYAM: ' + show(field('udyam')), size: 7.6),
                    text(
                      'Contact: ' +
                          show(settings?.sellerPhone ?? '') +
                          '   |   Email: ' +
                          show(settings?.sellerEmail ?? ''),
                      size: 7.4,
                    ),
                  ],
                ),
              ),
              pw.SizedBox(width: 8),
              pw.Expanded(
                flex: 36,
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    text('TAX INVOICE', size: 15, color: teal, bold: true),
                    gap(4),
                    text(
                      'Invoice no.  ' + invoiceNumber,
                      size: 10,
                      bold: true,
                      right: true,
                    ),
                    text('Dated  ' + dateStr, size: 9),
                    if (c.pageNumber > 1)
                      text(
                        'Continued  /  ' + customer.name,
                        size: 7,
                        right: true,
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        footer: (c) => pw.Container(
          margin: const pw.EdgeInsets.only(top: 7),
          padding: const pw.EdgeInsets.only(top: 4),
          decoration: pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: rule, width: .6)),
          ),
          child: pw.Row(
            children: [
              pw.Expanded(
                child: text(
                  'Computer-generated invoice   /   ' +
                      (standalone ? 'Standalone' : 'TallyPrime') +
                      '   /   ' +
                      invoiceNumber,
                  size: 7,
                  color: muted,
                ),
              ),
              text(
                'Page ${c.pageNumber} of ${c.pagesCount}',
                size: 7,
                color: muted,
              ),
            ],
          ),
        ),
        build: (c) => [
          pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(child: party(false)),
              pw.SizedBox(width: 7),
              pw.Expanded(child: party(true)),
            ],
          ),
          gap(6),
          grid,
          gap(6),
          pw.Table(
            columnWidths: {
              for (int i = 0; i < widths.length; i++)
                i: pw.FlexColumnWidth(widths[i].toDouble()),
            },
            border: pw.TableBorder.all(color: rule, width: .35),
            children: lines,
          ),
          gap(6),
          pw.Column(
            children: [
              summary,
              gap(7),
              box([
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    if (qr != null) ...[
                      pw.Column(
                        children: [
                          pw.Container(
                            color: PdfColors.white,
                            padding: const pw.EdgeInsets.all(6),
                            child: pw.BarcodeWidget(
                              barcode: pw.Barcode.qrCode(),
                              data: qr,
                              width: 61,
                              height: 61,
                              drawText: false,
                            ),
                          ),
                          label('SCAN TO PAY'),
                        ],
                      ),
                      pw.SizedBox(width: 12),
                    ],
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          label("COMPANY'S BANK DETAILS"),
                          gap(4),
                          text('A/c holder: ' + show(holder)),
                          text('Bank: ' + show(field('bank'))),
                          text(
                            'A/c no.: ' + show(field('account')),
                            bold: true,
                          ),
                          text(
                            'Branch: ' +
                                show(field('branch')) +
                                '   |   IFSC: ' +
                                show(field('ifsc')),
                          ),
                          if (qr != null) text('UPI: ' + upi),
                        ],
                      ),
                    ),
                    pw.SizedBox(width: 12),
                    pw.Expanded(
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          label('REMARKS'),
                          text(show(field('remarks'))),
                          gap(5),
                          label('TERMS'),
                          text(show(footerTerms)),
                        ],
                      ),
                    ),
                  ],
                ),
              ]),
              gap(8),
              pw.Row(
                children: [
                  pw.Expanded(
                    child: box([
                      gap(25),
                      text("Customer's seal and signature", size: 8),
                    ]),
                  ),
                  pw.SizedBox(width: 7),
                  pw.Expanded(
                    child: box([
                      text('For ' + companyName, bold: true, right: true),
                      gap(15),
                      text('Authorised signatory', right: true),
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
    return doc.save();
  }
}
