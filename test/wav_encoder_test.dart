import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ncbi_taxonomy_explorer/utils/wav_encoder.dart';

void main() {
  group('encodeFloat32SamplesToWav', () {
    test('writes a valid 44-byte canonical PCM WAV header for 24 kHz mono', () {
      const sampleRate = 24000;
      final samples = Float32List(10);
      final wav = encodeFloat32SamplesToWav(samples, sampleRate);
      final view = ByteData.sublistView(wav);

      expect(wav.length, 44 + samples.length * 2);

      // RIFF / WAVE / fmt / data FourCC markers
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(view.getUint32(4, Endian.little), 36 + samples.length * 2);
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(String.fromCharCodes(wav.sublist(12, 16)), 'fmt ');
      expect(view.getUint32(16, Endian.little), 16); // PCM chunk size
      expect(view.getUint16(20, Endian.little), 1); // PCM audio format
      expect(view.getUint16(22, Endian.little), 1); // Mono channels
      expect(view.getUint32(24, Endian.little), sampleRate);
      expect(view.getUint32(28, Endian.little), sampleRate * 2); // ByteRate
      expect(view.getUint16(32, Endian.little), 2); // BlockAlign
      expect(view.getUint16(34, Endian.little), 16); // BitsPerSample
      expect(String.fromCharCodes(wav.sublist(36, 40)), 'data');
      expect(view.getUint32(40, Endian.little), samples.length * 2);
    });

    test('handles empty samples with a valid 44-byte header and 0 data bytes',
        () {
      final wav = encodeFloat32SamplesToWav(Float32List(0), 24000);
      final view = ByteData.sublistView(wav);

      expect(wav.length, 44);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(view.getUint32(4, Endian.little), 36);
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(String.fromCharCodes(wav.sublist(12, 16)), 'fmt ');
      expect(String.fromCharCodes(wav.sublist(36, 40)), 'data');
      expect(view.getUint32(40, Endian.little), 0);
    });

    test('clamps out-of-range samples and treats NaN as zero', () {
      // Short buffer (< 10 ms at 24 kHz) bypasses fade so raw clamping is exact.
      final samples = Float32List.fromList([
        2.5,
        -3.0,
        double.nan,
        double.infinity,
        double.negativeInfinity,
        0.5,
        -0.5,
        0.0,
      ]);

      final wav = encodeFloat32SamplesToWav(samples, 24000);
      final view = ByteData.sublistView(wav);

      expect(view.getInt16(44 + 0, Endian.little), 32767);
      expect(view.getInt16(44 + 2, Endian.little), -32767);
      expect(view.getInt16(44 + 4, Endian.little), 0);
      expect(view.getInt16(44 + 6, Endian.little), 32767);
      expect(view.getInt16(44 + 8, Endian.little), -32767);
      expect(view.getInt16(44 + 10, Endian.little), (0.5 * 32767.0).round());
      expect(view.getInt16(44 + 12, Endian.little), (-0.5 * 32767.0).round());
      expect(view.getInt16(44 + 14, Endian.little), 0);
    });

    test('applies 5 ms linear fade-in and fade-out when enough samples exist',
        () {
      const sampleRate = 24000;
      const fadeSamples = 120; // 5 ms at 24 kHz
      const totalSamples = 600; // 25 ms
      final samples = Float32List(totalSamples)..fillRange(0, totalSamples, 1.0);

      final wav = encodeFloat32SamplesToWav(samples, sampleRate);
      final view = ByteData.sublistView(wav);

      int pcmAt(int index) => view.getInt16(44 + index * 2, Endian.little);

      // Endpoints smoothly start and end at 0.
      expect(pcmAt(0), 0);
      expect(pcmAt(totalSamples - 1), 0);

      // Midpoint of fade-in and fade-out is approximately half amplitude.
      expect(pcmAt(fadeSamples ~/ 2), closeTo(32767 ~/ 2, 2));
      expect(
        pcmAt(totalSamples - 1 - (fadeSamples ~/ 2)),
        closeTo(32767 ~/ 2, 2),
      );

      // Interior samples after fade-in and before fade-out are full scale.
      expect(pcmAt(fadeSamples), 32767);
      expect(pcmAt(totalSamples ~/ 2), 32767);
      expect(pcmAt(totalSamples - 1 - fadeSamples), 32767);

      // Fade-in is monotonically increasing; fade-out monotonically decreasing.
      for (var i = 1; i < fadeSamples; i++) {
        expect(pcmAt(i), greaterThan(pcmAt(i - 1)));
      }
      for (var i = totalSamples - fadeSamples; i < totalSamples; i++) {
        expect(pcmAt(i), lessThan(pcmAt(i - 1)));
      }
    });

    test('rejects non-positive sample rates', () {
      expect(
        () => encodeFloat32SamplesToWav(Float32List(4), 0),
        throwsArgumentError,
      );
      expect(
        () => encodeFloat32SamplesToWav(Float32List(4), -16000),
        throwsArgumentError,
      );
    });

    test('prepends and appends silence padding and applies smooth cosine fade',
        () {
      const sampleRate = 24000;
      const speechSamples = 2400; // 100 ms
      final samples = Float32List(speechSamples)..fillRange(0, speechSamples, 0.8);

      final wav = encodeFloat32SamplesToWav(
        samples,
        sampleRate,
        leadingSilenceMs: 80,
        trailingSilenceMs: 100,
        fadeInMs: 15.0,
        fadeOutMs: 20.0,
      );
      final view = ByteData.sublistView(wav);
      const leadingSamples = 1920; // 80 ms at 24 kHz
      const trailingSamples = 2400; // 100 ms at 24 kHz

      expect(
        wav.length,
        44 + (leadingSamples + speechSamples + trailingSamples) * 2,
      );

      int pcmAt(int index) => view.getInt16(44 + index * 2, Endian.little);

      // Leading and trailing padding regions are pure digital silence.
      for (var i = 0; i < leadingSamples; i++) {
        expect(pcmAt(i), 0);
      }
      for (
        var i = leadingSamples + speechSamples;
        i < leadingSamples + speechSamples + trailingSamples;
        i++
      ) {
        expect(pcmAt(i), 0);
      }

      // Speech interior reaches full target amplitude (~0.8 * 32767).
      expect(
        pcmAt(leadingSamples + speechSamples ~/ 2),
        closeTo((0.8 * 32767).round(), 2),
      );
    });
  });

  group('cleanTtsAudioBoundaries', () {
    test('drops isolated leading and trailing edge pops while keeping speech',
        () {
      const sampleRate = 24000;
      const frame = 240; // 10 ms
      // Layout: 20ms pop | 80ms silence | 200ms speech | 80ms silence | 20ms pop
      final totalFrames = 2 + 8 + 20 + 8 + 2;
      final samples = Float32List(totalFrames * frame);

      // Leading 20 ms pop
      samples.fillRange(0, 2 * frame, 0.2);
      // Main 200 ms speech (frames 10..29)
      samples.fillRange(10 * frame, 30 * frame, 0.5);
      // Trailing 20 ms pop (frames 38..39)
      samples.fillRange(38 * frame, 40 * frame, 0.2);

      final cleaned = cleanTtsAudioBoundaries(samples, sampleRate);

      // Cleaned slice should be ~200 ms speech + 20 ms lead + 35 ms trail = 255 ms
      // (6120 samples), well below the original 400 ms (9600 samples).
      expect(cleaned.length, lessThan(samples.length));
      expect(cleaned.length, closeTo((0.255 * sampleRate).round(), frame));

      // First and last samples of cleaned slice come from the quiet margin,
      // not the discarded edge pops.
      expect(cleaned.first, 0.0);
      expect(cleaned.last, 0.0);

      // Main speech core is preserved intact.
      expect(cleaned[cleaned.length ~/ 2], closeTo(0.5, 1e-6));
    });

    test('handles empty or silent buffers safely', () {
      expect(cleanTtsAudioBoundaries(Float32List(0), 24000), isEmpty);
      final silent = Float32List(2400);
      expect(cleanTtsAudioBoundaries(silent, 24000).length, silent.length);
    });
  });
}
