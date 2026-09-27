import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'settings_service.dart';

/// Metin tabanlı LLM çağrıları.
/// Ses tanıma ayrı (AresService + Gemini audio); bu servis yazılı/akıllı yanıt içindir.
class LlmService {
  final SettingsService settings;

  LlmService(this.settings);

  /// Kısa Türkçe yanıt. Hata olursa exception fırlatır (sessiz null yok).
  Future<String> akilliYanit(String kullaniciMesaji) async {
    final mesaj = kullaniciMesaji.trim();
    if (mesaj.isEmpty) {
      throw Exception('Boş mesaj');
    }

    final sistem = 'Sen ${settings.asistanAdi} adinda, ${settings.sahipAdi} adli '
        'kullanicinin Turkce konus an kisa ve net bir asistanisin. '
        'Cevaplarin 1-3 cumleyi gecmesin. Kod veya markdown yazma.';

    switch (settings.birincilApi) {
      case ApiProvider.nvidia:
        if (!settings.nvidiaHazir) {
          throw Exception('NVIDIA API anahtari eksik');
        }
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
        if (!settings.openaiHazir) {
          throw Exception('OpenAI API anahtari eksik');
        }
        return await _openaiUyumluCagir(
          baseUrl: 'https://api.openai.com/v1',
          apiKey: settings.openaiApiKey,
          model: 'gpt-4o-mini',
          sistem: sistem,
          kullanici: mesaj,
        );
      case ApiProvider.grok:
        if (!settings.grokHazir) {
          throw Exception('Grok API anahtari eksik');
        }
        return await _openaiUyumluCagir(
          baseUrl: 'https://api.x.ai/v1',
          apiKey: settings.grokApiKey,
          model: 'grok-2-latest',
          sistem: sistem,
          kullanici: mesaj,
        );
      case ApiProvider.custom:
        if (!settings.customHazir) {
          throw Exception('Ozel API URL veya anahtar eksik');
        }
        return await _openaiUyumluCagir(
          baseUrl: _normalizeBase(settings.customApiBaseUrl),
          apiKey: settings.customApiKey,
          model: 'default',
          sistem: sistem,
          kullanici: mesaj,
        );
      case ApiProvider.claude:
        if (!settings.claudeHazir) {
          throw Exception('Claude API anahtari eksik');
        }
        return await _claudeCagir(sistem: sistem, kullanici: mesaj);
      case ApiProvider.gemini:
      default:
        if (!settings.geminiHazir) {
          throw Exception('Gemini API anahtari eksik');
        }
        return await _geminiMetin(sistem: sistem, kullanici: mesaj);
    }
  }

  /// Ayarlar ekrani test butonu — her zaman okunabilir Turkce sonuc.
  Future<String> baglantiTesti() async {
    final beyin = settings.birincilEtiket;
    if (!settings.birincilHazir) {
      return 'Secili beyin ($beyin) icin API anahtari eksik. '
          'Once anahtari yapistirip KAYDET, sonra test et.';
    }
    try {
      final yanit = await akilliYanit('Sadece su kelimeleri yaz: baglanti tamam');
      if (yanit.trim().isEmpty) {
        return 'Sunucu bos yanit dondu. Model adini kontrol et ($beyin).';
      }
      return 'Basarili ($beyin): $yanit';
    } catch (e) {
      final msg = e.toString();
      debugPrint('baglantiTesti hata: $msg');
      // Kullaniciya kisaltilmis net mesaj
      if (msg.contains('401') || msg.contains('403')) {
        return 'Yetki hatasi (401/403): API anahtari yanlis veya suresi dolmus. ($beyin)';
      }
      if (msg.contains('404')) {
        return 'Model bulunamadi (404): Model adini kontrol et. ($beyin)';
      }
      if (msg.contains('429')) {
        return 'Kota asildi (429): Biraz bekleyip tekrar dene. ($beyin)';
      }
      if (msg.contains('SocketException') ||
          msg.contains('Failed host lookup') ||
          msg.contains('Network')) {
        return 'Internet baglantisi yok veya engellenmis.';
      }
      final kisa = msg.length > 180 ? '${msg.substring(0, 180)}...' : msg;
      return 'Hata ($beyin): $kisa';
    }
  }

