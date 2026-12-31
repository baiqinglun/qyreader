/// S3ObjectStore 错误分类单测：区分「对象不存在」与「读取失败」。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:minio/minio.dart';
import 'package:minio/models.dart';
// ignore: implementation_imports
import 'package:minio/src/minio_client.dart' show MinioResponse;
import 'package:qy_reader/data/sync/s3_object_store.dart';

MinioResponse _resp(int status) => MinioResponse.bytes(Uint8List(0), status);

void main() {
  test('仅 404 / NoSuchKey / NotFound 判定为对象不存在', () {
    final noSuchKey = MinioS3Error(
      'The specified key does not exist.',
      Error('NoSuchKey', null, 'The specified key does not exist.', null),
      _resp(404),
    );
    final notFound = MinioS3Error(
      'Not Found',
      Error('NotFound', null, 'Not Found', null),
      _resp(404),
    );
    final bare404 = MinioS3Error('Not Found', null, _resp(404));

    expect(isObjectNotFoundError(noSuchKey), isTrue);
    expect(isObjectNotFoundError(notFound), isTrue);
    expect(isObjectNotFoundError(bare404), isTrue);
  });

  test('NoSuchBucket、403、5xx、超时与网络异常一律不算对象不存在', () {
    final noSuchBucket = MinioS3Error(
      'The specified bucket does not exist.',
      Error('NoSuchBucket', null, 'The specified bucket does not exist.', null),
      _resp(404),
    );
    final forbidden = MinioS3Error(
      'Forbidden',
      Error('AccessDenied', null, 'Forbidden', null),
      _resp(403),
    );
    final serverError = MinioS3Error(
      'Server error',
      Error('InternalError', null, 'Server error', null),
      _resp(500),
    );

    expect(isObjectNotFoundError(noSuchBucket), isFalse);
    expect(isObjectNotFoundError(forbidden), isFalse);
    expect(isObjectNotFoundError(serverError), isFalse);
    expect(isObjectNotFoundError(TimeoutException('timeout')), isFalse);
    expect(isObjectNotFoundError(const SocketException('offline')), isFalse);
  });
}
