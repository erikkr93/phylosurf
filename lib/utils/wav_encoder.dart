import 'dart:math' as math;
import 'dart:typed_data';

const int _kWavHeaderBytes = 44;
const int _kMonoChannels = 1;
const int _kBitsPerSample = 16;
const int _kBytesPerSample = _kBitsPerSample ~/ 8;
const int _kPcmAudioFormat = 1;
const double _kDefaultFadeMs = 5.0;

/// Default leading digital silence (ms) added when encoding TTS utterances so
/// OS audio endpoints open cleanly without clipping initial consonants.
const int kDefaultTtsLeadingSilenceMs = 80;

/// Default trailing digital silence (ms) added when encoding TTS utterances so
/// OS audio endpoints close cleanly without end-of-buffer clicks.
const int kDefaultTtsTrailingSilenceMs = 100;

/// Default smooth fade-in duration (ms) applied to cleaned TTS utterances.
const double kDefaultTtsFadeInMs = 15.0;

/// Default smooth fade-out duration (ms) applied to cleaned TTS utterances.
const double kDefaultTtsFadeOutMs = 20.0;

/// Trims low-energy leading/trailing vocoder tails and isolated short edge pops
/// from raw TTS [samples] while preserving soft initial/final consonants via
/// generous safety margins.
///
/// Specifically:
/// 1. Computes 10 ms frame RMS energy across the utterance.
/// 2. Discards tiny isolated edge bursts (<= 50 ms) that sit at the very start
///    or end separated from the main speech by >= 40 ms of near-silence.
/// 3. Trims pure leading/trailing near-silence while retaining 20 ms leading
///    and 35 ms trailing margins around active speech.
Float32List cleanTtsAudioBoundaries(Float32List samples, int sampleRate) {
  if (sampleRate <= 0) {
    throw ArgumentError.value(
      sampleRate,
      'sampleRate',
      'Sample rate must be positive.',
    );
  }
  if (samples.isEmpty) {
    return Float32List(0);
  }

  final frameSize = math.max(1, (sampleRate * 0.010).round()); // 10 ms frames
  final numFrames = (samples.length / frameSize).ceil();
  if (numFrames < 6) {
    return Float32List.fromList(samples);
  }

  final frameRms = Float64List(numFrames);
  var peakRms = 0.0;
  for (var f = 0; f < numFrames; f++) {
    final start = f * frameSize;
    final end = math.min(start + frameSize, samples.length);
    var sumSq = 0.0;
    for (var i = start; i < end; i++) {
      final v = samples[i];
      if (!v.isNaN && v.isFinite) {
        final clamped = v.clamp(-1.0, 1.0);
        sumSq += clamped * clamped;
      }
    }
    final rms = math.sqrt(sumSq / math.max(1, end - start));
    frameRms[f] = rms;
    if (rms > peakRms) {
      peakRms = rms;
    }
  }

  if (peakRms < 1e-4) {
    return Float32List.fromList(samples);
  }

  // Adaptive energy threshold for active speech vs. near-silence.
  final silenceFloor = math.max(0.0025, peakRms * 0.015);
  final active = List<bool>.generate(
    numFrames,
    (i) => frameRms[i] >= silenceFloor,
    growable: false,
  );

  // Collect contiguous active islands [(startFrame, endFrameInclusive)].
  final islands = <(int, int)>[];
  var cursor = 0;
  while (cursor < numFrames) {
    if (!active[cursor]) {
      cursor++;
      continue;
    }
    final start = cursor;
    while (cursor + 1 < numFrames && active[cursor + 1]) {
      cursor++;
    }
    islands.add((start, cursor));
    cursor++;
  }

  if (islands.isEmpty) {
    return Float32List.fromList(samples);
  }

  // Drop isolated tiny edge blips (<= 5 frames = 50 ms) separated from the next
  // speech island by >= 4 frames (40 ms) of near-silence.
  const maxBlipFrames = 5;
  const minSeparationFrames = 4;

  var firstIslandIdx = 0;
  while (firstIslandIdx + 1 < islands.length) {
    final (s, e) = islands[firstIslandIdx];
    final (nextS, _) = islands[firstIslandIdx + 1];
    final duration = e - s + 1;
    final gap = nextS - e - 1;
    if (duration <= maxBlipFrames && gap >= minSeparationFrames) {
      firstIslandIdx++;
    } else {
      break;
    }
  }

  var lastIslandIdx = islands.length - 1;
  while (lastIslandIdx > firstIslandIdx) {
    final (s, e) = islands[lastIslandIdx];
    final (_, prevE) = islands[lastIslandIdx - 1];
    final duration = e - s + 1;
    final gap = s - prevE - 1;
    if (duration <= maxBlipFrames && gap >= minSeparationFrames) {
      lastIslandIdx--;
    } else {
      break;
    }
  }

  final firstActiveFrame = islands[firstIslandIdx].$1;
  final lastActiveFrame = islands[lastIslandIdx].$2;

  // Preserve generous margins (20 ms before, 35 ms after) so soft consonants
  // like /h/, /f/, /s/, /θ/ are never clipped.
  final leadingMarginSamples = (sampleRate * 0.020).round();
  final trailingMarginSamples = (sampleRate * 0.035).round();

  final trimStart = math.max(
    0,
    firstActiveFrame * frameSize - leadingMarginSamples,
  );
  final trimEnd = math.min(
    samples.length,
    (lastActiveFrame + 1) * frameSize + trailingMarginSamples,
  );

  if (trimEnd <= trimStart) {
    return Float32List.fromList(samples);
  }

  return Float32List.sublistView(samples, trimStart, trimEnd);
}

