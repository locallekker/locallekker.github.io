import 'package:flutter/material.dart';

/// A form field that looks like a dropdown but opens a bottom sheet with a
/// search box, so long option lists (provinces, cities) can be filtered by
/// typing instead of scrolling.
class SearchableSelectField extends FormField<String> {
  SearchableSelectField({
    super.key,
    required this.label,
    required this.options,
    String? value,
    this.onChanged,
    super.enabled,
    this.searchHint = 'Type to search',
    this.emptyText = 'No matches',
    String? helperText,
    this.decoration,
    super.validator,
    super.autovalidateMode,
  }) : super(
         initialValue: value,
         builder: (state) {
           final field = state as _SearchableSelectFieldState;
           return _SearchableSelectView(
             state: field,
             label: label,
             helperText: helperText,
           );
         },
       );

  final String label;
  final List<String> options;
  final ValueChanged<String?>? onChanged;
  final String searchHint;
  final String emptyText;

  /// Optional base decoration (border, prefix icon, fill) matching the host
  /// form; label, helper, error and the dropdown arrow are applied on top.
  final InputDecoration? decoration;

  @override
  FormFieldState<String> createState() => _SearchableSelectFieldState();

  /// Case-insensitive match; options starting with the query sort first so the
  /// most likely pick is at the top as the user types.
  static List<String> filter(List<String> options, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return List<String>.from(options);
    final starts = <String>[];
    final contains = <String>[];
    for (final option in options) {
      final lower = option.toLowerCase();
      if (lower.startsWith(q)) {
        starts.add(option);
      } else if (lower.contains(q)) {
        contains.add(option);
      }
    }
    return [...starts, ...contains];
  }
}

class _SearchableSelectFieldState extends FormFieldState<String> {
  @override
  SearchableSelectField get widget => super.widget as SearchableSelectField;

  @override
  void didUpdateWidget(covariant SearchableSelectField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Mirror DropdownButtonFormField: the parent owns the value.
    if (widget.initialValue != value) {
      setValue(widget.initialValue);
    }
  }

  Future<void> pick(BuildContext context) async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _SearchableSelectSheet(
        title: widget.label,
        options: widget.options,
        selected: value,
        searchHint: widget.searchHint,
        emptyText: widget.emptyText,
      ),
    );
    if (selected == null || !mounted) return;
    didChange(selected);
    widget.onChanged?.call(selected);
  }
}

class _SearchableSelectView extends StatelessWidget {
  const _SearchableSelectView({
    required this.state,
    required this.label,
    required this.helperText,
  });

  final _SearchableSelectFieldState state;
  final String label;
  final String? helperText;

  @override
  Widget build(BuildContext context) {
    final enabled = state.widget.enabled;
    final value = state.value;
    final theme = Theme.of(context);
    final base = state.widget.decoration ?? const InputDecoration();
    return InkWell(
      onTap: enabled ? () => state.pick(context) : null,
      child: InputDecorator(
        decoration: base.copyWith(
          labelText: label,
          helperText: helperText,
          errorText: state.errorText,
          enabled: enabled,
          suffixIcon: base.suffixIcon ?? const Icon(Icons.arrow_drop_down),
        ),
        isEmpty: value == null,
        child: value == null
            ? null
            : Text(
                value,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: enabled ? null : theme.disabledColor,
                ),
              ),
      ),
    );
  }
}

class _SearchableSelectSheet extends StatefulWidget {
  const _SearchableSelectSheet({
    required this.title,
    required this.options,
    required this.selected,
    required this.searchHint,
    required this.emptyText,
  });

  final String title;
  final List<String> options;
  final String? selected;
  final String searchHint;
  final String emptyText;

  @override
  State<_SearchableSelectSheet> createState() => _SearchableSelectSheetState();
}

class _SearchableSelectSheetState extends State<_SearchableSelectSheet> {
  final _searchController = TextEditingController();
  late List<String> _visible = List<String>.from(widget.options);

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _onQuery(String query) {
    setState(() {
      _visible = SearchableSelectField.filter(widget.options, query);
    });
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final maxHeight = MediaQuery.of(context).size.height * 0.85;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _searchController,
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: widget.searchHint,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _searchController.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _searchController.clear();
                            _onQuery('');
                          },
                        ),
                  border: const OutlineInputBorder(),
                ),
                onChanged: _onQuery,
                onSubmitted: (_) {
                  if (_visible.length == 1) {
                    Navigator.of(context).pop(_visible.single);
                  }
                },
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: _visible.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        widget.emptyText,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: _visible.length,
                      itemBuilder: (context, index) {
                        final option = _visible[index];
                        final isSelected = option == widget.selected;
                        return ListTile(
                          title: Text(option),
                          selected: isSelected,
                          trailing: isSelected ? const Icon(Icons.check) : null,
                          onTap: () => Navigator.of(context).pop(option),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
