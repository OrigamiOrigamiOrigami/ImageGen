import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/app_models.dart';
import 'config_service.dart';

enum ModelType { gptImage, nanoBanana, openai, gemini }

const _gptImagePrefix = 'gpt-image';
const _nanoBananaPrefix = 'nano-banana';

ModelType detectModelType(String model) {
  if (model.startsWith(_gptImagePrefix)) return ModelType.gptImage;
  if (model.startsWith(_nanoBananaPrefix)) return ModelType.nanoBanana;
  return ModelType.openai;
}

bool isNanoBanana2Family(String model) {
  if (model == 'nano-banana-2-lite') return false;
  return model == 'nano-banana-2' ||
      model == 'nano-banana-2.1' ||
      model == 'nano-banana-3' ||
      model.startsWith('nano-banana-2-') ||
      model.startsWith('nano-banana-3-');
}

/// vip / flare / sunburst：aspectRatio 传像素值（按 1K/2K/4K 档）
bool gptUsesPixelSize(String model) {
  return model == 'gpt-image-2-vip' ||
      model == 'gpt-image-2.5-sunburst' ||
      model == 'gpt-image-2.5-flare' ||
      model == 'gpt-image-2.6-sunburst' ||
      model == 'gpt-image-2.6-flare';
}

bool gptSupportsTransparentBackground(String model) {
  return model == 'gpt-image-2-vip' ||
      model == 'gpt-image-2.5-sunburst' ||
      model == 'gpt-image-2.5-flare' ||
      model == 'gpt-image-2.6' ||
      model == 'gpt-image-2.6-sunburst' ||
      model == 'gpt-image-2.6-flare';
}

/// 按模型返回可选 quality；空列表表示不展示（也不强制传）。
List<String> gptQualityOptions(String model) {
  return switch (model) {
    // 文档：2.5-sunburst 不支持 auto
    'gpt-image-2.5-sunburst' => const [
        'low',
        'medium',
        'high',
        'xhigh',
        'max',
      ],
    // 文档：2.5-flare / 2.6 flare&sunburst 仅 low/medium/high
    'gpt-image-2.5-flare' ||
    'gpt-image-2.6-flare' ||
    'gpt-image-2.6-sunburst' =>
      const ['low', 'medium', 'high'],
    'gpt-image-2-vip' => const ['medium'],
    'gpt-image-2' || 'gpt-image-2.5' || 'gpt-image-2.6' => const ['auto'],
    _ => const <String>[],
  };
}

String gptDefaultQuality(String model) {
  final opts = gptQualityOptions(model);
  if (opts.isEmpty) return 'auto';
  // vip / flare / sunburst：默认 medium（文档 vip 仅支持 medium）
  if (opts.contains('medium')) return 'medium';
  return opts.first;
}

/// 官方文档 1K/2K/4K 像素对照（gpt-image-2-vip / 2.5-flare / 2.5-sunburst）
/// https://qmy27nhsd9.apifox.cn/452409160e0
const _gptPixels1K = {
  'auto': '1024x1024',
  '1:1': '1024x1024',
  '16:9': '1280x720',
  '9:16': '720x1280',
  '4:3': '1152x864',
  '3:4': '864x1152',
  '3:2': '1536x1024',
  '2:3': '1024x1536',
  '5:4': '1120x896',
  '4:5': '896x1120',
  '21:9': '1456x624',
  '9:21': '624x1456',
  '2:1': '1536x768',
  '1:2': '768x1536',
  // 文档未给 1K，回退到 2K 档
  '1:3': '688x2048',
  '3:1': '2048x688',
};

