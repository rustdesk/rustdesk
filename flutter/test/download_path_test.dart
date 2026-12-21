import 'dart:io';

import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _sessionId = UuidValue('00000000-0000-4000-8000-000000000001');

class _Binding extends Fake implements RustdeskImpl {
  final sent = <String>[];
  final created = <String>[];
  bool? includeHidden;
  int nextId = 0;

  @override
  String mainGetCommonSync({required String key, dynamic hint}) =>
      '${++nextId}';

  @override
  int versionToNumber({required String v, dynamic hint}) => v
      .split('.')
      .map(int.parse)
      .fold(0, (version, part) => version * 1000 + part);

  @override
  Future<void> sessionSendFiles({
    required UuidValue sessionId,
    required int actId,
    required String path,
    required String to,
    required int fileNum,
    required bool includeHidden,
    required bool isRemote,
    required bool isDir,
    dynamic hint,
  }) async {
    expect(isRemote, isTrue);
    this.includeHidden = includeHidden;
    sent.add(to);
  }

  @override
  Future<void> sessionCreateDir({
    required UuidValue sessionId,
    required int actId,
    required String path,
    required bool isRemote,
    dynamic hint,
  }) async {
    expect(isRemote, isFalse);
    created.add(path);
  }

  @override
  Future<void> sessionCancelJob({
    required UuidValue sessionId,
    required int actId,
    dynamic hint,
  }) async {}
}

class _Session extends Fake implements FFI {
  @override
  final String id = 'download-test';
  @override
  UuidValue get sessionId => _sessionId;
  @override
  late final ffiModel = FfiModel(WeakReference(this));
}

class _Fetcher extends FileFetcher {
  _Fetcher() : super(() => _sessionId);
  List<String> emptyDirectories = [];
  List<String> emptyDirectoriesWithoutHidden = [];
  String? legacyTimeoutPath;
  String? timeoutPath;
  bool? includeHidden;

