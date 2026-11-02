part of 'delta_mail.dart';

typedef _TransferredFile = (DeltaFile, TransferableTypedData);
List<_TransferredFile> _transferFiles(List<DeltaFile> files) => [
  for (final file in files)
    (
      DeltaFile(
        name: file.name,
        bytes: Uint8List(0),
        mimeType: file.mimeType,
        voice: file.voice,
        durationMs: file.durationMs,
        sticker: file.sticker,
      ),
      TransferableTypedData.fromList([file.bytes]),
    ),
];
List<DeltaFile> _materializeFiles(List<_TransferredFile> files) => [
  for (final (file, bytes) in files)
    DeltaFile(
      name: file.name,
      bytes: bytes.materialize().asUint8List(),
      mimeType: file.mimeType,
      voice: file.voice,
      durationMs: file.durationMs,
      sticker: file.sticker,
    ),
];

Future<DeltaIncoming?> _readInWorker(
  (
    TransferableTypedData,
    PgpSecretKey,
    List<PgpPublicKey>,
    List<String>,
    DateTime?,
  )
  job,
) async {
  final result = await Isolate.run(() async {
    final read = await DeltaMail._read(
      job.$1.materialize().asUint8List(),
      job.$2,
      (_) async => job.$3,
      job.$4,
      job.$5,
    );
    return (
      read?._withFiles(const []),
      read == null ? <_TransferredFile>[] : _transferFiles(read.files),
    );
  });
  return result.$1?._withFiles(_materializeFiles(result.$2));
}

Future<String> _buildInWorker({
  required PgpSecretKey key,
  required String from,
  String? fromName,
  required List<DeltaRecipient> to,
  required String text,
  required String messageId,
  required DateTime date,
  List<DeltaRecipient> gossip = const [],
  List<(String, String)> extraHeaders = const [],
  String? inReplyTo,
  bool requestReadReceipt = false,
  String? subject,
  Random? random,
  List<_TransferredFile> files = const [],
  bool reaction = false,
  bool postMessage = false,
}) => Isolate.run(
  () => DeltaMail._build(
    key: key,
    from: from,
    fromName: fromName,
    to: to,
    text: text,
    messageId: messageId,
    date: date,
    gossip: gossip,
    extraHeaders: extraHeaders,
    inReplyTo: inReplyTo,
    requestReadReceipt: requestReadReceipt,
    subject: subject,
    random: random,
    files: _materializeFiles(files),
    reaction: reaction,
    postMessage: postMessage,
  ),
);