const _gptPixels2K = {
  'auto': '2048x2048',
  '1:1': '2048x2048',
  '16:9': '2048x1152',
  '9:16': '1152x2048',
  '4:3': '2304x1728',
  '3:4': '1728x2304',
  '3:2': '2048x1360',
  '2:3': '1360x2048',
  '5:4': '2240x1792',
  '4:5': '1792x2240',
  '21:9': '2912x1248',
  '9:21': '1248x2912',
  '2:1': '3072x1536',
  '1:2': '1536x3072',
  '1:3': '688x2048',
  '3:1': '2048x688',
};

const _gptPixels4K = {
  'auto': '2880x2880',
  '1:1': '2880x2880',
  '16:9': '3840x2160',
  '9:16': '2160x3840',
  '4:3': '3264x2448',
  '3:4': '2448x3264',
  '3:2': '3504x2336',
  '2:3': '2336x3504',
  '5:4': '3200x2560',
  '4:5': '2560x3200',
  '21:9': '3840x1648',
  '9:21': '1648x3840',
  '2:1': '3840x1920',
  '1:2': '1920x3840',
  '1:3': '1280x3840',
  '3:1': '3840x1280',
};

class ApiService {
  ApiService._();
  static final ApiService instance = ApiService._();

  Future<List<GenerateResult>> generateImages(
    Profile profile,
    GenerateParams params, {
    void Function(int progress)? onProgress,
  }) async {
    if (profile.apiKey.trim().isEmpty) {
      throw Exception('请先在设置中填写 API Key');
    }
    switch (profile.apiFormat) {
      case ApiFormat.grsai:
        return _generateGrsai(profile, params, onProgress);
      case ApiFormat.gemini:
        return _generateGemini(profile, params);
      case ApiFormat.openai:
        return _generateOpenAI(profile, params);
    }
  }

