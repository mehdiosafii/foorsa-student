/// The app's own tab bar, over the CRM and MFC.
///
/// The CRM says which tabs there are and how many are waiting
/// (src/lib/nativeTabs.ts in foorsa-reward; lib/native-tabs.ts in
/// conversation-os for MFC); the phone draws them, so a tab answers the
/// finger at once whatever the page is doing. Each page keeps its own bar in
/// its place, unseen, and says when a sheet, a call or a conversation covers
/// it: the app's bar then steps away.
library;

import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

/// Marks the pages the app draws the bar for, before anything loads.
const nativeTabsScript = """
(() => {
  const mark = () => { const root = document.documentElement; if (root) root.setAttribute('data-native-tabs', ''); return !!root; };
  if (!mark()) new MutationObserver((_, watch) => { if (mark()) watch.disconnect(); }).observe(document, { childList: true });
})();""";

/// What a page asks the phone's motor for (src/lib/phoneTouch.ts).
Future<void> playHaptic(Object? kind) {
  switch (kind) {
    case 'select':
      return HapticFeedback.selectionClick();
    case 'medium':
    case 'success':
      return HapticFeedback.mediumImpact();
    case 'error':
      return HapticFeedback.heavyImpact();
    default:
      return HapticFeedback.lightImpact();
  }
}

@immutable
class NativeTab {
  const NativeTab(this.key, this.label, this.badge);

  final String key;
  final String label;
  final int badge;

  /// The tabs a page reported, at most five; anything malformed is left out.
  static List<NativeTab> read(Object? value) {
    if (value is! List) return const [];
    final tabs = <NativeTab>[];
    for (final item in value) {
      if (item is! Map) continue;
      final key = item['key'], label = item['label'], badge = item['badge'];
      if (key is! String || !RegExp(r'^[a-z0-9-]{1,40}$').hasMatch(key)) continue;
      if (label is! String || label.trim().isEmpty) continue;
      tabs.add(NativeTab(key, label.trim(), badge is num && badge > 0 ? badge.toInt() : 0));
      if (tabs.length == 5) break;
    }
    return tabs;
  }

  @override
  bool operator ==(Object other) => other is NativeTab && other.key == key && other.label == label && other.badge == badge;

  @override
  int get hashCode => Object.hash(key, label, badge);
}

/// MFC's pages, and the one-tap way into it, live in the Chats view.
bool isChatsPage(Uri uri) =>
    uri.path == '/mfc' || uri.path.startsWith('/mfc/') || uri.path == '/api/conversation-os/open';

(IconData, IconData) _iconsFor(String key) => switch (key) {
  'home' => (CupertinoIcons.house, CupertinoIcons.house_fill),
  'chats' || 'chat' => (CupertinoIcons.chat_bubble, CupertinoIcons.chat_bubble_fill),
  'calls' => (CupertinoIcons.phone, CupertinoIcons.phone_fill),
  'visits' => (CupertinoIcons.person_2, CupertinoIcons.person_2_fill),
  'more' => (CupertinoIcons.square_grid_2x2, CupertinoIcons.square_grid_2x2_fill),
  _ => (CupertinoIcons.doc_text, CupertinoIcons.doc_text_fill),
};

/// The Foorsa Student app's floating dock: the pages' own bars have the same
/// size and place (StaffMobileNavigation.css, MFC's phone.css).
const nativeTabBarHeight = 72.0;
const _inset = 6.0;
const _ease = Cubic(.32, .72, 0, 1);

class NativeTabBar extends StatelessWidget {
  const NativeTabBar({
    super.key,
    required this.tabs,
    required this.active,
    required this.dark,
    required this.onTap,
    this.compact = false,
  });

  final List<NativeTab> tabs;
  final String active;
  final bool dark;

