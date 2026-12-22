import 'dart:async';
import 'dart:math';
import 'dart:ui' show DisplayFeature, DisplayFeatureType;

import 'package:bluebubbles/helpers/ui/theme_helpers.dart';
import 'package:bluebubbles/app/wrappers/stateful_boilerplate.dart';
import 'package:bluebubbles/app/wrappers/titlebar_wrapper.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:defer_pointer/defer_pointer.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

class TabletModeWrapper extends StatefulWidget {
  final Widget left;
  final Widget right;
  final double initialRatio;
  final double dividerWidth;
  final double minRatio;
  final double maxRatio;
  final bool allowResize;
  final double? minWidthLeft;
  final double? maxWidthLeft;
  final double dragMargin;

  const TabletModeWrapper({super.key,
    required this.left,
    required this.right,
    this.initialRatio = 0.5,
    this.allowResize = true,
    this.dividerWidth = 3.0,
    this.minRatio = 0,
    this.maxRatio = 1,
    this.minWidthLeft,
    this.maxWidthLeft,
    this.dragMargin = 5,
  }) : assert(initialRatio >= 0),
        assert(initialRatio <= 1),
        assert(minRatio >= 0),
        assert(maxRatio <= 1),
        assert(minRatio <= maxRatio);

  @override
  State<TabletModeWrapper> createState() => _TabletModeWrapperState();
}

class _TabletModeWrapperState extends OptimizedState<TabletModeWrapper> {
  static const double _minFoldPaneWidth = 200.0;

  //from 0-1
  late final RxDouble _ratio;
  StreamSubscription? _eventSub;
  Worker? _debounceWorker;
  double? _maxWidth;
  bool? altLayoutCache;
  bool _userResizedOnSoftFold = false;

  double _clampRatio(double val) => val.clamp(widget.minRatio, widget.maxRatio).toDouble();

  double get _width1 {
    final avail = max(0.0, _maxWidth ?? 0.0);
    final raw = max(
      min(_ratio.value * avail, widget.maxWidthLeft ?? double.infinity),
      widget.minWidthLeft ?? double.negativeInfinity,
    );
    return raw.clamp(0.0, avail).toDouble();
  }

  double get _width2 {
    final avail = max(0.0, _maxWidth ?? 0.0);
    return max(0.0, avail - _width1);
  }

  /// Finds a vertical hinge or fold that meaningfully divides the available width into two panes.
  DisplayFeature? _findVerticalFold(BuildContext context, BoxConstraints constraints) {
    final features = MediaQuery.maybeDisplayFeaturesOf(context);
    if (features == null || features.isEmpty) return null;
    for (final DisplayFeature feature in features) {
      final isFoldOrHinge = feature.type == DisplayFeatureType.fold || feature.type == DisplayFeatureType.hinge;
      if (!isFoldOrHinge) continue;
      final bounds = feature.bounds;
      final isVertical = bounds.height >= bounds.width;
      final leavesUsablePanes =
          bounds.left >= _minFoldPaneWidth && (constraints.maxWidth - bounds.right) >= _minFoldPaneWidth;
      if (isVertical && leavesUsablePanes) return feature;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _ratio = RxDouble(_clampRatio(ss.prefs.getDouble('splitRatio') ?? widget.initialRatio));
    _eventSub = eventDispatcher.stream.listen((event) {
      if (!mounted) return;
      if (event.item1 == 'split-refresh') {
        _ratio.value = _clampRatio(ss.prefs.getDouble('splitRatio') ?? _ratio.value);
        setState(() {});
      } else if (event.item1 == 'override-split' && event.item2 is num) {
        _ratio.value = _clampRatio((event.item2 as num).toDouble());
        setState(() {});
      }
    });
    _debounceWorker = debounce<double>(_ratio, (val) async {
      await ss.prefs.setDouble('splitRatio', val);
      eventDispatcher.emit('split-refresh', null);
    });
  }

  @override
  void dispose() {
    _eventSub?.cancel();
    _debounceWorker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!showAltLayout) {
      // this forcefully closes the chat controller if rotating from landscape -> portrait
      if ((altLayoutCache ?? false) && cm.activeChat != null) {
        altLayoutCache = false;
        cvc(cm.activeChat!.chat).close();
      }
      return TitleBarWrapper(child: widget.left);
    }
    altLayoutCache = true;
    return LayoutBuilder(
      builder: (context, BoxConstraints constraints) {
        final DisplayFeature? verticalFold = _findVerticalFold(context, constraints);
        if (verticalFold == null) {
          _userResizedOnSoftFold = false;
        }
        final bool hasPhysicalHinge = verticalFold != null &&
            (verticalFold.type == DisplayFeatureType.hinge || verticalFold.bounds.width > 0);
        final double dividerGap = (verticalFold != null && hasPhysicalHinge)
            ? max(verticalFold.bounds.width, widget.dividerWidth)
            : widget.dividerWidth;
        _maxWidth = max(0.0, constraints.maxWidth - dividerGap);
        final bool canResize = widget.allowResize && !hasPhysicalHinge;

        return DeferredPointerHandler(
          child: TitleBarWrapper(
          child: SizedBox(
            width: constraints.maxWidth,
            child: Obx(() {
              final bool snapToFold = verticalFold != null && (hasPhysicalHinge || !_userResizedOnSoftFold);
              final double leftWidth;
              final double rightWidth;
              if (snapToFold) {
                final double rawLeft = hasPhysicalHinge
                    ? verticalFold.bounds.left
                    : verticalFold.bounds.center.dx - (dividerGap / 2.0);
                leftWidth = rawLeft.clamp(0.0, _maxWidth!).toDouble();
                rightWidth = max(0.0, _maxWidth! - leftWidth);
              } else {
                leftWidth = _width1;
                rightWidth = _width2;
              }
              return Row(
                children: <Widget>[
                  SizedBox(
                    width: leftWidth,
                    child: widget.left,
                  ),
                  (canResize) ? Container(
                    width: dividerGap,
                    height: constraints.maxHeight,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          top: 0,
                          left: -widget.dragMargin,
                          right: -widget.dragMargin,
                          bottom: 0,
                          child: DeferPointer(child: MouseRegion(
                            cursor: SystemMouseCursors.resizeLeftRight,
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              child: Center(
                                child: Container(
                                  color: context.theme.colorScheme.properSurface,
                                  width: dividerGap,
                                ),
                              ),
                              onPanUpdate: (DragUpdateDetails details) {
                                if (_maxWidth == null || _maxWidth! <= 0) return;
                                final baseRatio = snapToFold
                                    ? (leftWidth / _maxWidth!)
                                    : _ratio.value;
                                if (verticalFold != null && !hasPhysicalHinge) {
                                  _userResizedOnSoftFold = true;
                                }
                                _ratio.value = _clampRatio(baseRatio + (details.delta.dx / _maxWidth!));
                                ns.listener.refresh();
                              },
                            ),
                          ))
                        )
                      ],
                    )
                  ) : Container(
                      width: dividerGap,
                      height: constraints.maxHeight,
                      color: context.theme.colorScheme.properSurface
                  ),
                  SizedBox(
                    width: rightWidth,
                    child: widget.right,
                  ),
                ],
              );
            }),
          ),
        ));
      },
    );
  }
}
