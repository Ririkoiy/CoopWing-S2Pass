class RoomConnectionPrefill {
  const RoomConnectionPrefill({
    required this.gamePort,
    required this.protocol,
    required this.source,
    required this.requestId,
    this.gameName,
    this.executablePath,
  });

  final int gamePort;
  final String protocol;
  final String source;
  final int requestId;
  final String? gameName;
  final String? executablePath;
}
