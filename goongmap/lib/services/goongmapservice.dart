import 'dart:convert';

import 'package:flutter_polyline_points/flutter_polyline_points.dart';
import 'package:http/http.dart' as http;
import 'package:maplibre_gl/maplibre_gl.dart';

class GoongMapService {
  final String goongApiKey;

  static const Duration _requestTimeout = Duration(seconds: 30);
  static const int _maxRouteDrawPoints = 500;

  GoongMapService({
    required this.goongApiKey,
  });

  Future<List<dynamic>> searchPlace(
    String input, {
    LatLng? location,
    double radiusKm = 50,
  }) async {
    if (input.trim().isEmpty) {
      return [];
    }

    final params = <String, String>{
      'api_key': goongApiKey,
      'input': input,
    };

    if (location != null) {
      params['location'] = '${location.latitude},${location.longitude}';
      params['radius'] = radiusKm.toString();
    }

    final url = Uri.https(
      'rsapi.goong.io',
      '/Place/AutoComplete',
      params,
    );

    final response = await http.get(url).timeout(
      _requestTimeout,
      onTimeout: () {
        throw Exception('Gợi ý địa điểm quá thời gian chờ. Kiểm tra mạng và thử lại');
      },
    );

    if (response.statusCode != 200) {
      throw Exception('Không gọi được API gợi ý địa điểm');
    }

    final data = jsonDecode(response.body);
    return data['predictions'] ?? [];
  }

  Future<PlaceDetailResult?> getPlaceDetail(dynamic place) async {
    final String placeId = place['place_id'];
    final String description = place['description'];

    final url = Uri.https(
      'rsapi.goong.io',
      '/Place/Detail',
      {
        'place_id': placeId,
        'api_key': goongApiKey,
      },
    );

    final response = await http.get(url).timeout(
      _requestTimeout,
      onTimeout: () {
        throw Exception('Lấy chi tiết địa điểm quá thời gian chờ. Kiểm tra mạng và thử lại');
      },
    );

    if (response.statusCode != 200) {
      throw Exception('Không gọi được API chi tiết địa điểm');
    }

    final data = jsonDecode(response.body);

    final location = data['result']['geometry']['location'];
    final double lat = location['lat'];
    final double lng = location['lng'];

    return PlaceDetailResult(
      description: description,
      latLng: LatLng(lat, lng),
    );
  }

  Future<PlaceDetailResult?> autoSelectFirstPlace(
    String input, {
    LatLng? location,
    double radiusKm = 50,
  }) async {
    final predictions = await searchPlace(
      input,
      location: location,
      radiusKm: radiusKm,
    );

    if (predictions.isEmpty) {
      return null;
    }

    return getPlaceDetail(predictions.first);
  }

  List<LatLng> simplifyRoutePoints(List<LatLng> points) {
    if (points.length <= _maxRouteDrawPoints) {
      return points;
    }

    final simplified = <LatLng>[];
    final step = points.length / _maxRouteDrawPoints;

    for (var i = 0; i < _maxRouteDrawPoints; i++) {
      simplified.add(points[(i * step).floor()]);
    }

    if (simplified.last != points.last) {
      simplified.add(points.last);
    }

    return simplified;
  }

  // Thêm hàm lấy địa chỉ từ tọa độ (Reverse Geocoding)
  Future<String> reverseGeocode(LatLng location) async {
    final url = Uri.https(
      'rsapi.goong.io',
      '/Geocode',
      {
        'latlng': '${location.latitude},${location.longitude}',
        'api_key': goongApiKey,
      },
    );

    try {
      final response = await http.get(url).timeout(_requestTimeout);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['results'] != null && data['results'].isNotEmpty) {
          return data['results'][0]['formatted_address'];
        }
      }
    } catch (e) {
      // Bỏ qua lỗi và trả về chuỗi mặc định nếu rớt mạng
    }

    return 'Vị trí của bạn (${location.latitude.toStringAsFixed(4)}, ${location.longitude.toStringAsFixed(4)})';
  }

  Future<RouteResult> getDirection({
    required LatLng startLatLng,
    required LatLng endLatLng,
  }) async {
    final url = Uri.https(
      'rsapi.goong.io',
      '/direction',
      {
        'origin': '${startLatLng.latitude},${startLatLng.longitude}',
        'destination': '${endLatLng.latitude},${endLatLng.longitude}',
        'vehicle': 'bike',
        'api_key': goongApiKey,
      },
    );

    final response = await http.get(url).timeout(
      _requestTimeout,
      onTimeout: () {
        throw Exception('Tìm đường quá thời gian chờ. Kiểm tra mạng và thử lại');
      },
    );

    if (response.statusCode != 200) {
      throw Exception('Không gọi được API tìm đường');
    }

    final data = jsonDecode(response.body);

    if (data['routes'] == null || data['routes'].isEmpty) {
      throw Exception('Không tìm thấy tuyến đường');
    }

    final route = data['routes'][0];
    final String encodedPolyline = route['overview_polyline']['points'];

    final List<PointLatLng> decodedPoints =
    PolylinePoints().decodePolyline(encodedPolyline);

    final List<LatLng> routePoints = decodedPoints
        .map((point) => LatLng(point.latitude, point.longitude))
        .toList();

    if (routePoints.isEmpty) {
      throw Exception('Không đọc được dữ liệu tuyến đường');
    }

    final leg = route['legs'][0];
    final distanceMeters = (leg['distance']['value'] as num?)?.toDouble() ?? 0;

    if (distanceMeters > 300000) {
      throw Exception(
        'Tuyến đường quá xa (${leg['distance']['text']}). '
        'Hãy chọn địa điểm cụ thể từ danh sách gợi ý',
      );
    }

    return RouteResult(
      points: routePoints,
      distanceText: leg['distance']['text'],
      durationText: leg['duration']['text'],
    );
  }
}

class PlaceDetailResult {
  final String description;
  final LatLng latLng;

  PlaceDetailResult({
    required this.description,
    required this.latLng,
  });
}

class RouteResult {
  final List<LatLng> points;
  final String distanceText;
  final String durationText;

  RouteResult({
    required this.points,
    required this.distanceText,
    required this.durationText,
  });
}