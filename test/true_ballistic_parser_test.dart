import 'package:flutter_test/flutter_test.dart';

import 'package:chrono_lite/models/drag_model.dart';
import 'package:chrono_lite/services/true_ballistic_client.dart';

/// Expected values were computed from the reference chain in
/// ChronoAndroid/ChronoIOS:
///   hertz = (int)(10525/24080 * raw)
///   m/s   = hertz * 299792458 / 10_525_000_000 / 2
/// raw 144583 -> hertz 63195 -> 900.0182604897863 m/s
void main() {
  /// Big-endian uint24 helper matching the wire layout at bytes[1..3].
  List<int> raw24(int raw) =>
      [(raw >> 16) & 0xFF, (raw >> 8) & 0xFF, raw & 0xFF];

  /// 0x0A must be exactly 20 bytes: type + 3 hertz + 4 veldist + padding.
  List<int> simplePacket(int raw) => [
        TrueBallisticParser.typeSimple,
        ...raw24(raw),
        0x00, 0x00, 0x00, 0x00, // packed velocity/distance — ignored
        ...List<int>.filled(12, 0),
      ];

  group('velocity extraction', () {
    test('simple packet (0x0A) yields muzzle velocity', () {
      final shot = TrueBallisticParser.parse(simplePacket(144583));

      expect(shot, isNotNull);
      expect(shot!.packetType, TrueBallisticParser.typeSimple);
      expect(shot.hertz, 63195);
      expect(shot.velocityMs, closeTo(900.018, 0.001));
    });

    test('ballistic packet (0x0B) yields velocity, BC and drag model', () {
      // type + hertz(3) + bc float(4) + drag model(1) — exactly what
      // create_bc_command() in the firmware's ble.c writes.
      final bytes = [
        TrueBallisticParser.typeBallistic,
        ...raw24(144583),
        0x3E, 0xA1, 0x47, 0xAE, // 0.315 as a big-endian float32
        0x03, // drag model 3 = G1
      ];

      final shot = TrueBallisticParser.parse(bytes);

      expect(shot, isNotNull);
      expect(shot!.packetType, TrueBallisticParser.typeBallistic);
      expect(shot.velocityMs, closeTo(900.018, 0.001));
      expect(shot.hasBc, isTrue);
      expect(shot.bc, closeTo(0.315, 1e-6));
      expect(shot.dragModel, TrueBallisticDragModel.g1);
      expect(shot.dragModelId, 3);
    });

    test('polynomial packet (0x0C) carries no BC', () {
      final bytes = [
        TrueBallisticParser.typePolynomial,
        ...raw24(144583),
        ...List<int>.filled(12, 0x3F),
        0x18,
        0x00,
        0x64,
      ];
      final shot = TrueBallisticParser.parse(bytes)!;
      expect(shot.hasBc, isFalse);
      expect(shot.bc, isNull);
      expect(shot.dragModel, isNull);
      expect(shot.dragModelId, isNull);
    });

    test('polynomial packet (0x0C) yields velocity and ignores coefficients',
        () {
      final bytes = [
        TrueBallisticParser.typePolynomial,
        ...raw24(100000),
        ...List<int>.filled(12, 0x3F), // three float32 coefficients
        0x18, // tx freq
        0x00, 0x64, // sampling freq
      ];

      final shot = TrueBallisticParser.parse(bytes);

      expect(shot, isNotNull);
      expect(shot!.packetType, TrueBallisticParser.typePolynomial);
      expect(shot.hertz, 43708);
      expect(shot.velocityMs, closeTo(622.486, 0.001));
    });

    test('a slower shot scales linearly', () {
      final shot = TrueBallisticParser.parse(simplePacket(50000));

      expect(shot!.hertz, 21854);
      expect(shot.velocityMs, closeTo(311.243, 0.001));
    });

    test('velocityFps converts m/s to the fps shot pipeline', () {
      final shot = TrueBallisticParser.parse(simplePacket(144583));
      // 900.018 m/s / 0.3048 = 2952.816... fps
      expect(shot!.velocityFps, closeTo(2952.82, 0.01));
    });
  });

  group('conversion helpers', () {
    test('rawToHertz reproduces the vendor rescale, truncation included', () {
      expect(TrueBallisticParser.rawToHertz(144583), 63195);
      expect(TrueBallisticParser.rawToHertz(100000), 43708);
      // Truncation floors sub-Hz raws to zero, which the idle guard relies on.
      expect(TrueBallisticParser.rawToHertz(1), 0);
    });

    test('hertzToMs matches the sibling apps doppler maths', () {
      expect(TrueBallisticParser.hertzToMs(63195), closeTo(900.018, 0.001));
      expect(TrueBallisticParser.hertzToMs(0), 0);
    });

    test('two-step rescale stays within 0.015 m/s of a direct 24.08 GHz solve',
        () {
      // The vendor's 10525/24080 detour cancels to a plain 24.08 GHz doppler
      // conversion; only their int truncation separates the two.
      const c = 299792458.0;
      for (final raw in [144583, 100000, 50000]) {
        final direct = raw * c / (2 * 24080000000.0);
        final twoStep =
            TrueBallisticParser.hertzToMs(TrueBallisticParser.rawToHertz(raw));
        expect((direct - twoStep).abs(), lessThan(0.015));
      }
    });
  });

  group('guards', () {
    test('rejects unknown packet types', () {
      expect(TrueBallisticParser.parse([0x0D, 0x02, 0x34, 0xC7]), isNull);
      expect(TrueBallisticParser.parse([0x00, 0x02, 0x34, 0xC7]), isNull);
    });

    test('rejects a truncated packet', () {
      expect(TrueBallisticParser.parse([]), isNull);
      expect(
          TrueBallisticParser.parse([TrueBallisticParser.typeSimple]), isNull);
      expect(
        TrueBallisticParser.parse([TrueBallisticParser.typeSimple, 0x02, 0x34]),
        isNull,
      );
    });

    test('rejects a 0x0A packet that is not exactly 20 bytes', () {
      final short = [TrueBallisticParser.typeSimple, ...raw24(144583)];
      expect(TrueBallisticParser.parse(short), isNull);
      expect(
          TrueBallisticParser.parse([...simplePacket(144583), 0x00]), isNull);
    });

    test('treats a zero reading as idle, not a shot', () {
      expect(TrueBallisticParser.parse(simplePacket(0)), isNull);
      // Raw values small enough to truncate to 0 Hz are idle too.
      expect(TrueBallisticParser.parse(simplePacket(1)), isNull);
    });

    test('rejects implausible velocities from corrupt doppler counts', () {
      // raw 1_000_000 -> ~6225 m/s — no projectile; must not reach the
      // shot pipeline. Ceiling mirrors the Pocket Pro's 10 000 fps guard.
      expect(TrueBallisticParser.parse(simplePacket(1000000)), isNull);
      // Max uint24 would be ~104 000 m/s.
      expect(TrueBallisticParser.parse(simplePacket(0xFFFFFF)), isNull);
      // A fast but plausible rifle shot still passes (raw 144583 ≈ 900 m/s).
      expect(TrueBallisticParser.parse(simplePacket(144583)), isNotNull);
    });
  });

  group('ballistic (0x0B) fields', () {
    List<int> ballisticPacket(List<int> bcBytes, int dragModel) => [
          TrueBallisticParser.typeBallistic,
          ...raw24(144583),
          ...bcBytes,
          dragModel,
        ];

    test('decodes the big-endian float32 BC', () {
      // 0x3F000000 = 0.5 exactly; 0x3DCCCCCD ≈ 0.1
      expect(
        TrueBallisticParser.parse(
          ballisticPacket([0x3F, 0x00, 0x00, 0x00], 4),
        )!
            .bc,
        0.5,
      );
      expect(
        TrueBallisticParser.parse(
          ballisticPacket([0x3D, 0xCC, 0xCC, 0xCD], 4),
        )!
            .bc,
        closeTo(0.1, 1e-6),
      );
    });

    test('maps every firmware drag-model id', () {
      const expected = {
        0: TrueBallisticDragModel.basic,
        1: TrueBallisticDragModel.g1Legacy,
        2: TrueBallisticDragModel.g7Legacy,
        3: TrueBallisticDragModel.g1,
        4: TrueBallisticDragModel.g7,
        5: TrueBallisticDragModel.ra4,
        6: TrueBallisticDragModel.ga,
      };
      expected.forEach((id, model) {
        final shot = TrueBallisticParser.parse(
          ballisticPacket([0x3F, 0x00, 0x00, 0x00], id),
        )!;
        expect(shot.dragModel, model, reason: 'id $id');
        expect(shot.dragModelId, id);
        expect(model.id, id);
      });
    });

    test('keeps an unknown drag-model id visible but unmapped', () {
      final shot = TrueBallisticParser.parse(
        ballisticPacket([0x3F, 0x00, 0x00, 0x00], 9),
      )!;
      expect(shot.bc, 0.5);
      expect(shot.dragModel, isNull);
      expect(shot.dragModelId, 9);
    });

    test('a truncated 0x0B still yields velocity but no BC', () {
      final short = [
        TrueBallisticParser.typeBallistic,
        ...raw24(144583),
        0x3F, 0x00, // half a float
      ];
      final shot = TrueBallisticParser.parse(short);
      expect(shot, isNotNull);
      expect(shot!.velocityMs, closeTo(900.018, 0.001));
      expect(shot.hasBc, isFalse);
      expect(shot.dragModelId, isNull);
    });

    test('rejects a non-finite or non-positive BC as corrupt', () {
      for (final bad in [
        [0x7F, 0xC0, 0x00, 0x00], // NaN
        [0x7F, 0x80, 0x00, 0x00], // +Inf
        [0x00, 0x00, 0x00, 0x00], // 0.0
        [0xBF, 0x00, 0x00, 0x00], // -0.5
      ]) {
        final shot = TrueBallisticParser.parse(ballisticPacket(bad, 3));
        expect(shot, isNotNull, reason: 'velocity must survive $bad');
        expect(shot!.bc, isNull, reason: '$bad');
        expect(shot.dragModel, isNull, reason: '$bad');
      }
    });

    test('toString shows BC and model when present', () {
      final shot = TrueBallisticParser.parse(
        ballisticPacket([0x3E, 0xA1, 0x47, 0xAE], 4),
      )!;
      expect(shot.toString(), contains('BC 0.315 G7'));
    });
  });

  group('captured 0x0B packets from a real True Ballistic', () {
    // 42 notifications captured from an HCI snoop log of the official FX
    // app (com.basepaintball.fxblue 2.1) on a Pixel 7a, 2026-11-29: one
    // "replay stored shot" burst of 40, then two single replays that
    // repeat the burst's last packet byte for byte. Air rifle, drag model
    // GA on every packet. Expected Hz, fps (to 0.1) and BC (to 1e-6) were
    // decoded independently of this parser, from the documented layout.
    const vectors = <(String, String, int, double, double)>[
      ('01', '0b00c89d3e13b3b506', 22447, 1048.8, 0.144240),
      ('02', '0b00c78b3e0bd88206', 22327, 1043.2, 0.136568),
      ('03', '0b00c7a43e0c095406', 22338, 1043.8, 0.136754),
      ('04', '0b00c8e33e176bf506', 22477, 1050.2, 0.147873),
      ('05', '0b00c8d63e0da6c606', 22472, 1050.0, 0.138332),
      ('06', '0b00c7ae3e1580e406', 22342, 1043.9, 0.145999),
      ('07', '0b00c67b3e0c8e8906', 22208, 1037.7, 0.137262),
      ('08', '0b00c7a33e0ad02e06', 22338, 1043.8, 0.135560),
      ('09', '0b00c9a73e158de506', 22563, 1054.3, 0.146049),
      ('10', '0b00cb123e11a9a506', 22722, 1061.7, 0.142249),
      ('11', '0b00c72b3e0ccd3906', 22285, 1041.3, 0.137502),
      ('12', '0b00c79e3e0d7c6d06', 22335, 1043.6, 0.138170),
      ('13', '0b00cb083e182ede06', 22717, 1061.5, 0.148616),
      ('14', '0b00c85a3e13b89406', 22418, 1047.5, 0.144259),
      ('15', '0b00ca443e10bbf206', 22632, 1057.5, 0.141342),
      ('16', '0b00c6db3e09331606', 22250, 1039.6, 0.133984),
      ('17', '0b00c8863e0e6ca706', 22437, 1048.4, 0.139086),
      ('18', '0b00c8aa3e0d9c8706', 22453, 1049.1, 0.138292),
      ('19', '0b00c8993e0d469006', 22445, 1048.8, 0.137964),
      ('20', '0b00cb333e11b43a06', 22736, 1062.4, 0.142289),
      ('21', '0b00c40e3de14d4506', 21937, 1025.0, 0.110011),
      ('22', '0b00c5c63de8adb506', 22129, 1034.0, 0.113613),
      ('23', '0b00c4ba3e039dbe06', 22012, 1028.5, 0.128531),
      ('24', '0b00cc143e0be6d306', 22835, 1067.0, 0.136623),
      ('25', '0b00c8f63e0aa5a506', 22486, 1050.7, 0.135398),
      ('26', '0b00c5e03df29eb906', 22140, 1034.5, 0.118467),
      ('27', '0b00c5903debdce706', 22105, 1032.9, 0.115167),
      ('28', '0b00c2f93de71ee106', 21816, 1019.4, 0.112852),
      ('29', '0b00c7633df6816706', 22310, 1042.4, 0.120364),
      ('30', '0b00c4cd3df5a20d06', 22020, 1028.9, 0.119938),
      ('31', '0b00c04a3de028c806', 21515, 1005.3, 0.109453),
      ('32', '0b00cb563e03bce906', 22752, 1063.1, 0.128650),
      ('33', '0b00c3e43df11b6106', 21918, 1024.1, 0.117728),
      ('34', '0b00c8273dfbb58c06', 22395, 1046.4, 0.122905),
      ('35', '0b00c36f3ded284806', 21867, 1021.7, 0.115799),
      ('36', '0b00c5933de744df06', 22107, 1033.0, 0.112924),
      ('37', '0b00c4a03dea1c2506', 22001, 1028.0, 0.114311),
      ('38', '0b00c6df3df656ce06', 22252, 1039.7, 0.120283),
      ('39', '0b00c94a3e0a4d6506', 22522, 1052.4, 0.135061),
      ('40', '0b00c5003dfde99106', 22043, 1030.0, 0.123981),
      ('41', '0b00c5003dfde99106', 22043, 1030.0, 0.123981),
      ('42', '0b00c5003dfde99106', 22043, 1030.0, 0.123981),
    ];

    List<int> hex(String h) => [
          for (var i = 0; i < h.length; i += 2)
            int.parse(h.substring(i, i + 2), radix: 16),
        ];

    test('every packet decodes to its velocity, BC and drag model', () {
      for (final (name, bytes, hz, fps, bc) in vectors) {
        final shot = TrueBallisticParser.parse(hex(bytes));
        expect(shot, isNotNull, reason: name);
        expect(shot!.packetType, TrueBallisticParser.typeBallistic,
            reason: name);
        expect(shot.hertz, hz, reason: name);
        expect(shot.velocityFps, closeTo(fps, 0.05), reason: name);
        expect(shot.bc, closeTo(bc, 5e-7), reason: name);
        expect(shot.dragModelId, 6, reason: name);
        expect(shot.dragModel, TrueBallisticDragModel.ga, reason: name);
        expect(shot.dragModel!.canonical, DragModel.ga, reason: name);
      }
    });

    test('worked example: captured_40', () {
      final shot = TrueBallisticParser.parse(hex('0b00c5003dfde99106'))!;
      expect(shot.velocityMs, closeTo(313.935, 0.001));
      expect(shot.toString(), contains('BC 0.124 GA'));
    });
  });

  group('3rd party interface (0x162B)', () {
    List<int> ascii(String s) => s.codeUnits;

    test('decodes 0 / 50 / 100 m velocities in tenths of fps', () {
      // The firmware's own commented-out test vector.
      final d = TrueBallisticParser.parseThirdParty(ascii('20434-20441-20623'));
      expect(d, isNotNull);
      expect(d!.muzzleFps, closeTo(2043.4, 1e-9));
      expect(d.fps50m, closeTo(2044.1, 1e-9));
      expect(d.fps100m, closeTo(2062.3, 1e-9));
      expect(d.hasDownrange, isTrue);
    });

    test('zero downrange fields mean the BC fit failed', () {
      final d = TrueBallisticParser.parseThirdParty(ascii('20434-00000-00000'));
      expect(d, isNotNull);
      expect(d!.muzzleFps, closeTo(2043.4, 1e-9));
      expect(d.fps50m, isNull);
      expect(d.fps100m, isNull);
      expect(d.hasDownrange, isFalse);
    });

    test('accepts the uint16 ceiling and tolerates trailing whitespace', () {
      final d =
          TrueBallisticParser.parseThirdParty(ascii('65535-00001-00000 '));
      expect(d!.muzzleFps, closeTo(6553.5, 1e-9));
      expect(d.fps50m, closeTo(0.1, 1e-9));
    });

    test('accepts the quoted form a real unit returned on READ', () {
      // Exact bytes of a READ of ...162B on a True Ballistic (2026-11-29):
      // 19 bytes, the 17-character string wrapped in literal quotes. The
      // 50 / 100 m fields are 00000 because the last shot was a replay.
      const read = [
        0x22, 0x31, 0x30, 0x32, 0x39, 0x37, 0x2d, 0x30, 0x30, 0x30, //
        0x30, 0x30, 0x2d, 0x30, 0x30, 0x30, 0x30, 0x30, 0x22,
      ];
      expect(String.fromCharCodes(read), '"10297-00000-00000"');
      final d = TrueBallisticParser.parseThirdParty(read);
      expect(d, isNotNull);
      expect(d!.muzzleFps, closeTo(1029.7, 1e-9));
      expect(d.fps50m, isNull);
      expect(d.fps100m, isNull);
      expect(d.hasDownrange, isFalse);
    });

    test('quoted and unquoted forms decode identically', () {
      for (final text in ['20434-20441-20623', '"20434-20441-20623"']) {
        final d = TrueBallisticParser.parseThirdParty(ascii(text))!;
        expect(d.muzzleFps, closeTo(2043.4, 1e-9), reason: text);
        expect(d.fps50m, closeTo(2044.1, 1e-9), reason: text);
        expect(d.fps100m, closeTo(2062.3, 1e-9), reason: text);
      }
    });

    test('rejects unbalanced or doubled quotes and a quoted boot string', () {
      for (final bad in [
        '"10297-00000-00000', // opening quote only
        '10297-00000-00000"', // closing quote only
        '""10297-00000-00000""', // two pairs
        '"Boot"',
        '""',
      ]) {
        expect(TrueBallisticParser.parseThirdParty(ascii(bad)), isNull,
            reason: bad);
      }
    });

    test('ignores trailing NULs and whitespace around the string', () {
      for (final bytes in [
        [...ascii('20434-20441-20623'), 0],
        [...ascii('20434-20441-20623'), 0, 0, 0],
        [...ascii('"10297-00000-00000"'), 0],
        [...ascii(' "10297-00000-00000" \r\n'), 0],
      ]) {
        final d = TrueBallisticParser.parseThirdParty(bytes);
        expect(d, isNotNull, reason: '$bytes');
      }
      final d = TrueBallisticParser.parseThirdParty(
        [...ascii('"10297-00000-00000"'), 0, 0],
      )!;
      expect(d.muzzleFps, closeTo(1029.7, 1e-9));
    });

    test('a NUL anywhere but the end is still rejected', () {
      expect(
        TrueBallisticParser.parseThirdParty(
          [...ascii('20434'), 0, ...ascii('-20441-20623')],
        ),
        isNull,
      );
      expect(TrueBallisticParser.parseThirdParty([0, 0]), isNull);
    });

    test('rejects a sign or inner whitespace in a field', () {
      // int.tryParse accepts all of these; the firmware never sends them.
      for (final bad in [
        '+1234-20441-20623',
        '20434-+2044-20623',
        ' 2043-20441-20623',
        '20434- 2044-20623',
        '2043 -20441-20623',
        '"+1029-00000-00000"',
      ]) {
        expect(TrueBallisticParser.parseThirdParty(ascii(bad)), isNull,
            reason: bad);
      }
    });

    test('ignores the boot placeholder and empty payloads', () {
      expect(TrueBallisticParser.parseThirdParty(ascii('Boot')), isNull);
      expect(TrueBallisticParser.parseThirdParty([]), isNull);
    });

    test('rejects malformed strings', () {
      for (final bad in [
        '2043-20441-20623', // four-digit field
        '20434-20441', // two fields
        '20434-20441-20623-00001', // four fields
        '2043a-20441-20623', // non-digit
        '20434_20441_20623', // wrong separator
        '00000-20441-20623', // zero muzzle
      ]) {
        expect(TrueBallisticParser.parseThirdParty(ascii(bad)), isNull,
            reason: bad);
      }
    });

    test('rejects binary frames that are not ASCII', () {
      expect(
        TrueBallisticParser.parseThirdParty([0x0B, 0x02, 0x34, 0xC7, 0x00]),
        isNull,
      );
    });

    test('toString renders missing downrange values', () {
      final d = TrueBallisticParser.parseThirdParty(ascii('20434-00000-00000'));
      expect(d.toString(), contains('2043.4 fps @0m'));
      expect(d.toString(), contains('— @50m'));
    });
  });

  group('device identification', () {
    test('matches the vendor advertised-name prefix', () {
      expect(TrueBallisticParser.matchesName('vXfS3c6k'), isTrue);
      expect(TrueBallisticParser.matchesName('vXfS3c6k-1234'), isTrue);
    });

    test('does not match other FX devices or null', () {
      expect(TrueBallisticParser.matchesName('FXCHR12'), isFalse);
      expect(TrueBallisticParser.matchesName('DRCHR17'), isFalse);
      expect(TrueBallisticParser.matchesName('FX-Level'), isFalse);
      expect(TrueBallisticParser.matchesName('FX Pocket Pro'), isFalse);
      expect(TrueBallisticParser.matchesName(''), isFalse);
      expect(TrueBallisticParser.matchesName(null), isFalse);
    });

    test('matchesAd accepts the service UUID by exact match only', () {
      expect(
        TrueBallisticClient.matchesAd(
          ['00001623-88ec-688c-644b-3fa706c0bb76'],
          'SomethingElse',
        ),
        isTrue,
      );
      expect(
        TrueBallisticClient.matchesAd(
          ['5445883a-3cab-42e5-b625-ca4e243f5a2c'], // Pocket Pro VRS
          'SomethingElse',
        ),
        isFalse,
      );
      expect(TrueBallisticClient.matchesAd([], 'vXfS3c6k-99'), isTrue);
    });

    test('matches the FxChr variant by name and by its bb75 service', () {
      expect(TrueBallisticParser.matchesName('FxChr20'), isTrue);
      expect(TrueBallisticClient.matchesAd([], 'FxChr20'), isTrue);
      expect(
        TrueBallisticClient.matchesAd(
          ['00001623-88ec-688c-644b-3fa706c0bb75'],
          'SomethingElse',
        ),
        isTrue,
      );
      // The real advert: Device Information only, name carries the match.
      expect(
        TrueBallisticClient.matchesAd(
          ['0000180a-0000-1000-8000-00805f9b34fb'],
          'SomethingElse',
        ),
        isFalse,
      );
    });

    test('FxChr shot frames match the vendor app readout', () {
      // HCI capture of seven shots, with the fps the vendor app showed.
      const captured = <List<int>, int>{
        [0x33, 0x1D, 0x09]: 622,
        [0x41, 0x9C, 0x0A]: 798,
        [0x41, 0xFE, 0x05]: 803,
        [0x41, 0x3B, 0x0A]: 794,
        [0x41, 0xFE, 0x0A]: 803,
        [0x42, 0xC1, 0x0B]: 812,
        [0x41, 0xFE, 0x0B]: 803,
      };
      captured.forEach((frame, fps) {
        final shot = TrueBallisticParser.parseFxChr(frame)!;
        expect(shot.velocityFps.round(), fps, reason: '$frame');
        expect(shot.packetType, TrueBallisticParser.typeFxChr);
        expect(shot.hertz, (frame[0] << 16) | (frame[1] << 8) | frame[2]);
        expect(shot.bc, isNull);
      });
      // The vendor app also showed the last shot as 244.7 m/s.
      expect(
        TrueBallisticParser.parseFxChr([0x41, 0xFE, 0x0B])!.velocityMs,
        closeTo(244.7, 0.05),
      );
    });

    test('parseFxChr rejects idle and wrong-length frames', () {
      expect(TrueBallisticParser.parseFxChr([0x00, 0x00, 0x00]), isNull);
      expect(TrueBallisticParser.parseFxChr([0x41, 0xFE]), isNull);
      expect(TrueBallisticParser.parseFxChr([0x41, 0xFE, 0x0B, 0x00]), isNull);
      expect(TrueBallisticParser.parseFxChr([]), isNull);
    });

    test('the True Ballistic parser still ignores 3-byte frames', () {
      expect(TrueBallisticParser.parse([0x41, 0xFE, 0x0B]), isNull);
    });
  });
}