  Future<String> _urlToBase64(String url) async {
    try {
      final res = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 90));
      if (res.statusCode != 200) {
        throw Exception('下载图片失败: ${res.statusCode}');
      }
      return base64Encode(res.bodyBytes);
    } on SocketException catch (e) {
      throw Exception('下载生成图片失败，请检查网络: ${e.message}');
    }
  }

  Map<String, dynamic>? _parseStreamLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;
    var json = trimmed;
    if (json.startsWith('data:')) {
      json = json.substring(5).trim();
    }
    if (json == '[DONE]' || json.isEmpty) return null;
    try {
      return jsonDecode(json) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  void _throwGrsaiStatus(Map<String, dynamic> data) {
    final status = data['status'] as String?;
    if (status == 'violation') {
      throw Exception('内容违规，请修改 Prompt 或参考图');
    }
    if (status == 'failed') {
      final raw = data['error'] as String? ?? '生成失败';
      throw Exception(_humanizeApiError(raw));
    }
  }

  Future<List<GenerateResult>> _resultsFromPayload(
    Map<String, dynamic> data,
  ) async {
    final results = data['results'] as List<dynamic>?;
    if (results == null || results.isEmpty) {
      throw Exception('未返回图片结果');
    }
    return Future.wait(results.map((r) async {
      final m = r as Map<String, dynamic>;
      final url = m['url'] as String?;
      if (url == null || url.isEmpty) {
        throw Exception('结果缺少图片 URL');
      }
      return GenerateResult(
        base64: await _urlToBase64(url),
        width: (m['width'] as num?)?.toInt() ?? 1024,
        height: (m['height'] as num?)?.toInt() ?? 1024,
      );
    }));
  }

  String _resolveGptAspectRatio(GenerateParams params) {
    final ratio = params.size ?? '1:1';
    if (gptUsesPixelSize(params.model)) {
      final tier = params.imageSize ?? '1K';
      final table = switch (tier) {
        '2K' => _gptPixels2K,
        '4K' => _gptPixels4K,
        _ => _gptPixels1K,
      };
      return table[ratio] ?? table['1:1']!;
    }
    if (ratio == 'auto') return '1:1';
    return ratio;
  }

  Map<String, dynamic> _buildGrsaiBody(
    GenerateParams params, {
    required String replyType,
  }) {
    final type = detectModelType(params.model);
    final images = params.urls ?? <String>[];
    final body = <String, dynamic>{
      'model': params.model,
      'prompt': params.prompt,
      'images': images,
      'replyType': replyType,
    };
    if (type == ModelType.nanoBanana) {
      body['aspectRatio'] = params.size ?? 'auto';
      if (params.imageSize != null && params.imageSize!.isNotEmpty) {
        body['imageSize'] = params.imageSize;
      }
    } else if (type == ModelType.gptImage) {
      body['aspectRatio'] = _resolveGptAspectRatio(params);
      final allowed = gptQualityOptions(params.model);
      var quality = params.quality?.trim();
      if (quality == null ||
          quality.isEmpty ||
          (allowed.isNotEmpty && !allowed.contains(quality))) {
        quality = allowed.isEmpty ? null : gptDefaultQuality(params.model);
      }
      if (quality != null && quality.isNotEmpty) {
        body['quality'] = quality;
      }
      final bg = params.background?.trim();
      if (bg != null && bg.isNotEmpty) {
        body['background'] = bg;
      }
    }
    return body;
  }

  /// 日志用：截断过长 prompt / base64，避免把整张参考图写进 app.log
  Map<String, dynamic> _bodyForLog(Map<String, dynamic> body) {
    final copy = Map<String, dynamic>.from(body);
    final prompt = copy['prompt'];
    if (prompt is String && prompt.length > 200) {
      copy['prompt'] = '${prompt.substring(0, 200)}…(${prompt.length}字)';
    }
    final images = copy['images'];
    if (images is List) {
      copy['images'] = images.map((e) {
        if (e is! String) return e;
        if (e.startsWith('data:')) {
          return 'data:…(${e.length} chars)';
        }
        if (e.length > 120) return '${e.substring(0, 120)}…';
        return e;
      }).toList();
    }
    return copy;
  }

  void _logRequest(String path, Map<String, dynamic> body) {
    ConfigService.instance.log(
      'INFO',
      'API POST $path body=${jsonEncode(_bodyForLog(body))}',
    );
  }

  void _logError(String context, Object error) {
    ConfigService.instance.log('ERROR', '$context: $error');
  }

  Never _throwHttp(int statusCode, String text) {
    final friendly = _friendlyHttpError(statusCode, text);
    _logError('HTTP $statusCode', text.length > 800 ? '${text.substring(0, 800)}…' : text);
    throw Exception(friendly);
  }

  /// 从 HTTP 正文里抽出可读错误（优先 JSON 的 error / message）。
  String _friendlyHttpError(int statusCode, String text) {
    final trimmed = text.trim();
    if (trimmed.isNotEmpty) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          final err = decoded['error'] ?? decoded['message'] ?? decoded['msg'];
          if (err is String && err.trim().isNotEmpty) {
            return _humanizeApiError(err.trim());
          }
          final status = decoded['status'];
          if (status == 'violation') {
            return '内容违规，请修改 Prompt 或参考图';
          }
        }
      } catch (_) {}
    }
    if (statusCode == 401 || statusCode == 403) {
      return '认证失败，请检查 API Key';
    }
    if (statusCode == 429) {
      return '请求过于频繁，请稍后再试';
    }
    if (statusCode >= 500) {
      return '服务端异常 ($statusCode)，请稍后再试';
    }
    if (trimmed.isEmpty) return '请求失败 ($statusCode)';
    final short = trimmed.length > 80 ? '${trimmed.substring(0, 80)}…' : trimmed;
    return '请求失败 ($statusCode)：$short';
  }

  String _humanizeApiError(String error) {
    final lower = error.toLowerCase();
    if (error.contains('模型正在修复') || lower.contains('under repair')) {
      return '模型正在修复，请稍后再试或换其他模型';
    }
    if (error.contains('违规') || lower.contains('violation')) {
      return '内容违规，请修改 Prompt 或参考图';
    }
    if (error.contains('余额') || error.contains('积分不足')) {
      return error;
    }
    return error;
  }

  Map<String, String> _authHeaders(Profile profile) => {
        'Authorization': 'Bearer ${profile.apiKey.trim()}',
        'Content-Type': 'application/json',
      };

  String _base(Profile profile) {
    final url = profile.baseUrl.trim().replaceAll(RegExp(r'/$'), '');
    if (url.isEmpty) {
      throw Exception('请填写 Base URL');
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      throw Exception('Base URL 必须以 http:// 或 https:// 开头');
    }
    return url;
  }

  Future<List<GenerateResult>> _generateGrsai(
    Profile profile,
    GenerateParams params,
    void Function(int progress)? onProgress,
  ) async {
    try {
      return await _generateGrsaiStream(profile, params, onProgress);
    } on Exception catch (e) {
      final msg = e.toString();
      if (msg.contains('流结束但未收到结果') ||
          msg.contains('请求失败') && msg.contains('stream')) {
        return _generateGrsaiAsync(profile, params, onProgress);
      }
      rethrow;
    }
  }

  Future<List<GenerateResult>> _generateGrsaiStream(
    Profile profile,
    GenerateParams params,
    void Function(int progress)? onProgress,
  ) async {
    final client = http.Client();
    try {
      final path = '${_base(profile)}/v1/api/generate';
      final body = _buildGrsaiBody(params, replyType: 'stream');
      _logRequest(path, body);
      final request = http.Request(
        'POST',
        Uri.parse(path),
      )
        ..headers.addAll({
          ..._authHeaders(profile),
          'Accept': 'text/event-stream, application/json',
        })
        ..body = jsonEncode(body);

      final response = await client
          .send(request)
          .timeout(const Duration(minutes: 5));
      if (response.statusCode != 200) {
        final text = await response.stream.bytesToString();
        _throwHttp(response.statusCode, text);
      }

      final ct = response.headers['content-type'] ?? '';
      if (ct.contains('application/json') &&
          !ct.contains('event-stream') &&
          !ct.contains('stream')) {
        final text = await response.stream.bytesToString();
        final data = jsonDecode(text) as Map<String, dynamic>;
        _throwGrsaiStatus(data);
        if (data['progress'] is num && onProgress != null) {
          onProgress((data['progress'] as num).toInt());
        }
        if (data['status'] == 'succeeded') {
          return _resultsFromPayload(data);
        }
        throw Exception(data['error'] as String? ?? '生成未完成');
      }

      var buffer = '';
      await for (final chunk in response.stream.transform(utf8.decoder)) {
        buffer += chunk;
        final lines = buffer.split('\n');
        buffer = lines.removeLast();

        for (final line in lines) {
          final data = _parseStreamLine(line);
          if (data == null) continue;

          if (data['progress'] is num && onProgress != null) {
            onProgress((data['progress'] as num).toInt());
          }

          _throwGrsaiStatus(data);

          if (data['status'] == 'succeeded') {
            return _resultsFromPayload(data);
          }
        }
      }
      throw Exception('流结束但未收到结果');
    } on SocketException catch (e) {
      _logError('连接失败', e.message);
      throw Exception('无法连接服务器，请检查网络与 Base URL: ${e.message}');
    } on HttpException catch (e) {
      _logError('HTTP异常', e.message);
      throw Exception('网络请求异常: ${e.message}');
    } catch (e) {
      if (e is Exception) {
        final s = e.toString();
        if (!s.contains('请求失败')) _logError('生成失败', e);
        rethrow;
      }
      _logError('生成失败', e);
      throw Exception('网络请求失败: $e（请检查 Base URL 与 API Key）');
    } finally {
      client.close();
    }
  }

  Future<List<GenerateResult>> _generateGrsaiAsync(
    Profile profile,
    GenerateParams params,
    void Function(int progress)? onProgress,
  ) async {
    final base = _base(profile);
    final headers = _authHeaders(profile);
    final path = '$base/v1/api/generate';
    final body = _buildGrsaiBody(params, replyType: 'async');
    _logRequest(path, body);
    final res = await http
        .post(
          Uri.parse(path),
          headers: headers,
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 60));

    if (res.statusCode != 200) {
      _throwHttp(res.statusCode, res.body);
    }

    final start = jsonDecode(res.body) as Map<String, dynamic>;
    _throwGrsaiStatus(start);
    if (start['status'] == 'succeeded') {
      return _resultsFromPayload(start);
    }

    final id = start['id'] as String?;
    if (id == null || id.isEmpty) {
      throw Exception('异步任务未返回 id');
    }

    const maxAttempts = 120;
    for (var i = 0; i < maxAttempts; i++) {
      if (i > 0) {
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      final poll = await http
          .get(
            Uri.parse('$base/v1/api/result').replace(
              queryParameters: {'id': id},
            ),
            headers: {'Authorization': headers['Authorization']!},
          )
          .timeout(const Duration(seconds: 30));

      if (poll.statusCode != 200) {
        _throwHttp(poll.statusCode, poll.body);
      }

      final data = jsonDecode(poll.body) as Map<String, dynamic>;
      if (data['progress'] is num && onProgress != null) {
        onProgress((data['progress'] as num).toInt());
      }

      _throwGrsaiStatus(data);

      if (data['status'] == 'succeeded') {
        return _resultsFromPayload(data);
      }
    }
    throw Exception('生成超时，请稍后在服务端查看任务状态');
  }

  Future<List<GenerateResult>> _generateOpenAI(
    Profile profile,
    GenerateParams params,
  ) async {
    const sizeMap = {
      '1:1': '1024x1024',
      '3:2': '1536x1024',
      '2:3': '1024x1536',
      'auto': '1024x1024',
    };
    final res = await http
        .post(
          Uri.parse('${_base(profile)}/v1/images/generations'),
          headers: {
            'Authorization': 'Bearer ${profile.apiKey.trim()}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'model': params.model.isNotEmpty
                ? params.model
                : (profile.defaultModel ?? 'dall-e-3'),
            'prompt': params.prompt,
            'n': params.n ?? 1,
            'size': sizeMap[params.size ?? '1:1'] ?? '1024x1024',
            'response_format': 'b64_json',
          }),
        )
        .timeout(const Duration(seconds: 120));

    if (res.statusCode != 200) {
      throw Exception('请求失败 ${res.statusCode}: ${res.body}');
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final items = data['data'] as List<dynamic>;
    return items
        .map((item) => GenerateResult(
              base64: (item as Map)['b64_json'] as String,
              width: 1024,
              height: 1024,
            ))
        .toList();
  }

  Future<List<GenerateResult>> _generateGemini(
    Profile profile,
    GenerateParams params,
  ) async {
    final model = params.model.isNotEmpty
        ? params.model
        : (profile.defaultModel ?? 'imagen-3.0-generate-002');
    final res = await http
        .post(
          Uri.parse('${_base(profile)}/v1beta/models/$model:predict'),
          headers: {
            'x-goog-api-key': profile.apiKey.trim(),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'instances': [
              {'prompt': params.prompt}
            ],
            'parameters': {
              'sampleCount': params.n ?? 1,
              'aspectRatio': params.size ?? '1:1',
            },
          }),
        )
        .timeout(const Duration(seconds: 120));

    if (res.statusCode != 200) {
      throw Exception('请求失败 ${res.statusCode}: ${res.body}');
    }

    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final preds = data['predictions'] as List<dynamic>;
    return preds
        .map((item) => GenerateResult(
              base64: (item as Map)['bytesBase64Encoded'] as String,
              width: 1024,
              height: 1024,
            ))
        .toList();
  }
}
