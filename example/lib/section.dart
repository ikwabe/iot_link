import 'package:flutter/material.dart';

/// A titled card that groups related controls.
class Section extends StatelessWidget {
  /// Creates a section.
  const Section({
    super.key,
    required this.title,
    required this.children,
    this.action,
  });

  /// The heading.
  final String title;

  /// An optional button shown next to the heading.
  final Widget? action;

  /// The section's content.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  ?action,
                ],
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}
