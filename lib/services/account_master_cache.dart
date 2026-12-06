import '../models/erp_models.dart';

/// Ultra-Fast In-Memory Cache for Patient/Customer & Wholesaler Master Details.
/// Provides instant (< 0.1ms) detail lookups for autocomplete text fields.
class AccountMasterCache {
  AccountMasterCache._();
  static final AccountMasterCache instance = AccountMasterCache._();

  final Map<String, Patient> _patientByName = {};
  final Map<String, Patient> _patientByMobile = {};
  final Map<String, Supplier> _supplierByName = {};
  bool _isInitialized = false;

  bool get isInitialized => _isInitialized;

  /// Builds or refreshes the account master cache
  void buildCache({List<Patient>? patients, List<Supplier>? suppliers}) {
    if (patients != null) {
      _patientByName.clear();
      _patientByMobile.clear();
      for (final p in patients) {
        final cleanName = p.name.trim().toLowerCase();
        final cleanMobile = p.mobile.trim();
        if (cleanName.isNotEmpty) _patientByName[cleanName] = p;
        if (cleanMobile.isNotEmpty) _patientByMobile[cleanMobile] = p;
      }
    }

    if (suppliers != null) {
      _supplierByName.clear();
      for (final s in suppliers) {
        final cleanName = s.name.trim().toLowerCase();
        if (cleanName.isNotEmpty) _supplierByName[cleanName] = s;
      }
    }

    _isInitialized = true;
  }

  /// O(1) Patient/Customer Lookup by Name (< 0.1ms)
  Patient? getPatientByName(String name) {
    return _patientByName[name.trim().toLowerCase()];
  }

  /// O(1) Patient/Customer Lookup by Mobile (< 0.1ms)
  Patient? getPatientByMobile(String mobile) {
    return _patientByMobile[mobile.trim()];
  }

  /// O(1) Wholesaler/Supplier Lookup by Name (< 0.1ms)
  Supplier? getSupplierByName(String name) {
    return _supplierByName[name.trim().toLowerCase()];
  }

  void invalidate() {
    _patientByName.clear();
    _patientByMobile.clear();
    _supplierByName.clear();
    _isInitialized = false;
  }
}
