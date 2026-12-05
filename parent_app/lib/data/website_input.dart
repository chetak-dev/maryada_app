String normalizeVisitedDomain(String raw) {
  final value = raw.trim().toLowerCase();
  if (value.isEmpty || RegExp(r'\s').hasMatch(value) ||
      (value.contains('@') && !value.contains('://'))) {
    return '';
  }
  final uri = Uri.tryParse(value.contains('://') ? value : 'https://$value');
  if (uri == null || !['http', 'https'].contains(uri.scheme) || uri.host.isEmpty) {
    return '';
  }
  final host = uri.host.replaceFirst(RegExp(r'^www\.'), '').replaceFirst(RegExp(r'\.$'), '');
  return host.length <= 253 && RegExp(r'^[a-z0-9-]+(\.[a-z0-9-]+)+$').hasMatch(host)
      ? host : '';
}

bool isMalformedWebsiteBlock(String detail) {
  final match = RegExp(r'^Blocked\s+(\S+)', caseSensitive: false).firstMatch(detail);
  if (match == null) return false;
  final target = match.group(1)!;
  return target.contains('@') && !target.contains('://');
}