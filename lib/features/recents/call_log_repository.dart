import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show DateUtils;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/contacts/contacts_repository.dart';
import '../../core/contacts/shown_number.dart';
import '../../core/crash_reporting.dart';
import '../../core/diagnostics/lag_diagnostics.dart';
import '../../core/prefs/dialer_prefs.dart';
import '../../core/telecom/call_info.dart';
import '../../core/telecom/telecom_bridge.dart';
import '../blocking/blocking_repository.dart';
import 'call_log.dart';
import '../../l10n/l10n.dart';

/// The system call log. The whole of it is read once Android reports a change; its newest calls also
/// whenever the app opens or a call ends ([refresh]), since that report can be 10 seconds late.
class CallLogRepository {
  CallLogRepository._();

  static final CallLogRepository instance = CallLogRepository._();

  final ValueNotifier<List<CallLogEntry>> calls = ValueNotifier(const []);

  /// False when call-log access is missing (not the default dialer).
  final ValueNotifier<bool> hasAccess = ValueNotifier(true);

  /// False until the first read answers, so Recents doesn't flash "No recent calls" on a cold start.
  final ValueNotifier<bool> loaded = ValueNotifier(false);

  Future<void> start() async {
    // Once loaded with access, the call-log observer keeps it current.
    if (TelecomBridge.instance.onCallLogChanged != null && hasAccess.value) return;
    TelecomBridge.instance.onCallLogChanged = () {
      _shape = null; // something is different, even with the same calls in it
      refresh();
      // Our own "seen" mark changes nothing Recents shows, and the whole log takes seconds on some phones.
      if (_marking || (_ownNotice?.isActive ?? false)) {
        _heldLoad = true;
      } else {
        _loadSoon();
      }
    };
    final read = _load(); // asked first: the cache must never hold up the real read
    if (!loaded.value) await _showCached();
    await read;
  }

  /// The last read, kept so a cold start shows Recents at once while the provider (seconds on a
  /// cold boot) answers, as AOSP Dialer's AnnotatedCallLog does. In the cache folder: never backed up.
  @visibleForTesting
  static Future<File> Function() cacheFile = () async =>
      File('${(await getApplicationCacheDirectory()).path}/call_log.json');

  /// About how many of the newest calls the cache keeps: it's read before the first frame, and a whole
  /// log (thousands of calls) took longer than everything else there. The real read brings the rest.
  static const startupCalls = 200;

  /// [startupCalls], then to the end of that day: a row counts its day's calls ([groupByDay]).
  static int _startupLength(List<CallLogEntry> calls) {
    var n = math.min(startupCalls, calls.length);
    while (n > 0 && n < calls.length && DateUtils.isSameDay(calls[n].date, calls[n - 1].date)) {
      n++;
    }
    return n;
  }

  /// Before the first frame, so a cold start opens on a full Recents rather than filling it a few
  /// frames later. Capped: a slow disk never holds the launch screen up.
  Future<void> preloadCached() {
    _opened = (now(), true);
    final cached = _showCached();
    // What was logged since; the frame doesn't wait for it, nor it for a disk that hangs.
    refresh(after: cached.timeout(const Duration(seconds: 1), onTimeout: () {}));
    return cached.timeout(const Duration(milliseconds: 150), onTimeout: () {});
  }

  Future<void> _showCached() async {
    final revision = _revision;
    try {
      final rows = (jsonDecode(await (await cacheFile()).readAsString()) as List).cast<Map<Object?, Object?>>();
      if (revision != _revision || loaded.value) return; // the real read already answered
      _savedRows = rows;
      _saved = rows.map(_entry).toList();
      calls.value = _saved.where((c) => !_pendingDeletes.contains(c.id)).toList();
      loaded.value = true;
    } catch (_) {
      // No cache yet, or unreadable: wait for the real read.
    }
  }

  static CallLogEntry _entry(Map<Object?, Object?> row) {
    final call = CallLogEntry.fromMap(row);
    rememberSpacing(call.number, call.formatted);
    return call;
  }

  /// What the cache file holds: its rows, and them as calls.
  List<Map<Object?, Object?>> _savedRows = const [];
  List<CallLogEntry> _saved = const [];

  /// Keeps the newest of [rows] (and [calls], the same as calls) for the next cold start, if they changed.
  void _keep(List<Map<Object?, Object?>> rows, List<CallLogEntry> calls) {
    final newest = calls.take(_startupLength(calls)).toList();
    // Against the saved copy, not what's shown: a deletion already took its rows out of that.
    if (sameCalls(newest, _saved)) return;
    _saved = newest;
    _savedRows = rows.take(newest.length).toList();
    _saveCache(_savedRows);
  }

