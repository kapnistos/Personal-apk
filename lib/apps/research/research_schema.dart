/// The research sections, ported from Research Organizer's `S` object.
///
/// Field keys, option lists and sort orders match Research Organizer exactly, so
/// its backups import without changes and can be written back out. Hints are
/// generic: your own specimen types and examples come in with your import.
library;

enum FieldType { text, area, date, number, url, select }

class ResearchField {
  const ResearchField(
    this.key,
    this.label, {
    this.type = FieldType.text,
    this.options = const [],
    this.required = false,
    this.hint,
    this.defaultToday = false,
    this.defaultValue,
    this.suggest,
  });
  final String key;
  final String label;
  final FieldType type;
  final List<String> options;
  final bool required;
  final String? hint;
  final bool defaultToday;
  final String? defaultValue;

  /// Where typing suggestions come from: 'types' (specimen types) or 'anneal' (annealing batches).
  final String? suggest;
}

class ResearchSection {
  const ResearchSection({
    required this.id,
    required this.title,
    required this.one,
    required this.sub,
    required this.fields,
    required this.sort,
  });

  /// Research Organizer's store key: plan, testplan, results, anneal, papers, notes, talks, next.
  final String id;
  final String title;

  /// Singular noun, as in "New milestone".
  final String one;
  final String sub;
  final List<ResearchField> fields;
  final int Function(Map<String, dynamic> a, Map<String, dynamic> b) sort;

  ResearchField? field(String key) => fields.where((f) => f.key == key).firstOrNull;

  /// The field that holds a date worth showing on the row.
  String? get dateKey => const ['due', 'date', 'start'].where((k) => field(k) != null).firstOrNull;
}

const _rank = {'Key': 0, 'Important': 1, 'Useful': 2, 'Background': 3, 'High': 0, 'Medium': 1, 'Low': 2};
const _doneWords = {'Done', 'Read', 'Cited', 'Confirmed'};

String _s(Map<String, dynamic> m, String k) => '${m[k] ?? ''}';

bool isDoneItem(Map<String, dynamic> m) => _doneWords.contains(_s(m, 'status'));

int _doneLast(Map<String, dynamic> a, Map<String, dynamic> b) => (isDoneItem(a) ? 1 : 0) - (isDoneItem(b) ? 1 : 0);

/// Undated rows sort after dated ones, as in Research Organizer ('9' sorts after any date).
String _or9(String v) => v.isEmpty ? '9' : v;
int _byDue(Map<String, dynamic> a, Map<String, dynamic> b) => _or9(_s(a, 'due')).compareTo(_or9(_s(b, 'due')));
int _byDate(Map<String, dynamic> a, Map<String, dynamic> b) => _s(b, 'date').compareTo(_s(a, 'date'));
int _byRank(Map<String, dynamic> a, Map<String, dynamic> b, String k) =>
    (_rank[_s(a, k)] ?? 9) - (_rank[_s(b, k)] ?? 9);

/// Natural order, so "Phase 2" sorts before "Phase 10".
int naturalCompare(String a, String b) {
  final re = RegExp(r'(\d+)|(\D+)');
  final x = re.allMatches(a.toLowerCase()).toList(), y = re.allMatches(b.toLowerCase()).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final p = x[i].group(0)!, q = y[i].group(0)!;
    final pn = int.tryParse(p), qn = int.tryParse(q);
    final c = pn != null && qn != null ? pn.compareTo(qn) : p.compareTo(q);
    if (c != 0) return c;
  }
  return x.length - y.length;
}

int _or(List<int Function()> steps) {
  for (final s in steps) {
    final c = s();
    if (c != 0) return c;
  }
  return 0;
}

const _notes = ResearchField('notes', 'Notes', type: FieldType.area);

