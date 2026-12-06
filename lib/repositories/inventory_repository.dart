import 'package:sqflite/sqflite.dart';
import '../database/db_helper.dart';
import '../models/erp_models.dart';
import '../services/server_config_service.dart';

class InventoryRepository {
  InventoryRepository();

  Future<Database> get _db async => await DbHelper.instance.database;

  /// Fetches total stock asset valuation at landing cost (scoped by branch)
  Future<double> getTotalPurchaseValuation() async {
    final db = await _db;
    final List<dynamic> args = [];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'stock_batches',
      args,
      branchId: ServerConfigService.instance.storeBranchId,
      filterDeleted: false,
      tableAlias: 'b',
    );
    final query = '''
      SELECT IFNULL(SUM(b.current_stock * (
        CASE 
          WHEN IFNULL(b.landing_cost, 0.0) > 0 THEN b.landing_cost 
          ELSE IFNULL(b.purchase_rate, 0.0) 
        END / CASE WHEN IFNULL(p.packing, 1) > 0 THEN p.packing ELSE 1 END
      )), 0.0) as total_val
      FROM stock_batches b
      JOIN product_master p ON b.product_id = p.id
      WHERE b.current_stock > 0$branchSuffix
    ''';

    final result = await db.rawQuery(query, args);
    if (result.isNotEmpty && result.first['total_val'] != null) {
      return (result.first['total_val'] as num).toDouble();
    }
    return 0.0;
  }

  static Future<double> getTotalInventoryValuation() async {
    return await InventoryRepository().getTotalPurchaseValuation();
  }

  static Future<List<Product>> getFefoBatches(String productId) async {
    final db = await DbHelper.instance.database;
    final List<dynamic> args = [productId];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'stock_batches',
      args,
      branchId: ServerConfigService.instance.storeBranchId,
      filterDeleted: false,
    );
    final query = '''
      SELECT product_id, batch_number, expiry_date, current_stock, purchase_rate, mrp
      FROM stock_batches
      WHERE product_id = ? AND current_stock > 0$branchSuffix
      ORDER BY expiry_date ASC
    ''';

    final rows = await db.rawQuery(query, args);
    List<Product> products = [];
    for (var r in rows) {
      products.add(Product(
        id: r['product_id']?.toString() ?? '',
        name: r['batch_number']?.toString() ?? '',
        stock: (r['current_stock'] as num?)?.toInt() ?? 0,
        mrp: (r['mrp'] as num?)?.toDouble() ?? 0.0,
        purchaseRate: (r['purchase_rate'] as num?)?.toDouble() ?? 0.0,
      ));
    }
    return products;
  }

  Future<int> archiveZeroStockBatches() async {
    final db = await _db;
    final List<dynamic> args = [];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'stock_batches',
      args,
      branchId: ServerConfigService.instance.storeBranchId,
      filterDeleted: false,
    );
    return await db.delete('stock_batches', where: 'current_stock <= 0$branchSuffix', whereArgs: args);
  }

  Future<void> updateBatchStock(String productId, String batchNumber, int newStock) async {
    final db = await _db;
    final List<dynamic> args = [productId, batchNumber];
    final branchSuffix = await DbHelper.buildScopedFilterSuffix(
      db,
      'stock_batches',
      args,
      branchId: ServerConfigService.instance.storeBranchId,
      filterDeleted: false,
    );
    await db.update(
      'stock_batches',
      {'current_stock': newStock},
      where: 'product_id = ? AND batch_number = ?$branchSuffix',
      whereArgs: args,
    );
  }
}
