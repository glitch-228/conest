import 'package:flutter_test/flutter_test.dart';
import 'package:conest/src/ui/bulk_attachment_state.dart';

void main() {
  test('cached data takes priority over transfer state', () {
    expect(classifyDirectAttachment(cached: true, hasSession: false,
      pausedByMe: false, pausedByPeer: false), BulkAttachmentAction.save);
  });
  test('only an existing locally paused transfer can be resumed', () {
    expect(classifyDirectAttachment(cached: false, hasSession: true,
      pausedByMe: true, pausedByPeer: true), BulkAttachmentAction.resume);
    expect(classifyDirectAttachment(cached: false, hasSession: false,
      pausedByMe: false, pausedByPeer: false), BulkAttachmentAction.unavailable);
    expect(classifyDirectAttachment(cached: false, hasSession: true,
      pausedByMe: false, pausedByPeer: true), BulkAttachmentAction.waiting);
  });
  test('group files distinguish cached, running and requestable', () {
    expect(classifyGroupFile(cached: true, eligible: false, hasSession: false, failed: false, paused: false), BulkGroupAction.completed);
    expect(classifyGroupFile(cached: false, eligible: false, hasSession: false, failed: false, paused: false), BulkGroupAction.unavailable);
    expect(classifyGroupFile(cached: false, eligible: true, hasSession: true, failed: false, paused: false), BulkGroupAction.waiting);
    expect(classifyGroupFile(cached: false, eligible: true, hasSession: false, failed: false, paused: false), BulkGroupAction.request);
    expect(classifyGroupFile(cached: false, eligible: true, hasSession: true, failed: true, paused: false), BulkGroupAction.request);
    expect(classifyGroupFile(cached: false, eligible: true, hasSession: true, failed: false, paused: true), BulkGroupAction.resume);
    expect(classifyGroupFile(cached: false, eligible: false, hasSession: true, failed: false, paused: true), BulkGroupAction.unavailable);
  });
}
