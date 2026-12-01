/// A NYC 311 service request as published in NYC Open Data (`erm2-nwe9`). Text fields are kept exactly as the agency wrote them.
class ServiceRequestStatus {
  const ServiceRequestStatus({
    required this.number,
    required this.status,
    required this.agency,
    required this.complaintType,
    required this.descriptor,
    required this.address,
    required this.resolutionDescription,
    this.agencyName = '',
    this.createdDate,
    this.closedDate,
    this.dueDate,
    this.resolutionUpdated,
  });

  final String number, status, agency, agencyName, complaintType, descriptor, address;

  /// The agency's own closure/progress text, verbatim. Empty when the agency has not published any.
  final String resolutionDescription;
  final DateTime? createdDate, closedDate, dueDate, resolutionUpdated;

  bool get isClosed => status.toLowerCase() == 'closed';

  Map<String, Object?> toJson() => {
        'number': number,
        'status': status,
        'agency': agency,
        'agencyName': agencyName,
        'complaintType': complaintType,
        'descriptor': descriptor,
        'address': address,
        'resolution': resolutionDescription,
        if (createdDate != null) 'created': createdDate!.toIso8601String(),
        if (closedDate != null) 'closed': closedDate!.toIso8601String(),
        if (dueDate != null) 'due': dueDate!.toIso8601String(),
        if (resolutionUpdated != null) 'updated': resolutionUpdated!.toIso8601String(),
      };

  static ServiceRequestStatus? fromJson(Object? j) {
    if (j is! Map || j['number'] is! String) return null;
    DateTime? d(String k) => j[k] is String ? DateTime.tryParse(j[k] as String) : null;
    String s(String k) => j[k] is String ? j[k] as String : '';
    return ServiceRequestStatus(
      number: j['number'] as String,
      status: s('status'),
      agency: s('agency'),
      agencyName: s('agencyName'),
      complaintType: s('complaintType'),
      descriptor: s('descriptor'),
      address: s('address'),
      resolutionDescription: s('resolution'),
      createdDate: d('created'),
      closedDate: d('closed'),
      dueDate: d('due'),
      resolutionUpdated: d('updated'),
    );
  }
}

/// A request number the user saved in the vault, with the last status we fetched (so it is readable offline).
class SavedServiceRequest {
  const SavedServiceRequest({required this.number, required this.savedAt, this.label = '', this.lastStatus, this.lastChecked});
  final String number;
  final DateTime savedAt;
  final String label;
  final ServiceRequestStatus? lastStatus;
  final DateTime? lastChecked;

  SavedServiceRequest withStatus(ServiceRequestStatus s, DateTime checked) =>
      SavedServiceRequest(number: number, savedAt: savedAt, label: label, lastStatus: s, lastChecked: checked);

  Map<String, Object?> toJson() => {
        'number': number,
        'savedAt': savedAt.toIso8601String(),
        if (label.isNotEmpty) 'label': label,
        if (lastStatus != null) 'status': lastStatus!.toJson(),
        if (lastChecked != null) 'checked': lastChecked!.toIso8601String(),
      };

  static SavedServiceRequest? fromJson(Object? j) {
    if (j is! Map || j['number'] is! String) return null;
    final number = Sr311Number.normalize(j['number'] as String);
    final saved = DateTime.tryParse('${j['savedAt']}');
    if (number == null || saved == null) return null;
    return SavedServiceRequest(
      number: number,
      savedAt: saved,
      label: j['label'] is String ? j['label'] as String : '',
      lastStatus: ServiceRequestStatus.fromJson(j['status']),
      lastChecked: j['checked'] is String ? DateTime.tryParse(j['checked'] as String) : null,
    );
  }
}

/// 311 request numbers: the portal shows `311-` plus digits, Open Data's `unique_key` is the digits only.
class Sr311Number {
  const Sr311Number._();

  static final _prefixed = RegExp(r'^311[\s\-–—_]+(\d[\d\s\-]*)$');
  static final _plain = RegExp(r'^\d{7,10}$');

  /// Digits only (7 to 10 of them) or null. Because the result is digits only it is safe to embed in a Socrata `$where`.
  /// The `311-` prefix is dropped only when followed by an explicit separator, so a bare number starting with 311 is kept.
  static String? normalize(String input) {
    var t = input.trim().toUpperCase();
    final m = _prefixed.firstMatch(t);
    if (m != null) t = m.group(1)!;
    t = t.replaceAll(RegExp(r'[\s\-–—]'), '');
    return _plain.hasMatch(t) ? t : null;
  }
}
