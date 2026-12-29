import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/data/nav_download.dart';

void main() {
  late ServerSocket server;
  final requests = <String>[];

  setUp(() async {
    requests.clear();
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  });
  tearDown(() => server.close());

  /// Answers every request with [bytes] and hangs up, or never when null.
  void answer(List<int>? bytes) => server.listen((socket) {
    socket.listen((data) async {
      requests.add(latin1.decode(data));
      if (bytes == null) return;
      socket.add(bytes);
      await socket.flush();
      await socket.close();
    }, onError: (_) {});
  });

  List<int> http(List<int> body, {String status = '200 OK', int? length}) => [
    ...latin1.encode(
      'HTTP/1.1 $status\r\ncontent-length: ${length ?? body.length}\r\n\r\n',
    ),
    ...body,
  ];

  // The real client and address, with the wire going to [server] in the clear.
  HttpClient client() => HttpClient()
    ..connectionFactory = (uri, _, _) {
      expect(uri.toString(), 'https://portal.amfiindia.com/spages/NAVAll.txt');
      return Socket.startConnect(server.address, server.port);
    };

  Future<String> download({Duration? timeout, int maxBytes = 1000}) =>
      downloadNavFile(
        client: client(),
        timeout: timeout ?? const Duration(seconds: 5),
        maxBytes: maxBytes,
      );

  test('the request is the same for everyone and says nothing', () async {
    answer(http(utf8.encode('Fund ’\n')));
    expect(await download(), 'Fund ’\n');
    expect(const LineSplitter().convert(requests.single)..sort(), [
      '',
      'GET /spages/NAVAll.txt HTTP/1.1',
      'accept-encoding: gzip',
      'host: portal.amfiindia.com',
      'user-agent: Dart',
    ]);
  });

  test('one bad byte does not lose the rest', () async {
    answer(http([...utf8.encode('a'), 0xff, ...utf8.encode('b\n')]));
    expect(await download(), 'a\uFFFDb\n');
  });

  test('refuses other statuses, and follows no redirect', () async {
    answer([
      ...latin1.encode(
        'HTTP/1.1 302 Found\r\nlocation: http://example.com/\r\n'
        'content-length: 0\r\n\r\n',
      ),
    ]);
    await expectLater(download(), throwsA(isA<HttpException>()));
    expect(requests, hasLength(1));
  });

  test('refuses an answer that is cut short', () async {
    answer(http(utf8.encode('half'), length: 900));
    await expectLater(download(), throwsA(isA<HttpException>()));
  });

  test('refuses one too large, also when it is packed small', () async {
    final big = List.filled(5000, 65);
    final packed = gzip.encode(big);
    expect(packed.length, lessThan(1000));
    answer([
      ...latin1.encode(
        'HTTP/1.1 200 OK\r\ncontent-encoding: gzip\r\n'
        'content-length: ${packed.length}\r\n\r\n',
      ),
      ...packed,
    ]);
    await expectLater(download(), throwsA(isA<HttpException>()));
    expect(await download(maxBytes: 5000), hasLength(5000));
  });

  test('gives up when no answer comes', () async {
    answer(null);
    await expectLater(
      download(timeout: const Duration(milliseconds: 100)),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('without a connection', () async {
    await server.close();
    await expectLater(download(), throwsA(isA<SocketException>()));
  });

  test('nothing else in Paisa can go online', () {
    final online = RegExp(
      r'HttpClient|Socket\b|package:http|WebSocket|NetworkImage|Image\.network',
    );
    expect(
      [
        for (final f in Directory('lib').listSync(recursive: true))
          if (f is File && online.hasMatch(f.readAsStringSync())) f.path,
      ],
      ['lib/data/nav_download.dart'],
    );
    for (final plist in ['Runner', 'ShareExt', 'PaisaWidget']) {
      final file = File('ios/$plist/Info.plist');
      expect(file.readAsStringSync(), isNot(contains('NSAppTransport')));
    }
  });
}