  @override
  Future<List<FileDirectory>> readEmptyDirs(
      String path, bool isLocal, bool showHidden) async {
    includeHidden = showHidden;
    if (showHidden && path == timeoutPath) {
      throw 'Failed to read empty dirs, timeout';
    }
    if (!showHidden && path == legacyTimeoutPath) {
      throw 'Failed to read empty dirs, timeout';
    }
    return (showHidden ? emptyDirectories : emptyDirectoriesWithoutHidden)
        .where((directory) => legacyTimeoutPath == null ||
            directory.startsWith('$path/'))
        .map((path) => FileDirectory()..path = path)
        .toList();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Binding binding;
  late _Session session;
  late _Fetcher fetcher;
  late FileController controller;
  late DirectoryData destination;

  setUp(() {
    binding = _Binding();
    platformFFI.setBindingForTesting(binding);
    session = _Session();
    session.ffiModel.pi.version = '1.5.1';
    fetcher = _Fetcher();
    destination =
        DirectoryData(FileDirectory()..path = '/downloads', DirectoryOptions());
    controller = FileController(
      isLocal: false,
      getSessionID: () => _sessionId,
      rootState: WeakReference(session),
      jobController: JobController(() => _sessionId, () => null),
      fileFetcher: fetcher,
      getOtherSideDirectoryData: () => destination,
    );
    controller.directory.value.path = '/remote';
  });

  tearDown(() => session.ffiModel.dispose());

  Future<void> download(String name, {bool directory = false}) async {
    final entry = Entry()
      ..name = name
      ..path = '/remote/$name'
      ..entryType = directory ? 0 : 4;
    final items = SelectedItems(isLocal: false)..add(entry);
    await controller.sendFiles(items, destination);
  }

  test('folder downloads include hidden files and empty folders by default',
      () async {
    session.ffiModel.pi.version = '1.5.6';
    fetcher.emptyDirectories = ['/remote/proj/.empty'];
    fetcher.emptyDirectoriesWithoutHidden = ['/remote/proj/legacy'];
    await download('proj', directory: true);
    expect(binding.includeHidden, isTrue);
    expect(fetcher.includeHidden, isTrue);
    expect(binding.created, ['/downloads/proj/.empty']);
  });

  test('older peers preserve hidden empty folders and link-only folders',
      () async {
    session.ffiModel.pi.version = '1.5.5';
    fetcher.emptyDirectories = ['/remote/proj/.empty', '/remote/proj/shared'];
    fetcher.emptyDirectoriesWithoutHidden = [
      '/remote/proj/shared',
      '/remote/proj/link-only',
    ];
    await download('proj', directory: true);
    expect(binding.includeHidden, isTrue);
    expect(binding.created, unorderedEquals([
      '/downloads/proj/.empty',
      '/downloads/proj/shared',
      '/downloads/proj/link-only',
    ]));
  });

  test('a legacy scan timeout keeps empty folders and the rest of the batch',
      () async {
    fetcher.legacyTimeoutPath = '/remote/first';
    fetcher.emptyDirectories = [
      '/remote/first/.empty',
      '/remote/second/.empty',
    ];
    final items = SelectedItems(isLocal: false);
    for (final name in ['first', 'second']) {
      items.add(Entry()
        ..name = name
        ..path = '/remote/$name'
        ..entryType = 0);
    }
    await controller.sendFiles(items, destination);
    expect(binding.created, [
      '/downloads/first/.empty',
      '/downloads/second/.empty',
    ]);
  });

  test('a folder scan timeout keeps the rest of the batch', () async {
    session.ffiModel.pi.version = '1.5.6';
    fetcher.timeoutPath = '/remote/first';
    fetcher.emptyDirectories = ['/remote/second/.empty'];
    final items = SelectedItems(isLocal: false);
    for (final name in ['first', 'second']) {
      items.add(Entry()
        ..name = name
        ..path = '/remote/$name'
        ..entryType = 0);
    }
    await controller.sendFiles(items, destination);
    expect(binding.created, ['/downloads/second/.empty']);
  });

  test('downloads refuse peer listing names that escape the local folder',
      () async {
    await download('report.txt');
    expect(binding.sent, ['/downloads/report.txt']);
    binding.sent.clear();
    for (final windows in [false, true]) {
      destination.options.isWindows = windows;
      destination.directory.path = windows ? r'C:\downloads' : '/downloads';
      for (final name in [
        '../outside.txt',
        '/outside.txt',
        '.',
        '..',
        '',
        'bad\x00name',
        if (windows) ...[r'..\outside.txt', r'C:\outside.txt', r'\\host\share'],
      ]) {
        await download(name);
        expect(binding.sent, isEmpty, reason: name);
        expect(controller.jobController.jobTable.last.state, JobState.error);
      }
    }
    await controller.jobController.jobDone({
      'id': '${controller.jobController.jobTable.last.id}',
      'file_num': '0',
    });
    expect(controller.jobController.jobTable.last.state, JobState.error);
  });

  test('empty-directory downloads reject paths outside the selected folder',
      () async {
    for (final path in ['/remote/other/empty', '/remote/docs/../out']) {
      fetcher.emptyDirectories = ['/remote/docs/ok', path];
      await download('docs', directory: true);
      expect(binding.created, isEmpty, reason: path);
      expect(controller.jobController.jobTable.last.state, JobState.error);
    }
    fetcher.emptyDirectories = ['/remote/docs', '/remote/docs/sub/empty'];
    await download('docs', directory: true);
    expect(binding.created, ['/downloads/docs', '/downloads/docs/sub/empty']);
  });

  test('empty-directory downloads refuse existing local links', () async {
    final temporary =
        await Directory.systemTemp.createTemp('rustdesk_download_');
    addTearDown(() => temporary.delete(recursive: true));
    final outside = await Directory('${temporary.path}/outside').create();
    final downloads = await Directory('${temporary.path}/downloads').create();
    await Link('${downloads.path}/docs').create(outside.path);
    destination.directory.path = downloads.path;
    destination.options.isWindows = Platform.isWindows;
    fetcher.emptyDirectories = ['/remote/docs/empty'];
    await download('docs', directory: true);
    expect(binding.created, isEmpty);
    expect(controller.jobController.jobTable.last.state, JobState.error);
  });
}
