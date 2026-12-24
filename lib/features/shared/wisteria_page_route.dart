import 'dart:async';

import 'package:flutter/material.dart';

/// Resolves once [animation] finishes (or immediately if null/settled),
/// keeping heavy destination builds from janking page-route transitions.
Future<void> waitForRouteTransition(Animation<double>? animation) {
  if (animation == null ||
      animation.status == AnimationStatus.completed ||
      animation.status == AnimationStatus.dismissed) {
    return Future.value();
  }
  final completer = Completer<void>();
  void listener(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      animation.removeStatusListener(listener);
      if (!completer.isCompleted) completer.complete();
    }
  }

  animation.addStatusListener(listener);
  return completer.future;
}

/// Desktop-optimized smooth navigation page route transition.
/// Fades in combined with a subtle horizontal slide for a polished desktop experience.
class WisteriaPageRoute<T> extends PageRouteBuilder<T> {
  final Widget page;

  WisteriaPageRoute({required this.page})
    : super(
        pageBuilder: (context, animation, secondaryAnimation) => page,
        transitionDuration: const Duration(milliseconds: 260),
        reverseTransitionDuration: const Duration(milliseconds: 200),
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          final slideAnimation =
              Tween<Offset>(
                begin: const Offset(0.03, 0),
                end: Offset.zero,
              ).animate(
                CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
              );

          final fadeAnimation = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOut,
          );

          return SlideTransition(
            position: slideAnimation,
            child: FadeTransition(opacity: fadeAnimation, child: child),
          );
        },
      );
}
