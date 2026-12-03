import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'media_tools.dart';
import 'models.dart';

enum VideoCodec { h264, hevc }

enum Quality { high, standard, small }

class ExportSettings {
  VideoCodec codec;
  Quality quality;
  bool hardware;

  /// Nur Einzelclips: ohne Neukodierung schneiden (sehr schnell, verlustfrei,
  /// aber nur an Keyframes genau und ohne Farbkorrektur).
  bool fastCopy;

  ExportSettings({
    this.codec = VideoCodec.h264,
    this.quality = Quality.high,
    this.hardware = true,
    this.fastCopy = false,
  });
}

class ExportJob {
  final String label;
  final String output;
  final List<String> args;
  final Duration duration;
  ExportJob(this.label, this.output, this.args, this.duration);
}

class ExportCancelled implements Exception {}

class ExportProcess {
  Process? _proc;
  bool cancelled = false;

  void cancel() {
    cancelled = true;
    _proc?.kill();
  }

  /// Führt FFmpeg aus und meldet den Fortschritt (0..1).
  Future<void> run(ExportJob job, void Function(double) onProgress) async {
    try {
      await _runOnce(job.args, job, onProgress);
    } on ExportCancelled {
      rethrow;
    } catch (e) {
      // Fallback ohne Hardware-Decoding, falls der Treiber Probleme macht.
      if (job.args.contains('-hwaccel') && !cancelled) {
        final args = <String>[];
        for (var i = 0; i < job.args.length; i++) {
          if (job.args[i] == '-hwaccel') {
            i++;
            continue;
          }
          args.add(job.args[i]);
        }
        await _runOnce(args, job, onProgress);
      } else {
        rethrow;
      }
    }
  }

  Future<void> _runOnce(
      List<String> args, ExportJob job, void Function(double) onProgress) async {
    if (cancelled) throw ExportCancelled();
    final proc = await Process.start(Tools.ffmpeg, args);
    _proc = proc;
    final errTail = <String>[];
    final totalUs = job.duration.inMicroseconds;

    final outSub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (line.startsWith('out_time_us=') || line.startsWith('out_time_ms=')) {
        final v = int.tryParse(line.split('=').last.trim());
        if (v != null && totalUs > 0) onProgress((v / totalUs).clamp(0.0, 1.0));
      } else if (line.startsWith('progress=end')) {
        onProgress(1.0);
      }
    });
    final errSub = proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      errTail.add(line);
      if (errTail.length > 25) errTail.removeAt(0);
    });

    final code = await proc.exitCode;
    await outSub.cancel();
    await errSub.cancel();
    _proc = null;
    if (cancelled) {
      try {
        File(job.output).deleteSync();
      } catch (_) {}
      throw ExportCancelled();
    }
    if (code != 0) {
      throw Exception('FFmpeg-Fehler (Code $code):\n${errTail.join('\n')}');
    }
  }
}

class Exporter {
  static String _sec(Duration d) => (d.inMicroseconds / 1e6).toStringAsFixed(6);

  static List<String> _common() =>
      ['-hide_banner', '-y', '-nostats', '-loglevel', 'error', '-progress', 'pipe:1'];

  static String _encoder(ExportSettings s) {
    if (s.codec == VideoCodec.hevc) {
      return s.hardware ? Tools.hevcEncoder : 'libx265';
    }
    return s.hardware ? Tools.h264Encoder : 'libx264';
  }

