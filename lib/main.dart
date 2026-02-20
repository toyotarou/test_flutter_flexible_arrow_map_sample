import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'utility/tile_provider.dart';

void main() => runApp(const MyApp());

/////////////////////////////////////////////////////////////////////////

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(debugShowCheckedModeBanner: false, home: MapArrowStationSamplePage());
  }
}

/////////////////////////////////////////////////////////////////////////

class MapArrowStationSamplePage extends StatefulWidget {
  const MapArrowStationSamplePage({super.key});

  @override
  State<MapArrowStationSamplePage> createState() => _MapArrowStationSamplePageState();
}

class _MapArrowStationSamplePageState extends State<MapArrowStationSamplePage> with SingleTickerProviderStateMixin {
  final MapController _mapController = MapController();

  final GlobalKey _stackKey = GlobalKey();
  final GlobalKey _mapKey = GlobalKey();

  final List<String> stations = <String>['上野', '品川', '東京', '渋谷', '新宿'];

  final Map<String, LatLng> stationLatLng = <String, LatLng>{
    '上野': const LatLng(35.714167, 139.777778),
    '品川': const LatLng(35.628471, 139.738760),
    '東京': const LatLng(35.681236, 139.767125),
    '渋谷': const LatLng(35.658034, 139.701636),
    '新宿': const LatLng(35.690921, 139.700258),
  };

  final Map<String, GlobalKey> _cardKeys = <String, GlobalKey>{};

  String? _selected;

  /// 矢印（stack座標）
  Offset? _fromPoint;
  Offset? _toPoint;

  /// ポリライン（GPS→駅）
  LatLng? _currentLatLng;
  StreamSubscription<Position>? _posSub;

  /// ポリライン上のラベル（stack座標）
  Offset? _polyLabelPoint;
  String? _polyLabelText;

  bool _recalcScheduled = false;

  /// ===== 矢印アニメ =====
  late final AnimationController _arrowCtrl;
  late final Animation<double> _arrowT;

  /////////////////////////////////////////////////////////////////////////////