/// Encodes normalized mono floating-point audio [samples] in `[-1.0, 1.0]` at
/// [sampleRate] Hz into a canonical 16-bit signed little-endian PCM WAV byte
/// buffer (`RIFF` / `WAVE` / `fmt ` / `data`).
///
/// Out-of-range samples are clamped to `[-1.0, 1.0]` and `NaN` values are
/// treated as `0.0`. A fade-in ([fadeInMs]) and fade-out ([fadeOutMs]) is
/// applied to the active samples (linear when using the legacy 5 ms default,
/// smooth raised-cosine when custom fade durations are specified), and optional
/// pure digital silence ([leadingSilenceMs], [trailingSilenceMs]) is prepended
/// and appended to prevent OS playback buffer clipping or end clicks.
Uint8List encodeFloat32SamplesToWav(
  Float32List samples,
  int sampleRate, {
  int leadingSilenceMs = 0,
  int trailingSilenceMs = 0,
  double fadeInMs = _kDefaultFadeMs,
  double fadeOutMs = _kDefaultFadeMs,
}) {
  if (sampleRate <= 0) {
    throw ArgumentError.value(
      sampleRate,
      'sampleRate',
      'Sample rate must be positive.',
    );
  }
  if (leadingSilenceMs < 0) {
    throw ArgumentError.value(
      leadingSilenceMs,
      'leadingSilenceMs',
      'Leading silence must be non-negative.',
    );
  }
  if (trailingSilenceMs < 0) {
    throw ArgumentError.value(
      trailingSilenceMs,
      'trailingSilenceMs',
      'Trailing silence must be non-negative.',
    );
  }

  final sampleCount = samples.length;
  final leadingPadSamples = sampleCount == 0
      ? 0
      : (sampleRate * (leadingSilenceMs / 1000.0)).round();
  final trailingPadSamples = sampleCount == 0
      ? 0
      : (sampleRate * (trailingSilenceMs / 1000.0)).round();
  final totalSamples = leadingPadSamples + sampleCount + trailingPadSamples;
  final dataByteLength = totalSamples * _kBytesPerSample;
  final totalByteLength = _kWavHeaderBytes + dataByteLength;

  final bytes = Uint8List(totalByteLength);
  final view = ByteData.sublistView(bytes);

  // RIFF chunk descriptor
  bytes[0] = 0x52; // 'R'
  bytes[1] = 0x49; // 'I'
  bytes[2] = 0x46; // 'F'
  bytes[3] = 0x46; // 'F'
  view.setUint32(4, 36 + dataByteLength, Endian.little);
  bytes[8] = 0x57; // 'W'
  bytes[9] = 0x41; // 'A'
  bytes[10] = 0x56; // 'V'
  bytes[11] = 0x45; // 'E'

  // fmt sub-chunk
  bytes[12] = 0x66; // 'f'
  bytes[13] = 0x6D; // 'm'
  bytes[14] = 0x74; // 't'
  bytes[15] = 0x20; // ' '
  view.setUint32(16, 16, Endian.little); // PCM sub-chunk size
  view.setUint16(20, _kPcmAudioFormat, Endian.little);
  view.setUint16(22, _kMonoChannels, Endian.little);
  view.setUint32(24, sampleRate, Endian.little);
  view.setUint32(
    28,
    sampleRate * _kMonoChannels * _kBytesPerSample,
    Endian.little,
  );
  view.setUint16(32, _kMonoChannels * _kBytesPerSample, Endian.little);
  view.setUint16(34, _kBitsPerSample, Endian.little);

  // data sub-chunk
  bytes[36] = 0x64; // 'd'
  bytes[37] = 0x61; // 'a'
  bytes[38] = 0x74; // 't'
  bytes[39] = 0x61; // 'a'
  view.setUint32(40, dataByteLength, Endian.little);

  if (sampleCount == 0) {
    return bytes;
  }

  final fadeInSamples = math.max(0, (sampleRate * (fadeInMs / 1000.0)).round());
  final fadeOutSamples = math.max(
    0,
    (sampleRate * (fadeOutMs / 1000.0)).round(),
  );
  final applyFadeIn =
      fadeInSamples > 0 && sampleCount >= fadeInSamples + fadeOutSamples;
  final applyFadeOut =
      fadeOutSamples > 0 && sampleCount >= fadeInSamples + fadeOutSamples;
  final useSmoothCosineFade =
      fadeInMs != _kDefaultFadeMs || fadeOutMs != _kDefaultFadeMs;

  // Leading and trailing padding bytes are already zero-initialized in Uint8List.
  for (var i = 0; i < sampleCount; i++) {
    var value = samples[i].toDouble();
    if (value.isNaN) {
      value = 0.0;
    } else if (value > 1.0) {
      value = 1.0;
    } else if (value < -1.0) {
      value = -1.0;
    }

    if (applyFadeIn && i < fadeInSamples) {
      final t = i / fadeInSamples;
      value *= useSmoothCosineFade ? 0.5 * (1.0 - math.cos(math.pi * t)) : t;
    }
    if (applyFadeOut) {
      final fromEnd = sampleCount - 1 - i;
      if (fromEnd < fadeOutSamples) {
        final t = fromEnd / fadeOutSamples;
        value *= useSmoothCosineFade ? 0.5 * (1.0 - math.cos(math.pi * t)) : t;
      }
    }

    final pcm16 = (value * 32767.0).round().clamp(-32768, 32767);
    final outIndex = leadingPadSamples + i;
    view.setInt16(
      _kWavHeaderBytes + (outIndex * _kBytesPerSample),
      pcm16,
      Endian.little,
    );
  }

  return bytes;
}
