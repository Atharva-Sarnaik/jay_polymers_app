import 'package:flutter/services.dart' show rootBundle;
import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../shared/models/models.dart';
import '../config/app_config.dart';
import '../pricing/money_engine.dart';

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
      throw StateError('Supply state / tax regime is AMBIGUOUS; resolve before generating invoice PDF.');
    }

    final orderDiscPct = order.orderDiscountPct ?? 0.0;
    final sellerState = RegExp(r'^\d{2}').hasMatch(sellerGstin)
        ? sellerGstin.substring(0, 2)
        : null;
    final buyerGstin = customer.gstin ?? '';
    final buyerState = RegExp(r'^\d{2}').hasMatch(buyerGstin)
        ? buyerGstin.substring(0, 2)
        : (customer.stateCode != null && RegExp(r'^\d{2}$').hasMatch(customer.stateCode!)
            ? customer.stateCode
            : null);
    final isInterState = order.taxRegime != null
        ? order.taxRegime == 'INTERSTATE'
        : (sellerState != null && buyerState != null && sellerState != buyerState);

    final hasAuthoritativeOrder = order.payablePaise != null &&
        order.taxablePaise != null &&
        order.totalTaxPaise != null;

    final quote = MoneyEngine.computeQuote(
      orderDiscountPct: orderDiscPct,
      isInterState: isInterState,
      roundOffEnabled: hasAuthoritativeOrder
          ? (order.roundOffPaise ?? 0) != 0 ||
              ((order.payablePaise! - (order.taxablePaise! + order.totalTaxPaise!)) != 0)
          : roundOffEnabled,
      lines: lineItems.map((item) {
        final variant = variantsById[item.variantId];
        // Prefer immutable line snapshot GST rate over mutable catalog variant
        final gstRate = item.lineTaxablePaise != null
            ? item.gstRatePct
            : (item.gstRatePct != 18.0 ? item.gstRatePct : (variant?.gstRatePct ?? item.gstRatePct));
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
      final gstRate = item.lineTaxablePaise != null ? item.gstRatePct : qLine.gstRatePct;
      final unit = item.unitSnapshot ?? variant?.tallyUnit ?? 'Nos';
      final effectiveRate = item.qty > 0 ? (lineTaxableP / 100.0) / item.qty : 0.0;

      rows.add([
        '${i + 1}',
        '${item.brandName ?? ''} ${item.seriesName ?? ''} ${item.variantName ?? ''}\nSKU ${variant?.sku ?? item.variantId}'.trim(),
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
    bool standalone=false,
  }) async {
    final fonts = await Future.wait(['NotoSans','NotoSansDevanagari','NotoSansGujarati'].map(
      (name) async => pw.Font.ttf(await rootBundle.load('assets/fonts/$name.ttf'))));
    final doc = pw.Document(theme:pw.ThemeData.withFont(base:fonts.first,bold:fonts.first,fontFallback:fonts.skip(1).toList()));
    final dateStr = DateFormat('dd MMM yyyy').format(invoiceDate ?? order.invoicedAt ?? DateTime.now());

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
    final isInterState = model.isInterState;
    final rows = model.rows;
    final taxableTotal = model.taxablePaise / 100.0;
    final totalTax = model.totalTaxPaise / 100.0;
    final grandTotal = model.payablePaise / 100.0;
    final roundOff = model.roundOffPaise / 100.0;
    final cgst = model.cgstPaise / 100.0;
    final sgst = model.sgstPaise / 100.0;

    doc.addPage(
      pw.MultiPage(
        maxPages: 200,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (context) => [
          // Header
          pw.Container(
            padding: const pw.EdgeInsets.all(14),
            decoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFF0D1C2B)),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(child:pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'TAX INVOICE',
                      style: pw.TextStyle(
                        color: const PdfColor.fromInt(0xFFE8A01F),
                        fontSize: 15,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Text(
                      companyName,
                      style: pw.TextStyle(
                        color: PdfColors.white,
                        fontSize: 13,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    if (sellerGstin.isNotEmpty)
                      pw.Text(
                        'GSTIN: $sellerGstin',
                        style: const pw.TextStyle(color: PdfColors.grey300, fontSize: 9),
                      ),
                    if (sellerAddress.isNotEmpty)
                      pw.Text(
                        [sellerAddress,settings?.sellerPhone,settings?.sellerEmail].whereType<String>().where((s)=>s.isNotEmpty).join('\n'),
                        style: const pw.TextStyle(color: PdfColors.grey300, fontSize: 8.5),
                      ),
                  ],
                )),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      'Invoice No: $invoiceNumber',
                      style: pw.TextStyle(
                        color: PdfColors.white,
                        fontSize: 11,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.SizedBox(height: 3),
                    pw.Text(
                      'Date: $dateStr',
                      style: const pw.TextStyle(color: PdfColors.grey300, fontSize: 9.5),
                    ),
                    pw.Text(
                      'Order: #${order.id.substring(0, 8).toUpperCase()}',
                      style: const pw.TextStyle(color: PdfColors.grey400, fontSize: 8.5),
                    ),
                  ],
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 14),

          // Buyer info
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey300, width: 0.5),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('BUYER', style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: PdfColors.grey700)),
                pw.SizedBox(height: 3),
                pw.Text(customer.name, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
                if (customer.address != null && customer.address!.isNotEmpty)
                  pw.Text(customer.address!, style: const pw.TextStyle(fontSize: 9)),
                if (customer.phone != null && customer.phone!.isNotEmpty)
                  pw.Text('Phone: ${customer.phone}', style: const pw.TextStyle(fontSize: 9)),
                if (buyerGstin.isNotEmpty)
                  pw.Text('GSTIN: $buyerGstin', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
              ],
            ),
          ),
          pw.SizedBox(height: 14),

          // Line items table
          pw.TableHelper.fromTextArray(
            headers: ['#', 'Item Description', 'HSN', 'Qty', 'MRP', 'Rate', 'GST', 'Amount'],
            data: rows,
            columnWidths: {1:const pw.FlexColumnWidth(3.5)},
            headerStyle: pw.TextStyle(color: PdfColors.white, fontSize: 8.5, fontWeight: pw.FontWeight.bold),
            headerDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFF0D1C2B)),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
            cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
            cellAlignments: {
              0: pw.Alignment.centerLeft,
              1: pw.Alignment.centerLeft,
              2: pw.Alignment.center,
              3: pw.Alignment.centerRight,
              4: pw.Alignment.centerRight,
              5: pw.Alignment.centerRight,
              6: pw.Alignment.centerRight,
              7: pw.Alignment.centerRight,
            },
          ),
          pw.SizedBox(height: 14),

          // Totals
          pw.Align(
            alignment: pw.Alignment.centerRight,
            child: pw.Container(
              width: 230,
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey300, width: 0.5),
              ),
              child: pw.Column(
                children: [
                  _totalRow('Taxable Value', 'Rs. ${taxableTotal.toStringAsFixed(2)}'),
                  if (isInterState)
                    _totalRow('IGST', 'Rs. ${totalTax.toStringAsFixed(2)}')
                  else ...[
                    _totalRow('CGST', 'Rs. ${cgst.toStringAsFixed(2)}'),
                    _totalRow('SGST', 'Rs. ${sgst.toStringAsFixed(2)}'),
                  ],
                  if (roundOff != 0)
                    _totalRow('Round Off', 'Rs. ${roundOff.toStringAsFixed(2)}'),
                  pw.Divider(color: PdfColors.grey400),
                  _totalRow('GRAND TOTAL', 'Rs. ${grandTotal.toStringAsFixed(2)}', bold: true),
                ],
              ),
            ),
          ),
          pw.SizedBox(height: 18),
          pw.Text(
            standalone ? 'Standalone invoice $invoiceNumber' : 'Synced with TallyPrime (Voucher No: $invoiceNumber) — Computer-generated Tax Invoice.',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
          ),
          if (footerTerms.isNotEmpty) ...[
            pw.SizedBox(height: 4),
            pw.Text(
              footerTerms,
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
            ),
          ],
        ],
      ),
    );

    return doc.save();
  }

  static pw.Widget _totalRow(String label, String value, {bool bold = false}) {
    final style = pw.TextStyle(
      fontSize: bold ? 10.5 : 9,
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
    );
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(label, style: style),
          pw.Text(value, style: style),
        ],
      ),
    );
  }
}
