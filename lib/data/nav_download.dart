import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../domain/fund_prices.dart';

/// AMFI's list of every mutual fund's latest price, which its own site offers
/// for download (SPEC 5.23). The only address Paisa ever contacts.
final navFileUrl = Uri.https('portal.amfiindia.com', '/spages/NAVAll.txt');

/// Downloads [navFileUrl] as text, or throws. The request is the same for
/// everyone: no query, body or cookie, and nothing about the user. The list is
/// about 1.5 MB, 0.3 MB on the wire. A redirect is refused, as it could lead
/// anywhere, https or not.
Future<String> downloadNavFile({
  HttpClient? client,
  Duration timeout = const Duration(seconds: 30),
  int maxBytes = 8 * 1024 * 1024,
}) async {
  final http = client ?? HttpClient();
  http.userAgent = 'Dart'; // its default also names the version
  Future<String> read() async {
    final request = await http.getUrl(navFileUrl);
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Status ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    // Counted once unpacked, so a small answer cannot grow without limit.
    await for (final chunk in response) {
      bytes.add(chunk);
      if (bytes.length > maxBytes) throw const HttpException('Too large');
    }
    // One bad byte in a name must not lose the other funds.
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  try {
    return await read().timeout(timeout);
  } finally {
    http.close(force: true);
  }
}

/// Every fund, or null when the answer is not the list. Off the main isolate,
/// as it has some 14,000 of them.
Future<Map<String, FundNav>?> fetchFundList() =>
    Isolate.run(() async => parseNavFile(await downloadNavFile()));
