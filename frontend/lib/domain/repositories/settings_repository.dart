import 'package:dio/dio.dart';
import '../../core/network/api_constants.dart';

class SettingsRepository {
  final Dio _dio = ApiConstants.createDio();
  Future<Options> _getAuthOptions() async {
    _dio.options.baseUrl = ApiConstants.baseUrl;
    final token = await ApiConstants.getAuthToken();
    return Options(headers: {'Authorization': 'Bearer $token'});
  }

  Future<Map<String, String>> getSettings() async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.get('/settings', options: options);
      final data = response.data;
      if (data != null && data['data'] != null) {
        final map = data['data'] as Map<String, dynamic>;
        return map.map((key, value) => MapEntry(key, value.toString()));
      }
      return {};
    } catch (e) {
      return {};
    }
  }

  Future<Map<String, String>> updateSettings(Map<String, String> updates) async {
    try {
      final options = await _getAuthOptions();
      final response = await _dio.put(
        '/settings',
        data: {'settings': updates},
        options: options,
      );
      final data = response.data;
      if (data != null && data['data'] != null) {
        final map = data['data'] as Map<String, dynamic>;
        return map.map((key, value) => MapEntry(key, value.toString()));
      }
      return updates;
    } catch (e) {
      rethrow;
    }
  }
}
