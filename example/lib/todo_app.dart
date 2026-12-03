import 'package:material_ui/material_ui.dart';

/// A small todo app the package's own tests drive.
class TodoApp extends StatelessWidget {
  const TodoApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Todos',
    routes: {
      '/': (_) => const TodoPage(),
      '/about': (_) => Scaffold(
        appBar: AppBar(title: const Text('About')),
        body: const Center(child: Text('Version 1.2.3')),
      ),
    },
  );
}

class TodoPage extends StatefulWidget {
  const TodoPage({super.key});
  @override
  State<TodoPage> createState() => _TodoPageState();
}

class _TodoPageState extends State<TodoPage> {
  final _controller = TextEditingController();
  final _todos = <({String title, bool done})>[];
  String _filter = 'All';
  bool _saving = false;

  void _add() {
    final title = _controller.text.trim();
    if (title.isEmpty) return;
    setState(() {
      _todos.add((title: title, done: false));
      _controller.clear();
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final visible = [
      for (final (index, todo) in _todos.indexed)
        if (_filter == 'All' || (_filter == 'Done') == todo.done) (index, todo),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Todos'),
        actions: [
          IconButton(
            tooltip: 'About',
            icon: const Icon(Icons.info_outline),
            onPressed: () => Navigator.of(context).pushNamed('/about'),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    identifier: 'new-todo',
                    child: TextField(
                      controller: _controller,
                      decoration: const InputDecoration(
                        labelText: 'New todo',
                        hintText: 'What needs doing?',
                      ),
                      onSubmitted: (_) => _add(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(onPressed: _add, child: const Text('Add')),
              ],
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (final filter in const ['All', 'Open', 'Done'])
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: ChoiceChip(
                    label: Text(filter),
                    selected: _filter == filter,
                    onSelected: (_) => setState(() => _filter = filter),
                  ),
                ),
            ],
          ),
          Semantics(
            liveRegion: true,
            child: Text('${_todos.where((t) => !t.done).length} remaining'),
          ),
          if (_saving) const Text('Saving…'),
          Expanded(
            child: ListView(
              children: [
                for (final (index, todo) in visible)
                  MergeSemantics(
                    child: Semantics(
                      identifier: 'todo',
                      child: CheckboxListTile(
                        title: Text(todo.title),
                        value: todo.done,
                        onChanged: (done) => setState(
                          () => _todos[index] = (
                            title: todo.title,
                            done: done ?? false,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: TextButton(
              onPressed: _saving ? null : _save,
              child: const Text('Save'),
            ),
          ),
        ],
      ),
    );
  }
}