  static List<String> _videoEncArgs(ExportSettings s) {
    final enc = _encoder(s);
    final q = s.quality.index; // 0 hoch, 1 standard, 2 klein
    final hevc = s.codec == VideoCodec.hevc;
    final args = <String>['-c:v', enc];
    if (enc.endsWith('_nvenc')) {
      final cq = (hevc ? [21, 25, 29] : [19, 23, 27])[q];
      args.addAll(['-preset', 'p5', '-tune', 'hq', '-rc', 'vbr', '-cq', '$cq', '-b:v', '0']);
      args.addAll(['-pix_fmt', 'yuv420p']);
    } else if (enc.endsWith('_qsv')) {
      final gq = [20, 24, 28][q];
      args.addAll(['-preset', 'medium', '-global_quality', '$gq', '-pix_fmt', 'nv12']);
    } else if (enc.endsWith('_amf')) {
      final qp = (hevc ? [20, 24, 28] : [18, 22, 26])[q];
      args.addAll(['-quality', 'quality', '-rc', 'cqp', '-qp_i', '$qp', '-qp_p', '$qp']);
      args.addAll(['-pix_fmt', 'yuv420p']);
    } else if (enc == 'libx265') {
      final crf = [20, 23, 27][q];
      args.addAll(['-preset', 'fast', '-crf', '$crf', '-pix_fmt', 'yuv420p']);
    } else {
      final crf = [18, 21, 25][q];
      args.addAll(['-preset', 'medium', '-crf', '$crf', '-pix_fmt', 'yuv420p']);
    }
    if (hevc) args.addAll(['-tag:v', 'hvc1']);
    return args;
  }

  static const _audioEnc = ['-c:a', 'aac', '-b:a', '192k', '-ar', '48000'];

  static int _even(int v) => v.isEven ? v : v + 1;

  /// Ausgabeauflösung je nach Format (Quer: wie der erste Clip).
  static (int, int) outputSize(OutputFormat f, MediaInfo first) {
    if (!f.isPortrait) return (_even(first.width), _even(first.height));
    final shortSide = first.width < first.height ? first.width : first.height;
    return shortSide >= 1080 ? (1080, 1920) : (720, 1280);
  }

  /// Videofilterkette für einen Clip: Farbe + Formatanpassung auf w×h.
  /// [fit] = bei Querformat auf w×h skalieren (Timeline), sonst Originalgröße.
  static String _videoChain(String inLabel, String outLabel, Clip c, OutputFormat f, int w, int h,
      {required bool fit, required String tag}) {
    final color = c.color.toFfmpegFilter();
    final pre = color != null ? '$color,' : '';
    switch (f) {
      case OutputFormat.landscape:
        if (!fit) return '[$inLabel]${pre}setsar=1[$outLabel];';
        return '[$inLabel]${pre}scale=$w:$h:force_original_aspect_ratio=decrease,'
            'pad=$w:$h:(ow-iw)/2:(oh-ih)/2,setsar=1[$outLabel];';
      case OutputFormat.portraitCrop:
        final x = c.cropX.clamp(-1.0, 1.0).toStringAsFixed(3);
        return "[$inLabel]${pre}crop=w='min(iw,ih*9/16)':h='min(ih,iw*16/9)'"
            ":x='(iw-ow)/2*(1+($x))':y='(ih-oh)/2',"
            'scale=$w:$h,setsar=1[$outLabel];';
      case OutputFormat.portraitBlur:
        final bw = w ~/ 8, bh = h ~/ 8;
        return '[$inLabel]${pre}split=2[bga$tag][fga$tag];'
            '[bga$tag]scale=$bw:$bh:force_original_aspect_ratio=increase,crop=$bw:$bh,'
            'boxblur=6:2,scale=$w:$h,eq=brightness=-0.08[bgb$tag];'
            '[fga$tag]scale=$w:$h:force_original_aspect_ratio=decrease[fgb$tag];'
            '[bgb$tag][fgb$tag]overlay=(W-w)/2:(H-h)/2,setsar=1[$outLabel];';
    }
  }

