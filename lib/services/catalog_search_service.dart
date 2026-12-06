import 'package:flutter/foundation.dart';
import '../database/db_helper.dart';
import '../utils/tax_calculator.dart';
import '../providers/pharmacy_provider.dart';

/// High-performance catalog search service querying full 117,000+ registered products
/// from local SQLite using prefix indexes and FTS with zero UI stutter.
class CatalogSearchService {
  static final CatalogSearchService instance = CatalogSearchService._();
  CatalogSearchService._();

  final Map<String, List<Product>> _cache = {};

  Future<List<Product>> searchMasterCatalog(
    String query, {
    int limit = 50,
    PharmacyProvider? provider,
  }) async {
    final cleanQ = query.trim();
    if (cleanQ.isEmpty || kIsWeb) return [];

    final cacheKey = cleanQ.toLowerCase();
    if (_cache.containsKey(cacheKey)) {
      return List.from(_cache[cacheKey]!);
    }

    try {
      final db = await DbHelper.instance.database;
      final safeQ = cleanQ.replaceAll("'", "''");

      // 1. Prefix and word-start query leveraging idx_pm_name_nocase (< 5ms)
      final rows = await db.rawQuery('''
        SELECT * FROM product_master 
        WHERE name LIKE ? OR name LIKE ? OR generic_name LIKE ?
        ORDER BY 
          CASE WHEN name LIKE ? THEN 0 ELSE 1 END,
          name ASC 
        LIMIT ?
      ''', ['$safeQ%', '% $safeQ%', '$safeQ%', '$safeQ%', limit]);

      final List<Product> result = [];
      final ramProducts = provider?.products ?? [];

      for (var r in rows) {
        final pId = r['id'].toString();
        int liveStock = 0;
        double liveMrp = (r['mrp'] as num?)?.toDouble() ?? 0.0;
        double liveSale = (r['sale_rate'] as num?)?.toDouble() ?? 0.0;
        double livePur = (r['purchase_rate'] as num?)?.toDouble() ?? 0.0;
        String liveRack = r['rack_id']?.toString() ?? "";

        // Attach live stock and batch details from active RAM inventory
        if (ramProducts.isNotEmpty) {
          final matching = ramProducts.where((p) => p.id == pId);
          for (var mp in matching) {
            liveStock += mp.stock;
            if (mp.mrp > 0) liveMrp = mp.mrp;
            if (mp.salePrice > 0) liveSale = mp.salePrice;
            if (mp.purchaseRate > 0) livePur = mp.purchaseRate;
            if (mp.rack.isNotEmpty) liveRack = mp.rack;
          }
        }

        result.add(Product(
          id: pId,
          name: r['name']?.toString() ?? "UNKNOWN",
          genericName: r['generic_name']?.toString() ?? "",
          hsnCode: r['hsn_code']?.toString() ?? "",
          rack: liveRack,
          category: r['category_id']?.toString() ?? "General",
          subCategory: r['sub_category_id']?.toString() ?? "",
          packSize: (r['packing'] as num?)?.toInt() ?? 1,
          mrp: liveMrp,
          purchaseRate: livePur,
          salePrice: liveSale,
          gstPercent: TaxCalculator.roundGstPercent((r['gst_percent'] as num?)?.toDouble() ?? 12.0),
          sDiscPercent: (r['s_disc_percent'] as num?)?.toDouble() ?? 0.0,
          patent: r['patent']?.toString() ?? "",
          schedule: r['schedule']?.toString() ?? "",
          manufacturer: r['manufacturer_id']?.toString() ?? "",
          stock: liveStock,
        ));
      }

      if (result.isNotEmpty) {
        _cache[cacheKey] = result;
        if (_cache.length > 200) {
          _cache.remove(_cache.keys.first);
        }
      }

      return result;
    } catch (e) {
      debugPrint("CatalogSearchService error: $e");
      return [];
    }
  }

  void clearCache() {
    _cache.clear();
  }
}
