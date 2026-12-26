/// Snapshot of a peer record used to decide whether two records describe the
/// same physical machine.
class PeerFingerprint {
  const PeerFingerprint({
    required this.id,
    required this.name,
    required this.online,
    required this.isComputer,
    this.machineId,
    this.tailscaleAddress,
  });

  final String id;
  final String name;
  final bool online;

  /// True for SendHere desktop peers (mDNS or identify `peer: true`), false
  /// for browser sessions and phones.
  final bool isComputer;

  /// Stable hardware fingerprint shared by every install on this machine.
  final String? machineId;
  final String? tailscaleAddress;
}

/// Normalises a device name for fuzzy comparison: lower-case, with spaces and
/// punctuation removed, so "Bruce’s Mac mini" and "Bruce's Mac mini" match.
String normalizePeerName(String name) {
  final buffer = StringBuffer();
  final alphanumeric = RegExp(r'[\p{L}\p{N}]', unicode: true);
  for (final rune in name.toLowerCase().runes) {
    final char = String.fromCharCode(rune);
    if (alphanumeric.hasMatch(char)) buffer.write(char);
  }
  return buffer.toString();
}

/// Whether [stale] is an old record of the same machine as [live].
///
/// [live] is the record that just proved it is alive (mDNS discovery or a peer
/// connection), so only offline records are considered stale. Matching rules,
/// strongest first:
/// 1. Same hardware fingerprint on both records.
/// 2. Same remembered Tailscale address (a conflicting address rules it out).
/// 3. Same normalised name, or one name is a prefix of the other with a short
///    machine suffix ("Bruce的MacBook Pro" vs "Bruce的MacBook Pro i9").
bool isLikelySameMachine(PeerFingerprint stale, PeerFingerprint live) {
  if (stale.id == live.id) return false;
  if (stale.online) return false;
  if (!live.isComputer || !stale.isComputer) return false;
  final staleHw = stale.machineId;
  final liveHw = live.machineId;
  if (staleHw != null && liveHw != null) {
    return staleHw == liveHw;
  }
  final staleTs = stale.tailscaleAddress;
  final liveTs = live.tailscaleAddress;
  if (staleTs != null && liveTs != null) {
    return staleTs == liveTs;
  }
  final a = normalizePeerName(stale.name);
  final b = normalizePeerName(live.name);
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b) return true;
  final shorter = a.length <= b.length ? a : b;
  final longer = a.length <= b.length ? b : a;
  return shorter.length >= 6 &&
      longer.startsWith(shorter) &&
      longer.length - shorter.length <= 4;
}
