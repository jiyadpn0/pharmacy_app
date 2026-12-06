import 'dart:collection';

/// High-performance In-Memory LRU Cache for Product Purchase & Sales Histories.
/// Provides instant (< 1ms) history loading for entry pages and reports.
class ProductHistoryCache {
  ProductHistoryCache._();
  static final ProductHistoryCache instance = ProductHistoryCache._();

  static const int _maxCacheEntries = 300;

  final LinkedHashMap<String, List<Map<String, dynamic>>> _purchaseHistoryCache = LinkedHashMap();
  final LinkedHashMap<String, List<Map<String, dynamic>>> _salesHistoryCache = LinkedHashMap();

  String _cleanKey(String name, [String? id]) {
    final cleanName = name.trim().toLowerCase();
    final cleanId = id?.trim().toLowerCase() ?? '';
    return cleanId.isNotEmpty ? '$cleanId::$cleanName' : cleanName;
  }

  /// Get cached purchase history
  List<Map<String, dynamic>>? getPurchaseHistory(String name, [String? id]) {
    final key = _cleanKey(name, id);
    if (key.isEmpty) return null;
    if (_purchaseHistoryCache.containsKey(key)) {
      // Refresh key order for LRU behavior
      final value = _purchaseHistoryCache.remove(key)!;
      _purchaseHistoryCache[key] = value;
      return value;
    }
    return null;
  }

  /// Put purchase history into cache
  void putPurchaseHistory(String name, List<Map<String, dynamic>> history, [String? id]) {
    final key = _cleanKey(name, id);
    if (key.isEmpty) return;
    if (_purchaseHistoryCache.containsKey(key)) {
      _purchaseHistoryCache.remove(key);
    } else if (_purchaseHistoryCache.length >= _maxCacheEntries) {
      _purchaseHistoryCache.remove(_purchaseHistoryCache.keys.first);
    }
    _purchaseHistoryCache[key] = history;
  }

  /// Get cached sales history
  List<Map<String, dynamic>>? getSalesHistory(String name, [String? id]) {
    final key = _cleanKey(name, id);
    if (key.isEmpty) return null;
    if (_salesHistoryCache.containsKey(key)) {
      final value = _salesHistoryCache.remove(key)!;
      _salesHistoryCache[key] = value;
      return value;
    }
    return null;
  }

  /// Put sales history into cache
  void putSalesHistory(String name, List<Map<String, dynamic>> history, [String? id]) {
    final key = _cleanKey(name, id);
    if (key.isEmpty) return;
    if (_salesHistoryCache.containsKey(key)) {
      _salesHistoryCache.remove(key);
    } else if (_salesHistoryCache.length >= _maxCacheEntries) {
      _salesHistoryCache.remove(_salesHistoryCache.keys.first);
    }
    _salesHistoryCache[key] = history;
  }

  /// Invalidate cache when invoices or purchases are modified/saved
  void invalidateAll() {
    _purchaseHistoryCache.clear();
    _salesHistoryCache.clear();
  }

  void invalidateProduct(String name, [String? id]) {
    final key = _cleanKey(name, id);
    _purchaseHistoryCache.remove(key);
    _salesHistoryCache.remove(key);
  }
}
