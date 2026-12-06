/// One "listen locally, forward to the host" rule, matching the desktop
/// port mapping page so both platforms can read the same idea.
class PortMappingRule {
  const PortMappingRule({
    required this.id,
    required this.deviceId,
    required this.name,
    required this.localPort,
    required this.targetAddress,
    required this.targetPort,
  });

  final String id;
  final String deviceId;
  final String name;
  final int localPort;
  final String targetAddress;
  final int targetPort;

  PortMappingRule copyWith({
    String? name,
    int? localPort,
    String? targetAddress,
    int? targetPort,
  }) {
    return PortMappingRule(
      id: id,
      deviceId: deviceId,
      name: name ?? this.name,
      localPort: localPort ?? this.localPort,
      targetAddress: targetAddress ?? this.targetAddress,
      targetPort: targetPort ?? this.targetPort,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'deviceId': deviceId,
    'name': name,
    'localPort': localPort,
    'targetAddress': targetAddress,
    'targetPort': targetPort,
  };

  static PortMappingRule? fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString() ?? '';
    final deviceId = json['deviceId']?.toString() ?? '';
    final localPort = (json['localPort'] as num?)?.toInt() ?? 0;
    final targetPort = (json['targetPort'] as num?)?.toInt() ?? 0;
    if (id.isEmpty || localPort <= 0 || targetPort <= 0) return null;
    return PortMappingRule(
      id: id,
      deviceId: deviceId,
      name: json['name']?.toString() ?? '',
      localPort: localPort,
      targetAddress: json['targetAddress']?.toString() ?? '127.0.0.1',
      targetPort: targetPort,
    );
  }

  /// "127.0.0.1:8080 → 127.0.0.1:80" shown in the rule list.
  String get summary => '本机 :$localPort → $targetAddress:$targetPort';
}
