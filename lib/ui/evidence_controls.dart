part of '../app.dart';

Future<void> manageSavedSources(BuildContext context, StudyController store) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => SavedSourcesPage(store: store)),
    );

class SavedSourcesPage extends StatelessWidget {
  const SavedSourcesPage({super.key, required this.store});
  final StudyController store;

  Future<void> remove(BuildContext context, TextEvidence source) async {
    if (!await confirm(
      context,
      'Delete saved source?',
      'Delete this original text or feedback from your local library? '
          'Tasks, drafts and their quoted excerpts will remain. Saved AI plans will be invalidated. '
          'Export a backup first if you want to keep the complete source. This cannot be undone.',
      confirmLabel: 'Delete source',
    )) {
      return;
    }
    try {
      await store.deleteEvidence(source.id);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Unable to delete source. ${store.error ?? 'Please try again.'}',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Saved sources')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: AnimatedBuilder(
            animation: store,
            builder: (context, _) => ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: store.evidence.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(
                      '${store.evidence.length}/${StudySnapshot.maxEvidenceRecords} saved sources. '
                      'Delete selected sources to make room; nothing is removed automatically. '
                      'Task and draft quotations are kept when an original source is deleted.',
                    ),
                  );
                }
                final source = store.evidence[store.evidence.length - index];
                return Card(
                  key: ValueKey(source.id),
                  margin: const EdgeInsets.only(bottom: 12),
                  child: ExpansionTile(
                    title: Text(
                      source.text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${source.feedback ? 'Marked feedback' : 'Task source'} · '
                      '${source.createdAt.year}/${source.createdAt.month}/${source.createdAt.day}',
                    ),
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: SelectableText(source.text),
                      ),
                      TextButton.icon(
                        onPressed: store.busy
                            ? null
                            : () => remove(context, source),
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Delete saved source'),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}
