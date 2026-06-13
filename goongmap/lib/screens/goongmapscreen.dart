import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:maplibre_gl/maplibre_gl.dart';

import '../services/goongmapservice.dart';
import 'package:geolocator/geolocator.dart';

class GoongMapScreen extends StatefulWidget {
  const GoongMapScreen({super.key});

  @override
  State<GoongMapScreen> createState() => _GoongMapScreenState();
}

class _GoongMapScreenState extends State<GoongMapScreen> {
  final String mapTileKey = 'FLbT8e0e397WFTFXYPCMszh5M0ne8dD28KZDqwp4';
  final String goongApiKey = 'UBltZfRtnZOwkDS6xuaozaG5P2mHjtbFHb75qO1i';

  late final GoongMapService goongMapService;

  MapLibreMapController? mapController;

  final TextEditingController startController = TextEditingController();
  final TextEditingController endController = TextEditingController();

  List<dynamic> suggestions = [];
  String activeInput = '';

  LatLng? startLatLng;
  LatLng? endLatLng;

  Symbol? startSymbol;
  Symbol? endSymbol;
  Symbol? motorbikeSymbol;

  Circle? userLocationCircle;

  Line? routeLine;

  List<LatLng> routePoints = [];
  List<double> routeCumulativeDistanceKm = [];

  String distanceText = '';
  String durationText = '';

  double totalDistanceKm = 0;
  double traveledDistanceKm = 0;
  double currentSpeedKmh = 0;

  final double fakeSpeedKmh = 35;

  bool isLoadingRoute = false;
  bool isTripStarted = false;
  bool isRealTrip = false; // Phân biệt đi thật hay mô phỏng
  bool isMotorbikeIconLoaded = false;
  bool isMapStyleLoaded = false;

  Completer<void>? _styleLoadedCompleter;
  Uint8List? _motorbikeImageBytes;
  Timer? _mapLoadTimer;

  static const double _motorbikeIconSize = 0.22;
  static const String _motorbikeIconAnchor = 'center';
  static const double _motorbikeLookAheadKm = 0.03;
  static const LatLng _defaultMapCenter = LatLng(10.762622, 106.660172);

  Timer? tripTimer; // Dành cho mô phỏng
  StreamSubscription<Position>? positionStream; // Dành cho đi thực tế
  LatLng? lastRealPosition; // Lưu tọa độ GPS lần cập nhật trước

  LatLng get searchBiasLocation {
    return startLatLng ?? endLatLng ?? _defaultMapCenter;
  }

  @override
  void initState() {
    super.initState();

    _styleLoadedCompleter = Completer<void>();
    _preloadMotorbikeIcon();

    goongMapService = GoongMapService(goongApiKey: goongApiKey);

    _checkMapNetwork();
    _mapLoadTimer = Timer(const Duration(seconds: 20), () {
      if (!isMapStyleLoaded && mounted) {
        showMessage(
          'Bản đồ chưa tải được. Thử Cold Boot emulator hoặc chạy trên điện thoại thật.',
        );
      }
    });
  }

  Future<void> _checkMapNetwork() async {
    final styleUrl =
        'https://tiles.goong.io/assets/goong_map_web.json?api_key=$mapTileKey';

    try {
      final response = await http
          .head(Uri.parse(styleUrl))
          .timeout(const Duration(seconds: 10));

      if (response.statusCode >= 400 && mounted) {
        showMessage(
          'Goong trả về lỗi ${response.statusCode}. Kiểm tra Map Tile Key.',
        );
      }
    } catch (_) {
      if (mounted) {
        showMessage(
          'Emulator/thiết bị không có internet. Bản đồ cần mạng để tải tiles.',
        );
      }
    }
  }

  Future<void> _preloadMotorbikeIcon() async {
    try {
      final ByteData bytes = await rootBundle.load(
        'assets/images/motorbike.png',
      );
      _motorbikeImageBytes = bytes.buffer.asUint8List();
    } catch (_) {
      // Icon will be loaded again when starting the trip.
    }
  }

