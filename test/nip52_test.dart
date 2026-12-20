/// NIP-52 calendar test over WebSocket: Ana publishes a time-based
/// event 31923 (arrives live by `#D`), edits it with the
/// same `d` and replaces; date-based event 31922 and another only
/// with deprecated `name`; calendar 31924 collecting them
/// by `#a`; Beto event asking to enter that calendar;
/// RSVP 31925 accepted/declined queried by `#a`/`#p`;
/// rejections without storing (without d/title, unreal dates or end
/// not later, non-unix start/end, D absent/outside/repeated,
/// broken tzid, broken geohash, broken/repeated participant, `a`
/// to wrong kind/repeated, broken status/fb, RSVP p that
/// is not the author); NIP-11 declares 52 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-52: calendar 31922/31923/31924 and RSVP 31925', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final caro = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cCaro = await rt.connect();
    final cReader = await rt.connect();

    final startAt = now + 3600;
    final day = startAt ~/ 86400;
    cReader.send([
      'REQ',
      'hoy',
      {
        'kinds': [31923],
        '#D': ['$day']
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Time-based event with participants, place and topics.
    List<List<String>> tagsTime(String title) => [
          ['d', 'asado-1'],
          ['title', title],
          ['summary', 'Asado de fin de año'],
          ['image', 'https://example.com/asado.png'],
          ['start', '$startAt'],
          ['end', '${startAt + 7200}'],
          ['D', '$day'],
          if ((startAt + 7200) ~/ 86400 != day)
            ['D', '${(startAt + 7200) ~/ 86400}'],
          ['start_tzid', 'America/Montevideo'],
          ['location', 'Casa de Ana'],
          ['g', '6g6c'],
          ['p', beto.publicKey, rt.url, 'invitado'],
          ['p', caro.publicKey, '', 'invitada'],
          ['t', 'asado'],
          ['r', 'https://example.com/asado'],
        ];
    final barbecue = Event.create(ana,
        kind: 31923,
        content: 'Traer ensalada',
        tags: tagsTime('Asado'),
        createdAt: now);
    expect((await publish(cAna, barbecue))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], barbecue.id);
    print('live by #D: $day ${live[2]['tags']}');
    cReader.send(['CLOSE', 'hoy']);

    // 2) Edit with same d: replaces, does not duplicate.
    final barbecueEdited = Event.create(ana,
        kind: 31923,
        content: 'Traer ensalada y pan',
        tags: tagsTime('Asado (editado)'),
        createdAt: now + 1);
    expect((await publish(cAna, barbecueEdited))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [31923],
      'authors': [ana.publicKey],
      '#d': ['asado-1']
    });
    expect(r.events.map((e) => e['id']), [barbecueEdited.id]);
    print('replacement by d: 1 event, the edited one');

    // 3) Date-based event and another only with deprecated name.
    final vacation = Event.create(ana,
        kind: 31922,
        content: 'Descanso',
        tags: [
          ['d', 'vacaciones'],
          ['title', 'Vacaciones'],
          ['start', '2026-12-24'],
          ['end', '2026-12-27'],
          ['location', 'Piriápolis'],
        ],
        createdAt: now + 2);
    expect((await publish(cAna, vacation))[2], isTrue);
    final meets = Event.create(ana,
        kind: 31922,
        content: '',
        tags: [
          ['d', 'cumple'],
          ['name', 'Cumpleaños'],
          ['start', '2027-01-15'],
        ],
        createdAt: now + 3);
    expect((await publish(cAna, meets))[2], isTrue);

    // 4) Calendar 31924 collecting both by coordinate.
    final coordBarbecue = '31923:${ana.publicKey}:asado-1';
    final coordVacation = '31922:${ana.publicKey}:vacaciones';
    final calendar = Event.create(ana,
        kind: 31924,
        content: 'Mi calendario',
        tags: [
          ['d', 'personal'],
          ['title', 'Personal'],
          ['a', coordBarbecue, rt.url],
          ['a', coordVacation],
        ],
        createdAt: now + 4);
    expect((await publish(cAna, calendar))[2], isTrue);
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [31924],
      '#a': [coordBarbecue]
    });
    expect(r.events.map((e) => e['id']), [calendar.id]);
    print('calendar by #a: ${r.events.length}');

    // 5) Beto asks to enter Ana calendar with an a to 31924.
    final coordCalendar = '31924:${ana.publicKey}:personal';
    final match = Event.create(beto,
        kind: 31922,
        content: 'Fútbol 5',
        tags: [
          ['d', 'partido'],
          ['title', 'Partido'],
          ['start', '2026-12-20'],
          ['a', coordCalendar],
        ],
        createdAt: now + 5);
    expect((await publish(cBeto, match))[2], isTrue);
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [31922],
      '#a': [coordCalendar]
    });
    expect(r.events.map((e) => e['id']), [match.id]);
    print('inclusion request by #a: ${r.events.length}');

    // 6) RSVP: Beto accepts (with e and p to the author), Caro declines.
    final rsvpBeto = Event.create(beto,
        kind: 31925,
        content: 'Llevo postre',
        tags: [
          ['d', 'rsvp-asado'],
          ['a', coordBarbecue, rt.url],
          ['e', barbecueEdited.id, rt.url],
          ['status', 'accepted'],
          ['fb', 'busy'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 6);
    expect((await publish(cBeto, rsvpBeto))[2], isTrue);
    final rsvpCaro = Event.create(caro,
        kind: 31925,
        content: 'No puedo',
        tags: [
          ['d', 'rsvp-asado'],
          ['a', coordBarbecue],
          ['status', 'declined'],
        ],
        createdAt: now + 7);
    expect((await publish(cCaro, rsvpCaro))[2], isTrue);
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [31925],
      '#a': [coordBarbecue]
    });
    expect(r.events.map((e) => e['id']).toSet(), {rsvpBeto.id, rsvpCaro.id});
    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [31925],
      '#p': [ana.publicKey]
    });
    expect(r.events.map((e) => e['id']), [rsvpBeto.id]);
    print('RSVP by #a: 2, by author #p: 1');

    // Rejections: none is stored.
    List<List<String>> baseDate() => [
          ['d', 'x'],
          ['title', 'X'],
          ['start', '2026-12-24'],
        ];
    List<List<String>> baseTime() => [
          ['d', 'x'],
          ['title', 'X'],
          ['start', '$startAt'],
          ['D', '$day'],
        ];
    final invalid = <(String, int, List<List<String>>)>[
      ('date without d', 31922, baseDate()..removeAt(0)),
      ('date without title nor name', 31922, baseDate()..removeAt(1)),
      ('title duplicado', 31922, baseDate()..add(['title', 'Otro'])),
      ('start not ISO', 31922, baseDate()..[2] = ['start', '24/12/2026']),
      ('start fecha irreal', 31922, baseDate()..[2] = ['start', '2026-02-30']),
      ('end not later', 31922, baseDate()..add(['end', '2026-12-24'])),
      (
        'image no http',
        31922,
        baseDate()..add(['image', 'ftp://example.com/x.png'])
      ),
      ('geohash broken', 31922, baseDate()..add(['g', 'ailo'])),
      ('broken participant', 31922, baseDate()..add(['p', 'xyz'])),
      (
        'participante repetido',
        31922,
        baseDate()
          ..add(['p', beto.publicKey])
          ..add(['p', beto.publicKey, '', 'otro rol'])
      ),
      ('a a to event, not calendar', 31922, baseDate()..add(['a', coordBarbecue])),
      ('t with space', 31922, baseDate()..add(['t', 'fin de año'])),
      ('r not http', 31922, baseDate()..add(['r', 'example.com'])),
      ('time without start', 31923, baseTime()..removeAt(2)),
      ('start not unix', 31923, baseTime()..[2] = ['start', '2026-12-14T20:00']),
      ('end not later', 31923, baseTime()..add(['end', '$startAt'])),
      ('without D', 31923, baseTime()..removeAt(3)),
      ('D does not cover start', 31923, baseTime()..[3] = ['D', '${day + 1}']),
      ('D out of span', 31923, baseTime()..add(['D', '${day + 30}'])),
      ('D repetido', 31923, baseTime()..add(['D', '$day'])),
      (
        'tzid roto',
        31923,
        baseTime()..add(['start_tzid', 'America Montevideo'])
      ),
      (
        'calendario sin title',
        31924,
        [
          ['d', 'x'],
          ['a', coordBarbecue],
        ]
      ),
      (
        'calendario a a nota',
        31924,
        [
          ['d', 'x'],
          ['title', 'X'],
          ['a', '1:${ana.publicKey}:x'],
        ]
      ),
      (
        'calendario a repetido',
        31924,
        [
          ['d', 'x'],
          ['title', 'X'],
          ['a', coordBarbecue],
          ['a', coordBarbecue],
        ]
      ),
      (
        'calendario hint no ws',
        31924,
        [
          ['d', 'x'],
          ['title', 'X'],
          ['a', coordBarbecue, 'https://example.com'],
        ]
      ),
      (
        'rsvp sin a',
        31925,
        [
          ['d', 'x'],
          ['status', 'accepted'],
        ]
      ),
      (
        'rsvp dos a',
        31925,
        [
          ['d', 'x'],
          ['a', coordBarbecue],
          ['a', coordVacation],
          ['status', 'accepted'],
        ]
      ),
      (
        'rsvp a a calendario',
        31925,
        [
          ['d', 'x'],
          ['a', coordCalendar],
          ['status', 'accepted'],
        ]
      ),
      (
        'rsvp sin status',
        31925,
        [
          ['d', 'x'],
          ['a', coordBarbecue],
        ]
      ),
      (
        'rsvp status roto',
        31925,
        [
          ['d', 'x'],
          ['a', coordBarbecue],
          ['status', 'maybe'],
        ]
      ),
      (
        'rsvp fb roto',
        31925,
        [
          ['d', 'x'],
          ['a', coordBarbecue],
          ['status', 'tentative'],
          ['fb', 'ocupado'],
        ]
      ),
      (
        'rsvp e roto',
        31925,
        [
          ['d', 'x'],
          ['a', coordBarbecue],
          ['e', 'xyz'],
          ['status', 'accepted'],
        ]
      ),
      (
        'rsvp p no es autor',
        31925,
        [
          ['d', 'x'],
          ['a', coordBarbecue],
          ['status', 'accepted'],
          ['p', caro.publicKey],
        ]
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, tags) = invalid[i];
      final ev = Event.create(ana,
          kind: kind, content: 'x', tags: tags, createdAt: now + 10 + i);
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-52'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    // The valid stuff stays intact after the rejections (the original
    // barbecue was already replaced by the edit).
    r = await reqUntilEose(cReader, 'q6', {
      'kinds': [31922, 31923, 31924, 31925]
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      barbecueEdited.id,
      vacation.id,
      meets.id,
      calendar.id,
      match.id,
      rsvpBeto.id,
      rsvpCaro.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(52));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
