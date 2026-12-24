part of 'patient_analytics_page.dart';

Color _color(WisteriaColorPalette c, int index) {
  if (index == 0) return c.violet;
  return HSLColor.fromAHSL(
    1,
    (264 + index * 137.508) % 360,
    .50,
    c.dark ? .69 : .405,
  ).toColor();
}

class _Distribution extends StatelessWidget {
  final List<String> categories;
  final Map<String, int> counts;
  final Map<String, Color> colors;
  final int total;
  final String selected;
  final ValueChanged<String> onSelect;
  final bool stacked;
  const _Distribution({
    required this.categories,
    required this.counts,
    required this.colors,
    required this.total,
    required this.selected,
    required this.onSelect,
    required this.stacked,
  });

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    String percent(String name) =>
        '${(100 * counts[name]! / total).toStringAsFixed(1)}%';
    final slices = <Widget>[];
    var start = -math.pi / 2;
    for (final name in categories) {
      final angle = start;
      final sweep = counts[name]! / total * 2 * math.pi;
      start += sweep;
      slices.add(
        TweenAnimationBuilder<double>(
          key: ValueKey('slice-$name'),
          tween: Tween(
            begin: 0,
            end: selected == name && categories.length > 1 ? 10 : 0,
          ),
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          builder: (context, distance, child) =>
              ClipPath(clipper: _Slice(angle, sweep, distance), child: child),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: WisteriaTooltip(
              message: '$name · ${counts[name]} (${percent(name)})',
              child: GestureDetector(
                onTap: () => onSelect(name),
                child: ColoredBox(color: colors[name]!),
              ),
            ),
          ),
        ),
      );
    }
    final donut = RepaintBoundary(
      child: SizedBox.square(
        dimension: 164,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ...slices,
            IgnorePointer(
              child: Center(
                child: SizedBox(
                  width: 82,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '$total',
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.bold,
                            color: c.textPrimary,
                          ),
                        ),
                        Text('Total exams', style: c.label),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    Widget cells(Widget name, String count, String share) => Row(
      children: [
        Expanded(child: name),
        SizedBox(
          width: 48,
          child: Text(
            count,
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        SizedBox(
          width: 64,
          child: Text(
            share,
            textAlign: TextAlign.end,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
    final legend = Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: DefaultTextStyle.merge(
              style: c.label,
              child: cells(
                const Text(
                  'Category',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                'Exams',
                'Share',
              ),
            ),
          ),
          Divider(height: 1, color: c.border),
          Flexible(
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                children: [
                  for (final name in categories)
                    Material(
                      color: name == selected
                          ? c.violet.withValues(alpha: .09)
                          : Colors.transparent,
                      child: InkWell(
                        onTap: () => onSelect(name),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 9,
                          ),
                          child: DefaultTextStyle.merge(
                            style: TextStyle(
                              fontSize: 12.5,
                              color: c.textPrimary,
                              fontWeight: selected == name
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                            child: cells(
                              Row(
                                children: [
                                  Icon(
                                    Icons.circle,
                                    size: 9,
                                    color: colors[name],
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: WisteriaTooltip(
                                      message: name,
                                      child: Text(
                                        name,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              '${counts[name]}',
                              percent(name),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return Container(
      decoration: c.frame,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Screening distribution', style: c.heading),
          const SizedBox(height: 6),
          Expanded(
            child: Flex(
              direction: stacked ? Axis.vertical : Axis.horizontal,
              children: [
                donut,
                SizedBox(width: 14, height: stacked ? 12 : 0),
                legend,
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Counts reflect screenings, including normal results. They do not indicate disease prevalence.',
            style: c.label,
          ),
        ],
      ),
    );
  }
}

class _Slice extends CustomClipper<Path> {
  final double start, sweep, distance;
  _Slice(this.start, this.sweep, this.distance);
  @override
  Path getClip(Size size) {
    final center =
        size.center(Offset.zero) +
        Offset.fromDirection(start + sweep / 2, distance);
    Rect circle(double inset) =>
        Rect.fromCircle(center: center, radius: size.shortestSide / 2 - inset);
    if (sweep >= 2 * math.pi) {
      return Path()
        ..fillType = PathFillType.evenOdd
        ..addOval(circle(11))
        ..addOval(circle(35));
    }
    return Path()
      ..arcTo(circle(11), start, sweep, true)
      ..arcTo(circle(35), start + sweep, -sweep, false)
      ..close();
  }

  @override
  bool shouldReclip(_Slice old) =>
      old.start != start || old.sweep != sweep || old.distance != distance;
}

class _Confidence extends StatelessWidget {
  final List<Screening> points;
  final List<String> categories;
  final String selected;
  final Map<String, String> models;
  final String? model;
  final ValueChanged<String> onSelect, onModel;
  const _Confidence({
    required this.points,
    required this.categories,
    required this.selected,
    required this.onSelect,
    required this.models,
    required this.model,
    required this.onModel,
  });

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    final classes =
        points.map((s) => s.prediction ?? 'Unlabelled').toSet().toList()
          ..sort();
    return Container(
      decoration: c.frame,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text('Model confidence', style: c.heading),
              _Choice(
                title: 'Plot category',
                width: 200,
                value: selected,
                items: {for (final k in categories) k: k},
                onChange: onSelect,
              ),
            ],
          ),
          const SizedBox(height: 5),
          if (models.length > 1)
            _Choice(
              title: 'Model',
              width: double.infinity,
              value: model!,
              items: models,
              onChange: onModel,
            )
          else if (model != null)
            WisteriaTooltip(
              message: models[model]!,
              child: Text(
                models[model]!,
                style: c.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (points.isEmpty)
            Expanded(
              child: Center(
                child: Text(
                  'No successful model scores for this selection.',
                  style: c.label,
                ),
              ),
            )
          else ...[
            Expanded(
              child: RepaintBoundary(
                child: _Plot(
                  key: ValueKey(model),
                  points: points,
                  classes: classes,
                ),
              ),
            ),
            SizedBox(
              height: 24,
              child: SingleChildScrollView(
                primary: false,
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final (index, name) in classes.indexed) ...[
                      _marker(c, index),
                      const SizedBox(width: 5),
                      Text(name, style: c.label.copyWith(color: c.textPrimary)),
                      const SizedBox(width: 16),
                    ],
                  ],
                ),
              ),
            ),
          ],
          Text(
            'Confidence describes the model’s prediction only. It does not measure severity, recovery or diagnostic certainty.',
            style: c.label,
          ),
        ],
      ),
    );
  }
}

Widget _marker(WisteriaColorPalette c, int index) {
  const shapes = [
    Icons.circle,
    Icons.square,
    Icons.change_history_rounded,
    Icons.diamond,
    Icons.add,
    Icons.close,
    Icons.hexagon,
  ];
  return Icon(shapes[index % shapes.length], size: 15, color: _color(c, index));
}

class _Plot extends StatelessWidget {
  final List<Screening> points;
  final List<String> classes;
  const _Plot({super.key, required this.points, required this.classes});

  String _tooltip(Screening point) {
    final d = point.exam.examinationDate;
    return '${_date(d)}  ${_time(d)}\nPrediction: ${point.prediction ?? 'Unavailable'}\n'
        'Model: ${point.model}\nVersion: ${point.version ?? 'Unavailable'}\nConfidence: ${point.confidenceLabel}';
  }

  @override
  Widget build(BuildContext context) {
    final c = WisteriaColors.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        const top = 14.0;
        final height = math.max(0.0, box.maxHeight - 54);
        final axisStyle = c.label.copyWith(fontSize: 11);
        final scale = MediaQuery.textScalerOf(context).scale(11) / 11;
        final labelWidth = 48 * scale;
        final width = math.max(
          box.maxWidth - labelWidth,
          math.max(112 * scale, 112 * scale + 30 * (points.length - 1)),
        );
        final step = (width - 112 * scale) / math.max(1, points.length - 1);
        double x(int i) =>
            points.length == 1 ? width / 2 : 56 * scale + step * i;
        final interval = (110 * scale / math.max(1, step)).ceil();
        String tick(int i) {
          final date = points[i].exam.examinationDate;
          final repeated =
              (i > 0 &&
                  DateUtils.isSameDay(
                    points[i - 1].exam.examinationDate,
                    date,
                  )) ||
              (i + 1 < points.length &&
                  DateUtils.isSameDay(
                    points[i + 1].exam.examinationDate,
                    date,
                  ));
          return repeated ? '${_date(date)}  ${_time(date)}' : _date(date);
        }

        return Row(
          children: [
            SizedBox(
              width: labelWidth,
              child: Stack(
                children: [
                  for (int i = 0; i <= 4; i++)
                    Positioned(
                      right: 8,
                      top: top + height * i / 4 - 8 * scale,
                      child: Text('${100 - 25 * i}%', style: axisStyle),
                    ),
                ],
              ),
            ),
            Expanded(
              child: _HorizontalViewport(
                child: SizedBox(
                  width: width,
                    child: Stack(
                      children: [
                        for (int i = 0; i <= 4; i++)
                          Positioned(
                            top: top + height * i / 4,
                            left: 0,
                            right: 0,
                            child: Container(height: 1, color: c.borderSubtle),
                          ),
                        Positioned(
                          top: top,
                          left: 0,
                          height: height,
                          child: Container(width: 1, color: c.border),
                        ),
                        if (points.length >= 2)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _ConfidenceLinePainter(
                                  offsets: [
                                    for (final (i, point) in points.indexed)
                                      Offset(
                                        x(i),
                                        top + height * (1 - point.confidence!),
                                      ),
                                  ],
                                  color: c.violet.withValues(alpha: .42),
                                ),
                              ),
                            ),
                          ),
                        for (final (i, point) in points.indexed) ...[
                        Positioned(
                          left: x(i) - 13,
                          top: top + height * (1 - point.confidence!) - 13,
                          child: WisteriaTooltip(
                            message: _tooltip(point),
                            waitDuration: const Duration(milliseconds: 150),
                            child: SizedBox.square(
                              key: ValueKey('point-${point.exam.id}'),
                              dimension: 26,
                              child: Center(
                                child: _marker(
                                  c,
                                  classes.indexOf(
                                    point.prediction ?? 'Unlabelled',
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (i == points.length - 1 ||
                            (i % interval == 0 &&
                                points.length - 1 - i >= interval))
                          Positioned(
                            left: x(i) - 55 * scale,
                            top: top + height + 9,
                            width: 110 * scale,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                tick(i),
                                style: axisStyle,
                                maxLines: 1,
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ConfidenceLinePainter extends CustomPainter {
  final List<Offset> offsets;
  final Color color;
  _ConfidenceLinePainter({required this.offsets, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    if (offsets.length < 2) return;
    final path = Path()..moveTo(offsets.first.dx, offsets.first.dy);
    for (final pt in offsets.skip(1)) {
      path.lineTo(pt.dx, pt.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_ConfidenceLinePainter old) =>
      old.offsets != offsets || old.color != color;
}