  Future<bool> waitForMapStyle({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (isMapStyleLoaded) {
      return true;
    }

    final completer = _styleLoadedCompleter;
    if (completer == null) {
      return false;
    }

    try {
      await completer.future.timeout(timeout);
      return isMapStyleLoaded;
    } catch (_) {
      return false;
    }
  }

  Future<void> loadMotorbikeIcon() async {
    if (mapController == null || isMotorbikeIconLoaded) {
      return;
    }

    if (!isMapStyleLoaded) {
      final ready = await waitForMapStyle();
      if (!ready) {
        return;
      }
    }

    try {
      final Uint8List imageBytes =
          _motorbikeImageBytes ??
          (await rootBundle.load(
            'assets/images/motorbike.png',
          )).buffer.asUint8List();

      await mapController!.addImage('motorbike-icon', imageBytes);

      isMotorbikeIconLoaded = true;
    } catch (e) {
      showMessage(
        'Không load được ảnh xe máy. Kiểm tra assets/images/motorbike.png và pubspec.yaml',
      );
    }
  }

  Future<void> searchPlace(String input, String type) async {
    if (input.trim().isEmpty) {
      setState(() {
        suggestions = [];
      });
      return;
    }

    activeInput = type;

    try {
      final result = await goongMapService.searchPlace(
        input,
        location: searchBiasLocation,
      );

      setState(() {
        suggestions = result;
      });
    } catch (e) {
      showMessage(e.toString());
    }
  }

  Future<void> selectPlace(dynamic place) async {
    try {
      final result = await goongMapService.getPlaceDetail(place);

      if (result == null) return;

      if (activeInput == 'start') {
        startController.text = result.description;
        startLatLng = result.latLng;

        await addStartMarker(result.latLng);
      } else {
        endController.text = result.description;
        endLatLng = result.latLng;

        await addEndMarker(result.latLng);
      }

      setState(() {
        suggestions = [];
      });

      mapController?.animateCamera(
        CameraUpdate.newLatLngZoom(result.latLng, 15),
      );
    } catch (e) {
      showMessage(e.toString());
    }
  }

  Future<void> autoSelectFirstPlace(String input, String type) async {
    try {
      final result = await goongMapService.autoSelectFirstPlace(
        input,
        location: searchBiasLocation,
      );

      if (result == null) return;

      if (type == 'start') {
        startController.text = result.description;
        startLatLng = result.latLng;

        await addStartMarker(result.latLng);
      } else {
        endController.text = result.description;
        endLatLng = result.latLng;

        await addEndMarker(result.latLng);
      }
    } catch (e) {
      showMessage(e.toString());
    }
  }

  Future<void> addStartMarker(LatLng latLng) async {
    if (!await waitForMapStyle()) return;

    if (startSymbol != null) {
      await mapController?.removeSymbol(startSymbol!);
    }

    startSymbol = await mapController?.addSymbol(
      SymbolOptions(
        geometry: latLng,
        iconImage: 'marker-15',
        iconSize: 1.5,
        textField: 'Điểm đi',
        textOffset: const Offset(0, 1.5),
      ),
    );
  }

  Future<void> addEndMarker(LatLng latLng) async {
    if (!await waitForMapStyle()) return;

    if (endSymbol != null) {
      await mapController?.removeSymbol(endSymbol!);
    }

    endSymbol = await mapController?.addSymbol(
      SymbolOptions(
        geometry: latLng,
        iconImage: 'marker-15',
        iconSize: 1.5,
        textField: 'Điểm đến',
        textOffset: const Offset(0, 1.5),
      ),
    );
  }

  Future<void> hideStartMarkerForTrip() async {
    if (startSymbol != null) {
      await mapController?.removeSymbol(startSymbol!);
      startSymbol = null;
    }
    if (userLocationCircle != null) {
      await mapController?.removeCircle(userLocationCircle!);
      userLocationCircle = null;
    }
  }

  Future<void> restoreStartMarker() async {
    if (startLatLng != null && startSymbol == null) {
      await addStartMarker(startLatLng!);
    }
  }

  Future<void> drawRoute() async {
    setState(() {
      isLoadingRoute = true;
    });

    tripTimer?.cancel();
    positionStream?.cancel();

    try {
      if (!await waitForMapStyle()) {
        showMessage('Bản đồ đang tải, vui lòng thử lại sau giây lát');
        return;
      }

      if (startLatLng == null && startController.text.trim().isNotEmpty) {
        await autoSelectFirstPlace(startController.text.trim(), 'start');
      }

      if (endLatLng == null && endController.text.trim().isNotEmpty) {
        await autoSelectFirstPlace(endController.text.trim(), 'end');
      }

      if (startLatLng == null || endLatLng == null) {
        showMessage(
          'Không xác định được địa điểm. Hãy chọn từ danh sách gợi ý bên dưới',
        );
        return;
      }

      final routeResult = await goongMapService.getDirection(
        startLatLng: startLatLng!,
        endLatLng: endLatLng!,
      );

      routePoints = routeResult.points;
      routeCumulativeDistanceKm = buildCumulativeDistances(routePoints);

      totalDistanceKm = routeCumulativeDistanceKm.isEmpty
          ? 0
          : routeCumulativeDistanceKm.last;

      traveledDistanceKm = 0;
      currentSpeedKmh = 0;
      isTripStarted = false;

      if (motorbikeSymbol != null) {
        await mapController?.removeSymbol(motorbikeSymbol!);
        motorbikeSymbol = null;
      }

      if (routeLine != null) {
        await mapController?.removeLine(routeLine!);
      }

      routeLine = await mapController?.addLine(
        LineOptions(
          geometry: goongMapService.simplifyRoutePoints(routePoints),
          lineWidth: 5,
          lineOpacity: 0.9,
        ),
      );

      setState(() {
        distanceText = routeResult.distanceText;
        durationText = routeResult.durationText;
        suggestions = [];
      });

      zoomToRoute();
    } catch (e) {
      showMessage(e.toString());
    } finally {
      if (mounted) {
        setState(() {
          isLoadingRoute = false;
        });
      }
    }
  }

  // --- HÀM MỚI: CHUYẾN ĐI THỰC TẾ (LẮNG NGHE GPS LIÊN TỤC) ---
  Future<void> startRealTrip() async {
    if (routePoints.isEmpty) {
      showMessage('Bạn cần tìm đường trước khi bắt đầu chuyến đi');
      return;
    }

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      showMessage('Vui lòng bật định vị (GPS) trên thiết bị!');
      await Geolocator.openLocationSettings();
      return;
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      showMessage('Quyền vị trí bị từ chối vĩnh viễn. Đang mở cài đặt App...');
      await Geolocator.openAppSettings();
      return;
    }
    if (permission == LocationPermission.denied) return;

    await loadMotorbikeIcon();
    if (!isMotorbikeIconLoaded) return;

    tripTimer?.cancel();
    positionStream?.cancel();

    traveledDistanceKm = 0;
    currentSpeedKmh = 0;
    lastRealPosition = null;

    setState(() {
      isTripStarted = true;
      isRealTrip = true;
    });

    await hideStartMarkerForTrip();

    // Lấy vị trí ban đầu
    final initialPos = await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
    );
    lastRealPosition = LatLng(initialPos.latitude, initialPos.longitude);