  /// A page is being read downwards: the dock steps back until it is not.
  final bool compact;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final at = tabs.indexWhere((tab) => tab.key == active);
    final radius = BorderRadius.circular(nativeTabBarHeight / 2);
    Duration time(int ms) => still ? Duration.zero : Duration(milliseconds: ms);
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 0, 14, math.max(12, MediaQuery.viewPaddingOf(context).bottom)),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: AnimatedScale(
            scale: compact ? .8 : 1,
            alignment: Alignment.bottomCenter,
            duration: time(360),
            curve: _ease,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                boxShadow: const [
                  BoxShadow(color: Color(0x0F111C2C), blurRadius: 2, offset: Offset(0, 1)),
                  BoxShadow(color: Color(0x4D111C2C), blurRadius: 24, spreadRadius: -10, offset: Offset(0, 8)),
                ],
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: radius,
                      color: dark ? const Color(0xD9232D3B) : const Color(0xD9FFFFFF),
                      border: Border.all(color: dark ? const Color(0x1FEBF2FA) : const Color(0x17111C2C), width: .5),
                    ),
                    child: SizedBox(
                      height: nativeTabBarHeight,
                      child: Padding(
                        padding: const EdgeInsets.all(_inset),
                        // Never larger than the dock can hold, whatever the phone's text size.
                        child: MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.15,
                          child: Stack(children: [
                            // The lit place glides to the tab chosen.
                            AnimatedAlign(
                              duration: time(420),
                              curve: _ease,
                              alignment: Alignment(tabs.length < 2 ? 0 : math.max(0, at) / (tabs.length - 1) * 2 - 1, 0),
                              child: FractionallySizedBox(
                                widthFactor: 1 / math.max(1, tabs.length),
                                heightFactor: 1,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(30),
                                    color: at < 0
                                        ? const Color(0x00000000)
                                        : (dark ? const Color(0x1FFFFFFF) : const Color(0x12111C2C)),
                                  ),
                                ),
                              ),
                            ),
                            Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              for (final tab in tabs)
                                Expanded(
                                  child: _TabButton(
                                    key: ValueKey(tab.key),
                                    tab: tab,
                                    active: tab.key == active,
                                    dark: dark,
                                    compact: compact,
                                    onTap: onTap,
                                  ),
                                ),
                            ]),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabButton extends StatefulWidget {
  const _TabButton({super.key, required this.tab, required this.active, required this.dark, required this.compact, required this.onTap});

  final NativeTab tab;
  final bool active;
  final bool dark;
  final bool compact;
  final ValueChanged<String> onTap;

  @override
  State<_TabButton> createState() => _TabButtonState();
}

class _TabButtonState extends State<_TabButton> {
  bool _pressed = false;

  void _press(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab, active = widget.active;
    final color = active
        ? (widget.dark ? const Color(0xFFF4F6F9) : const Color(0xFF111C2C))
        : (widget.dark ? const Color(0xFFB3BDCB) : const Color(0xFF5B6878));
    final (outline, filled) = _iconsFor(tab.key);
    final still = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      selected: active,
      label: tab.badge > 0 ? '${tab.label}, ${tab.badge} waiting' : tab.label,
      excludeSemantics: true,
      onTap: () => widget.onTap(tab.key),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _press(true),
        onTapCancel: () => _press(false),
        onTapUp: (_) => _press(false),
        onTap: () {
          HapticFeedback.selectionClick();
          widget.onTap(tab.key);
        },
        child: AnimatedScale(
          scale: _pressed && !still ? .92 : 1,
          duration: Duration(milliseconds: _pressed ? 80 : 260),
          curve: _pressed ? Curves.easeOut : Curves.easeOutBack,
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            AnimatedSlide(
              offset: Offset(0, widget.compact ? .36 : 0),
              duration: Duration(milliseconds: still ? 0 : 360),
              curve: _ease,
              child: Stack(clipBehavior: Clip.none, children: [
              Icon(active ? filled : outline, size: 25, color: color),
              if (tab.badge > 0)
                Positioned(
                  left: 15,
                  top: -4,
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 18),
                    height: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: const Color(0xFFE0243A), borderRadius: BorderRadius.circular(9)),
                    child: Text(tab.badge > 99 ? '99+' : '${tab.badge}',
                        style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 11, height: 1, fontWeight: FontWeight.w700)),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 4),
            AnimatedOpacity(
              opacity: widget.compact ? 0 : 1,
              duration: Duration(milliseconds: still ? 0 : 160),
              child: Text(tab.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11, height: 1.2, fontWeight: FontWeight.w500)),
            ),
          ]),
        ),
      ),
    );
  }
}
