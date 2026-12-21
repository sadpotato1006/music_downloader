import 'package:flutter_test/flutter_test.dart';
import 'package:qingting/cloud_login_helpers.dart';

void main() {
  test('isCloudLoginCallbackUri validates exact callback origin and path', () {
    expect(
      isCloudLoginCallbackUri(
        Uri.parse('https://127.0.0.1:9010/callback?code=abc&state=xyz'),
      ),
      isTrue,
    );
    expect(
      isCloudLoginCallbackUri(
        Uri.parse('https://127.0.0.1:9010/callback'),
      ),
      isTrue,
    );
    expect(isCloudLoginCallbackUri(null), isFalse);
    expect(
      isCloudLoginCallbackUri(
        Uri.parse('http://127.0.0.1:9010/callback?code=abc'),
      ),
      isFalse,
    );
    expect(
      isCloudLoginCallbackUri(
        Uri.parse('https://attacker.example:9010/callback?code=abc'),
      ),
      isFalse,
    );
    expect(
      isCloudLoginCallbackUri(
        Uri.parse('https://127.0.0.1:9011/callback?code=abc'),
      ),
      isFalse,
    );
    expect(
      isCloudLoginCallbackUri(
        Uri.parse('https://127.0.0.1:9010/other?code=abc'),
      ),
      isFalse,
    );
    expect(
      isCloudLoginCallbackUri(
        Uri.parse('https://user@127.0.0.1:9010/callback?code=abc'),
      ),
      isFalse,
    );
    expect(
      isCloudLoginCallbackUri(
        Uri.parse('https://127.0.0.1:9010/callback?code=abc#frag'),
      ),
      isFalse,
    );
  });

  test('sanitizeCloudLoginUrlForLog keeps only origin, path, and sorted query keys', () {
    expect(
      sanitizeCloudLoginUrlForLog(
        Uri.parse(
          'https://yunpan.ustb.edu.cn:443/oauth2/signin?state=secretState&code=secretCode#hidden',
        ),
      ),
      'https://yunpan.ustb.edu.cn/oauth2/signin?keys=code,state',
    );
    expect(
      sanitizeCloudLoginUrlForLog(
        Uri.parse(
          'https://127.0.0.1:9010/callback?state=secretState&code=secretCode',
        ),
      ),
      'https://127.0.0.1:9010/callback?keys=code,state',
    );
    expect(
      sanitizeCloudLoginUrlForLog(
        Uri.parse('https://sso.ustb.edu.cn/ac/#/index?lck=superSecret'),
      ),
      'https://sso.ustb.edu.cn/ac/',
    );
    expect(
      sanitizeCloudLoginUrlForLog(
        Uri.parse('https://yunpan.ustb.edu.cn/oauth2/signin'),
      ),
      'https://yunpan.ustb.edu.cn/oauth2/signin',
    );
  });
}