final researchSections = <ResearchSection>[
  ResearchSection(
    id: 'plan',
    title: 'Research plan',
    one: 'milestone',
    sub: 'Phases and milestones of the whole project. Group them with the phase name.',
    fields: const [
      ResearchField('title', 'Milestone', required: true),
      ResearchField('phase', 'Phase', hint: 'e.g. Phase 1: Specimen preparation'),
      ResearchField(
        'status',
        'Status',
        type: FieldType.select,
        options: ['Not started', 'In progress', 'Done', 'Blocked'],
      ),
      ResearchField('progress', 'Progress %', type: FieldType.number),
      ResearchField('start', 'Start', type: FieldType.date),
      ResearchField('due', 'Target date', type: FieldType.date),
      ResearchField('notes', 'Details', type: FieldType.area),
    ],
    sort: (a, b) => _or([
      () => naturalCompare(_s(a, 'phase'), _s(b, 'phase')),
      () =>
          _or9(_s(a, 'start').isEmpty ? _s(a, 'due') : _s(a, 'start'))
              .compareTo(_or9(_s(b, 'start').isEmpty ? _s(b, 'due') : _s(b, 'start'))),
    ]),
  ),
  ResearchSection(
    id: 'testplan',
    title: 'Testing plan',
    one: 'planned test',
    sub: 'What you intend to test, how many specimens, and how far along each is.',
    fields: const [
      ResearchField('title', 'Planned test', required: true, hint: 'e.g. Type A at 80 °C, compression'),
      ResearchField('specimen', 'Grade / specimen type', suggest: 'types'),
      ResearchField('method', 'Method', hint: 'e.g. uniaxial compression, indentation'),
      ResearchField('temp', 'Test temperature (°C)', type: FieldType.number),
      ResearchField('teff', 'Effective temperature (°C)', type: FieldType.number),
      ResearchField('condition', 'Condition / annealing', suggest: 'anneal', hint: 'e.g. annealed 24 h'),
      ResearchField('qty', 'Specimens planned', type: FieldType.number),
      ResearchField('done', 'Specimens done', type: FieldType.number),
      ResearchField(
        'status',
        'Status',
        type: FieldType.select,
        options: ['Planned', 'Ready', 'Running', 'Done', 'On hold'],
      ),
      ResearchField('due', 'Target date', type: FieldType.date),
      _notes,
    ],
    sort: (a, b) => _or([() => _doneLast(a, b), () => _byDue(a, b)]),
  ),
  ResearchSection(
    id: 'results',
    title: 'Results',
    one: 'finding',
    sub: 'Your findings in words.',
    fields: const [
      ResearchField('title', 'Finding', required: true),
      ResearchField('date', 'Date', type: FieldType.date, defaultToday: true),
      ResearchField('related', 'Related tests / batches', hint: 'e.g. T-004 to T-009'),
      ResearchField(
        'confidence',
        'Confidence',
        type: FieldType.select,
        options: ['Preliminary', 'Needs repeat', 'Confirmed'],
      ),
      ResearchField('summary', 'Summary', type: FieldType.area),
    ],
    sort: _byDate,
  ),
  ResearchSection(
    id: 'anneal',
    title: 'Annealing',
    one: 'annealing batch',
    sub: 'Each furnace run: what went in, the schedule, and how it went.',
    fields: const [
      ResearchField('title', 'Batch / run ID', required: true, hint: 'e.g. A-03'),
      ResearchField('material', 'Grade / specimens', suggest: 'types', hint: 'e.g. Type A ×6'),
      ResearchField('temp', 'Temperature (°C)', type: FieldType.number),
      ResearchField('hold', 'Hold time', hint: 'e.g. 24 h'),
      ResearchField('ramp', 'Heating rate', hint: 'e.g. 2 °C/min'),
      ResearchField(
        'cooling',
        'Cooling',
        type: FieldType.select,
        options: ['Furnace cool', 'Controlled rate', 'Air cool', 'Quench', 'Other'],
      ),
      ResearchField('atmosphere', 'Atmosphere', hint: 'Air, N₂, vacuum'),
      ResearchField('qty', 'Specimens', type: FieldType.number),
      ResearchField('start', 'Start date', type: FieldType.date, defaultToday: true),
      ResearchField('end', 'Out of furnace', type: FieldType.date),
      ResearchField(
        'status',
        'Status',
        type: FieldType.select,
        options: ['Planned', 'In furnace', 'Cooling', 'Done', 'Problem'],
      ),
      ResearchField('notes', 'Observations', type: FieldType.area),
    ],
    sort: (a, b) => _or([() => _doneLast(a, b), () => _s(b, 'start').compareTo(_s(a, 'start'))]),
  ),
  ResearchSection(
    id: 'papers',
    title: 'Papers',
    one: 'paper',
    sub: 'Your reading list ranked by importance.',
    fields: const [
      ResearchField('title', 'Title', required: true),
      ResearchField('authors', 'Authors'),
      ResearchField('year', 'Year', type: FieldType.number),
      ResearchField('venue', 'Journal / venue'),
      ResearchField('link', 'Link or DOI (https://…)', type: FieldType.url),
      ResearchField(
        'importance',
        'Importance',
        type: FieldType.select,
        options: ['Key', 'Important', 'Useful', 'Background'],
      ),
      ResearchField('status', 'Status', type: FieldType.select, options: ['To read', 'Reading', 'Read', 'Cited']),
      ResearchField('tags', 'Tags', hint: 'e.g. fracture, ageing'),
      ResearchField('notes', 'Notes / why it matters', type: FieldType.area),
      ResearchField('abstract', 'Abstract or key passages', type: FieldType.area),
    ],
    sort: (a, b) => _or([() => _byRank(a, b, 'importance'), () => _doneLast(a, b)]),
  ),
  ResearchSection(
    id: 'notes',
    title: 'Notes',
    one: 'note',
    sub: 'Free notes: ideas, lab observations, methods, meeting scraps. Pin the ones you need often.',
    fields: const [
      ResearchField('title', 'Title', required: true),
      ResearchField('date', 'Date', type: FieldType.date, defaultToday: true),
      ResearchField(
        'category',
        'Category',
        type: FieldType.select,
        options: ['General', 'Idea', 'Lab', 'Method', 'Meeting', 'Literature', 'Writing'],
      ),
      ResearchField('pin', 'Pinned', type: FieldType.select, options: ['No', 'Yes']),
      ResearchField('tags', 'Tags'),
      ResearchField('body', 'Note', type: FieldType.area),
    ],
    sort: (a, b) => _or([() => (_s(b, 'pin') == 'Yes' ? 1 : 0) - (_s(a, 'pin') == 'Yes' ? 1 : 0), () => _byDate(a, b)]),
  ),
  ResearchSection(
    id: 'talks',
    title: 'Discussions',
    one: 'discussion',
    sub: 'What was discussed, what was decided, and what to do.',
    fields: const [
      ResearchField('title', 'Topic', required: true),
      ResearchField('date', 'Date', type: FieldType.date, defaultToday: true),
      ResearchField('who', 'With', hint: 'e.g. supervisor'),
      ResearchField('notes', 'What we discussed', type: FieldType.area),
      ResearchField('decisions', 'Decisions', type: FieldType.area),
      ResearchField('actions', 'Action items (one per line)', type: FieldType.area),
    ],
    sort: _byDate,
  ),
  ResearchSection(
    id: 'next',
    title: 'Next steps',
    one: 'task',
    sub: 'Everything there is to do, most urgent first.',
    fields: const [
      ResearchField('title', 'Task', required: true),
      ResearchField(
        'priority',
        'Priority',
        type: FieldType.select,
        options: ['High', 'Medium', 'Low'],
        defaultValue: 'Medium',
      ),
      ResearchField('status', 'Status', type: FieldType.select, options: ['To do', 'Doing', 'Done']),
      ResearchField('due', 'Due', type: FieldType.date),
      ResearchField(
        'area',
        'Area',
        type: FieldType.select,
        options: ['Testing', 'Annealing', 'Papers', 'Analysis', 'Writing', 'Admin', 'Other'],
      ),
      _notes,
    ],
    sort: (a, b) => _or([
      () => _doneLast(a, b),
      () => (_rank[_s(a, 'priority')] ?? 1) - (_rank[_s(b, 'priority')] ?? 1),
      () => _byDue(a, b),
    ]),
  ),
];

ResearchSection? researchSection(String id) => researchSections.where((s) => s.id == id).firstOrNull;

/// Research Organizer's section keys, in its order.
final researchKeys = [for (final s in researchSections) s.id];
