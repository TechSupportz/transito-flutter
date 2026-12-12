import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transito/widgets/common/app_symbol.dart';

/// The full-screen search layout shared by place and station search: a search field, a row of
/// chips under it, and [body] below.
class SearchShell extends StatelessWidget {
  const SearchShell({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.onClear,
    required this.chips,
    required this.body,
    this.hint = 'Search...',
    this.onSubmitted,
    this.textCapitalization = TextCapitalization.none,
    this.autocorrect = true,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback onClear;
  final List<Widget> chips;
  final Widget body;
  final String hint;
  final TextCapitalization textCapitalization;
  final bool autocorrect;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(
          shape: const RoundedRectangleBorder(),
          backgroundColor: scheme.surfaceContainerHigh,
          scrolledUnderElevation: 0,
          title: TextField(
            controller: controller,
            focusNode: focusNode,
            autofocus: true,
            onChanged: onChanged,
            onSubmitted: onSubmitted,
            keyboardType: TextInputType.text,
            textCapitalization: textCapitalization,
            autocorrect: autocorrect,
            decoration: InputDecoration(
              hintText: hint,
              isDense: false,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
            ),
            onTapOutside: (event) => focusNode.unfocus(),
          ),
          actions: [
            ListenableBuilder(
              listenable: controller,
              builder: (context, _) => AnimatedOpacity(
                duration: const Duration(milliseconds: 300),
                curve: Easing.standard,
                opacity: controller.text.isNotEmpty ? 1.0 : 0.0,
                child: IconButton(
                  icon: const AppSymbol(Symbols.clear_rounded),
                  onPressed: onClear,
                ),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh,
                borderRadius: const BorderRadius.only(
                  bottomLeft: Radius.circular(12),
                  bottomRight: Radius.circular(12),
                ),
              ),
              child: ShaderMask(
                shaderCallback: (Rect bounds) {
                  return const LinearGradient(
                    begin: Alignment(0.8, 0.0),
                    end: Alignment(1.0, 0.0),
                    colors: [Colors.white, Colors.transparent],
                    stops: [0.0, 1.0],
                  ).createShader(bounds);
                },
                blendMode: BlendMode.dstIn,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(bottom: 8, left: 16, right: 16),
                  child: Row(spacing: 8, mainAxisSize: MainAxisSize.max, children: chips),
                ),
              ),
            ),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }
}
