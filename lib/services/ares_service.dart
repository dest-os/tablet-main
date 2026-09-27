import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:http/http.dart' as http;
import 'settings_service.dart';
import 'llm_service.dart';

/// ARES'in durumları: ekranda gösterilecek göstergeyi belirler.
enum AresDurum { pasif, dinliyor, isliyorum, konusuyor }

/// Tek bir görev/komut tanımı. ares_tasks.json içindeki her blok
/// bu sınıfa dönüşür.
class AresTask {
  final String tur; // 'tam_eslesme' | 'onek'
  final String eylem; // 'kategori_ac' | 'uygulama_ac' | 'internette_ara' | 'soyle'
  final String? parametre;
  final List<String> tetikleyiciler;
  final String? yanit;

  AresTask({
    required this.tur,
    required this.eylem,
    required this.tetikleyiciler,
    this.parametre,
    this.yanit,
  });

  factory AresTask.fromJson(Map<String, dynamic> j) {
    return AresTask(
      tur: (j['tur'] ?? 'tam_eslesme').toString(),
      eylem: (j['eylem'] ?? 'soyle').toString(),
      parametre: j['parametre']?.toString(),
      tetikleyiciler: (j['tetikleyiciler'] as List? ?? const [])
          .map((e) => e.toString())
          .toList(),
      yanit: j['yanit']?.toString(),
    );
  }
}

class AresConfig {
  final String asistanAdi;
  final String sahibiAdi;
  final String karsilamaMesaji;
  final String anlasilmadiMesaji;
  final String uygulamaBulunamadiMesaji;
  final List<AresTask> gorevler;

  AresConfig({
    required this.asistanAdi,
    required this.sahibiAdi,
    required this.karsilamaMesaji,
    required this.anlasilmadiMesaji,
    required this.uygulamaBulunamadiMesaji,
    required this.gorevler,
  });

