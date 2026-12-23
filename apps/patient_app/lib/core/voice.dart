import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _channel = MethodChannel('healthhub/voice');

/// Opens the phone's own speech prompt and returns what was said, or null if the person cancelled. Android only:
/// elsewhere, or on a phone with no speech service, it throws.
final voiceInputProvider = Provider<Future<String?> Function()>((ref) => () => _channel.invokeMethod<String>('listen'));
