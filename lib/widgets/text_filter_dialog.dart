import 'package:flutter/material.dart';
import '../utils/theme_constants.dart';

class TextFilterDialog extends StatefulWidget {
  final String columnName;
  final List<String> uniqueValues;

  const TextFilterDialog({
    super.key,
    required this.columnName,
    required this.uniqueValues,
  });

  @override
  State<TextFilterDialog> createState() => _TextFilterDialogState();
}

class _TextFilterDialogState extends State<TextFilterDialog> with SingleTickerProviderStateMixin {
  late TabController _tabController;
  String _selectedCondition = "Begins With";
  String _customOp1 = "Contains";
  String _customOp2 = "Does Not Contain";
  bool _customMatchAll = true;
  final TextEditingController _textCtrl = TextEditingController();
  final TextEditingController _customText2Ctrl = TextEditingController();
  final List<String> _textConditions = [
    "Equals", "Does Not Equal", "Contains", "Does Not Contain",
    "Begins With", "Ends With", "Is like", "Is not like",
    "Is Blank", "Is Not Blank", "Custom Filter"
  ];
  final List<String> _customClauseOps = [
    "Equals", "Does Not Equal", "Contains", "Does Not Contain",
    "Begins With", "Ends With", "Is Blank", "Is Not Blank"
  ];
  final TextEditingController _searchCtrl = TextEditingController();
  List<String> _displayValues = [];
  Set<String> _selectedValues = {};
  bool _isAllSelected = true;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _displayValues = widget.uniqueValues;
    _selectedValues = widget.uniqueValues.toSet();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _textCtrl.dispose();
    _customText2Ctrl.dispose();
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

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final size = MediaQuery.of(context).size;
    final double dialogWidth = 260.0.clamp(180.0, (size.width - 24).clamp(180.0, 320.0));
    final double dialogHeight = 320.0.clamp(220.0, (size.height - 24).clamp(220.0, 420.0));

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
                Tab(text: "Text Filter"),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildValuesTab(c),
                _buildTextFiltersTab(c),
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
                          'type': 'text_custom',
                          'condition': 'Custom Filter',
                          'logicalOperator': _customMatchAll ? 'AND' : 'OR',
                          'clauses': [
                            {'condition': _customOp1, 'value': _textCtrl.text},
                            {'condition': _customOp2, 'value': _customText2Ctrl.text},
                          ],
                        });
                      } else {
                        Navigator.pop(context, {
                          'type': 'text',
                          'condition': _selectedCondition,
                          'value': _textCtrl.text,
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
          )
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

  Widget _buildTextFiltersTab(AppThemeColors c) {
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
                items: _textConditions.map((String value) {
                  return DropdownMenuItem<String>(value: value, child: Text(value, overflow: TextOverflow.ellipsis));
                }).toList(),
                onChanged: (newValue) => setState(() => _selectedCondition = newValue!),
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (_selectedCondition == "Custom Filter") ...[
            _buildClauseDropdown(c, _customOp1, (v) => setState(() => _customOp1 = v)),
            const SizedBox(height: 6),
            if (!["Is Blank", "Is Not Blank"].contains(_customOp1))
              _buildFilterInput(c, _textCtrl, "First value..."),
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
            if (!["Is Blank", "Is Not Blank"].contains(_customOp2))
              _buildFilterInput(c, _customText2Ctrl, "Second value..."),
          ] else if (!["Is Blank", "Is Not Blank"].contains(_selectedCondition))
            _buildFilterInput(c, _textCtrl, "Value..."),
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

  Widget _buildFilterInput(AppThemeColors c, TextEditingController ctrl, String hint) {
    return SizedBox(
      height: 30,
      child: TextField(
        controller: ctrl,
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