  String _normalizeBase(String url) {
    var u = url.trim();
    if (u.endsWith('/')) u = u.substring(0, u.length - 1);
    if (u.endsWith('/chat/completions')) {
      u = u.replaceAll(RegExp(r'/chat/completions$'), '');
    }
    return u;
  }

  Future<String> _openaiUyumluCagir({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String sistem,
    required String kullanici,
  }) async {
    final base = _normalizeBase(baseUrl);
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
        .timeout(const Duration(seconds: 45));
    if (yanit.statusCode < 200 || yanit.statusCode >= 300) {
      final body = yanit.body.length > 200
          ? yanit.body.substring(0, 200)
          : yanit.body;
      throw Exception('HTTP ${yanit.statusCode}: $body');
    }
    final data = jsonDecode(yanit.body) as Map<String, dynamic>;
    final content = data['choices']?[0]?['message']?['content'];
    final text = content?.toString().trim() ?? '';
    if (text.isEmpty) {
      throw Exception('Bos icerik: ${yanit.body.length > 100 ? yanit.body.substring(0, 100) : yanit.body}');
    }
    return text;
  }

  Future<String> _claudeCagir({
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
        .timeout(const Duration(seconds: 45));
    if (yanit.statusCode < 200 || yanit.statusCode >= 300) {
      throw Exception('Claude HTTP ${yanit.statusCode}: ${yanit.body.length > 120 ? yanit.body.substring(0, 120) : yanit.body}');
    }
    final data = jsonDecode(yanit.body) as Map<String, dynamic>;
    final blocks = data['content'] as List? ?? [];
    if (blocks.isEmpty) {
      throw Exception('Claude bos content');
    }
    final text = blocks.first['text']?.toString().trim() ?? '';
    if (text.isEmpty) throw Exception('Claude bos metin');
    return text;
  }

  /// Gemini metin — birden fazla model dener.
  Future<String> _geminiMetin({
    required String sistem,
    required String kullanici,
  }) async {
    final tercih = settings.geminiModel.trim();
    final modeller = <String>[
      if (tercih.isNotEmpty) tercih,
      'gemini-2.0-flash',
      'gemini-1.5-flash',
      'gemini-1.5-flash-latest',
      'gemini-1.5-pro',
      'gemini-pro',
    ];
    // Tekrarlari kaldir
    final sirali = <String>[];
    for (final m in modeller) {
      if (m.isNotEmpty && !sirali.contains(m)) sirali.add(m);
    }

    String sonHata = '';
    for (final model in sirali) {
      try {
        return await _geminiTekModel(
          model: model,
          sistem: sistem,
          kullanici: kullanici,
        );
      } catch (e) {
        sonHata = e.toString();
        debugPrint('Gemini model $model basarisiz: $e');
        // 401/403 anahtar hatasi ise diger modellere gerek yok
        if (sonHata.contains('401') ||
            sonHata.contains('403') ||
            sonHata.contains('API_KEY')) {
          rethrow;
        }
      }
    }
    throw Exception('Hicbir Gemini modeli yanit vermedi. Son hata: $sonHata');
  }

  Future<String> _geminiTekModel({
    required String model,
    required String sistem,
    required String kullanici,
  }) async {
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent'
      '?key=${settings.geminiApiKey.trim()}',
    );
    final govde = jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': '$sistem\n\nKullanici: $kullanici'},
          ],
        },
      ],
    });
    final yanit = await http
        .post(uri, headers: {'Content-Type': 'application/json'}, body: govde)
        .timeout(const Duration(seconds: 30));
    if (yanit.statusCode != 200) {
      throw Exception(
          'Gemini HTTP ${yanit.statusCode} ($model): '
          '${yanit.body.length > 150 ? yanit.body.substring(0, 150) : yanit.body}');
    }
    final data = jsonDecode(yanit.body) as Map<String, dynamic>;
    if (data['candidates'] == null) {
      final sebep = data['promptFeedback']?['blockReason'] ?? data['error'];
      throw Exception('Gemini aday yok ($model): $sebep');
    }
    final text =
        data['candidates']?[0]?['content']?['parts']?[0]?['text']?.toString().trim() ??
            '';
    if (text.isEmpty) {
      throw Exception('Gemini bos metin ($model)');
    }
    return text;
  }
}
