import 'package:animestream/ui/theme/types.dart';
import 'package:flutter/material.dart';

/// The default MOZZAI green theme (near-black, Nuvio-inspired)
class LimeZest implements ThemeItem {
  @override
  int get id => 01;

  @override
  String get name => "Mozzai Green";

  @override
  bool get dev => false;

  @override
  AnimeStreamTheme get lightVariant => AnimeStreamTheme(
        accentColor: const Color(0xFF12A150),
        backgroundColor: const Color(0xffF8F9FA),
        textMainColor: const Color(0xff141519),
        textSubColor: const Color(0xff707278),
        modalSheetBackgroundColor: Colors.white,
        backgroundSubColor: const Color(0xffE5E7EB),
        onAccent: Colors.black,
      );

  @override
  AnimeStreamTheme get theme => AnimeStreamTheme(
        accentColor: const Color(0xFF1ED760),
        backgroundColor: const Color(0xff07090A),
        backgroundSubColor: const Color(0xff141A17),
        textMainColor: const Color(0xffFFFFFF),
        textSubColor: const Color(0xffA0A2A8),
        modalSheetBackgroundColor: const Color(0xff0E1311),
        onAccent: Colors.black,
      );
}
