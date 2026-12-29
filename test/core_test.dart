import 'package:flutter_test/flutter_test.dart';
import 'package:pill_time/core/csv_export.dart';
import 'package:pill_time/core/format.dart';
import 'package:pill_time/core/gap_parser.dart';
import 'package:pill_time/core/models.dart';
import 'package:pill_time/core/scheduler.dart';

DateTime d(int day, int h, [int m = 0]) => DateTime(2026, 1, day, h, m);

List<DoseEntry> logOf(List<(DateTime, Med)> doses) => [
  for (final (i, (t, med)) in doses.indexed)
    DoseEntry(id: '$i', takenAt: t, medIds: [med.id], medNames: [med.name]),
];

final every6 = Med(
  id: 'a',
  name: 'A',
  schedule: const IntervalSchedule(6),
  minGapMinutes: 300,
);

final twiceDaily = Med(
  id: 'b',
  name: 'B',
  schedule: const TimesSchedule([ClockTime(8, 0), ClockTime(20, 0)]),
  minGapMinutes: 600,
);

void main() {
  group('interval schedule', () {
    test('never taken is due now', () {
      expect(statusFor(every6, [], d(1, 3)).due, isTrue);
    });

    test('too early before the minimum gap', () {
      final s = statusFor(every6, logOf([(d(1, 2), every6)]), d(1, 4));
      expect(s.tooEarly, isTrue);
      expect(s.due, isFalse);
      expect(s.safeAt, d(1, 7));
      expect(s.nextDue, d(1, 8));
    });

    test('a late dose moves the next one later', () {
      final s = statusFor(every6, logOf([(d(1, 5, 30), every6)]), d(1, 6));
      expect(s.nextDue, d(1, 11, 30));
    });

    test('due window starts 20 minutes early', () {
      final log = logOf([(d(1, 0), every6)]);
      expect(statusFor(every6, log, d(1, 5, 45)).due, isTrue);
      expect(statusFor(every6, log, d(1, 5, 30)).due, isFalse);
    });

    test('never due before the safe time, even inside the window', () {
      final tight = every6.copyWith(minGapMinutes: 360);
      final log = logOf([(d(1, 0), tight)]);
      expect(statusFor(tight, log, d(1, 5, 50)).due, isFalse);
      expect(statusFor(tight, log, d(1, 5, 50)).tooEarly, isTrue);
    });
  });

  group('fixed-time schedule', () {
    test('a late morning dose pushes the evening dose later', () {
      final log = logOf([(d(1, 11), twiceDaily)]);
      final s = statusFor(twiceDaily, log, d(1, 12));
      expect(s.planned, d(1, 20));
      expect(s.nextDue, d(1, 21));
      expect(s.shifted, isTrue);
      expect(statusFor(twiceDaily, log, d(1, 20, 30)).tooEarly, isTrue);
      expect(statusFor(twiceDaily, log, d(1, 21)).due, isTrue);
    });

    test('a slightly early dose still covers its slot', () {
      final s = statusFor(
        twiceDaily,
        logOf([(d(1, 7, 50), twiceDaily)]),
        d(1, 8, 5),
      );
      expect(s.planned, d(1, 20));
      expect(s.due, isFalse);
    });

    test('the evening dose rolls over to tomorrow morning', () {
      final s = statusFor(
        twiceDaily,
        logOf([(d(1, 20, 10), twiceDaily)]),
        d(1, 23),
      );
      expect(s.nextDue, d(2, 8));
    });

    test('missed slots show one dose due, not several', () {
      final s = statusFor(twiceDaily, logOf([(d(1, 8), twiceDaily)]), d(3, 9));
      expect(s.due, isTrue);
      expect(s.nextDue, d(1, 20));
    });

    test('never taken: most recent slot today is due', () {
      expect(statusFor(twiceDaily, [], d(1, 9)).nextDue, d(1, 8));
      expect(statusFor(twiceDaily, [], d(1, 6)).nextDue, d(1, 8));
    });
  });

  group('once a day', () {
    final daily = Med(
      id: 'c',
      name: 'C',
      schedule: const TimesSchedule([ClockTime(8, 0)]),
      minGapMinutes: 18 * 60,
    );

    test('a dose at any time of day has a next dose', () {
      for (var minute = 0; minute < 24 * 60; minute++) {
        final t = d(10, 0, minute);
        final s = statusFor(daily, logOf([(t, daily)]), t);
        expect(s.nextDue!.isAfter(t), isTrue, reason: '$t');
      }
    });
  });

  group('alarms when a dose is missed', () {
    test('later clock times still ring', () {
      final s = statusFor(twiceDaily, logOf([(d(1, 8), twiceDaily)]), d(1, 9));
      final times = upcomingAlerts([s], d(1, 9)).map((g) => g.time);
      expect(times, [d(1, 20), d(2, 8), d(2, 20)]);
    });

    test('a med added after its morning time rings tonight', () {
      final s = statusFor(twiceDaily, [], d(1, 9));
      expect(upcomingAlerts([s], d(1, 9)).first.time, d(1, 20));
    });

    test('no alarm inside the gap after a late dose', () {
      final log = logOf([(d(1, 11), twiceDaily)]);
      final s = statusFor(twiceDaily, log, d(1, 12));
      final times = upcomingAlerts([s], d(1, 12)).map((g) => g.time);
      expect(times, [d(1, 21), d(2, 8), d(2, 20)]);
    });

    test('follow-ups are kept for 30 minutes, until logged', () {
      final log = logOf([(d(1, 8), twiceDaily)]);
      List<AlertGroup> at(DateTime now, List<DoseEntry> l) =>
          recentlyDue([statusFor(twiceDaily, l, now)], now);
      expect(at(d(1, 20, 5), log).single.time, d(1, 20));
      expect(at(d(1, 20, 45), log), isEmpty);
      final logged = logOf([(d(1, 8), twiceDaily), (d(1, 20, 4), twiceDaily)]);
      expect(at(d(1, 20, 5), logged), isEmpty);
    });
  });

  group('alarms when an every X hours dose is missed', () {
    final log = logOf([(d(1, 8), every6)]);
    List<DateTime> ringsAt(DateTime now, [List<DoseEntry>? l]) => [
      for (final g in upcomingAlerts([statusFor(every6, l ?? log, now)], now))
        g.time,
    ];

    test('it rings again every X hours', () {
      expect(ringsAt(d(1, 9)), [
        d(1, 14),
        d(1, 20),
        d(2, 2),
        d(2, 8),
        d(2, 14),
        d(2, 20),
      ]);
    });

    test('opening the app after a missed dose keeps the later alarms', () {
      expect(ringsAt(d(1, 15)).first, d(1, 20));
      expect(ringsAt(d(1, 20)).first, d(2, 2));
      expect(ringsAt(d(9, 9)).first, d(9, 14));
    });

    test('logging a late dose restarts the alarms from that dose', () {
      final late = logOf([(d(1, 8), every6), (d(1, 16), every6)]);
      expect(ringsAt(d(1, 16), late).first, d(1, 22));
    });

    test('nothing rings before the safe time', () {
      final wide = every6.copyWith(minGapMinutes: 8 * 60);
      final s = statusFor(wide, logOf([(d(1, 8), wide)]), d(1, 9));
      expect(upcomingAlerts([s], d(1, 9)).first.time, d(1, 16));
    });

    test('a med never logged has no alarm times yet', () {
      expect(ringsAt(d(1, 9), []), isEmpty);
      final s = statusFor(every6, [], d(1, 9));
      expect(recentlyDue([s], d(1, 9)), isEmpty);
    });

    test('follow-ups are kept after a second missed dose', () {
      final a = statusFor(every6, log, d(1, 20, 5));
      expect(recentlyDue([a], d(1, 20, 5)).single.time, d(1, 20));
      expect(recentlyDue([a], d(1, 20, 45)), isEmpty);
      final b = statusFor(
        twiceDaily,
        logOf([(d(1, 8), twiceDaily)]),
        d(2, 8, 5),
      );
      expect(recentlyDue([b], d(2, 8, 5)).single.time, d(2, 8));
    });

    test('a frequent med does not crowd out a daily one', () {
      final often = Med(
        id: 'o',
        name: 'Often',
        schedule: const IntervalSchedule(2),
        minGapMinutes: 60,
      );
      final daily = Med(
        id: 'n',
        name: 'Daily',
        schedule: const TimesSchedule([ClockTime(7, 0)]),
        minGapMinutes: 60,
      );
      final now = d(1, 8);
      final all = upcomingAlerts([
        statusFor(often, logOf([(now, often)]), now),
        statusFor(daily, logOf([(now, daily)]), now),
      ], now);
      final kept = limitAlerts(all, 8);
      expect(kept.length, 8);
      expect(kept.first.time, d(1, 10));
      expect(kept.last.names, ['Daily']);
      expect(kept.last.time, d(2, 7));
    });
  });

  test('statuses put due meds first and skip inactive ones', () {
    final off = every6.copyWith(name: 'Off', active: false);
    final log = logOf([(d(1, 5), every6)]);
    final rows = allStatuses([every6, twiceDaily, off], log, d(1, 9));
    expect(rows.map((r) => r.med.name), ['B', 'A']);
  });

  test('alerts within 5 minutes are grouped', () {
    final a = statusFor(every6, logOf([(d(1, 0), every6)]), d(1, 1));
    final b = statusFor(
      every6.copyWith(name: 'A2'),
      logOf([(d(1, 0, 3), every6)]),
      d(1, 1),
    );
    final groups = upcomingAlerts([
      a,
      b,
    ], d(1, 1), horizon: const Duration(hours: 8));
    expect(groups.length, 1);
    expect(groups.first.time, d(1, 6));
  });

  group('gap suggestions from label text', () {
    test('ranges use the lower number', () {
      final s = suggestGap(
        'Take 1 tablet every 4 to 6 hours while symptoms persist',
      );
      expect(s!.minutes, 240);
      expect(s.phrase, 'every 4 to 6 hours');
    });
    test(
      'words',
      () => expect(suggestGap('one tablet every twelve hours')!.minutes, 720),
    );
    test(
      'twice daily',
      () =>
          expect(suggestGap('Administer twice daily with food')!.minutes, 720),
    );
    test(
      'once daily',
      () => expect(suggestGap('Take once daily')!.minutes, 1440),
    );
    test(
      'nothing found',
      () => expect(suggestGap('as directed by a physician'), isNull),
    );
  });

  test('json round trip', () {
    final m = Med.fromJson(twiceDaily.toJson());
    expect(m.name, 'B');
    expect((m.schedule as TimesSchedule).times, [
      const ClockTime(8, 0),
      const ClockTime(20, 0),
    ]);
    final e = DoseEntry.fromJson(logOf([(d(1, 3), every6)]).first.toJson());
    expect(e.takenAt, d(1, 3));
  });

  test('csv', () {
    final csv = logToCsv([
      DoseEntry(
        id: '1',
        takenAt: d(1, 3, 5),
        medIds: ['a', 'b'],
        medNames: ['A', 'B, extra'],
      ),
    ]);
    expect(
      csv,
      'date,time,meds,photo,note\n2026-01-01,03:05,"A; B, extra",,\n',
    );
  });

  test('formatting', () {
    expect(gapText(270), '4 hr 30 min');
    expect(whenText(d(2, 3, 40), d(1, 22)), 'Tomorrow 3:40 AM');
    expect(whenText(d(1, 15), d(1, 9)), '3:00 PM');
  });
}