  /// One write at a time, so an older one can't end up on top.
  Future<void> _saving = Future.value();

  Future<void> _saveCache(List<Map<Object?, Object?>>? rows) => _saving = _saving.then((_) async {
    try {
      final file = await cacheFile();
      rows == null ? await file.delete() : await file.writeAsString(jsonEncode(rows));
    } catch (_) {
      // Best effort: the next read writes it again.
    }
  });

  Timer? _reload;
  final _pendingDeletes = <int>{};
  int _revision = 0;

  Future<void>? _reading;

  /// Done once the read in flight (if any) is, failed or not: the contacts read waits for it.
  Future<void> get settled => _reading?.catchError((Object _) {}) ?? Future<void>.value();

  Future<void> _load() {
    _reload?.cancel(); // this read has what that one was for
    return _reading = _read();
  }

  /// A call ending fires a burst of changes; read once they settle.
  void _loadSoon() {
    _reload?.cancel();
    _reload = Timer(const Duration(milliseconds: 300), _load);
  }

  /// The log's newest id and length, and the list that has all of its new calls; null when none is known to.
  (int, int, List<CallLogEntry>)? _shape;

  /// A read of the whole log that a [refresh] overlapped, for the next one to put its newer calls on.
  List<CallLogEntry>? _whole;

  Future<void>? _refreshing;
  bool _refreshAgain = false;
  int _refreshes = 0, _loads = 0, _deletions = 0;

  /// Brings [calls] up to date with the newest calls and drops deleted ones, without the whole log
  /// (seconds on some phones) or Android's notice (10 seconds late for an app in the background).
  /// Asked while one runs, it runs once more. [after]: the saved copy, which these go on top of.
  Future<void> refresh({Future<void>? after}) {
    _refreshAgain = _refreshing != null;
    return _refreshing ??= _refresh(after).whenComplete(() {
      _refreshing = null;
      if (_refreshAgain) return refresh();
    });
  }

  Future<void> _refresh(Future<void>? after) async {
    if (!hasAccess.value) return;
    _refreshes++;
    final deletions = _deletions;
    final asked = now();
    final (id, count) = switch (_shape) {
      (final id, final count, final list) when identical(list, calls.value) => (id, count),
      _ => (-1, 0), // any other list is brought up to date
    };
    final Map<String, Object?>? answer;
    try {
      answer = await TelecomBridge.instance.getNewestCalls(id, count);
      await after;
    } on MissingPluginException {
      return; // Widget tests have no native side.
    } on PlatformException catch (e, stack) {
      // Without access, the read of the whole log says so.
      if (e.code != 'NO_PERMISSION') reportOnce('call_log_newest', e, stack);
      return;
    }
    if (answer == null) return _noteStale(calls.value, asked);
    if (answer['processMs'] case final int age) _processStart = now().subtract(Duration(milliseconds: age));
    if (deletions != _deletions) {
      refresh(); // read before a deletion: it may still have those calls
      return;
    }
    final ids = (answer['ids']! as List).cast<int>().toSet();
    final rows = (answer['rows']! as List)
        .cast<Map<Object?, Object?>>()
        .where((row) => !_pendingDeletes.contains(row['id']))
        .toList();
    final newest = rows.map(_entry).toList();
    final fresh = {for (final c in newest) c.id};
    // Of an older list, what's still in the log and not among the newest.
    bool stays(Object? id) => ids.contains(id) && !fresh.contains(id) && !_pendingDeletes.contains(id);
    final under = _whole ?? calls.value;
    _whole = null;
    final list = [...newest, ...under.where((c) => stays(c.id))];
    final before = calls.value;
    if (!sameCalls(list, before)) calls.value = list;
    loaded.value = true;
    _noteStale(before, asked);
    _keep([...rows, ..._savedRows.where((r) => stays(r['id']))], [...newest, ..._saved.where((c) => stays(c.id))]);
    // More calls came than it reads: the whole log has the rest.
    final known = under.fold(0, (id, c) => math.max(id, c.id));
    final have = {for (final c in list) c.id, ..._pendingDeletes};
    final gap = under.isNotEmpty && ids.any((id) => id > known && !have.contains(id));
    _shape = gap || _refreshAgain ? null : (ids.fold(0, math.max), ids.length, calls.value);
    if (gap && _loads == 0) _loadSoon();
  }

  Set<String> _live = const {};
  List<Timer> _afterCall = const [];

