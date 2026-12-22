import '../../core/dates.dart';
import '../../core/json.dart';
import 'story_rules.dart';

/// The workspace a new installation starts with.
Json seedWorkspace() {
  final l = newLine('Quick Start');
  final b = fork(l, 'Cross-device collaboration', null);
  const examples = <List<dynamic>>[
    [
      'Work across Mac and Windows',
      0,
      0,
      0,
      'Teamwork',
      'orange',
      'Sign in to GitHub on both computers, connect the same repository and enter the same workspace passphrase.',
    ],
    ['Add tags to today’s task', 0, 1, 1, 'Practice', 'blue', 'Open the task details to add several colored tags at once.'],
    ['Drag a card to another list', 1, 0, 1, 'Board', 'teal', 'Drag it to Done, or click the circle on the card.'],
    ['Open Daypick', 2, 0, 2, 'Getting started', 'green', 'Select a branch on the left to see only the tasks on that branch.'],
    [
      'Join a team story from GitHub',
      0,
      2,
      1,
      'Teamwork',
      'purple',
      'Sign in at the top right to see repository invitations. Choose Link Repository, then pick the story to join.',
    ],
  ];
  const due = [1080, 960, 1020, 540, 720];
  for (var i = 0; i < examples.length; i++) {
    final x = examples[i];
    editTask(l, i == 4 ? b : l.main, null, {
      'title': x[0],
      'notes': x[6],
      'priority': x[3],
      'status': x[1],
      'day': day(x[2] as int),
      'due': due[i],
      'tags': [
        {'name': x[4], 'color': x[5]}
      ],
    }, null);
  }
  return {
    'lines': [l.json],
    'links': [],
    'repos': [],
    'account': null,
    'theme': 'light',
    'selected': l.id,
  };
}
