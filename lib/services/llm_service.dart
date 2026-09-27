import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'settings_service.dart';

/// Metin tabanlı LLM çağrıları (NVIDIA, OpenAI uyumlu, özel ajan, Gemini metin).
/// Ses tanıma hâlâ AresService + Gemini ile yapılır; bu servis "beyin" yanıtları içindir.
class LlmService {
  final SettingsService settings;

  LlmService(this.settings);

  /// Kısa Türkçe asistan yanıtı üretir. Başarısız olursa null döner.
  Future<String?> akilliYanit(String kullaniciMesaji) async {
    final mesaj = kullaniciMesaji.trim();
    if (mesaj.isEmpty) return null;

    final sistem = 'Sen ${settings.asistanAdi} adında, ${settings.sahipAdi} adlı '
        'kullanıcının Türkçe konuşan kısa ve net bir asistanısın. '
        'Cevapların 1-3 cümleyi geçmesin. Kod veya markdown yazma.';

    try {
      switch (settings.birincilApi) {
        case ApiProvider.nvidia:
          return await _openaiUyumluCagir(
            baseUrl: 'https://integrate.api.nvidia.com/v1',
            apiKey: settings.nvidiaApiKey,
            model: settings.nvidiaModel.trim().isEmpty
                ? 'meta/llama-3.1-8b-instruct'
                : settings.nvidiaModel.trim(),
            sistem: sistem,
            kullanici: mesaj,
          );
        case ApiProvider.openai:
          return await _openaiUyumluCagir(
            baseUrl: 'https://api.openai.com/v1',
            apiKey: settings.openaiApiKey,
            model: 'gpt-4o-mini',
            sistem: sistem,
            kullanici: mesaj,
          );
        case ApiProvider.grok:
          return await _openaiUyumluCagir(
            baseUrl: 'https://api.x.ai/v1',
            apiKey: settings.grokApiKey,
            model: 'grok-2-latest',
            sistem: sistem,
            kullanici: mesaj,
          );
        case ApiProvider.custom:
          return await _openaiUyumluCagir(
            baseUrl: _normalizeBase(settings.customApiBaseUrl),
            apiKey: settings.customApiKey,
            model: 'default',
            sistem: sistem,
            kullanici: mesaj,
          );
        case ApiProvider.claude:
          return await _claudeCagir(sistem: sistem, kullanici: mesaj);
        case ApiProvider.gemini:
        default:
          return await _geminiMetin(sistem: sistem, kullanici: mesaj);
      }
    } catch (e) {
      debugPrint('LlmService hata: $e');
      return null;
    }
  }

  /// Ayarlar ekranından "Bağlantıyı test et" için.
  Future<String> baglantiTesti() async {
    if (!settings.birincilHazir) {
      return 'Seçili beyin için API anahtarı eksik.';
    }
    try {
      final yanit = await akilliYanit('Sadece "bağlantı tamam" yaz.');
      if (yanit == null || yanit.trim().isEmpty) {
        return 'Yanıt boş geldi. Anahtar veya model adını kontrol et.';
      }
      return 'Başarılı: $yanit';
    } catch (e) {
      return 'Hata: $e';
    }
  }

  String _normalizeBase(String url) {
    var u = url.trim();
    if (u.endsWith('/')) u = u.substring(0, u.length - 1);
    // Kullanıcı tam chat/completions yazmış olabilir
    if (u.endsWith('/chat/completions')) {
      u = u.replaceAll(RegExp(r'/chat/completions$'), '');
    }
    return u;
  }

  Future<String?> _openaiUyumluCagir({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String sistem,
    required String kullanici,
  }) async {
    final base = _normalizeSafe(baseUrl);
    final uri = Uri.parse('$base/chat/completions');
    final govde = jsonEncode({
      'model': model,
      'messages': [
        {'role': 'system', 'content': sistem},
        {'role': 'user', 'content': kullanici},
      ],
      'temperature': 0.6,
      'max_tokens': 200,
    });
    final yanit = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${apiKey.trim()}',
          },
          body: govde,
        )
        .timeout(const Duration(seconds: 30));
    if (yanit.statusCode < 200 || yanit.statusCode >= 300) {
      throw Exception('HTTP ${yanit.statusCode}: ${yanit.body.length > 120 ? yanit.body.substring(0, 120) : yanit.body}');
    }
    final data = jsonDecode(yanit.body) as Map<String, dynamic>;
    final content = data['choices']?[0]?['message']?['content'];
    return content?.toString().trim();
  }

  String _normalizeSafe(String baseUrl) {
    var u = baseUrl.trim();
    if (u.endsWith('/')) u = u.substring(0, u.length - 1);
    if (u.endsWith('/chat/completions')) {
      u = u.replaceAll(RegExp(r'/chat/completions$'), '');
    }
    return u;
  }

  Future<String?> _claudeCagir({
    required String sistem,
    required String kullanici,
  }) async {
    final uri = Uri.parse('https://api.anthropic.com/v1/messages');
    final govde = jsonEncode({
      'model': 'claude-3-5-haiku-latest',
      'max_tokens': 200,
      'system': sistem,
      'messages': [
        {'role': 'user', 'content': kullanici},
      ],
    });
    final yanit = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'x-api-key': settings.claudeApiKey.trim(),
            'anthropic-version': '2023-06-01',
          },
          body: govde,
        )
        .timeout(const Duration(seconds: 30));
    if (yanit.statusCode < 200 || yanit.statusCode >= 300) {
      throw Exception('Claude HTTP ${yanit.statusCode}');
    }
    final data = jsonDecode(yanit.body) as Map<String, dynamic>;
    final blocks = data['content'] as List? ?? [];
    if (blocks.isEmpty) return null;
    return blocks.first['text']?.toString().trim();
  }

  Future<String?> _geminiMetin({
    required String sistem,
    required String kullanici,
  }) async {
    final model = settings.geminiModel.trim().isEmpty
        ? 'gemini-2.0-flash'
        : settings.geminiModel.trim();
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent'
      '?key=${settings.geminiApiKey.trim()}',
    );
    final govde = jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': '$sistem\n\nKullanıcı: $kullanici'},
          ],
        },
      ],
    });
    final yanit = await http
        .post(uri, headers: {'Content-Type': 'application/json'}, body: govde)
        .timeout(const Duration(seconds: 25));
    if (yanit.statusCode != 200) {
      throw Exception('Gemini metin HTTP ${yanit.statusCode}');
    }
    final data = jsonDecode(yanit.body) as Map<String, dynamic>;
    final text = data['candidates']?[0]?['content']?['parts']?[0]?['text'];
    return text?.toString().trim();
  }
}
