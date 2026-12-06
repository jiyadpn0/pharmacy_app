import 'package:flutter/material.dart';
import '../utils/theme_constants.dart';

class NumericFilterDialog extends StatefulWidget {
  final String columnName;
  final double minValue;
  final double maxValue;
  final List<String> uniqueValues;

  const NumericFilterDialog({
    super.key,
    required this.columnName,
    this.minValue = 0,
    this.maxValue = 10000,
    this.uniqueValues = const [],
  });

  @override
  State<NumericFilterDialog> createState() => _NumericFilterDialogState();
}

class _NumericFilterDialogState extends State<NumericFilterDialog> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  String _selectedCondition = "Between";
  String _customOp1 = "Greater Than Or Equal To";
  String _customOp2 = "Less Than Or Equal To";
  bool _customMatchAll = true;
  late double _currentMin;
  late double _currentMax;
  final TextEditingController _fromCtrl = TextEditingController();
  final TextEditingController _toCtrl = TextEditingController();
  final TextEditingController _singleValueCtrl = TextEditingController();
  final TextEditingController _customVal2Ctrl = TextEditingController();

  final List<String> _numericConditions = [
    "Equals", "Does Not Equal", "Is Null", "Is Not Null", "Between",
    "Greater Than", "Greater Than Or Equal To", "Less Than",
    "Less Than Or Equal To", "Top N", "Bottom N", "Above Average",
    "Below Average", "Custom Filter"
  ];

  final List<String> _customClauseOps = [
    "Equals", "Does Not Equal", "Greater Than", "Greater Than Or Equal To",
    "Less Than", "Less Than Or Equal To", "Is Null", "Is Not Null"
  ];

  final TextEditingController _searchCtrl = TextEditingController();
  List<String> _displayValues = [];
  Set<String> _selectedValues = {};
  bool _isAllSelected = true;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _currentMin = widget.minValue;
    _currentMax = widget.maxValue;
    _fromCtrl.text = _currentMin.toStringAsFixed(0);
    _toCtrl.text = _currentMax.toStringAsFixed(0);

    _displayValues = widget.uniqueValues;
    _selectedValues = widget.uniqueValues.toSet();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _fromCtrl.dispose();
    _toCtrl.dispose();
    _singleValueCtrl.dispose();
    _customVal2Ctrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _filterChecklist(String query) {
    setState(() {
      if (query.isEmpty) {
        _displayValues = widget.uniqueValues;
      } else {
        _displayValues = widget.uniqueValues
            .where((v) => v.toLowerCase().contains(query.toLowerCase()))
            .toList();
      }
    });
  }

  void _updateSliderFromText() {
    double? from = double.tryParse(_fromCtrl.text);
    double? to = double.tryParse(_toCtrl.text);
    if (from != null && to != null && from <= to) {
      setState(() {
        _currentMin = from.clamp(widget.minValue, widget.maxValue);
        _currentMax = to.clamp(widget.minValue, widget.maxValue);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final size = MediaQuery.of(context).size;
    final double dialogWidth = 280.0.clamp(200.0, (size.width - 24).clamp(200.0, 340.0));
    final double dialogHeight = 330.0.clamp(240.0, (size.height - 24).clamp(240.0, 440.0));

    return Container(
      width: dialogWidth,
      height: dialogHeight,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: c.isDark ? 0.35 : 0.14),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: c.cardBg,
        borderRadius: BorderRadius.circular(5),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
          Container(
            height: 36,
            color: c.headerBg,
            child: TabBar(
              controller: _tabController,
              labelColor: Colors.blueAccent,
              unselectedLabelColor: c.secondaryText,
              indicatorColor: Colors.blueAccent,
              labelStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
              labelPadding: EdgeInsets.zero,
              tabs: const [
                Tab(text: "Values"),
                Tab(text: "Numeric Filter"),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildValuesTab(c),
                _buildNumericFiltersTab(c),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: c.headerBg,
              border: Border(top: BorderSide(color: c.border)),
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(6)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                SizedBox(
                  height: 26,
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(context, {'condition': 'Clear'}),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: c.border),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    child: Text("Clear", style: TextStyle(color: c.secondaryText, fontSize: 11)),
                  ),
                ),
                SizedBox(
                  height: 26,
                  child: ElevatedButton(
                    onPressed: () {
                      if (_tabController.index == 0) {
                        Navigator.pop(context, {
                          'type': 'checklist',
                          'values': _selectedValues.toList(),
                        });
                      } else if (_selectedCondition == "Custom Filter") {
                        Navigator.pop(context, {
                          'type': 'numeric_custom',
                          'condition': 'Custom Filter',
                          'logicalOperator': _customMatchAll ? 'AND' : 'OR',
                          'clauses': [
                            {'condition': _customOp1, 'value': double.tryParse(_singleValueCtrl.text)},
                            {'condition': _customOp2, 'value': double.tryParse(_customVal2Ctrl.text)},
                          ],
                        });
                      } else {
                        Navigator.pop(context, {
                          'type': 'numeric',
                          'condition': _selectedCondition,
                          'from': _currentMin,
                          'to': _currentMax,
                          'value': double.tryParse(_singleValueCtrl.text) ?? 0.0,
                        });
                      }
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.blue.shade700,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    child: const Text("OK", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ),
          ],
        ),
      ),
    );
  }

  Widget _buildValuesTab(AppThemeColors c) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(6.0),
          child: SizedBox(
            height: 28,
            child: TextField(
              controller: _searchCtrl,
              onChanged: _filterChecklist,
              style: TextStyle(fontSize: 11, color: c.primaryText),
              decoration: InputDecoration(
                hintText: "Search...",
                hintStyle: TextStyle(fontSize: 11, color: c.secondaryText),
                suffixIcon: Icon(Icons.search, size: 14, color: c.secondaryText),
                filled: true,
                fillColor: c.inputBg,
                border: const OutlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              CheckboxListTile(
                value: _isAllSelected,
                title: Text("(All)", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: c.primaryText)),
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                onChanged: (val) {
                  setState(() {
                    _isAllSelected = val ?? false;
                    if (_isAllSelected) {
                      _selectedValues.addAll(_displayValues);
                    } else {
                      _selectedValues.removeAll(_displayValues);
                    }
                  });
                },
              ),
              ..._displayValues.map((value) {
                return CheckboxListTile(
                  value: _selectedValues.contains(value),
                  title: Text(value, style: TextStyle(fontSize: 11, color: c.primaryText)),
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                  onChanged: (val) {
                    setState(() {
                      if (val == true) {
                        _selectedValues.add(value);
                      } else {
                        _selectedValues.remove(value);
                        _isAllSelected = false;
                      }
                    });
                  },
                );
              }),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNumericFiltersTab(AppThemeColors c) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(10.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: c.inputBg,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: c.border),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _selectedCondition,
                isExpanded: true,
                dropdownColor: c.surface,
                icon: Icon(Icons.arrow_drop_down, size: 18, color: c.secondaryText),
                style: TextStyle(fontSize: 11, color: c.primaryText),
                items: _numericConditions.map((String value) {
                  return DropdownMenuItem<String>(
                    value: value,
                    child: Text(value, overflow: TextOverflow.ellipsis),
                  );
                }).toList(),
                onChanged: (newValue) => setState(() => _selectedCondition = newValue!),
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (_selectedCondition == "Between") ...[
            Row(
              children: [
                Text("From ", style: TextStyle(fontSize: 11, color: c.secondaryText)),
                Expanded(
                  child: SizedBox(
                    height: 28,
                    child: TextField(
                      controller: _fromCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: TextStyle(fontSize: 11, color: c.primaryText),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: c.inputBg,
                        border: const OutlineInputBorder(),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                      ),
                      onSubmitted: (_) => _updateSliderFromText(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text("To ", style: TextStyle(fontSize: 11, color: c.secondaryText)),
                Expanded(
                  child: SizedBox(
                    height: 28,
                    child: TextField(
                      controller: _toCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: TextStyle(fontSize: 11, color: c.primaryText),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: c.inputBg,
                        border: const OutlineInputBorder(),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                      ),
                      onSubmitted: (_) => _updateSliderFromText(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 30,
              child: RangeSlider(
                values: RangeValues(
                  _currentMin.clamp(widget.minValue, widget.maxValue),
                  _currentMax.clamp(widget.minValue, widget.maxValue),
                ),
                min: widget.minValue,
                max: widget.maxValue > widget.minValue ? widget.maxValue : widget.minValue + 1,
                divisions: 100,
                onChanged: (RangeValues values) {
                  setState(() {
                    _currentMin = values.start;
                    _currentMax = values.end;
                    _fromCtrl.text = _currentMin.toStringAsFixed(0);
                    _toCtrl.text = _currentMax.toStringAsFixed(0);
                  });
                },
              ),
            ),
          ] else if (_selectedCondition == "Custom Filter") ...[
            _buildClauseDropdown(c, _customOp1, (v) => setState(() => _customOp1 = v)),
            const SizedBox(height: 6),
            if (!["Is Null", "Is Not Null"].contains(_customOp1))
              _buildNumericInput(c, _singleValueCtrl, "First number..."),
            const SizedBox(height: 8),
            Row(
              children: [
                ChoiceChip(
                  label: const Text("AND", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                  selected: _customMatchAll,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _customMatchAll = true),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text("OR", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                  selected: !_customMatchAll,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => _customMatchAll = false),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _buildClauseDropdown(c, _customOp2, (v) => setState(() => _customOp2 = v)),
            const SizedBox(height: 6),
            if (!["Is Null", "Is Not Null"].contains(_customOp2))
              _buildNumericInput(c, _customVal2Ctrl, "Second number..."),
          ] else if (!["Is Null", "Is Not Null", "Above Average", "Below Average"].contains(_selectedCondition)) ...[
            _buildNumericInput(c, _singleValueCtrl, "Value..."),
          ]
        ],
      ),
    );
  }

  Widget _buildClauseDropdown(AppThemeColors c, String current, ValueChanged<String> onChanged) {
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: c.inputBg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: current,
          isExpanded: true,
          dropdownColor: c.surface,
          icon: Icon(Icons.arrow_drop_down, size: 16, color: c.secondaryText),
          style: TextStyle(fontSize: 11, color: c.primaryText),
          items: _customClauseOps.map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }

  Widget _buildNumericInput(AppThemeColors c, TextEditingController ctrl, String hint) {
    return SizedBox(
      height: 30,
      child: TextField(
        controller: ctrl,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        style: TextStyle(fontSize: 11, color: c.primaryText),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(fontSize: 11, color: c.secondaryText),
          filled: true,
          fillColor: c.inputBg,
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        ),
      ),
    );
  }
}