  @override
  void initState() {
    super.initState();

    for (final String s in stations) {
      _cardKeys[s] = GlobalKey(debugLabel: 'card_$s');
    }

    _arrowCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 520));
    _arrowT = CurvedAnimation(parent: _arrowCtrl, curve: Curves.easeOutBack);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _initLocation();
      _recalcAll();
    });
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _arrowCtrl.dispose();
    super.dispose();
  }

  /////////////////////////////////////////////////////////////////////////////
  /// GPS初期化
  Future<void> _initLocation() async {
    if (!await Geolocator.isLocationServiceEnabled()) return;

    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;

    final Position p = await Geolocator.getCurrentPosition();
    _currentLatLng = LatLng(p.latitude, p.longitude);

    _posSub =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 10),
        ).listen((Position pos) {
          if (!mounted) return;
          setState(() => _currentLatLng = LatLng(pos.latitude, pos.longitude));
          _scheduleRecalc(); // 追従のみ（アニメは走らせない）
        });

    setState(() {});
  }

  /////////////////////////////////////////////////////////////////////////////

  void _onTapStation(String s) {
    final bool willSelect = _selected != s;

    setState(() {
      _selected = willSelect ? s : null;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _recalcAll();

      // ✅ タップで選択したときだけ「ビヨーン」
      if (willSelect) {
        _arrowCtrl.forward(from: 0);
      } else {
        _arrowCtrl.stop();
      }
    });
  }

  void _clear() {
    setState(() {
      _selected = null;
      _fromPoint = null;
      _toPoint = null;
      _polyLabelPoint = null;
      _polyLabelText = null;
    });
    _arrowCtrl.stop();
  }

  void _scheduleRecalc() {
    if (_recalcScheduled) return;
    _recalcScheduled = true;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _recalcScheduled = false;
      if (!mounted) return;
      _recalcAll(); // 地図操作やGPS更新で追従
    });
  }

  /////////////////////////////////////////////////////////////////////////////
  /// stack内の任意アンカー座標を取得
  Offset? _anchorInStack(GlobalKey key, {required Offset anchor}) {
    final BuildContext? targetCtx = key.currentContext;
    final BuildContext? stackCtx = _stackKey.currentContext;
    if (targetCtx == null || stackCtx == null) return null;

    final RenderBox? targetRo = targetCtx.findRenderObject() as RenderBox?;
    final RenderBox? stackRo = stackCtx.findRenderObject() as RenderBox?;
    if (targetRo == null || stackRo == null) return null;

    final Size size = targetRo.size;
    final Offset global = targetRo.localToGlobal(Offset(size.width * anchor.dx, size.height * anchor.dy));
    return stackRo.globalToLocal(global);
  }

  /////////////////////////////////////////////////////////////////////////////
  /// LatLng → stack座標
  Offset? _latLngToStackPoint(LatLng latLng) {
    final BuildContext? stackCtx = _stackKey.currentContext;
    final BuildContext? mapCtx = _mapKey.currentContext;
    if (stackCtx == null || mapCtx == null) return null;

    final RenderBox? stackRo = stackCtx.findRenderObject() as RenderBox?;
    final RenderBox? mapRo = mapCtx.findRenderObject() as RenderBox?;
    if (stackRo == null || mapRo == null) return null;

    final Offset mapTopLeftGlobal = mapRo.localToGlobal(Offset.zero);
    final Offset mapTopLeftInStack = stackRo.globalToLocal(mapTopLeftGlobal);

    final MapCamera camera = _mapController.camera;
    final math.Point<double> p = camera.latLngToScreenPoint(latLng);

    return mapTopLeftInStack + Offset(p.x, p.y);
  }

  /////////////////////////////////////////////////////////////////////////////
  /// 距離(m) → 表示文字
  String _formatMeters(double meters) {
    if (meters >= 1000) {
      final double km = meters / 1000.0;
      return '${km.toStringAsFixed(2)} km';
    }
    return '${meters.toStringAsFixed(0)} m';
  }

  /// 徒歩時間（分）: 80m/分（= 4.8km/h）
  String _formatWalkTime(double meters) {
    const double metersPerMinute = 80.0;
    final int minutes = (meters / metersPerMinute).ceil();
    if (minutes < 60) return '$minutes 分';
    final int h = minutes ~/ 60;
    final int m = minutes % 60;
    return '$h 時間 ${m}分';
  }

  /////////////////////////////////////////////////////////////////////////////
  /// ポリライン（GPS→駅）
  List<Polyline> _buildPolylines() {
    if (_currentLatLng == null || _selected == null) return <Polyline>[];
    final LatLng target = stationLatLng[_selected!]!;
    return <Polyline>[
      Polyline(points: <LatLng>[_currentLatLng!, target], strokeWidth: 4, color: Colors.blueAccent),
    ];
  }

  /////////////////////////////////////////////////////////////////////////////
  /// まとめて再計算（矢印＋ラベル）
  void _recalcAll() {
    _recalcArrowPoints();
    _recalcPolylineLabel();
  }

  /////////////////////////////////////////////////////////////////////////////
  /// 矢印の from/to を再計算（カードの辺から伸ばす）
  void _recalcArrowPoints() {
    if (_selected == null) {
      setState(() {
        _fromPoint = null;
        _toPoint = null;
      });
      return;
    }

    final LatLng? targetLatLng = stationLatLng[_selected!];
    if (targetLatLng == null) return;

    final Offset? to = _latLngToStackPoint(targetLatLng);
    if (to == null) return;

    final BuildContext? cardCtx = _cardKeys[_selected!]!.currentContext;
    final BuildContext? stackCtx = _stackKey.currentContext;
    if (cardCtx == null || stackCtx == null) return;

    final RenderBox cardRo = cardCtx.findRenderObject()! as RenderBox;
    final RenderBox stackRo = stackCtx.findRenderObject()! as RenderBox;

    // カード中心（stack座標）
    final Offset cardCenter = stackRo.globalToLocal(cardRo.localToGlobal(cardRo.size.center(Offset.zero)));

    // カード左右端（stack座標）
    final Offset cardLeft = stackRo.globalToLocal(cardRo.localToGlobal(Offset(0, cardRo.size.height * 0.5)));
    final Offset cardRight = stackRo.globalToLocal(
      cardRo.localToGlobal(Offset(cardRo.size.width, cardRo.size.height * 0.5)),
    );

    // チラつき防止マージン
    const double margin = 6.0;

    final bool isTargetRight = to.dx > cardRight.dx + margin;
    final bool isTargetLeft = to.dx < cardLeft.dx - margin;
    final bool isTargetAbove = to.dy < cardCenter.dy;

    final Offset anchor = isTargetRight
        ? const Offset(1.0, 0.5) // 右辺
        : isTargetLeft
        ? const Offset(0.0, 0.5) // 左辺
        : (isTargetAbove ? const Offset(0.5, 0.0) : const Offset(0.5, 1.0)); // 上辺/下辺

    final Offset? from = _anchorInStack(_cardKeys[_selected!]!, anchor: anchor);

    setState(() {
      _fromPoint = from;
      _toPoint = to;
    });
  }

  /////////////////////////////////////////////////////////////////////////////
  /// 「黒背景ラベル」をポリライン上（中点）に貼る
  void _recalcPolylineLabel() {
    if (_currentLatLng == null || _selected == null) {
      setState(() {
        _polyLabelPoint = null;
        _polyLabelText = null;
      });
      return;
    }

    final LatLng target = stationLatLng[_selected!]!;

    final double meters = Geolocator.distanceBetween(
      _currentLatLng!.latitude,
      _currentLatLng!.longitude,
      target.latitude,
      target.longitude,
    );
    final String label = '距離: ${_formatMeters(meters)}  /  徒歩: ${_formatWalkTime(meters)}';

    final Offset? a = _latLngToStackPoint(_currentLatLng!);
    final Offset? b = _latLngToStackPoint(target);
    if (a == null || b == null) return;

    final Offset mid = Offset((a.dx + b.dx) / 2, (a.dy + b.dy) / 2).translate(0, -14);

    setState(() {
      _polyLabelPoint = mid;
      _polyLabelText = label;
    });
  }

  /////////////////////////////////////////////////////////////////////////////

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('GPS→駅：ポリライン + ラベル + 矢印(ビヨーン)'),
        actions: <Widget>[
          IconButton(icon: const Icon(Icons.refresh), onPressed: _recalcAll),
          IconButton(icon: const Icon(Icons.clear), onPressed: _clear),
        ],
      ),
      body: SafeArea(
        child: Stack(
          key: _stackKey,
          children: <Widget>[
            Positioned.fill(
              child: FlutterMap(
                key: _mapKey,
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: stationLatLng['東京']!,
                  initialZoom: 12.5,
                  onPositionChanged: (_, __) => _scheduleRecalc(),
                ),
                children: <Widget>[
                  TileLayer(
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    tileProvider: CachedTileProvider(),
                    userAgentPackageName: 'com.example.app',
                  ),

                  // GPS→駅 ポリライン
                  PolylineLayer(polylines: _buildPolylines()),

                  MarkerLayer(
                    markers: <Marker>[
                      if (_currentLatLng != null)
                        Marker(point: _currentLatLng!, width: 26, height: 26, child: const _CurrentMarker()),
                      for (final String s in stations)
                        Marker(
                          point: stationLatLng[s]!,
                          width: 140,
                          height: 40,
                          child: _StationMarker(label: s, selected: _selected == s),
                        ),
                    ],
                  ),
                ],
              ),
            ),

            // 右端：駅カード縦並び
            Positioned(
              top: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: <Widget>[
                        for (final String s in stations) ...<Widget>[
                          _StationCard(
                            key: _cardKeys[s],
                            label: s,
                            selected: _selected == s,
                            onTap: () => _onTapStation(s),
                          ),
                          const SizedBox(height: 10),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // ポリライン上の黒背景ラベル
            if (_polyLabelPoint != null && _polyLabelText != null)
              Positioned(
                left: _polyLabelPoint!.dx,
                top: _polyLabelPoint!.dy,
                child: _InfoChip(text: _polyLabelText!),
              ),

            // 矢印（カード → 目的駅）ビヨーン
            IgnorePointer(
              child: AnimatedBuilder(
                animation: _arrowT,
                builder: (_, __) {
                  return CustomPaint(
                    size: Size.infinite,
                    painter: _ArrowPainter(
                      fromPoint: _fromPoint,
                      toPoint: _toPoint,
                      t: (_selected == null) ? 0.0 : _arrowT.value,
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/////////////////////////////////////////////////////////////////////////

class _StationCard extends StatelessWidget {
  const _StationCard({super.key, required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? Colors.yellowAccent : Colors.white,
      borderRadius: BorderRadius.circular(12),
      elevation: selected ? 6 : 2,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? Colors.black : Colors.black26, width: 2),
          ),
          child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
        ),
      ),
    );
  }
}

/////////////////////////////////////////////////////////////////////////

class _StationMarker extends StatelessWidget {
  const _StationMarker({required this.label, required this.selected});

  final String label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: selected ? Colors.orangeAccent : Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(width: 2),
      ),
      child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
    );
  }
}

/////////////////////////////////////////////////////////////////////////

class _CurrentMarker extends StatelessWidget {
  const _CurrentMarker();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.blueAccent,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 3),
      ),
    );
  }
}

