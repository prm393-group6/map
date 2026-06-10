import 'dart:convert';

import 'package:flutter_polyline_points/flutter_polyline_points.dart';
import 'package:http/http.dart' as http;
import 'package:maplibre_gl/maplibre_gl.dart';

class GoongMapService {
  final String goongApiKey;

  GoongMapService({
    required this.goongApiKey,
  });

  Future<List<dynamic>> searchPlace(String input) async {
    if (input.trim().isEmpty) {
      return [];
    }

    final url = Uri.https(
      'rsapi.goong.io',
      '/Place/AutoComplete',
      {
        'api_key': goongApiKey,
        'input': input,
      },
    );

    final response = await http.get(url);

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

    final response = await http.get(url);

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

  Future<PlaceDetailResult?> autoSelectFirstPlace(String input) async {
    final predictions = await searchPlace(input);

    if (predictions.isEmpty) {
      return null;
    }

    return getPlaceDetail(predictions.first);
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

    final response = await http.get(url);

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