import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class SmartSearchableDropdown extends StatefulWidget {
  final List<String> options;
  final String initialValue;
  final Function(String) onSelected;
  final bool isHeader;
  final Color? textColor;

  const SmartSearchableDropdown({
    super.key,
    required this.options,
    required this.initialValue,
    required this.onSelected,
    this.isHeader = false,
    this.textColor,
  });

  @override
  State<SmartSearchableDropdown> createState() => _SmartSearchableDropdownState();
}

class _SmartSearchableDropdownState extends State<SmartSearchableDropdown> {
  late TextEditingController _controller;
  final FocusNode _focusNode = FocusNode();
  final ScrollController _optionsScrollCtrl = ScrollController();
  int _highlightedIndex = 0;
  bool _isDisposing = false;

  static const double _optionItemExtent = 28.0;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant SmartSearchableDropdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue &&
        !_focusNode.hasFocus &&
        _controller.text != widget.initialValue) {
      _controller.text = widget.initialValue;
    }
  }

  @override
  void dispose() {
    _isDisposing = true;
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _optionsScrollCtrl.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (_isDisposing || !mounted) return;
    if (!_focusNode.hasFocus) {
      _resolveSelection();
    }
  }

  void _scrollToHighlighted() {
    if (!_optionsScrollCtrl.hasClients) return;
    final target = (_highlightedIndex * _optionItemExtent).clamp(
      0.0,
      _optionsScrollCtrl.position.maxScrollExtent,
    );
    _optionsScrollCtrl.jumpTo(target);
  }

  List<String> _getFilteredOptions(String text) {
    final cleanText = text.trim().toLowerCase();
    if (cleanText.isEmpty) {
      return widget.options;
    }
    final startsWith = widget.options.where((String option) => option.toLowerCase().startsWith(cleanText)).toList();
    final contains = widget.options.where((String option) => !option.toLowerCase().startsWith(cleanText) && option.toLowerCase().contains(cleanText)).toList();
    return [...startsWith, ...contains];
  }

  void _resolveSelection() {
    if (_isDisposing || !mounted) return;
    final currentText = _controller.text.trim();
    if (currentText.isEmpty) {
      _controller.text = "";
      widget.onSelected("");
      return;
    }

    final filtered = _getFilteredOptions(currentText);
    if (filtered.isNotEmpty) {
      int idx = _highlightedIndex.clamp(0, filtered.length - 1);
      final selectedOption = filtered[idx];
      _controller.text = selectedOption;
      widget.onSelected(selectedOption);
    } else {
      _controller.text = "";
      widget.onSelected("");
    }
  }

  @override
  Widget build(BuildContext context) {
    return RawAutocomplete<String>(
      textEditingController: _controller,
      focusNode: _focusNode,
      optionsBuilder: (TextEditingValue textEditingValue) {
        return _getFilteredOptions(textEditingValue.text);
      },
      onSelected: (String selection) {
        _controller.text = selection;
        widget.onSelected(selection);
        FocusScope.of(context).unfocus();
      },
      fieldViewBuilder: (context, textController, fieldFocusNode, onFieldSubmitted) {
        return Focus(
          skipTraversal: true,
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent || event is KeyRepeatEvent) {
              final opts = _getFilteredOptions(textController.text);
              if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                if (opts.isNotEmpty) {
                  setState(() {
                    _highlightedIndex = (_highlightedIndex + 1).clamp(0, opts.length - 1);
                  });
                  _scrollToHighlighted();
                }
                return KeyEventResult.handled;
              } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                if (opts.isNotEmpty) {
                  setState(() {
                    _highlightedIndex = (_highlightedIndex - 1).clamp(0, opts.length - 1);
                  });
                  _scrollToHighlighted();
                }
                return KeyEventResult.handled;
              } else if (opts.isNotEmpty &&
                  (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
                int idx = _highlightedIndex.clamp(0, opts.length - 1);
                final selected = opts[idx];
                _controller.text = selected;
                widget.onSelected(selected);
                FocusScope.of(context).unfocus();
                return KeyEventResult.handled;
              }
            }
            return KeyEventResult.ignored;
          },
          child: TextField(
            controller: textController,
            focusNode: fieldFocusNode,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              color: widget.textColor ?? Colors.black87,
            ),
            decoration: const InputDecoration(
              isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: 2, horizontal: 1),
              border: InputBorder.none,
            ),
            onChanged: (val) {
              setState(() {
                _highlightedIndex = 0;
              });
            },
            onSubmitted: (_) {
              _resolveSelection();
              FocusScope.of(context).unfocus();
            },
          ),
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 4.0,
            color: Colors.white,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220, maxWidth: 260),
              child: ListView.builder(
                controller: _optionsScrollCtrl,
                itemExtent: _optionItemExtent,
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                itemCount: options.length,
                itemBuilder: (context, index) {
                  final option = options.elementAt(index);
                  final isHighlighted = (index == _highlightedIndex.clamp(0, options.length - 1));
                  return InkWell(
                    onTap: () {
                      _highlightedIndex = index;
                      onSelected(option);
                    },
                    child: Container(
                      color: isHighlighted ? Colors.blue.shade50 : Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                      child: Text(
                        option,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: isHighlighted ? FontWeight.bold : FontWeight.normal,
                          color: isHighlighted ? Colors.blue.shade900 : Colors.black87,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}
