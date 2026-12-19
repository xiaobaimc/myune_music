import 'package:material_ui/material_ui.dart';
import '../page/song_list/library_group_sort.dart';

class LibrarySortDialog extends StatefulWidget {
  final String title;
  final String nameLabel;
  final List<LibraryGroupSortField> fields;
  final LibraryGroupSortOption initialOption;

  const LibrarySortDialog({
    super.key,
    required this.title,
    required this.nameLabel,
    required this.fields,
    required this.initialOption,
  });

  @override
  State<LibrarySortDialog> createState() => _LibrarySortDialogState();
}

class _LibrarySortDialogState extends State<LibrarySortDialog> {
  late LibraryGroupSortField _selectedField;
  late bool _isDescending;

  @override
  void initState() {
    super.initState();
    _selectedField = widget.fields.contains(widget.initialOption.field)
        ? widget.initialOption.field
        : widget.fields.first;
    _isDescending = widget.initialOption.descending;
  }

  void _onFieldChanged(LibraryGroupSortField? value) {
    if (value == null || value == _selectedField) return;
    setState(() {
      _selectedField = value;
      // 切换排序维度时联动该维度的默认升降序，用户仍可手动调整复选框
      _isDescending = value.defaultDescending;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          RadioGroup<LibraryGroupSortField>(
            groupValue: _selectedField,
            onChanged: _onFieldChanged,
            child: Column(
              children: [
                for (final field in widget.fields)
                  RadioListTile<LibraryGroupSortField>(
                    title: Text(field.dialogLabel(nameLabel: widget.nameLabel)),
                    value: field,
                  ),
              ],
            ),
          ),
          const Divider(),
          CheckboxListTile(
            title: const Text('倒序排列'),
            value: _isDescending,
            onChanged: (value) => setState(() => _isDescending = value ?? false),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: () {
            Navigator.of(context).pop(
              LibraryGroupSortOption(
                field: _selectedField,
                descending: _isDescending,
              ),
            );
          },
          child: const Text('应用排序'),
        ),
      ],
    );
  }
}
