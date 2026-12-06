import 'package:sqflite/sqflite.dart';
import '../database/db_helper.dart';
import '../services/server_config_service.dart';

class SalesRepository {
  static final SalesRepository instance = SalesRepository._internal();
  SalesRepository._internal();

  Future<Database> get _db async => await DbHelper.instance.database;

  /// Fetches total sales amount for a given date range (scoped by active branch & soft-delete)
  Future<double> getTotalSalesAmount(DateTime fromDate, DateTime toDate) async {
    final db = await _db;
    final fromStr = fromDate.toIso8601String().split('T')[0];
    final toStr = '${toDate.toIso8601String().split('T')[0]}\u007f';

    final List<dynamic> args = [fromStr, toStr];
    final scopedSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'sales_invoices',
      args,
      branchId: ServerConfigService.instance.storeBranchId,
    );

    final query = '''
      SELECT SUM(IFNULL(grand_total, IFNULL(total_amount, 0.0))) as total
      FROM sales_invoices
      WHERE date >= ? AND date <= ?$scopedSuffix
    ''';

    final result = await db.rawQuery(query, args);
    if (result.isNotEmpty && result.first['total'] != null) {
      return (result.first['total'] as num).toDouble();
    }
    return 0.0;
  }
}
