import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/scan/scan_models.dart';

abstract class ScanRepository {
  /// Sends one photo to be described. The server keeps neither the photo nor the answer.
  Future<ScanResult> analyse({required ScanKind kind, required Uint8List bytes, required String mediaType, String note = ''});
}

class HttpScanRepository implements ScanRepository {
  HttpScanRepository(this._api);
  final Api _api;

  @override
  Future<ScanResult> analyse({required ScanKind kind, required Uint8List bytes, required String mediaType, String note = ''}) => guard(() async {
        final res = await _api.assistant.post<Map<String, dynamic>>(
          '/v1/assistant/scan',
          data: {'kind': kind.name, 'mediaType': mediaType, 'image': base64Encode(bytes), if (note.trim().isNotEmpty) 'note': note.trim()},
          // Reading a photo takes the AI far longer than an ordinary request.
          options: Options(sendTimeout: const Duration(seconds: 60), receiveTimeout: const Duration(seconds: 100)),
        );
        return ScanResult.fromJson(res.data!);
      });
}
