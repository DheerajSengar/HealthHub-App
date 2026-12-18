import 'package:dio/dio.dart';
import 'package:patient_app/core/api/api_client.dart';
import 'package:patient_app/core/api/api_exception.dart';
import 'package:patient_app/features/assistant/assistant_models.dart';

abstract class AssistantRepository {
  Future<AssistantInfo> info();
  Future<AssistantInfo> setAiConsent(bool allowed);
  Future<AssistantInfo> setScanConsent(bool allowed);
  Future<List<Conversation>> conversations();
  Future<List<ChatMessage>> messages(String conversationId);

  /// [messageId] is chosen once per question and sent again on every retry, so a lost reply never asks twice.
  Future<ChatMessage> send({required String conversationId, required String messageId, required String text});
  Future<void> rate(String messageId, bool helpful);
  Future<void> delete(String conversationId);
  Future<void> deleteAll();
}

class HttpAssistantRepository implements AssistantRepository {
  HttpAssistantRepository(this._api);
  final Api _api;
  static const _base = '/v1/assistant';

  @override
  Future<AssistantInfo> info() => guard(() async => AssistantInfo.fromJson((await _api.assistant.get<Map<String, dynamic>>(_base)).data!));

  @override
  Future<AssistantInfo> setAiConsent(bool allowed) => guard(() async =>
      AssistantInfo.fromJson((await _api.assistant.put<Map<String, dynamic>>('$_base/consent', data: {'ai': allowed})).data!));

  @override
  Future<AssistantInfo> setScanConsent(bool allowed) => guard(() async =>
      AssistantInfo.fromJson((await _api.assistant.put<Map<String, dynamic>>('$_base/consent', data: {'scan': allowed})).data!));

  @override
  Future<List<Conversation>> conversations() => guard(() async {
        final res = await _api.assistant.get<Map<String, dynamic>>('$_base/conversations');
        return [for (final c in res.data!['conversations'] as List<dynamic>) Conversation.fromJson(c as Map<String, dynamic>)];
      });

  @override
  Future<List<ChatMessage>> messages(String conversationId) => guard(() async {
        final res = await _api.assistant.get<Map<String, dynamic>>('$_base/conversations/$conversationId');
        return [for (final m in res.data!['messages'] as List<dynamic>) ChatMessage.fromJson(m as Map<String, dynamic>)];
      });

  @override
  Future<ChatMessage> send({required String conversationId, required String messageId, required String text}) => guard(() async {
        final res = await _api.assistant.post<Map<String, dynamic>>(
          '$_base/messages',
          data: {'conversationId': conversationId, 'messageId': messageId, 'text': text},
          // A written answer takes longer than an ordinary request.
          options: Options(receiveTimeout: const Duration(seconds: 100)),
        );
        return ChatMessage.fromJson(res.data!['reply'] as Map<String, dynamic>);
      });

  @override
  Future<void> rate(String messageId, bool helpful) =>
      guard(() => _api.assistant.put<dynamic>('$_base/messages/$messageId/feedback', data: {'helpful': helpful}));

  @override
  Future<void> delete(String conversationId) => guard(() => _api.assistant.delete<dynamic>('$_base/conversations/$conversationId'));

  @override
  Future<void> deleteAll() => guard(() => _api.assistant.delete<dynamic>('$_base/conversations'));
}