  factory AresConfig.fromJson(Map<String, dynamic> j) {
    return AresConfig(
      asistanAdi: (j['asistan_adi'] ?? 'ARES').toString(),
      sahibiAdi: (j['sahibi_adi'] ?? '').toString(),
      karsilamaMesaji:
          (j['karsilama_mesaji'] ?? 'Merhaba, senin için ne yapabilirim?').toString(),
      anlasilmadiMesaji: (j['anlasilmadi_mesaji'] ?? 'Bunu anlayamadım.').toString(),
      uygulamaBulunamadiMesaji:
          (j['uygulama_bulunamadi_mesaji'] ?? 'Uygulama bulunamadı.').toString(),
      gorevler: (j['gorevler'] as List? ?? const [])
          .map((e) => AresTask.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

/// ARES'in tüm mantığını yöneten servis.
class AresService extends ChangeNotifier {
  final FlutterTts _tts = FlutterTts();
  final AudioRecorder _kayitci = AudioRecorder();
  final SettingsService settings;

  AresConfig? _config;
  bool _baslatildi = false;

  AresDurum durum = AresDurum.pasif;
  String canliMetin = '';
  String sonYanit = '';
  String sonSoylenen = '';

  /// Kategori açma isteği geldiğinde çağrılır (örn. "SOSYAL").
  Future<void> Function(String kategori)? onKategoriAc;

  /// Uygulama açma isteği: bulunup açılabildiyse true döner.
  Future<bool> Function(String uygulamaAdi)? onUygulamaAc;

  /// İnternette arama isteği.
  Future<void> Function(String sorgu)? onInternetAra;

  static const String _varsayilanGorevDosyasi = 'assets/ares_tasks.json';
  static const String _kullaniciGorevDosyaAdi = 'ares_gorevler.json';
  static const String _genelKlasorYolu = '/storage/emulated/0/ARES';

  AresService({required this.settings});

  Future<void> baslat() async {
    if (_baslatildi) return;
    _baslatildi = true;

    try {
      await _tts.setLanguage('tr-TR');
      await _tts.setSpeechRate(0.48);
      await _tts.setPitch(1.0);
      await _tts.awaitSpeakCompletion(true);
      await _kadinSesiSecmeyeCalis();
    } catch (e) {
      debugPrint('ARES: TTS başlatılamadı: $e');
    }

    _config = await _gorevleriYukle();
  }

  Future<void> _kadinSesiSecmeyeCalis() async {
    try {
      final sesler = await _tts.getVoices;
      if (sesler is! List) return;

      final turkceSesler = sesler.where((s) {
        final locale = (s['locale'] ?? '').toString().toLowerCase();
        return locale.contains('tr');
      }).toList();

      if (turkceSesler.isEmpty) return;

      const kadinIpuclari = ['female', 'kadın', 'woman', '#female', '-a-', '-c-', '-d-'];

      Map? secilen;
      for (final s in turkceSesler) {
        final ad = (s['name'] ?? '').toString().toLowerCase();
        if (kadinIpuclari.any((ipucu) => ad.contains(ipucu))) {
          secilen = s as Map;
          break;
        }
      }

      if (secilen != null) {
        await _tts.setVoice({
          'name': secilen['name'].toString(),
          'locale': secilen['locale'].toString(),
        });
        debugPrint('ARES: seçilen ses -> ${secilen['name']}');
      }
    } catch (e) {
      debugPrint('ARES: ses listesi alınamadı: $e');
    }
  }

  Future<Directory?> _dosyaKlasoru() async {
    try {
      final genel = Directory(_genelKlasorYolu);
      if (!await genel.exists()) {
        await genel.create(recursive: true);
      }
      final testDosyasi = File('${genel.path}/.ares_test');
      await testDosyasi.writeAsString('ok');
      await testDosyasi.delete();
      return genel;
    } catch (e) {
      debugPrint('ARES: /storage/emulated/0/ARES yazılamadı, yedek konuma geçiliyor: $e');
    }
    return getExternalStorageDirectory();
  }

  Future<AresConfig> _gorevleriYukle() async {
    try {
      final dizin = await _dosyaKlasoru();
      if (dizin != null) {
        final dosya = File('${dizin.path}/$_kullaniciGorevDosyaAdi');
        if (!await dosya.exists()) {
          final varsayilanIcerik = await rootBundle.loadString(_varsayilanGorevDosyasi);
          await dosya.writeAsString(varsayilanIcerik);
        }
        final icerik = await dosya.readAsString();
        final json = jsonDecode(icerik) as Map<String, dynamic>;
        // Ayarlardan gelen isimleri uygula
        if (settings.sahipAdi.isNotEmpty) {
          json['sahibi_adi'] = settings.sahipAdi;
        }
        if (settings.asistanAdi.isNotEmpty) {
          json['asistan_adi'] = settings.asistanAdi;
        }
        // Karşılama mesajını kişiselleştir
        final sahip = settings.sahipAdi.isNotEmpty ? settings.sahipAdi : 'İbrahim';
        json['karsilama_mesaji'] =
            'Merhaba $sahip, senin için ne yapabilirim?';
        return AresConfig.fromJson(json);
      }
    } catch (e) {
      debugPrint('ARES: Cihazdaki görev dosyası okunamadı, varsayılan kullanılıyor: $e');
    }
    final varsayilanIcerik = await rootBundle.loadString(_varsayilanGorevDosyasi);
    return AresConfig.fromJson(jsonDecode(varsayilanIcerik) as Map<String, dynamic>);
  }

  String _trKucuk(String s) {
    return s.replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();
  }

  String? _bicimlendir(String? sablon, String deger) {
    if (sablon == null) return null;
    return sablon.replaceAll('%s', deger);
  }

  Future<void> konus(String metin) async {
    durum = AresDurum.konusuyor;
    sonYanit = metin;
    notifyListeners();
    try {
      await _tts.speak(metin);
    } catch (e) {
      debugPrint('ARES: konuşma hatası: $e');
    }
  }

  /// Alkış (veya elle) tetiklendiğinde çağrılır.
  Future<void> uyandirVeDinle() async {
    if (!_baslatildi) await baslat();
    // Her seferinde ayarları ve görevleri tazele
    await settings.yukle();
    _config = await _gorevleriYukle();
    final cfg = _config!;

    await konus(cfg.karsilamaMesaji);

    // Ses tanıma şu an Gemini üzerinden çalışır.
    // Birincil beyin başka seçilmiş olsa bile STT için Gemini gerekir.
    if (!settings.geminiHazir) {
      final beyin = settings.birincilEtiket;
      await konus(
        'Ses tanıma için Gemini API anahtarı gerekli. '
        'Ayarlar ekranından Gemini anahtarını ekle. '
        'Birincil beynin şu an $beyin olarak kayıtlı.',
      );
      durum = AresDurum.pasif;
      notifyListeners();
      return;
    }

    if (!settings.birincilHazir &&
        settings.birincilApi != ApiProvider.gemini) {
      final etiket = settings.birincilEtiket;
      await konus(
        'Seçtiğin birincil API için anahtar eksik. '
        'Ayarlar ekranından $etiket anahtarını ekle '
        'veya birincil beyni Gemini yap.',
      );
      // Yine de Gemini ile dinlemeye devam edebiliriz
    }

    durum = AresDurum.dinliyor;
    canliMetin = 'Sizi dinliyorum...';
    notifyListeners();

    String soylenen = '';
    try {
      soylenen = await _kaydetVeYaziyaCevir();
    } catch (e) {
      debugPrint('ARES: kayıt/tanıma hatası: $e');
      durum = AresDurum.isliyorum;
      notifyListeners();
      await konus('Bir hata oldu: $e');
      durum = AresDurum.pasif;
      notifyListeners();
      return;
    }

    durum = AresDurum.isliyorum;
    notifyListeners();

    if (soylenen.trim().isEmpty) {
      await konus('Sizi duyamadım, tekrar dener misiniz?');
    } else {
      sonSoylenen = soylenen.trim();
      notifyListeners();
      await _komutuIsle(soylenen);
    }

    durum = AresDurum.pasif;
    notifyListeners();
  }

  Future<String> _kaydetVeYaziyaCevir() async {
    final izinVar = await _kayitci.hasPermission();
    if (!izinVar) {
      throw Exception('mikrofon izni verilmemiş');
    }

    final gecici = await getTemporaryDirectory();
    final dosyaYolu =
        '${gecici.path}/ares_kayit_${DateTime.now().millisecondsSinceEpoch}.wav';

    await _kayitci.start(
      const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
      path: dosyaYolu,
    );

    final sure = settings.dinlemeSuresi.clamp(3, 15);
    await Future.delayed(Duration(seconds: sure));

    final kaydedilenYol = await _kayitci.stop();
    if (kaydedilenYol == null) {
      throw Exception('kayıt durdurulamadı');
    }

    final dosya = File(kaydedilenYol);
    if (!await dosya.exists()) {
      throw Exception('kayıt dosyası oluşmadı');
    }

    final boyut = await dosya.length();
    if (boyut < 2000) {
      throw Exception(
          'kayıt neredeyse boş, $boyut bayt (mikrofon çalışmamış olabilir)');
    }

    return _gemininSesiYaziyaCevirmesi(dosya);
  }

  Future<String> _gemininSesiYaziyaCevirmesi(File sesDosyasi) async {
    final bayt = await sesDosyasi.readAsBytes();
    final base64Ses = base64Encode(bayt);

    final model = settings.geminiModel.trim().isEmpty
        ? 'gemini-1.5-flash'
        : settings.geminiModel.trim();

    final url = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent'
      '?key=${settings.geminiApiKey}',
    );

    final govde = jsonEncode({
      'contents': [
        {
          'parts': [
            {
              'text':
                  'Bu ses kaydında Türkçe olarak söylenen komutu, başka hiçbir '
                  'açıklama ya da noktalama eklemeden, sadece düz metin olarak yaz.'
            },
            {
              'inline_data': {'mime_type': 'audio/wav', 'data': base64Ses},
            },
          ],
        },
      ],
    });

    http.Response yanit;
    try {
      yanit = await http
          .post(url, headers: {'Content-Type': 'application/json'}, body: govde)
          .timeout(const Duration(seconds: 25));
    } catch (e) {
      throw Exception('internet/Gemini bağlantı hatası: $e');
    }

    if (yanit.statusCode != 200) {
      // Model bulunamadıysa 1.5-flash'e düş
      if (yanit.statusCode == 404 || yanit.body.contains('not found')) {
        return _geminiYedekModel(sesDosyasi);
      }
      throw Exception(
          'Gemini hata kodu ${yanit.statusCode}: '
          '${yanit.body.length > 150 ? yanit.body.substring(0, 150) : yanit.body}');
    }

    final data = jsonDecode(yanit.body) as Map<String, dynamic>;

    if (data['candidates'] == null) {
      final engelSebebi = data['promptFeedback']?['blockReason'];
      throw Exception(
          'Gemini yanıt vermedi${engelSebebi != null ? ", sebep: $engelSebebi" : ""}');
    }

    final metin = data['candidates']?[0]?['content']?['parts']?[0]?['text'];
    final sonuc = (metin ?? '').toString().trim();
    if (sonuc.isEmpty) {
      throw Exception('Gemini boş metin döndürdü');
    }
    return sonuc;
  }

  /// Model 404 verirse gemini-1.5-flash ile dene.
  Future<String> _geminiYedekModel(File sesDosyasi) async {
    final bayt = await sesDosyasi.readAsBytes();
    final base64Ses = base64Encode(bayt);
    final url = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/gemini-1.5-flash:generateContent'
      '?key=${settings.geminiApiKey}',
    );
    final govde = jsonEncode({
      'contents': [
        {
          'parts': [
            {
              'text':
                  'Bu ses kaydında Türkçe olarak söylenen komutu, başka hiçbir '
                  'açıklama ya da noktalama eklemeden, sadece düz metin olarak yaz.'
            },
            {
              'inline_data': {'mime_type': 'audio/wav', 'data': base64Ses},
            },
          ],
        },
      ],
    });
    final yanit = await http
        .post(url, headers: {'Content-Type': 'application/json'}, body: govde)
        .timeout(const Duration(seconds: 25));
    if (yanit.statusCode != 200) {
      throw Exception('Gemini yedek model de başarısız: ${yanit.statusCode}');
    }
    final data = jsonDecode(yanit.body) as Map<String, dynamic>;
    final metin = data['candidates']?[0]?['content']?['parts']?[0]?['text'];
    return (metin ?? '').toString().trim();
  }

  Future<void> _komutuIsle(String soylenen) async {
    final cfg = _config;
    if (cfg == null || soylenen.trim().isEmpty) {
      await konus(cfg?.anlasilmadiMesaji ?? 'Bunu anlayamadım.');
      return;
    }

    final temiz = _trKucuk(soylenen.trim());

    for (final gorev in cfg.gorevler) {
      if (gorev.tur == 'onek') {
        for (final onek in gorev.tetikleyiciler) {
          final onekTemiz = _trKucuk(onek);
          if (temiz.startsWith(onekTemiz)) {
            final parametre =
                soylenen.trim().substring(onek.trim().length).trim();
            await _eylemiCalistir(
                gorev, parametre.isEmpty ? soylenen.trim() : parametre);
            return;
          }
        }
      } else {
        for (final t in gorev.tetikleyiciler) {
          if (temiz.contains(_trKucuk(t))) {
            await _eylemiCalistir(gorev, gorev.parametre ?? '');
            return;
          }
        }
      }
    }

    // Kural eslesmedi → birincil beyin ile kisa akilli yanit dene
    try {
      final llm = LlmService(settings);
      final akilli = await llm.akilliYanit(soylenen);
      if (akilli.trim().isNotEmpty) {
        await konus(akilli);
      } else {
        await konus(cfg.anlasilmadiMesaji);
      }
    } catch (e) {
      debugPrint('ARES akilli yanit hatasi: $e');
      await konus(
        'Komutu anlayamadim ve beyin yanit veremedi. '
        'Ayarlardan API anahtarini ve birincil beyni kontrol et.',
      );
    }
  }

  /// Yazılı komut (ARES kategorisinden veya başka yerden).
  Future<void> metinKomutuIsle(String metin) async {
    if (!_baslatildi) await baslat();
    await settings.yukle();
    _config = await _gorevleriYukle();
    final temiz = metin.trim();
    if (temiz.isEmpty) return;
    durum = AresDurum.isliyorum;
    sonSoylenen = temiz;
    notifyListeners();
    await _komutuIsle(temiz);
    durum = AresDurum.pasif;
    notifyListeners();
  }

  Future<void> _eylemiCalistir(AresTask gorev, String parametre) async {
    switch (gorev.eylem) {
      case 'kategori_ac':
        await onKategoriAc?.call(gorev.parametre ?? '');
        await konus(gorev.yanit ?? 'Açıyorum.');
        break;

      case 'uygulama_ac':
        final bulundu = await onUygulamaAc?.call(parametre) ?? false;
        if (bulundu) {
          await konus(
              _bicimlendir(gorev.yanit, parametre) ?? '$parametre açılıyor.');
        } else {
          await konus(
              _config?.uygulamaBulunamadiMesaji ?? 'Uygulama bulunamadı.');
        }
        break;

      case 'internette_ara':
        await onInternetAra?.call(parametre);
        await konus(
            _bicimlendir(gorev.yanit, parametre) ?? '$parametre aranıyor.');
        break;

      case 'soyle':
      default:
        await konus(gorev.yanit ?? '');
    }
  }

  @override
  void dispose() {
    _kayitci.dispose();
    _tts.stop();
    super.dispose();
  }
}
