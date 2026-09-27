import 'package:flutter/material.dart';
import '../services/ares_service.dart';

/// ARES'in o anki durumunu (dinliyor / işliyor / konuşuyor) ekranın
/// altında küçük bir bilgi kartı olarak gösterir. Pasif durumdayken
/// hiçbir şey göstermez, ana ekranı kapatmaz.
class AresOverlay extends StatelessWidget {
  final AresService ares;

  const AresOverlay({super.key, required this.ares});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ares,
      builder: (context, _) {
        if (ares.durum == AresDurum.pasif) {
          return const SizedBox.shrink();
        }

        String baslik;
        IconData ikon;
        switch (ares.durum) {
          case AresDurum.dinliyor:
            baslik = 'Dinliyorum...';
            ikon = Icons.mic;
            break;
          case AresDurum.isliyorum:
            baslik = 'İşleniyor...';
            ikon = Icons.hourglass_top;
            break;
          case AresDurum.konusuyor:
            baslik = 'ARES';
            ikon = Icons.remove_red_eye;
            break;
          case AresDurum.pasif:
            baslik = '';
            ikon = Icons.remove_red_eye;
            break;
        }

        final govdeMetni = ares.durum == AresDurum.dinliyor
            ? (ares.canliMetin.isEmpty ? 'Sizi dinliyorum...' : ares.canliMetin)
            : ares.sonYanit;

        return Positioned(
          left: 40,
          right: 40,
          bottom: 60,
          child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
              decoration: BoxDecoration(
                color: Colors.black.withOpacity(0.78),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFF00BFFF), width: 1.6),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF00BFFF).withOpacity(0.4),
                    blurRadius: 24,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(ikon, color: const Color(0xFF00BFFF), size: 20),
                      const SizedBox(width: 8),
                      Text(
                        baslik,
                        style: const TextStyle(
                          color: Color(0xFF00BFFF),
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          letterSpacing: 1,
                        ),
                      ),
                    ],
                  ),
                  if (ares.sonSoylenen.isNotEmpty &&
                      (ares.durum == AresDurum.isliyorum || ares.durum == AresDurum.konusuyor)) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Siz: "${ares.sonSoylenen}"',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.65),
                        fontSize: 13,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ],
                  if (govdeMetni.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      govdeMetni,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