/////////////////////////////////////////////////////////////////////////

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.75),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withOpacity(0.25)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(
          text,
          style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }
}

/////////////////////////////////////////////////////////////////////////

class _ArrowPainter extends CustomPainter {
  _ArrowPainter({required this.fromPoint, required this.toPoint, required this.t});

  final Offset? fromPoint;
  final Offset? toPoint;

  /// 0..1（線の伸び具合）
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    if (fromPoint == null || toPoint == null) return;

    // tで終点を補間（ビヨーン）
    final Offset tip = Offset.lerp(fromPoint, toPoint, t.clamp(0.0, 1.0))!;

    final Paint border = Paint()
      ..color = Colors.black
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.round;

    final Paint stroke = Paint()
      ..color = Colors.redAccent
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;

    // 本体
    canvas.drawLine(fromPoint!, tip, border);
    canvas.drawLine(fromPoint!, tip, stroke);

    // 頭：伸びきる直前は描かない（短いと不自然なので）
    if (t < 0.92) return;

    _drawHead(canvas, border, tip);
    _drawHead(canvas, stroke, tip);
  }

  void _drawHead(Canvas canvas, Paint paint, Offset tip) {
    final double angle = math.atan2(tip.dy - fromPoint!.dy, tip.dx - fromPoint!.dx);
    const double len = 22.0;
    const double ang = 0.65;

    final Offset p1 = Offset(tip.dx - len * math.cos(angle - ang), tip.dy - len * math.sin(angle - ang));
    final Offset p2 = Offset(tip.dx - len * math.cos(angle + ang), tip.dy - len * math.sin(angle + ang));

    canvas.drawLine(tip, p1, paint);
    canvas.drawLine(tip, p2, paint);
  }

  @override
  bool shouldRepaint(covariant _ArrowPainter oldDelegate) {
    return oldDelegate.fromPoint != fromPoint || oldDelegate.toPoint != toPoint || oldDelegate.t != t;
  }
}
