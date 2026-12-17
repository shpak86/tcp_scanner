import 'dart:math';

import 'tcp_scanner_task_report.dart';
import '../domain/entities/report.dart';
import '../domain/interactor/scanner_isolate_interactor.dart';
import '../presentation/tcp_scanner_task_exception.dart';

class TcpScannerTask {
  final String host;
  late final List<int> ports;
  final Duration socketTimeout;
  final bool shuffle;
  late final int parallelism;
  bool _isRunning = false;
  final List<ScannerIsolateInteractor> _scanners = [];

  bool get isRunning => _isRunning;

  TcpScannerTask(this.host, List<int> ports,
      {this.socketTimeout = const Duration(seconds: 1), this.shuffle = false, int parallelism = 4}) {
    if (ports.isEmpty) {
      throw TcpScannerTaskException('Ports list is empty');
    } else if (parallelism < 1) {
      throw TcpScannerTaskException('\'parallelism\' should be a positive number');
    } else if (ports.any((port)=> port < 0 || 65535 < port )) {
      throw TcpScannerTaskException('Some port is out of range 0-65535');
    }
    //  Copy ports list and shuffle them if it's needed
    var portsList = ports.toSet().toList();
    if (shuffle) portsList.shuffle();
    this.ports = portsList;
    // Calculate number of isolates. The number of isolates can't be more than the number of ports.
    this.parallelism = min(parallelism, ports.length);
  }

  /// Start scanning task
  Future<TcpScannerTaskReport> start() async {
    if (_isRunning) {
      throw TcpScannerTaskException('Scanning is in progress');
    }
    _isRunning = true;
    try {
      // Drop scanners from a previous run so terminated isolates are never reused
      _scanners.clear();
      // Split the list of ports into sublists
      var portsPerScanner = (ports.length / parallelism).ceil();
      var sublistFirstIndex = 0;
      var sublistLastIndex = 0;
      while (sublistFirstIndex < ports.length) {
        sublistLastIndex = min(sublistFirstIndex + portsPerScanner, ports.length);
        var portsSublist = ports.sublist(sublistFirstIndex, sublistLastIndex);
        _scanners.add(ScannerIsolateInteractor(host, portsSublist,
            parallelism: parallelism, shuffle: shuffle, socketTimeout: socketTimeout));
        sublistFirstIndex = sublistLastIndex;
      }
      // Start scan for each sublist
      var reports = await Future.wait(_scanners.map((scanner) => scanner.scan()));
      // Collect results to the resulting report
      var scanReport = Report(host, ports, status: ReportStatus.finished);
      reports.forEach((report) {
        scanReport.addOpen(ports: report.openPorts);
        scanReport.addClosed(ports: report.closedPorts);
      });
      return _reportToTcpScannerTaskReport(scanReport);
    } catch (_) {
      // Release isolates left from a failed run and rethrow
      _scanners.forEach((scanner) => scanner.cancel());
      _scanners.clear();
      rethrow;
    } finally {
      _isRunning = false;
    }
  }

  /// Request scan report report
  Future<TcpScannerTaskReport> get report async {
    var scanReport = Report(host, ports);
    if (_scanners.isEmpty) {
      return _reportToTcpScannerTaskReport(scanReport);
    }
    var reports = await Future.wait(_scanners.map((scanner) => scanner.report));
    reports.forEach((report) {
      scanReport.addOpen(ports: report.openPorts);
      scanReport.addClosed(ports: report.closedPorts);
    });
    // Aggregate the status: progress wins over cancelled, cancelled wins over finished
    if (reports.any((report) => report.status == ReportStatus.progress)) {
      scanReport.status = ReportStatus.progress;
    } else if (reports.any((report) => report.status == ReportStatus.cancelled)) {
      scanReport.status = ReportStatus.cancelled;
    } else if (reports.every((report) => report.status == ReportStatus.finished)) {
      scanReport.status = ReportStatus.finished;
    } else {
      scanReport.status = ReportStatus.undefined;
    }
    return _reportToTcpScannerTaskReport(scanReport);
  }

  /// Cancel scanner task
  Future<TcpScannerTaskReport> cancel() async {
    if (!_isRunning) {
      throw TcpScannerTaskException('TcpScannerTask can\'t be cancelled');
    }
    var scanReport = await report;
    var resultReport = TcpScannerTaskReport(scanReport.host, scanReport.ports, scanReport.openPorts,
        scanReport.closedPorts, TcpScannerTaskReportStatus.cancelled);
    _scanners.forEach((scanner) => scanner.cancel());
    _scanners.clear();
    _isRunning = false;
    return resultReport;
  }

  /// Map Report to TcpScannerTaskReport
  TcpScannerTaskReport _reportToTcpScannerTaskReport(Report report) {
    TcpScannerTaskReportStatus status;
    switch (report.status) {
      case ReportStatus.progress:
        status = TcpScannerTaskReportStatus.progress;
        break;
      case ReportStatus.finished:
        status = TcpScannerTaskReportStatus.finished;
        break;
      case ReportStatus.cancelled:
        status = TcpScannerTaskReportStatus.cancelled;
        break;
      default:
        status = TcpScannerTaskReportStatus.undefined;
        break;
    }
    return TcpScannerTaskReport(report.host, report.ports, report.openPorts, report.closedPorts, status);
  }
}
