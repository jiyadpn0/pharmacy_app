import 'package:flutter/foundation.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdf/pdf.dart';
import '../models/erp_models.dart';

class PdfWorkerService {
  static String _sanitizePdfText(String s) {
    return s
        .replaceAll('₹', 'Rs.')
        .replaceAll(RegExp(r'[\u2018\u2019]'), "'")
        .replaceAll(RegExp(r'[\u201C\u201D]'), '"')
        .replaceAll(RegExp(r'[\u2013\u2014]'), '-')
        .replaceAll(RegExp(r'[^\x20-\x7E\r\n\t]'), ' ');
  }

  /// Offloads PDF document compilation to a background worker isolate
  static Future<Uint8List> generateInvoicePdfInBackground({
    required SaleInvoice invoice,
    required CompanyProfile company,
  }) async {
    final safeTotal = invoice.grandTotal.isFinite ? invoice.grandTotal : 0.0;
    final serializedItems = invoice.items
        .map((item) => <String, dynamic>{
              'name': _sanitizePdfText(item.product.name),
              'batch': _sanitizePdfText(item.product.batch),
              'qty': item.qty,
              'rate': (item.sRate.isFinite ? item.sRate : 0.0).toStringAsFixed(2),
              'total': (item.total.isFinite ? item.total : 0.0).toStringAsFixed(2),
            })
        .toList();

    return await compute(_compilePdfIsolate, {
      'entryNo': _sanitizePdfText(invoice.entryNo),
      'date': invoice.date.toIso8601String(),
      'customerAcc': _sanitizePdfText(invoice.customerAcc),
      'patient': _sanitizePdfText(invoice.patient),
      'grandTotal': safeTotal.toStringAsFixed(2),
      'companyName': _sanitizePdfText(company.name),
      'companyAddress': _sanitizePdfText(company.address),
      'companyGst': _sanitizePdfText(company.gstIn),
      'items': serializedItems,
    });
  }

  static Future<Uint8List> _compilePdfIsolate(Map<String, dynamic> data) async {
    final pdf = pw.Document();
    final rawItems = (data['items'] as List?) ?? const [];

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        build: (pw.Context context) {
          return [
            pw.Text(
              data['companyName']?.toString() ?? '',
              style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
            ),
            if ((data['companyAddress']?.toString() ?? '').isNotEmpty)
              pw.Text(
                data['companyAddress']?.toString() ?? '',
                style: const pw.TextStyle(fontSize: 10),
              ),
            if ((data['companyGst']?.toString() ?? '').isNotEmpty)
              pw.Text(
                "GSTIN: ${data['companyGst']}",
                style: const pw.TextStyle(fontSize: 10),
              ),
            pw.Divider(),
            pw.SizedBox(height: 6),
            pw.Text(
              "Invoice No: ${data['entryNo']}",
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
            ),
            pw.Text("Date: ${data['date']}"),
            pw.Text("Customer: ${data['customerAcc']} (${data['patient']})"),
            pw.SizedBox(height: 12),
            if (rawItems.isNotEmpty)
              pw.TableHelper.fromTextArray(
                headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
                cellStyle: const pw.TextStyle(fontSize: 9),
                headers: const ['#', 'Item Name', 'Batch', 'Qty', 'Rate', 'Total'],
                data: List<List<String>>.generate(rawItems.length, (idx) {
                  final row = rawItems[idx] as Map;
                  return [
                    '${idx + 1}',
                    row['name']?.toString() ?? '',
                    row['batch']?.toString() ?? '',
                    '${row['qty'] ?? 0}',
                    row['rate']?.toString() ?? '0.00',
                    row['total']?.toString() ?? '0.00',
                  ];
                }),
              ),
            pw.SizedBox(height: 12),
            pw.Divider(),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.end,
              children: [
                pw.Text(
                  "Grand Total: INR ${data['grandTotal']}",
                  style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
                ),
              ],
            ),
          ];
        },
      ),
    );

    return await pdf.save();
  }
}
