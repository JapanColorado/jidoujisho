// Ports cases from reader.mokuro.app's volume-record-merge.test.ts plus
// mergeVolumePair/profile rules. Pure Dart (the project has no flutter_test
// dev dependency): run with `dart run test/mokuro_volume_data_merge_test.dart`
// from yuuna/. Exits non-zero on failure.
// ignore_for_file: avoid_dynamic_calls, avoid_print
import 'dart:io';
import 'dart:convert';
import 'package:yuuna/src/mokuro/mokuro_sync_merge.dart';

int failures = 0;
void expectEq(Object? actual, Object? expected, String name) {
  final a = jsonEncode(actual);
  final e = jsonEncode(expected);
  if (a != e) {
    failures++;
    print('FAIL $name\n  got:      $a\n  expected: $e');
  } else {
    print('ok   $name');
  }
}

Map<String, dynamic> m(Map<String, dynamic> x) =>
    jsonDecode(jsonEncode(x)) as Map<String, dynamic>;
String iso(int ms) => MokuroSyncMerge.isoFromMs(ms);
final synced = [
  [1000, 38, 3800],
  [2000, 39, 3900],
  [3000, 40, 4000]
];

void main() {
  final live = MokuroSyncMerge.mergeLiveVolumeRecords;
  expectEq(
      live(
          m({
            'progress': 41,
            'recentPageTurns': [
              ...synced,
              [5000, 41, 4100]
            ]
          }),
          m({'progress': 40, 'recentPageTurns': synced}))['recentPageTurns'],
      [
        ...synced,
        [5000, 41, 4100]
      ],
      'keeps loser turns no dupes');
  expectEq(
      live(
          m({'progress': 40, 'recentPageTurns': synced}),
          m({
            'progress': 40,
            'recentPageTurns': [
              ...synced,
              [4000, 41, 4100]
            ]
          }))['recentPageTurns'],
      [
        ...synced,
        [4000, 41, 4100]
      ],
      'takes turns newer never saw');
  expectEq(
      live(
          m({
            'recentPageTurns': [
              [1000, 1],
              [2000, 2, 200]
            ]
          }),
          m({
            'recentPageTurns': [
              [1000, 1, 100],
              [2000, 2]
            ]
          }))['recentPageTurns'],
      [
        [1000, 1, 100],
        [2000, 2, 200]
      ],
      '2-tuple vs 3-tuple');
  expectEq(
      live(
          m({
            'progress': 41,
            'timeReadInMinutes': 150,
            'recentPageTurns': [
              ...synced,
              [9000, 41, 1]
            ]
          }),
          m({
            'progress': 120,
            'timeReadInMinutes': 200,
            'recentPageTurns': [
              ...synced,
              [8000, 120, 1]
            ]
          }))['timeReadInMinutes'],
      200,
      'diverged larger timer');
  expectEq(
      live(
          m({
            'progress': 40,
            'timeReadInMinutes': 60,
            'recentPageTurns': synced
          }),
          m({
            'progress': 40,
            'timeReadInMinutes': 600,
            'recentPageTurns': synced
          }))['timeReadInMinutes'],
      60,
      'no divergence winner timer');
  expectEq(
      live(m({'progress': 5, 'timeReadInMinutes': 3}),
          m({'progress': 50, 'timeReadInMinutes': 30})),
      {'progress': 5, 'timeReadInMinutes': 3},
      'no turns winner untouched');
  final fresh = m({
    'progress': 2,
    'forgotAt': iso(5000),
    'recentPageTurns': [
      [6000, 2, 20]
    ]
  });
  final r1 = live(fresh,
      m({'progress': 40, 'timeReadInMinutes': 90, 'recentPageTurns': synced}));
  expectEq([
    r1['recentPageTurns'],
    r1['forgotAt'],
    r1['timeReadInMinutes']
  ], [
    [
      [6000, 2, 20]
    ],
    iso(5000),
    null
  ], 'forget horizon');
  final r2 = live(
      fresh,
      m({
        'progress': 40,
        'archivedReads': [
          {'at': 100, 'pages': 10, 'chars': 1, 'completed': true},
          {'at': 5000, 'pages': 20, 'chars': 2, 'completed': true},
          {'at': 7000, 'pages': 30, 'chars': 3, 'completed': true}
        ],
        'recentPageTurns': synced
      }));
  expectEq(
      r2['archivedReads'],
      [
        {'at': 7000, 'pages': 30, 'chars': 3, 'completed': true}
      ],
      'archived before forget dropped');
  final r3 = live(
      m({
        'progress': 41,
        'archivedReads': [
          {'at': 100, 'pages': 10, 'chars': 1, 'completed': true}
        ],
        'recentPageTurns': [
          ...synced,
          [9000, 41, 1]
        ]
      }),
      m({'progress': 2, 'forgotAt': iso(2500), 'recentPageTurns': []}));
  expectEq([r3['archivedReads'], r3['forgotAt']], [[], iso(2500)],
      'winner archived up to loser horizon go');
  final r4 = live(
      m({
        'progress': 41,
        'recentPageTurns': [
          ...synced,
          [9000, 41, 1]
        ]
      }),
      m({'progress': 2, 'forgotAt': iso(2500), 'recentPageTurns': []}));
  expectEq(
      r4['recentPageTurns'],
      [
        [3000, 40, 4000],
        [9000, 41, 1]
      ],
      'later horizon stale winner');
  final a1 = MokuroSyncMerge.applyForgetHorizon(
      m({
        'progress': 41,
        'recentPageTurns': [
          ...synced,
          [9000, 41, 1]
        ]
      }),
      iso(2000));
  expectEq([
    a1['recentPageTurns'],
    a1['forgotAt']
  ], [
    [
      [3000, 40, 4000],
      [9000, 41, 1]
    ],
    iso(2000)
  ], 'applyForgetHorizon');
  expectEq(
      MokuroSyncMerge.applyForgetHorizon(
          m({
            'progress': 1,
            'forgotAt': iso(8000),
            'recentPageTurns': [
              [9000, 1, 1]
            ]
          }),
          iso(2000))['forgotAt'],
      iso(8000),
      'horizon never moves back');
  expectEq(
      live(
              m({
                'progress': 60,
                'archivedReads': [
                  {'at': 100, 'pages': 10, 'chars': 1, 'completed': true}
                ],
                'recentPageTurns': []
              }),
              m({
                'progress': 0,
                'archivedReads': [
                  {'at': 100, 'pages': 10, 'chars': 1, 'completed': true},
                  {'at': 500, 'pages': 200, 'chars': 9, 'completed': true}
                ],
                'recentPageTurns': []
              }))['archivedReads']
          .map((r) => r['at'])
          .toList(),
      [100, 500],
      'archived union');
  final older = {'time_ms': 600000, 'chars': 900, 'before': 1000};
  final newer = {'time_ms': 300000, 'chars': 1200, 'before': 2000};
  expectEq(
      live(m({'legacyStats': older}), m({'legacyStats': newer}))['legacyStats'],
      older,
      'winner snapshot');
  expectEq(live(m({'progress': 3}), m({'legacyStats': older}))['legacyStats'],
      older, 'loser snapshot carried');
  expectEq(
      live(m({'progress': 2, 'forgotAt': '2026-05-01T00:00:00.000Z'}),
          m({'progress': 40, 'legacyStats': older}))['legacyStats'],
      null,
      'forgotten snapshot not back 1');
  expectEq(
      live(m({'progress': 40, 'legacyStats': older}),
              m({'progress': 2, 'forgotAt': '2026-05-01T00:00:00.000Z'}))[
          'legacyStats'],
      null,
      'forgotten snapshot not back 2');

  // mergeVolumePair
  final pair = MokuroSyncMerge.mergeVolumePair;
  expectEq(
      pair(
          m({'progress': 10, 'lastProgressUpdate': '2026-01-02T00:00:00.000Z'}),
          m({
            'progress': 20,
            'lastProgressUpdate': '2026-01-03T00:00:00.000Z',
            'series_title': 'S'
          })),
      {
        'progress': 20,
        'lastProgressUpdate': '2026-01-03T00:00:00.000Z',
        'series_title': 'S'
      },
      'newest wins');
  // blank record with only addedOn must not outrank real reading
  expectEq(
      pair(
          m({'addedOn': '2026-06-01T00:00:00.000Z'}),
          m({
            'progress': 50,
            'lastProgressUpdate': '2026-01-01T00:00:00.000Z',
            'addedOn': '2025-01-01T00:00:00.000Z'
          }))['progress'],
      50,
      'addedOn ignored between live');
  // tombstone newer wins
  expectEq(
      pair(
          m({'progress': 50, 'lastProgressUpdate': '2026-01-01T00:00:00.000Z'}),
          m({
            'deletedOn': '2026-02-01T00:00:00.000Z',
            'lastProgressUpdate': '2026-02-01T00:00:00.000Z'
          })),
      {
        'lastProgressUpdate': '2026-02-01T00:00:00.000Z',
        'deletedOn': '2026-02-01T00:00:00.000Z'
      },
      'tombstone wins');
  // re-import revives against tombstone (addedOn counts vs tombstone)
  final rv = pair(
      m({
        'addedOn': '2026-03-01T00:00:00.000Z',
        'forgotAt': '2026-02-01T00:00:00.000Z'
      }),
      m({
        'deletedOn': '2026-02-01T00:00:00.000Z',
        'lastProgressUpdate': '2026-02-01T00:00:00.000Z'
      }));
  expectEq(
      rv,
      {
        'addedOn': '2026-03-01T00:00:00.000Z',
        'forgotAt': '2026-02-01T00:00:00.000Z'
      },
      're-import revives');
  // completedAt inheritance + unknown fields kept
  final ca = pair(
      m({
        'progress': 100,
        'completed': true,
        'lastProgressUpdate': '2026-05-01T00:00:00.000Z',
        'futureField': {'x': 1}
      }),
      m({
        'progress': 99,
        'completed': true,
        'completedAt': '2026-04-01T00:00:00.000Z',
        'lastProgressUpdate': '2026-04-01T00:00:00.000Z'
      }));
  expectEq([
    ca['completedAt'],
    ca['futureField']
  ], [
    '2026-04-01T00:00:00.000Z',
    {'x': 1}
  ], 'completedAt inherited, unknown kept');
  // tie symmetric
  final x =
      m({'progress': 3, 'lastProgressUpdate': '2026-01-01T00:00:00.000Z'});
  final y =
      m({'progress': 4, 'lastProgressUpdate': '2026-01-01T00:00:00.000Z'});
  expectEq(pair(x, y), pair(y, x), 'tie is symmetric');
  // normalise
  expectEq(
      MokuroSyncMerge.normaliseRecord({
        'progress': 0,
        'chars': 0,
        'completed': false,
        'lastProgressUpdate': '1970-01-01T00:00:00.000Z',
        'settings': {'singlePageView': 'dual'},
        'recentPageTurns': [],
        'completedAt': 'junk',
        'x': 1
      }),
      {'x': 1},
      'normalise drops defaults');
  // purge
  final now = DateTime.parse('2026-12-01T00:00:00Z').millisecondsSinceEpoch;
  expectEq(
      MokuroSyncMerge.purgeTombstones({
        'a': {'deletedOn': '2026-10-01T00:00:00.000Z'},
        'b': {'deletedOn': '2026-11-20T00:00:00.000Z'},
        'c': {'progress': 1}
      }, now)
          .keys
          .toList(),
      ['b', 'c'],
      'purge 30 days');
  // profiles
  final pm = MokuroSyncMerge.mergeProfiles({
    'Mobile': {'lastUpdated': '2026-11-01T00:00:00.000Z', 'v': 'local'}
  }, {
    'Mobile': {'lastUpdated': '2026-11-02T00:00:00.000Z', 'v': 'cloud'},
    'Desktop': {'lastUpdated': '2026-11-02T00:00:00Z'}
  }, now);
  expectEq([pm['Mobile']['v'], pm['Desktop']['lastUpdated']],
      ['cloud', '2026-11-02T00:00:00.000Z'], 'profiles newest + reformat');
  final pb = MokuroSyncMerge.mergeProfiles({
    'Mobile': {'lastUpdated': '2026-11-01T00:00:00.000Z', 'v': 'local'}
  }, {
    'Mobile': {'lastUpdated': '2030-01-01T00:00:00.000Z', 'v': 'cloud'}
  }, now);
  expectEq(pb['Mobile']['v'], 'local', 'bogus cloud forfeits');
  expectEq(
      MokuroSyncMerge.stableStringify({
        'b': 1,
        'a': [
          {'d': 1.0, 'c': 2}
        ]
      }),
      '{"a":[{"c":2,"d":1}],"b":1}',
      'stableStringify');
  expectEq(MokuroSyncMerge.isoFromMs(1764547200123), '2025-12-01T00:00:00.123Z',
      'iso format');
  print(failures == 0 ? 'ALL PASSED' : '$failures FAILED');
  if (failures > 0) {
    exit(1);
  }
}
