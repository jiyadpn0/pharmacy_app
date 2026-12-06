import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';
import '../models/product_ranking.dart';

class ExportService {
  static final ExportService instance = ExportService._internal();
  ExportService._internal();

  double _safeDouble(double v) => v.isFinite ? v : 0.0;

  Uint8List? exportProductRankingToExcel(
    List<ProductRanking> rankings,
    List<Map<String, dynamic>> customMetricColumns, {
    bool showRanking = true,
    bool showMonths = true,
  }) {
    try {
      var excel = Excel.createExcel();
      Sheet sheet = excel['Product Ranking'];
      excel.delete('Sheet1');

      List<CellValue> header = [
        TextCellValue('ID'),
        TextCellValue('Product Name'),
        TextCellValue('Pack'),
        TextCellValue('Category'),
        TextCellValue('Rack'),
        TextCellValue('MRP'),
        TextCellValue('Purchase Rate'),
        TextCellValue('Generic Name'),
        TextCellValue('Preferred Wholesale'),
        TextCellValue('Current Stock'),
      ];

      final int monthCount = (showMonths && rankings.isNotEmpty)
          ? rankings.first.monthlyStats.length
          : 0;
      for (int i = 0; i < monthCount; i++) {
        header.add(TextCellValue('M${i + 1} Month Sale'));
      }

      if (showRanking) {
        for (int i = 0; i < customMetricColumns.length; i++) {
          final colTitle = customMetricColumns[i]['title']?.toString().trim();
          header.add(TextCellValue(
            (colTitle != null && colTitle.isNotEmpty)
                ? colTitle
                : 'Criteria ${String.fromCharCode(68 + i)}',
          ));
        }
        header.add(TextCellValue('Rank Score'));
      }

      sheet.appendRow(header);

      for (var r in rankings) {
        List<CellValue> row = [
          TextCellValue(r.id),
          TextCellValue(r.name),
          IntCellValue(r.pack),
          TextCellValue(r.category),
          TextCellValue(r.rack),
          DoubleCellValue(_safeDouble(r.mrp)),
          DoubleCellValue(_safeDouble(r.pRate)),
          TextCellValue(r.genericName),
          TextCellValue(r.preferredWholesale),
          DoubleCellValue(_safeDouble(r.currentStock)),
        ];

        for (int i = 0; i < monthCount; i++) {
          final val = i < r.monthlyStats.length ? r.monthlyStats[i].monthSale : 0.0;
          row.add(DoubleCellValue(_safeDouble(val)));
        }

        if (showRanking) {
          for (int i = 0; i < customMetricColumns.length; i++) {
            final letter = String.fromCharCode(68 + i);
            row.add(DoubleCellValue(_safeDouble(r.customCriteria[letter] ?? 0.0)));
          }
          row.add(DoubleCellValue(_safeDouble(r.weightedScore)));
        }

        sheet.appendRow(row);
      }

      final bytes = excel.save();
      return bytes != null ? Uint8List.fromList(bytes) : null;
    } catch (e) {
      debugPrint("Excel Export Error: $e");
      return null;
    }
  }
}
