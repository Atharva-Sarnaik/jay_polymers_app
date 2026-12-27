import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../shared/models/models.dart';
import '../config/app_config.dart';

class TallyInvoicePdf {
  TallyInvoicePdf._();

  static Future<Uint8List> build({
    required String invoiceNumber,
    required Order order,
    required Customer customer,
    required List<OrderLineItem> lineItems,
    required Map<String, Variant> variantsById,
    AppSettings? settings,
    DateTime? invoiceDate,
  }) async {
    final doc = pw.Document();
    final dateStr = DateFormat('dd MMM yyyy').format(invoiceDate ?? order.invoicedAt ?? DateTime.now());
    final orderDiscPct = order.orderDiscountPct ?? 0.0;

    final companyName = (settings?.companyName.isNotEmpty ?? false)
        ? settings!.companyName
        : AppConfig.companyName;
    final sellerGstin = (settings?.sellerGstin.isNotEmpty ?? false)
        ? settings!.sellerGstin
        : AppConfig.sellerGstin;
    final sellerAddress = (settings?.sellerAddress.isNotEmpty ?? false)
        ? settings!.sellerAddress
        : AppConfig.sellerAddress;
    final roundOffEnabled = settings?.roundOffEnabled ?? true;
    final footerTerms = settings?.invoiceTerms ?? '';
    final sellerState = RegExp(r'^\d{2}').hasMatch(sellerGstin)
        ? sellerGstin.substring(0, 2)
        : null;
    final buyerGstin = customer.gstin ?? '';
    final buyerState = RegExp(r'^\d{2}').hasMatch(buyerGstin)
        ? buyerGstin.substring(0, 2)
        : null;
    final isInterState =
        sellerState != null && buyerState != null && sellerState != buyerState;

    double taxableTotal = 0;
    double totalTax = 0;
    final rows = <List<String>>[];

    for (int i = 0; i < lineItems.length; i++) {
      final item = lineItems[i];
      final variant = variantsById[item.variantId];
      final gstRate = variant?.gstRatePct ?? 18.0;
      final unit = variant?.tallyUnit ?? 'Nos';
      final effectiveRate = item.computedUnitPrice * (1 - orderDiscPct / 100);
      final lineAmount = double.parse((effectiveRate * item.qty).toStringAsFixed(2));
      taxableTotal += lineAmount;
      totalTax += lineAmount * (gstRate / 100);

      rows.add([
        '${i + 1}',
        '${item.brandName ?? ''} ${item.variantName ?? ''}'.trim(),
        item.hsnCode ?? variant?.hsnCode ?? '',
        '${item.qty} $unit',
        item.mrpSnapshot.toStringAsFixed(2),
        effectiveRate.toStringAsFixed(2),
        '${gstRate.toStringAsFixed(0)}%',
        lineAmount.toStringAsFixed(2),
      ]);
    }

    taxableTotal = double.parse(taxableTotal.toStringAsFixed(2));
    totalTax = double.parse(totalTax.toStringAsFixed(2));
    final rawGrand = taxableTotal + totalTax;
    final grandTotal = roundOffEnabled
        ? rawGrand.roundToDouble()
        : double.parse(rawGrand.toStringAsFixed(2));
    final roundOff = double.parse((grandTotal - rawGrand).toStringAsFixed(2));
    final cgst = isInterState ? 0.0 : double.parse((totalTax / 2).toStringAsFixed(2));
    final sgst = isInterState ? 0.0 : double.parse((totalTax - cgst).toStringAsFixed(2));

    doc.addPage(
      pw.MultiPage(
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
                pw.Column(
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
                        sellerAddress,
                        style: const pw.TextStyle(color: PdfColors.grey300, fontSize: 8.5),
                      ),
                  ],
                ),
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
            'Synced with TallyPrime (Voucher No: $invoiceNumber) — Computer-generated Tax Invoice.',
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