    if (motorbikeSymbol != null) {
      await mapController?.removeSymbol(motorbikeSymbol!);
    }

    motorbikeSymbol = await mapController?.addSymbol(
      _buildMotorbikeSymbolOptions(lastRealPosition!, initialPos.heading),
    );

    mapController?.animateCamera(
      CameraUpdate.newLatLngZoom(lastRealPosition!, 17),
    );

    // Lắng nghe thay đổi vị trí liên tục
    positionStream =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 2, // Chỉ cập nhật khi đi được 2 mét để tránh nhiễu
          ),
        ).listen((Position position) async {
          final newPosition = LatLng(position.latitude, position.longitude);

          if (lastRealPosition != null) {
            final double distanceAdd = calculateDistanceKm(
              lastRealPosition!.latitude,
              lastRealPosition!.longitude,
              newPosition.latitude,
              newPosition.longitude,
            );
            traveledDistanceKm += distanceAdd;
          }

          // position.speed trả về mét/giây. Nhân 3.6 ra km/h
          currentSpeedKmh = position.speed * 3.6;
          if (currentSpeedKmh < 0) currentSpeedKmh = 0;

          // Tính góc quay của xe
          double bearing = position.heading;
          if (bearing <= 0 && lastRealPosition != null) {
            bearing = calculateBearing(
              lastRealPosition!.latitude,
              lastRealPosition!.longitude,
              newPosition.latitude,
              newPosition.longitude,
            );
          }

          if (motorbikeSymbol != null) {
            await mapController?.updateSymbol(
              motorbikeSymbol!,
              _buildMotorbikeSymbolOptions(newPosition, bearing),
            );
          }

          // Camera đi theo xe
          mapController?.animateCamera(CameraUpdate.newLatLng(newPosition));

          lastRealPosition = newPosition;

          // Cập nhật lại Text hiển thị
          if (mounted) setState(() {});
        });
  }

  // --- HÀM CŨ: CHUYẾN ĐI MÔ PHỎNG ---
  Future<void> startTripSimulation() async {
    if (routePoints.isEmpty) return;

    await loadMotorbikeIcon();
    if (!isMotorbikeIconLoaded) return;

    tripTimer?.cancel();
    positionStream?.cancel();

    traveledDistanceKm = 0;
    currentSpeedKmh = fakeSpeedKmh;

    setState(() {
      isTripStarted = true;
      isRealTrip = false;
    });

    final LatLng firstPoint = routePoints.first;

    if (motorbikeSymbol != null) {
      await mapController?.removeSymbol(motorbikeSymbol!);
    }

    await hideStartMarkerForTrip();

    motorbikeSymbol = await mapController?.addSymbol(
      _buildMotorbikeSymbolOptions(firstPoint, getBearingAtDistance(0)),
    );

    mapController?.animateCamera(CameraUpdate.newLatLngZoom(firstPoint, 17));

    const int intervalMs = 300;

    tripTimer = Timer.periodic(const Duration(milliseconds: intervalMs), (
      timer,
    ) async {
      final double distancePerTickKm = fakeSpeedKmh * intervalMs / 3600000;

      traveledDistanceKm += distancePerTickKm;

      if (traveledDistanceKm >= totalDistanceKm) {
        traveledDistanceKm = totalDistanceKm;
        currentSpeedKmh = 0;

        final LatLng lastPoint = routePoints.last;

        if (motorbikeSymbol != null) {
          await mapController?.updateSymbol(
            motorbikeSymbol!,
            _buildMotorbikeSymbolOptions(
              lastPoint,
              getBearingAtDistance(totalDistanceKm),
            ),
          );
        }

        mapController?.animateCamera(CameraUpdate.newLatLng(lastPoint));
        timer.cancel();
        await restoreStartMarker();

        setState(() {
          isTripStarted = false;
        });

        showMessage('Đã đến điểm đến');
        return;
      }

      final LatLng currentPosition = getPositionByDistance(traveledDistanceKm);

      if (motorbikeSymbol != null) {
        await mapController?.updateSymbol(
          motorbikeSymbol!,
          _buildMotorbikeSymbolOptions(
            currentPosition,
            getBearingAtDistance(traveledDistanceKm),
          ),
        );
      }

      mapController?.animateCamera(CameraUpdate.newLatLng(currentPosition));
      setState(() {});
    });
  }

  List<double> buildCumulativeDistances(List<LatLng> points) {
    final List<double> cumulative = [];
    if (points.isEmpty) return cumulative;

    double total = 0;
    cumulative.add(0);

    for (int i = 0; i < points.length - 1; i++) {
      final double segmentDistance = calculateDistanceKm(
        points[i].latitude,
        points[i].longitude,
        points[i + 1].latitude,
        points[i + 1].longitude,
      );

      total += segmentDistance;
      cumulative.add(total);
    }
    return cumulative;
  }

  LatLng getPositionByDistance(double distanceKm) {
    if (routePoints.isEmpty) {
      return const LatLng(10.762622, 106.660172);
    }

    if (distanceKm <= 0) return routePoints.first;
    if (distanceKm >= totalDistanceKm) return routePoints.last;

    for (int i = 0; i < routeCumulativeDistanceKm.length - 1; i++) {
      final double startDistance = routeCumulativeDistanceKm[i];
      final double endDistance = routeCumulativeDistanceKm[i + 1];

      if (distanceKm >= startDistance && distanceKm <= endDistance) {
        final LatLng startPoint = routePoints[i];
        final LatLng endPoint = routePoints[i + 1];

        final double segmentLength = endDistance - startDistance;

        if (segmentLength == 0) return endPoint;

        final double ratio = (distanceKm - startDistance) / segmentLength;

        final double lat =
            startPoint.latitude +
            (endPoint.latitude - startPoint.latitude) * ratio;

        final double lng =
            startPoint.longitude +
            (endPoint.longitude - startPoint.longitude) * ratio;

        return LatLng(lat, lng);
      }
    }
    return routePoints.last;
  }

  SymbolOptions _buildMotorbikeSymbolOptions(LatLng position, double bearing) {
    return SymbolOptions(
      geometry: position,
      iconImage: 'motorbike-icon',
      iconSize: _motorbikeIconSize,
      iconAnchor: _motorbikeIconAnchor,
      iconRotate: bearing - 90,
      zIndex: 10,
    );
  }

  double getBearingAtDistance(double distanceKm) {
    if (routePoints.length < 2) return 0;

    final LatLng from = getPositionByDistance(distanceKm);
    final LatLng to = getPositionByDistance(
      min(distanceKm + _motorbikeLookAheadKm, totalDistanceKm),
    );

    if (from.latitude != to.latitude || from.longitude != to.longitude) {
      return calculateBearing(
        from.latitude,
        from.longitude,
        to.latitude,
        to.longitude,
      );
    }

    if (distanceKm <= 0) {
      return calculateBearing(
        routePoints[0].latitude,
        routePoints[0].longitude,
        routePoints[1].latitude,
        routePoints[1].longitude,
      );
    }

    final int lastIndex = routePoints.length - 1;
    return calculateBearing(
      routePoints[lastIndex - 1].latitude,
      routePoints[lastIndex - 1].longitude,
      routePoints[lastIndex].latitude,
      routePoints[lastIndex].longitude,
    );
  }

  double calculateBearing(double lat1, double lon1, double lat2, double lon2) {
    final double dLon = degreesToRadians(lon2 - lon1);
    final double lat1Rad = degreesToRadians(lat1);
    final double lat2Rad = degreesToRadians(lat2);

    final double y = sin(dLon) * cos(lat2Rad);
    final double x =
        cos(lat1Rad) * sin(lat2Rad) - sin(lat1Rad) * cos(lat2Rad) * cos(dLon);

    final double bearingRad = atan2(y, x);
    return (bearingRad * 180 / pi + 360) % 360;
  }

  double calculateDistanceKm(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const double earthRadiusKm = 6371;

    final double dLat = degreesToRadians(lat2 - lat1);
    final double dLon = degreesToRadians(lon2 - lon1);

    final double a =
        sin(dLat / 2) * sin(dLat / 2) +
        cos(degreesToRadians(lat1)) *
            cos(degreesToRadians(lat2)) *
            sin(dLon / 2) *
            sin(dLon / 2);

    final double c = 2 * atan2(sqrt(a), sqrt(1 - a));
    return earthRadiusKm * c;
  }

  double degreesToRadians(double degrees) {
    return degrees * pi / 180;
  }

  void zoomToRoute() {
    if (startLatLng == null || endLatLng == null) return;

    mapController?.animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(
            min(startLatLng!.latitude, endLatLng!.latitude),
            min(startLatLng!.longitude, endLatLng!.longitude),
          ),
          northeast: LatLng(
            max(startLatLng!.latitude, endLatLng!.latitude),
            max(startLatLng!.longitude, endLatLng!.longitude),
          ),
        ),
        left: 50,
        top: 190,
        right: 50,
        bottom: 90,
      ),
    );
  }

  void zoomIn() {
    mapController?.animateCamera(CameraUpdate.zoomIn());
  }

  void zoomOut() {
    mapController?.animateCamera(CameraUpdate.zoomOut());
  }

  Future<void> stopTrip() async {
    tripTimer?.cancel();
    positionStream?.cancel();

    await restoreStartMarker();

    setState(() {
      isTripStarted = false;
      currentSpeedKmh = 0;
    });
  }

  Future<void> _getCurrentLocationForStart() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      showMessage('Vui lòng bật định vị (GPS) trên thiết bị!');
      await Geolocator.openLocationSettings();
      return;
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.deniedForever) {
      showMessage('Quyền vị trí bị từ chối vĩnh viễn. Đang mở cài đặt App...');
      await Geolocator.openAppSettings();
      return;
    }

    if (permission == LocationPermission.denied) {
      showMessage('Bạn cần cấp quyền để sử dụng chức năng này.');
      return;
    }

    showMessage('Đang lấy vị trí hiện tại...');

    try {
      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );
      final target = LatLng(position.latitude, position.longitude);

      startLatLng = target;

      final address = await goongMapService.reverseGeocode(target);
      startController.text = address;

      await addStartMarker(target);

      if (userLocationCircle != null) {
        await mapController?.removeCircle(userLocationCircle!);
      }

      userLocationCircle = await mapController?.addCircle(
        CircleOptions(
          geometry: target,
          circleColor: '#2196F3',
          circleRadius: 10,
          circleStrokeWidth: 3,
          circleStrokeColor: '#FFFFFF',
        ),
      );

      mapController?.animateCamera(CameraUpdate.newLatLngZoom(target, 16.5));
    } catch (e) {
      showMessage('Lỗi khi lấy vị trí: $e');
    }
  }

  void showMessage(String message) {
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message.replaceAll('Exception: ', ''))),
    );
  }

  @override
  void dispose() {
    _mapLoadTimer?.cancel();
    tripTimer?.cancel();
    positionStream?.cancel(); // Đừng quên dọn dẹp bộ nhớ GPS
    startController.dispose();
    endController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final String styleUrl =
        'https://tiles.goong.io/assets/goong_map_web.json?api_key=$mapTileKey';

    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(title: const Text('Demo Bản Đồ Goong')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: buildSearchPanelContent(),
          ),
          Expanded(
            child: Stack(
              children: [
                MapLibreMap(
                  styleString: styleUrl,
                  initialCameraPosition: const CameraPosition(
                    target: LatLng(10.762622, 106.660172),
                    zoom: 13,
                  ),
                  translucentTextureSurface: true,
                  onMapCreated: (controller) {
                    mapController = controller;
                  },
                  onStyleLoadedCallback: () {
                    _mapLoadTimer?.cancel();
                    isMapStyleLoaded = true;
                    final completer = _styleLoadedCompleter;
                    if (completer != null && !completer.isCompleted) {
                      completer.complete();
                    }
                    mapController?.animateCamera(
                      CameraUpdate.newLatLngZoom(_defaultMapCenter, 13),
                    );
                    if (mounted) {
                      setState(() {});
                    }
                  },
                ),
                buildZoomButtons(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget buildSearchPanelContent() {
    return Column(
      children: [
        buildInputField(
          controller: startController,
          hintText: 'Nhập điểm đi',
          icon: Icons.trip_origin,
          type: 'start',
          suffixIcon: Icons.my_location,
          onSuffixTap: _getCurrentLocationForStart,
        ),
        const SizedBox(height: 8),
        buildInputField(
          controller: endController,
          hintText: 'Nhập điểm đến',
          icon: Icons.location_on,
          type: 'end',
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          height: 44,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF9156F1), // Tím
              foregroundColor: Colors.white,
            ),
            onPressed: isLoadingRoute ? null : drawRoute,
            icon: isLoadingRoute
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.route),
            label: Text(
              isLoadingRoute ? 'Đang tìm đường...' : 'Tìm đường',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
        const SizedBox(height: 8),

        // --- GIAO DIỆN NÚT BẤM KHI TÌM ĐƯỜNG XONG ---
        if (routePoints.isNotEmpty && !isTripStarted)
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.orange, // Cam
                      foregroundColor: Colors.white,
                    ),
                    onPressed: startTripSimulation,
                    icon: const Icon(Icons.play_circle_fill),
                    label: const Text(
                      'Mô phỏng',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF9156F1), // Tím
                      foregroundColor: Colors.white,
                    ),
                    onPressed: startRealTrip,
                    icon: const Icon(Icons.motorcycle),
                    label: const Text(
                      'Đi thực tế',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ),
            ],
          ),

        if (isTripStarted)
          SizedBox(
            width: double.infinity,
            height: 44,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              onPressed: stopTrip,
              icon: const Icon(Icons.stop),
              label: Text(
                isRealTrip ? 'Kết thúc hành trình' : 'Dừng mô phỏng',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),

        if (distanceText.isNotEmpty && durationText.isNotEmpty)
          buildRouteInfo(),
        if (suggestions.isNotEmpty) buildSuggestionList(),
      ],
    );
  }

  Widget buildInputField({
    required TextEditingController controller,
    required String hintText,
    required IconData icon,
    required String type,
    IconData? suffixIcon,
    VoidCallback? onSuffixTap,
  }) {
    return TextField(
      controller: controller,
      decoration: InputDecoration(
        hintText: hintText,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        prefixIcon: Icon(icon, color: Colors.grey.shade600, size: 20),
        suffixIcon: suffixIcon != null
            ? IconButton(
                icon: Icon(suffixIcon, color: Colors.orange, size: 20),
                onPressed: onSuffixTap,
                tooltip: 'Lấy vị trí hiện tại',
                splashRadius: 20,
              )
            : null,
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFF9156F1), width: 1.5),
        ),
      ),
      onChanged: (value) {
        if (type == 'start') {
          startLatLng = null;
        } else {
          endLatLng = null;
        }
        searchPlace(value, type);
      },
      onTap: () {
        activeInput = type;
      },
    );
  }

  Widget buildRouteInfo() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        'Khoảng cách tuyến đường: $distanceText\n'
        'Thời gian dự kiến: $durationText\n'
        'Đã đi: ${traveledDistanceKm.toStringAsFixed(2)} km / '
        '${totalDistanceKm.toStringAsFixed(2)} km\n'
        'Tốc độ: ${currentSpeedKmh.toStringAsFixed(0)} km/h',
        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget buildSuggestionList() {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      constraints: const BoxConstraints(maxHeight: 250),
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: suggestions.length,
        itemBuilder: (context, index) {
          final place = suggestions[index];

          return ListTile(
            leading: const Icon(Icons.place),
            title: Text(
              place['description'] ?? '',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () {
              selectPlace(place);
            },
          );
        },
      ),
    );
  }

  Widget buildZoomButtons() {
    return Positioned(
      right: 16,
      bottom: 32,
      child: Column(
        children: [
          FloatingActionButton.small(
            heroTag: 'zoomIn',
            onPressed: zoomIn,
            child: const Icon(Icons.add),
          ),
          const SizedBox(height: 8),
          FloatingActionButton.small(
            heroTag: 'zoomOut',
            onPressed: zoomOut,
            child: const Icon(Icons.remove),
          ),
        ],
      ),
    );
  }
}
