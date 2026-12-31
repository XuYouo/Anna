import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:ui/theme/theme_context.dart';

/// Renders the official ACP Audio content block in the shared card route.
///
/// The source can be a URL or an inline base64 data URL. It deliberately does
/// not depend on a Harness name or on the workspace resource service, so the
/// same card works for every ACP adapter.
class AcpAudioCard extends StatefulWidget {
  const AcpAudioCard({super.key, required this.cardData});

  final Map<String, dynamic> cardData;

  @override
  State<AcpAudioCard> createState() => _AcpAudioCardState();
}

class _AcpAudioCardState extends State<AcpAudioCard> {
  AudioPlayer? _player;
  bool _loading = false;
  bool _failed = false;

  @override
  void didUpdateWidget(AcpAudioCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_player == null && !_failed) return;
    for (final field in const [
      'audioUrl',
      'url',
      'uri',
      'audioDataUrl',
      'data',
      'mimeType',
    ]) {
      if (oldWidget.cardData[field] != widget.cardData[field]) {
        _releasePlayer();
        _failed = false;
        return;
      }
    }
  }

  void _releasePlayer() {
    final player = _player;
    _player = null;
    _loading = false;
    if (player != null) unawaited(player.dispose());
  }

  Object? _resolveSource(Map<String, dynamic> data) {
    final rawUrl = (data['audioUrl'] ?? data['url'] ?? data['uri'])
        ?.toString()
        .trim();
    if (rawUrl != null &&
        (rawUrl.startsWith('http://') || rawUrl.startsWith('https://'))) {
      return Uri.parse(rawUrl);
    }
    final rawData = (data['audioDataUrl'] ?? data['data'])?.toString().trim();
    if (rawData == null || rawData.isEmpty) return null;
    final comma = rawData.indexOf(',');
    final mimeType = (data['mimeType'] ?? 'audio/mpeg').toString();
    final start = rawData.startsWith('data:') && comma >= 0 ? comma + 1 : 0;
    final bytes = base64.decoder.convert(rawData, start);
    return _AcpMemoryAudioSource(bytes, mimeType);
  }

  @override
  void dispose() {
    _releasePlayer();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_loading) return;
    var player = _player;
    try {
      if (player == null) {
        // Scrolling past a card must not allocate a native player, download
        // a URL or decode an inline recording.
        final source = _resolveSource(widget.cardData);
        if (source == null) throw const FormatException('Missing audio');
        player = AudioPlayer();
        _player = player;
        setState(() {
          _loading = true;
          _failed = false;
        });
        if (source is Uri) {
          await player.setUrl(source.toString());
        } else {
          await player.setAudioSource(source as AudioSource);
        }
        if (!mounted || !identical(player, _player)) return;
        setState(() => _loading = false);
      }
      if (player.processingState == ProcessingState.completed) {
        await player.seek(Duration.zero);
        if (!mounted || !identical(player, _player)) return;
      } else if (player.playing) {
        await player.pause();
        return;
      }
      await player.play();
    } catch (_) {
      if (!mounted || !identical(_player, player)) return;
      _releasePlayer();
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final title = (widget.cardData['title'] ?? '音频').toString();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: context.isDarkTheme
            ? palette.surfaceSecondary
            : const Color(0xFFF8F9FB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: context.isDarkTheme
              ? palette.borderSubtle
              : const Color(0xFFE0E0E0),
        ),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '播放音频',
            onPressed: _loading ? null : _toggle,
            icon: StreamBuilder<PlayerState>(
              stream: _player?.playerStateStream,
              builder: (context, snapshot) => Icon(
                _player != null &&
                        snapshot.data?.playing == true &&
                        snapshot.data?.processingState !=
                            ProcessingState.completed
                    ? Icons.pause_circle_outline
                    : Icons.play_circle_outline,
              ),
            ),
          ),
          Expanded(
            child: Text(
              _failed ? '$title（无法播放）' : title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: palette.textPrimary),
            ),
          ),
          if (_loading)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
        ],
      ),
    );
  }
}

class _AcpMemoryAudioSource extends StreamAudioSource {
  _AcpMemoryAudioSource(this._bytes, this._contentType);

  final Uint8List _bytes;
  final String _contentType;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final from = start ?? 0;
    final to = end ?? _bytes.length;
    return StreamAudioResponse(
      sourceLength: _bytes.length,
      contentLength: to - from,
      offset: from,
      stream: Stream.value(Uint8List.sublistView(_bytes, from, to)),
      contentType: _contentType,
    );
  }
}
