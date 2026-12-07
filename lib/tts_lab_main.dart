import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';

import 'services/kitten_model_manager.dart';
import 'tts_lab/tts_lab_controller.dart';
import 'utils/platform_shortcuts.dart';

void main() {
  if (!kDebugMode) {
    throw UnsupportedError(
      'PhyloSurf TTS Validation Lab is only available in local debug builds.',
    );
  }
  runApp(const TtsValidationLabApp());
}

/// Standalone desktop validation app for comparing KittenTTS model variants,
/// inspecting phonemizer IPA output, and A/B testing against OS TTS.
class TtsValidationLabApp extends StatelessWidget {
  const TtsValidationLabApp({super.key, this.controller});

  final TtsLabController? controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PhyloSurf TTS Validation Lab',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F766E),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2DD4BF),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      themeMode: ThemeMode.system,
      home: TtsValidationLabPage(controller: controller),
    );
  }
}

class TtsValidationLabPage extends StatefulWidget {
  const TtsValidationLabPage({super.key, this.controller});

  final TtsLabController? controller;

  @override
  State<TtsValidationLabPage> createState() => _TtsValidationLabPageState();
}

class _TtsValidationLabPageState extends State<TtsValidationLabPage> {
  late TtsLabController _controller;
  late bool _ownsController;
  late final TextEditingController _inputController;
  late final TextEditingController _customIpaController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? TtsLabController();
    _inputController = TextEditingController(text: _controller.inputText);
    _customIpaController = TextEditingController(text: _controller.customIpa);
    _controller.addListener(_onControllerChanged);
    unawaited(_controller.init());
  }

  @override
  void didUpdateWidget(covariant TtsValidationLabPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      _controller.removeListener(_onControllerChanged);
      if (_ownsController) {
        _controller.dispose();
      }
      _ownsController = widget.controller == null;
      _controller = widget.controller ?? TtsLabController();
      _controller.addListener(_onControllerChanged);
      _syncTextControllersFromController();
      unawaited(_controller.init());
    }
  }

  void _syncTextControllersFromController() {
    if (_inputController.text != _controller.inputText) {
      _inputController.value = TextEditingValue(
        text: _controller.inputText,
        selection: TextSelection.collapsed(
          offset: _controller.inputText.length,
        ),
      );
    }
    if (_customIpaController.text != _controller.customIpa) {
      _customIpaController.value = TextEditingValue(
        text: _controller.customIpa,
        selection: TextSelection.collapsed(
          offset: _controller.customIpa.length,
        ),
      );
    }
  }

  void _onControllerChanged() {
    _syncTextControllersFromController();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    if (_ownsController) {
      _controller.dispose();
    }
    _inputController.dispose();
    _customIpaController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.graphic_eq_rounded, color: colorScheme.primary),
            const SizedBox(width: 10),
            const Flexible(
              child: Text(
                'PhyloSurf TTS Validation Lab',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          if (_controller.isAnyPlaying)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton.tonalIcon(
                onPressed: _controller.stop,
                icon: const Icon(Icons.stop_rounded, size: 18),
                label: const Text('Stop'),
              ),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildInputCard(theme),
                const SizedBox(height: 16),
                _buildPipelineCard(theme),
                const SizedBox(height: 20),
                _buildModelsSection(theme),
                const SizedBox(height: 20),
                _buildOsBaselineCard(theme),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInputCard(ThemeData theme) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Input Text & Presets', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('tts_lab_input_field'),
              controller: _inputController,
              onChanged: _controller.setInputText,
              decoration: InputDecoration(
                labelText: 'Scientific name or test phrase',
                hintText: 'Paste or type any taxon name...',
                border: const OutlineInputBorder(),
                suffixIcon: _controller.inputText.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear input',
                        onPressed: () => _controller.setInputText(''),
                        icon: const Icon(Icons.clear),
                      )
                    : null,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in kTtsLabPresets)
                  ActionChip(
                    label: Text(preset),
                    onPressed: () => _controller.setInputText(preset),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPipelineCard(ThemeData theme) {
    final colorScheme = theme.colorScheme;
    final autoIpa = _controller.autoIpa;
    final fallbackText = _controller.fallbackText;
    final tokenCount = _controller.effectiveCodepoints.length;
    final invalidChars = _controller.invalidCustomIpaChars;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Pipeline Output & Synthesis Controls',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const SizedBox(width: 8),
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text('$tokenCount / $kKittenMaxTokenCount tokens'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'Auto-generated KittenTTS IPA',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.45,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                autoIpa.isEmpty ? '(empty)' : autoIpa,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontFamily: monospaceFontFamily,
                  fontFamilyFallback: kMonospaceFontFamilyFallback,
                  color: autoIpa.isEmpty
                      ? colorScheme.onSurfaceVariant
                      : colorScheme.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'OS Fallback Respelling',
              style: theme.textTheme.labelMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            SelectableText(
              fallbackText.isEmpty ? '(empty)' : fallbackText,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: fallbackText.isEmpty
                    ? colorScheme.onSurfaceVariant
                    : colorScheme.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const ValueKey('tts_lab_boundary_cleanup_switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Boundary artifact cleanup'),
              subtitle: const Text(
                'Appends trailing "." for clean stop, trims edge pops, '
                'applies 15/20 ms cosine fade, and pads 80/100 ms silence',
              ),
              value: _controller.boundaryCleanupEnabled,
              onChanged: _controller.setBoundaryCleanupEnabled,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Override IPA manually'),
              subtitle: const Text(
                'Send a custom IPA string directly to KittenTTS',
              ),
              value: _controller.useCustomIpa,
              onChanged: _controller.setUseCustomIpa,
            ),
            if (_controller.useCustomIpa) ...[
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('tts_lab_custom_ipa_field'),
                      controller: _customIpaController,
                      onChanged: _controller.setCustomIpa,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontFamily: monospaceFontFamily,
                        fontFamilyFallback: kMonospaceFontFamilyFallback,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Custom KittenTTS IPA',
                        hintText: 'Enter valid IPA symbols...',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: _controller.syncCustomIpaFromAuto,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Reset from Auto'),
                  ),
                ],
              ),
              if (invalidChars.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: colorScheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Unsupported KittenTTS characters (skipped): '
                          '${invalidChars.map((c) => '"$c"').join(', ')}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Divider(height: 1),
            ),
            Wrap(
              spacing: 24,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 260,
                  child: InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Speaker',
                      border: OutlineInputBorder(),
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                    ),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<int>(
                        key: const ValueKey('tts_lab_speaker_dropdown'),
                        isExpanded: true,
                        value: _controller.speakerId,
                        items: [
                          for (var i = 0; i < kKittenSpeakerLabels.length; i++)
                            DropdownMenuItem<int>(
                              value: i,
                              child: Text(
                                kKittenSpeakerLabels[i],
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (value) {
                          if (value != null) {
                            _controller.setSpeakerId(value);
                          }
                        },
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 320,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Speed: ${_controller.speed.toStringAsFixed(2)}x',
                        style: theme.textTheme.labelLarge,
                      ),
                      Slider(
                        key: const ValueKey('tts_lab_speed_slider'),
                        value: _controller.speed.clamp(0.60, 1.30).toDouble(),
                        min: 0.60,
                        max: 1.30,
                        divisions: 14,
                        label: '${_controller.speed.toStringAsFixed(2)}x',
                        onChanged: _controller.setSpeed,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModelsSection(ThemeData theme) {
    final models = _controller.models;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'KittenTTS Models (Compare Sizes)',
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          'Download and play different KittenTTS model sizes side by side '
          'using the same IPA input, speaker, and speed.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final useTwoColumns = constraints.maxWidth >= 760;
            if (!useTwoColumns) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < models.length; i++) ...[
                    _ModelComparisonCard(
                      spec: models[i],
                      state: _controller.stateFor(models[i].id),
                      isActiveModel: _controller.activeModelId == models[i].id,
                      onPlay: () => _controller.synthesizeAndPlay(models[i]),
                      onStop: _controller.stop,
                      onDownload: () => _controller.downloadModel(models[i]),
                      onDelete: () => _controller.deleteModel(models[i]),
                    ),
                    if (i + 1 < models.length) const SizedBox(height: 12),
                  ],
                ],
              );
            }

            final rows = <Widget>[];
            for (var i = 0; i < models.length; i += 2) {
              final left = models[i];
              final right = i + 1 < models.length ? models[i + 1] : null;
              rows.add(
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _ModelComparisonCard(
                        spec: left,
                        state: _controller.stateFor(left.id),
                        isActiveModel: _controller.activeModelId == left.id,
                        onPlay: () => _controller.synthesizeAndPlay(left),
                        onStop: _controller.stop,
                        onDownload: () => _controller.downloadModel(left),
                        onDelete: () => _controller.deleteModel(left),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: right != null
                          ? _ModelComparisonCard(
                              spec: right,
                              state: _controller.stateFor(right.id),
                              isActiveModel:
                                  _controller.activeModelId == right.id,
                              onPlay: () =>
                                  _controller.synthesizeAndPlay(right),
                              onStop: _controller.stop,
                              onDownload: () =>
                                  _controller.downloadModel(right),
                              onDelete: () => _controller.deleteModel(right),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              );
              if (i + 2 < models.length) {
                rows.add(const SizedBox(height: 12));
              }
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: rows,
            );
          },
        ),
      ],
    );
  }

  Widget _buildOsBaselineCard(ThemeData theme) {
    final colorScheme = theme.colorScheme;
    final fallbackText = _controller.fallbackText;
    final isSpeaking = _controller.isOsSpeaking;
    final osError = _controller.osLastError;

    return Card(
      key: const ValueKey('tts_lab_os_baseline_card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'OS Native Baseline (flutter_tts)',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.tonalIcon(
                  onPressed: isSpeaking
                      ? _controller.stop
                      : (fallbackText.isEmpty
                            ? null
                            : _controller.speakWithOsFallback),
                  icon: Icon(
                    isSpeaking
                        ? Icons.stop_rounded
                        : Icons.record_voice_over_rounded,
                    size: 18,
                  ),
                  label: Text(isSpeaking ? 'Stop' : 'Play OS Voice'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Respelling sent to OS voice: '
              '${fallbackText.isEmpty ? '(empty)' : fallbackText}',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            if (osError != null) ...[
              const SizedBox(height: 8),
              Text(
                osError,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ModelComparisonCard extends StatelessWidget {
  const _ModelComparisonCard({
    required this.spec,
    required this.state,
    required this.isActiveModel,
    required this.onPlay,
    required this.onStop,
    required this.onDownload,
    required this.onDelete,
  });

  final KittenModelSpec spec;
  final ModelLabState state;
  final bool isActiveModel;
  final VoidCallback onPlay;
  final VoidCallback onStop;
  final VoidCallback onDownload;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isActive = isActiveModel || state.isPlaying || state.isSynthesizing;

    final (badgeLabel, badgeBg, badgeFg) = _statusBadge(colorScheme);

    return Card(
      key: ValueKey('model_card_${spec.id}'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        spec.displayName,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        spec.subtitle,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: badgeBg,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    badgeLabel,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: badgeFg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _MetaTag(label: spec.parametersLabel),
                _MetaTag(label: '~${spec.approxSizeMb.toStringAsFixed(1)} MB'),
                Text(
                  spec.id,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontFamily: monospaceFontFamily,
                    fontFamilyFallback: kMonospaceFontFamilyFallback,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (state.isDownloading || state.isSynthesizing) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: state.isDownloading ? state.downloadProgress : null,
              ),
              if (state.statusMessage != null) ...[
                const SizedBox(height: 4),
                Text(
                  state.statusMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: isActive
                      ? onStop
                      : (state.isDownloading ? null : onPlay),
                  icon: Icon(
                    isActive ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    size: 18,
                  ),
                  label: Text(isActive ? 'Stop' : 'Play'),
                ),
                if (!state.isDownloaded)
                  OutlinedButton.icon(
                    onPressed: state.isDownloading ? null : onDownload,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text(
                      state.isDownloading ? 'Downloading...' : 'Download',
                    ),
                  )
                else
                  IconButton(
                    tooltip: 'Delete cached model',
                    onPressed: state.isDownloading ? null : onDelete,
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
              ],
            ),
            if (state.lastLatencyMs != null) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  _TelemetryItem(
                    label: 'Latency',
                    value: '${state.lastLatencyMs} ms',
                  ),
                  if (state.lastDurationSeconds != null)
                    _TelemetryItem(
                      label: 'Duration',
                      value: '${state.lastDurationSeconds!.toStringAsFixed(2)} s',
                    ),
                  if (state.lastSampleRate != null)
                    _TelemetryItem(
                      label: 'Rate',
                      value: _formatSampleRate(state.lastSampleRate!),
                    ),
                  if (state.lastPeakAmplitude != null)
                    _TelemetryItem(
                      label: 'Peak',
                      value: state.lastPeakAmplitude!.toStringAsFixed(2),
                    ),
                ],
              ),
            ],
            if (state.lastError != null) ...[
              const SizedBox(height: 8),
              Text(
                state.lastError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  (String, Color, Color) _statusBadge(ColorScheme colorScheme) {
    if (state.isPlaying) {
      return ('Playing', colorScheme.primary, colorScheme.onPrimary);
    }
    if (state.isSynthesizing) {
      return (
        'Synthesizing...',
        colorScheme.tertiaryContainer,
        colorScheme.onTertiaryContainer,
      );
    }
    if (state.isDownloading) {
      return (
        'Downloading...',
        colorScheme.secondaryContainer,
        colorScheme.onSecondaryContainer,
      );
    }
    if (state.isDownloaded) {
      return (
        'Ready',
        colorScheme.primaryContainer,
        colorScheme.onPrimaryContainer,
      );
    }
    return (
      'Not downloaded',
      colorScheme.surfaceContainerHighest,
      colorScheme.onSurfaceVariant,
    );
  }

  static String _formatSampleRate(int sampleRate) {
    if (sampleRate % 1000 == 0) {
      return '${sampleRate ~/ 1000} kHz';
    }
    return '${(sampleRate / 1000).toStringAsFixed(1)} kHz';
  }
}

class _MetaTag extends StatelessWidget {
  const _MetaTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _TelemetryItem extends StatelessWidget {
  const _TelemetryItem({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label: ',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          TextSpan(
            text: value,
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}