  /// The calls going on. One that's over is logged a moment later, and the vault takes its own out
  /// 3 seconds later: look then, however late Android's notice is.
  void callsChanged(CallSnapshot snapshot) {
    // Some vivo phones never remove a missed call, so one that's disconnected counts as over.
    final live = {
      for (final c in snapshot.calls)
        if (c.state != CallState.disconnected) c.id,
    };
    final ended = _live.difference(live).isNotEmpty;
    _live = live;
    if (ended || live.isNotEmpty) _opened = null; // logged late because it was still going on
    if (!ended) return;
    for (final timer in _afterCall) {
      timer.cancel();
    }
    _afterCall = [
      for (final ms in [500, 1500, 4000]) Timer(Duration(milliseconds: ms), refresh),
    ];
  }

  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  /// When the app was last opened and whether it had to start, until [_noteStale] has no more to check.
  (DateTime, bool)? _opened;
  bool _openNoted = false;
  DateTime? _processStart;

  /// The app is back on screen after being out of sight.
  void returned() {
    _opened = _live.isEmpty && !_afterCall.any((t) => t.isActive) ? (now(), false) : null;
    _openNoted = false;
  }

  /// Notes on every report how up to date the list was when the app last opened, and reports a call that
  /// was over before then but took over a second to show ([before] is the list without it). Timings only.
  void _noteStale(List<CallLogEntry> before, DateTime asked) {
    final opened = _opened;
    if (opened == null) return;
    final (at, started) = opened;
    final took = now().difference(at);
    if (took.inMinutes > 0) {
      _opened = null; // Android's notice takes 10 seconds and the slowest read 14: later is something else
      return;
    }
    final newest = before.firstOrNull?.date;
    final stale =
        newest != null && calls.value.any((c) => c.date.isAfter(newest) && c.date.add(c.duration).isBefore(at));
    if (_openNoted && !stale) return;
    _openNoted = true;
    final newProcess = _processStart != null && at.difference(_processStart!).inSeconds < 10;
    final how = !started
        ? 'returned'
        : newProcess
        ? 'new process'
        : 'new engine';
    reportKeys({
      'calls_open': how,
      'calls_stale_ms': stale ? '${took.inMilliseconds}' : '0',
      'calls_read_ms': '${now().difference(asked).inMilliseconds}',
    });
    if (stale && took.inSeconds > 0) _reportStale(how);
  }

  Future<void> _reportStale(String how) async {
    if (!await DialerPrefs.instance.onceADay('stale_calls_reported')) return;
    reportOnce('StaleCalls', ReportedFailure('StaleCalls', how), StackTrace.current);
  }

  Future<void> _read() async {
    final diagnosticTimer = Stopwatch()..start();
    LagDiagnostics.instance.action(DiagnosticAction.callLogLoad);
    final revision = ++_revision;
    final refreshes = _refreshes;
    final asked = now();
    _loads++;
    try {
      final log = await TelecomBridge.instance.getCallLog();
      if (revision != _revision) return;
      final rows = log.where((row) => !_pendingDeletes.contains(row['id'])).toList();
      final loaded = rows.map(_entry).toList();
      _keep(rows, loaded);
      var shown = false;
      if (_refreshing != null || refreshes != _refreshes) {
        // Newer calls may be on the list already, or deleted ones off it: ask again and put this under that.
        _shape = null;
        _whole = loaded;
        await refresh().timeout(const Duration(seconds: 3), onTimeout: () {});
        if (revision != _revision) return;
        shown = !identical(_whole, loaded);
        _whole = null;
      }
      // Unchanged rows (a change elsewhere in the log) rebuild nothing.
      if (!shown && !sameCalls(loaded, calls.value)) {
        final before = calls.value;
        calls.value = loaded;
        _noteStale(before, asked);
      }
      hasAccess.value = true;
      this.loaded.value = true;
    } on PlatformException catch (e) {
      if (revision != _revision) return;
      if (e.code != 'NO_PERMISSION') rethrow;
      calls.value = const [];
      _saved = const [];
      _savedRows = const [];
      _saveCache(null); // no access, so keep no copy either
      hasAccess.value = false;
      loaded.value = true;
    } finally {
      _loads--;
      LagDiagnostics.instance.action(DiagnosticAction.callLogLoad, elapsed: diagnosticTimer.elapsed);
    }
  }