  /// Einzelnen Clip exportieren.
  static ExportJob clipJob(Clip c, String output, ExportSettings s,
      {OutputFormat format = OutputFormat.landscape}) {
    final args = _common();
    if (s.fastCopy && !format.isPortrait) {
      args.addAll([
        '-ss', _sec(c.inPoint), '-i', c.path, '-t', _sec(c.length),
        '-map', '0:v:0', '-map', '0:a:0?',
        '-c', 'copy', '-avoid_negative_ts', 'make_zero',
        '-movflags', '+faststart',
        output,
      ]);
      return ExportJob(c.name, output, args, c.length);
    }
    args.addAll(['-hwaccel', 'auto', '-ss', _sec(c.inPoint), '-i', c.path, '-t', _sec(c.length)]);
    if (format.isPortrait) {
      final (w, h) = outputSize(format, c.info);
      final graph = '${_videoChain('0:v:0', 'vout', c, format, w, h, fit: true, tag: '0')}';
      args.addAll([
        '-filter_complex', graph.substring(0, graph.length - 1),
        '-map', '[vout]', '-map', '0:a:0?',
      ]);
    } else {
      args.addAll(['-map', '0:v:0', '-map', '0:a:0?']);
      final vf = c.color.toFfmpegFilter();
      if (vf != null) args.addAll(['-vf', vf]);
    }
    if ((c.volume - 1.0).abs() > 0.001) {
      args.addAll(['-af', 'volume=${c.volume.toStringAsFixed(3)}']);
    }
    args.addAll(_videoEncArgs(s));
    args.addAll(_audioEnc);
    args.addAll(['-movflags', '+faststart', output]);
    return ExportJob(c.name, output, args, c.length);
  }

  /// Gesamte Timeline (alle Clips hintereinander + Musik) exportieren.
  /// [only] = nur diese Clips (z. B. die Auswahl) zusammenfügen, dann ohne Musik.
  static ExportJob timelineJob(Project p, String output, ExportSettings s, {List<Clip>? only}) {
    final clips = only ?? p.clips;
    final first = clips.first.info;
    final (w, h) = outputSize(p.format, first);
    final fps = first.frameRate;
    final total = clips.fold(Duration.zero, (Duration a, c) => a + c.length);

    final args = _common();
    for (final c in clips) {
      args.addAll(['-hwaccel', 'auto', '-ss', _sec(c.inPoint), '-t', _sec(c.length), '-i', c.path]);
    }
    final m = only == null ? p.music : null;
    final useMusic = m != null && m.offset < total;
    if (useMusic) args.addAll(['-i', m.path]);

    final f = StringBuffer();
    final concatIn = StringBuffer();
    for (var i = 0; i < clips.length; i++) {
      final c = clips[i];
      final len = _sec(c.length);
      f.write(_videoChain('$i:v:0', 'f$i', c, p.format, w, h, fit: true, tag: '$i'));
      f.write('[f$i]fps=$fps,format=yuv420p,trim=duration=$len,setpts=PTS-STARTPTS[v$i];');
      if (c.info.hasAudio) {
        f.write('[$i:a:0]aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,'
            'volume=${c.volume.toStringAsFixed(3)},apad,atrim=duration=$len,asetpts=PTS-STARTPTS[a$i];');
      } else {
        f.write('anullsrc=r=48000:cl=stereo,atrim=duration=$len[a$i];');
      }
      concatIn.write('[v$i][a$i]');
    }
    f.write('${concatIn}concat=n=${clips.length}:v=1:a=1[vout][acat];');

    if (useMusic) {
      final mi = clips.length;
      var playLen = total - m.offset;
      if (m.length < playLen) playLen = m.length;
      final delayMs = m.offset.inMilliseconds;
      f.write('[$mi:a:0]atrim=start=${_sec(m.songStart)}:duration=${_sec(playLen)},asetpts=PTS-STARTPTS,'
          'aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo,'
          'volume=${m.volume.toStringAsFixed(3)}');
      if (m.fadeOut && playLen > const Duration(seconds: 4)) {
        final st = playLen - const Duration(seconds: 3);
        f.write(',afade=t=out:st=${_sec(st)}:d=3');
      }
      if (delayMs > 0) f.write(',adelay=$delayMs:all=1');
      f.write('[mus];');
      f.write('[acat][mus]amix=inputs=2:duration=first:dropout_transition=0:normalize=0[aout]');
    } else {
      f.write('[acat]anull[aout]');
    }

    args.addAll(['-filter_complex', f.toString(), '-map', '[vout]', '-map', '[aout]']);
    args.addAll(_videoEncArgs(s));
    args.addAll(_audioEnc);
    args.addAll(['-t', _sec(total), '-movflags', '+faststart', output]);
    return ExportJob(only == null ? 'Film' : 'Auswahl', output, args, total);
  }
}
