import 'package:flutter/material.dart';

/// Prominent animated top entry button for the AI assistant placed
/// above the name card in [ContentTemplateEditorPage] and [TemplateEditorPage].
class AiAssistantHeroCard extends StatefulWidget {
  final bool isSending;
  final String statusText;
  final int turnCount;
  final VoidCallback onTap;
  final String title;
  final String defaultSubtitle;

  const AiAssistantHeroCard({
    super.key,
    required this.isSending,
    required this.statusText,
    required this.turnCount,
    required this.onTap,
    this.title = 'AI 模板助手',
    this.defaultSubtitle = '对话生成、改编或优化内容模板',
  });

  @override
  State<AiAssistantHeroCard> createState() => _AiAssistantHeroCardState();
}

class _AiAssistantHeroCardState extends State<AiAssistantHeroCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmerCtrl;

  @override
  void initState() {
    super.initState();
    _shimmerCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..forward();
  }

  @override
  void didUpdateWidget(covariant AiAssistantHeroCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isSending && !widget.isSending) {
      _shimmerCtrl.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _shimmerCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final subtitle = widget.isSending
        ? widget.statusText
        : (widget.turnCount > 0
            ? '已对话 ${widget.turnCount} 轮 · 点击继续调整'
            : widget.defaultSubtitle);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: widget.onTap,
        child: AnimatedBuilder(
          animation: _shimmerCtrl,
          builder: (context, child) {
            final t = _shimmerCtrl.value;
            final beginX = -1.6 + t * 3.2;
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    cs.primary.withValues(alpha: 0.92),
                    Color.lerp(cs.primary, cs.tertiary, 0.45) ?? cs.primary,
                  ],
                ),
                boxShadow: [
                  BoxShadow(
                    color: cs.primary.withValues(alpha: 0.24),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                gradient: LinearGradient(
                  begin: Alignment(beginX, -0.4),
                  end: Alignment(beginX + 0.7, 0.4),
                  colors: [
                    Colors.white.withValues(alpha: 0.0),
                    Colors.white.withValues(alpha: 0.16),
                    Colors.white.withValues(alpha: 0.0),
                  ],
                ),
              ),
              child: child,
            );
          },
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: widget.isSending
                    ? const SizedBox(
                        width: 19,
                        height: 19,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(
                        Icons.auto_awesome,
                        color: Colors.white,
                        size: 22,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.white.withValues(alpha: 0.9),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.arrow_forward_ios_rounded,
                size: 16,
                color: Colors.white.withValues(alpha: 0.9),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