  /// Whether [a] and [b] are the same rows, field for field but [CallLogEntry.isNew], which no screen shows.
  @visibleForTesting
  static bool sameCalls(List<CallLogEntry> a, List<CallLogEntry> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i];
      if (x.id != y.id ||
          x.number != y.number ||
          x.formatted != y.formatted ||
          x.name != y.name ||
          x.networkName != y.networkName ||
          x.type != y.type ||
          x.date != y.date ||
          x.duration != y.duration ||
          x.simId != y.simId ||
          x.isPrivate != y.isPrivate ||
          x.app != y.app ||
          x.appPackage != y.appPackage ||
          x.isVideo != y.isVideo ||
          x.isWifi != y.isWifi ||
          x.isHd != y.isHd ||
          x.isVolte != y.isVolte ||
          x.isVonr != y.isVonr) {
        return false;
      }
    }
    return true;
  }

  Future<void> delete(Iterable<int> ids) async {
    final deleting = ids.toSet().difference(_pendingDeletes);
    if (deleting.isEmpty) return;
    final removed = calls.value.where((c) => deleting.contains(c.id)).toList();
    _pendingDeletes.addAll(deleting);
    ++_revision;
    calls.value = calls.value.where((c) => !deleting.contains(c.id)).toList();
    try {
      await TelecomBridge.instance.deleteCalls(deleting.toList());
    } catch (_) {
      _pendingDeletes.removeAll(deleting);
      ++_revision;
      final current = {for (final c in calls.value) c.id: c};
      for (final c in removed) {
        current.putIfAbsent(c.id, () => c);
      }
      calls.value = current.values.toList()..sort((a, b) => b.date.compareTo(a.date));
      rethrow;
    }
    _pendingDeletes.removeAll(deleting);
    ++_revision;
    ++_deletions;
    // A read failure must not turn a successful deletion into a failed deletion.
    try {
      await _load();
    } on PlatformException {
      // The next observer notification retries the read.
    }
  }

  /// Marks missed calls seen (clears their notification). Asks the call log itself rather than
  /// [calls], which can still be loading or predate the missed call when the app opens.
  Future<void> markMissedSeen() async {
    var marked = 0;
    _marking = true;
    try {
      marked = await TelecomBridge.instance.markMissedRead();
    } on PlatformException {
      // No call log access yet; the next open retries.
    } on MissingPluginException {
      // Widget tests have no native side.
    } finally {
      _marking = false;
      // Its notice can come before the answer or a moment after.
      if (marked > 0) {
        _ownNotice?.cancel();
        _ownNotice = Timer(const Duration(seconds: 2), () {});
      } else if (_heldLoad) {
        _loadSoon(); // nothing was marked, so that notice was something else's
      }
      _heldLoad = false;
    }
  }

  /// While marking calls seen, and for a moment after: a notice then is most likely only that.
  bool _marking = false, _heldLoad = false;
  Timer? _ownNotice;

  /// The SIM to call [number] on without asking: the one its newest logged call used; null when
  /// it has none, and the caller asks. Call-log `simId`s are the same `component|accountId` as
  /// `getSims()`, but may name a SIM since removed: callers check.
  String? recentSim(String number) {
    final key = numberKey(number);
    if (key.isEmpty) return null;
    for (final c in calls.value) {
      final sim = c.simId;
      if (sim != null && sim.isNotEmpty && numberKey(c.number) == key) return sim;
    }
    return null;
  }

  /// The number the keypad's empty Call button fills in ([DialerPrefs.emptyCall]): the newest call's,
  /// or the newest outgoing one's, that can be called back; null when there's none.
  String? get redialNumber {
    final any = DialerPrefs.instance.emptyCall.value == 'last';
    for (final c in calls.value) {
      if (c.number.isEmpty || c.isPrivate || c.isApp || c.type == CallType.blocked) continue;
      if (c.type == CallType.outgoing) return c.number;
      // A caller blocked since counts as blocked, as Calls hides them.
      if (any && !BlockingRepository.instance.isBlocked(c.number)) return c.number;
    }
    return null;
  }
}

/// What Recents shows for a call: [callerText], or Private number.
String callerName(AppLocalizations l10n, CallLogEntry call) =>
    call.isPrivate || call.number.isEmpty ? l10n.privateNumber : callerText(call);

/// Who [call] was with: the saved contact, else the network's name for the number, else the name
/// Android kept with the call, else the number.
String callerText(CallLogEntry call) {
  final contacts = ContactsRepository.instance;
  String? named(String? name) => name == null || name.trim().isEmpty ? null : name.trim();
  // Android's kept name is the contact's when the call was logged. It leads only while the contacts
  // can't be asked; after that it's a contact since deleted. An app's calls keep the app's own name.
  final keptFirst = call.isApp || !contacts.loaded;
  return contacts.nameFor(call.number) ??
      (keptFirst ? named(call.name) ?? named(call.networkName) : named(call.networkName) ?? named(call.name)) ??
      shownNumber(call.number, call.formatted);
}

/// Who a call is with, for grouping: the saved contact (all their numbers), else the number;
/// only the number while Calls doesn't group by contact ([DialerPrefs.groupByContact]).
String callerKey(CallLogEntry call) {
  if (!DialerPrefs.instance.groupByContact.value) return numberKey(call.number);
  final id = ContactsRepository.instance.contactFor(call.number)?.id;
  return id != null ? 'contact:$id' : numberKey(call.number);
}
