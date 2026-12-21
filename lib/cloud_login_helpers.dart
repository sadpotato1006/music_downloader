import 'anyshare_auth.dart';

const cloudLoginDesktopUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Safari/537.36';

/// Strictly validates whether [uri] matches [AnyShareAuth.callbackUrl].
bool isCloudLoginCallbackUri(Uri? uri) {
  if (uri == null) return false;
  final expected = Uri.parse(AnyShareAuth.callbackUrl);
  final actualScheme = uri.scheme.toLowerCase();
  final expectedScheme = expected.scheme.toLowerCase();
  if (actualScheme != expectedScheme) return false;
  if (uri.host.toLowerCase() != expected.host.toLowerCase()) return false;
  final actualPort = uri.hasPort ? uri.port : _defaultPortForScheme(actualScheme);
  final expectedPort =
      expected.hasPort ? expected.port : _defaultPortForScheme(expectedScheme);
  if (actualPort != expectedPort) return false;
  if (uri.path != expected.path) return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.hasFragment) return false;
  return true;
}

int _defaultPortForScheme(String scheme) {
  return switch (scheme) {
    'https' => 443,
    'http' => 80,
    _ => -1,
  };
}

/// Formats [uri] for diagnostic logs without exposing query values or fragments.
String sanitizeCloudLoginUrlForLog(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  final host = uri.host.toLowerCase();
  final port = uri.hasPort ? ':${uri.port}' : '';
  final path = uri.path.isEmpty ? '/' : uri.path;
  final base = scheme.isEmpty ? path : '$scheme://$host$port$path';
  if (uri.queryParametersAll.isEmpty) return base;
  final keys = uri.queryParametersAll.keys.toList()..sort();
  return '$base?keys=${keys.join(',')}';
}
