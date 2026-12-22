import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyi/assistant.dart';
import 'package:xiaoyi/cloud.dart';
import 'package:xiaoyi/memory.dart';
import 'package:xiaoyi/store.dart';
import 'support.dart';

void main() {
  late Directory dir;
  late MemoryStore db;
  late Assistant bot;
  late List<Json> calls;
  late Json proposal;
  final date = DateTime(2026, 12, 22, 10);
  Future<Reply> say(String s) => bot.turn(s, spokenInput: true, clock: date);
  Memory item(String name, String place) =>
      Memory(name: name, raw: name, item: true, created: date, place: place);
  Future<void> smart() async {
    await db.setOption('mode', 'smart');
    await db.setOption('cloud', '1');
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-actions-');
    db = await testStore(dir);
    calls = [];
    proposal = {};
    bot = Assistant(
      db,
      Cloud(
        db,
        transport: (_, body) async {
          calls.add(body);
          return {
            'choices': [
              {
                'message': {'content': jsonEncode(proposal)},
              },
            ],
          };
        },
      )..key = 'fixture',
    );
  });
  tearDown(() async {
    await bot.close();
    await db.close();
    await dir.delete(recursive: true);
  });
  test(
    'voice relocation updates the original and can be corrected and undone',
    () async {
      final old = item('耳机', '玄关')
        ..notes = '白色'
        ..aliases = '耳麦'
        ..photos = ['${newId()}.jpg'];
      await db.save([old]);
      final result = await say('帮我把之前的耳机移动到书房抽屉。');
      expect(result.changed, isTrue, reason: result.text);
      final row = db.library.get(old.id)!;
      expect(row.name, '耳机');
      expect(row.place, '书房抽屉');
      expect(row.notes, old.notes);
      expect(row.photos, old.photos);
      expect(row.history.length, 2);
      expect(db.library.ordered, hasLength(1));
      await say('刚才说错了，是客厅');
      expect(db.library.get(old.id)!.place, '客厅');
      expect(db.library.get(old.id)!.history.length, 2);
      await say('耳机在哪');
      await say('把它移到床头柜');
      expect(db.library.location(db.library.get(old.id)!), '床头柜');
      await db.undo();
      expect(db.library.get(old.id)!.place, '客厅');
      await say('耳麦的位置改成书房');
      expect(db.library.get(old.id)!.place, '书房');
    },
  );
  test(
    'selection, original location, cancellation and stale move never target another item',
    () async {
      final a = item('钥匙', '桌上'), b = item('钥匙', '门口');
      await db.save([a, b]);
      final options = await say('把钥匙挪到车里');
      expect(options.choose, isTrue);
      expect(options.ids, unorderedEquals([a.id, b.id]));
      expect((await say('第二个')).changed, isTrue);
      expect(db.library.get(options.ids.last)!.place, '车里');
      await say('把钥匙从车里移动到包里');
      expect(db.library.get(options.ids.last)!.place, '包里');
      await say('把钥匙挪到楼下');
      await say('取消');
      await say('把钥匙挪到楼下');
      await db.save([item('水杯', '卧室')]);
      expect((await say('第一个')).changed, isFalse);
      expect((await say('把钥匙从厨房移到门厅')).changed, isFalse);
      expect((await say('不要把水杯移到桌上')).changed, isFalse);
      expect((await say('把新电脑移动到桌上')).changed, isFalse);
      expect(db.library.ordered.length, 3);
      expect(db.library.named('水杯').single.place, '卧室');
    },
  );
  test(
    'container move propagates and a missing destination can be supplied in a follow-up',
    () async {
      final box = item('蓝盒子', '客厅');
      final child = item('耳机', '')..parent = box.id;
      await db.save([box, child]);
      expect((await say('移动蓝盒子')).changed, isFalse);
      expect((await say('放到书房')).changed, isTrue);
      expect(db.library.location(db.library.get(child.id)!), '书房 › 蓝盒子');
      expect(db.library.get(child.id)!.history, hasLength(2));
      expect((await say('把蓝盒子移到耳机')).changed, isFalse);
      expect((await say('把蓝盒子移到蓝盒子')).changed, isFalse);
      expect(db.library.ordered, hasLength(2));
    },
  );
  test(
    'smart model proposes a literal move only, requires confirmation and respects privacy',
    () async {
      await smart();
      final old = item('鼠标', '桌子')..notes = '不要发送';
      await db.save([old]);
      const input = '鼠标换个地方，今后收纳在书房抽屉';
      proposal = {
        'operation': 'move',
        'item': '鼠标',
        'changes': {'place': '书房抽屉'},
      };
      final proposalReply = await say(input);
      expect(proposalReply.confirmAction, isTrue, reason: proposalReply.text);
      expect(calls, hasLength(1));
      expect(jsonEncode(calls), isNot(contains('不要发送')));
      expect(db.library.get(old.id)!.place, '桌子');
      expect((await say('确认')).changed, isTrue);
      expect(db.library.get(old.id)!.place, '书房抽屉');
      proposal['changes'] = {'place': '汽车后备箱'};
      expect((await say(input)).confirmAction, isFalse);
      await db.setOption('privacy', '1');
      expect((await say(input)).changed, isFalse);
      expect(calls, hasLength(2));
      expect((await say('把鼠标移到床头')).changed, isTrue);
      expect(db.library.get(old.id)!.private, isTrue);
    },
  );
  test(
    'opposite directions, per-person repayment and spoken 差 totals stay separate',
    () async {
      await smart();
      for (final s in [
        '小王差我五百块钱',
        '我借给小李200元',
        '我欠小王100',
        '我差了小张三十元',
        '小王还给我一百二',
        '我还给小王五十块',
      ]) {
        final r = await say(s);
        expect(r.changed, isTrue, reason: '$s ${r.text}');
      }
      final all = db.library.totalLoans;
      expect(all.lent, 70000);
      expect(all.borrowed, 13000);
      expect(all.receivable, 58000);
      expect(all.payable, 8000);
      final lent = await say('我借出去多少钱？');
      expect(lent.text, contains('借出 700 元'));
      expect(lent.text, contains('还没收回 580 元'));
      expect(lent.text, contains('小王 380 元'));
      expect((await say('谁还欠我多少钱')).text, contains('小李 200 元'));
      expect((await say('我差了多少钱')).text, contains('还欠 80 元'));
      expect((await say('我还欠小王多少钱')).text, contains('还欠小王 50 元'));
      expect((await say('小王还欠我多少')).text, contains('小王还欠你 380 元'));
      expect((await say('我借给小赵多少钱')).text, contains('小赵 0 元'));
      expect(db.library.ordered, hasLength(6));
      expect(calls, isEmpty);
    },
  );
  test(
    'Mandarin names and fractions are not swallowed into the amount',
    () async {
      final examples = <String, (String, int, LoanKind)>{
        '张三欠了我三百元': ('张三', 30000, LoanKind.lend),
        '我欠李四一百零二': ('李四', 10200, LoanKind.borrow),
        '小李向我借了三块五': ('小李', 350, LoanKind.lend),
        '我找小赵借了两百元五角八分': ('小赵', 20058, LoanKind.borrow),
        '我借给了张三500.02元': ('张三', 50002, LoanKind.lend),
        '我昨天向赵六借了1万2': ('赵六', 1200000, LoanKind.borrow),
        '记个事，王五差我一千二百三十四块': ('王五', 123400, LoanKind.lend),
        '昨天小张借给我50.08块钱': ('小张', 5008, LoanKind.borrow),
      };
      for (final e in examples.entries) {
        final reply = await say(e.key);
        expect(reply.changed, isTrue, reason: '${e.key} ${reply.text}');
        final m = bot.current!;
        expect((m.person, m.cents, m.loan), e.value, reason: e.key);
      }
      expect(bot.current!.occurred.day, 21);
    },
  );
  test(
    'omitted name, amount, inferred direction and full settlement are resolved safely',
    () async {
      expect((await say('我差了三百块')).text, contains('欠谁'));
      expect((await say('小陈')).changed, isTrue);
      expect((await say('李四欠我')).text, contains('多少元'));
      expect((await say('700')).changed, isTrue);
      expect((await say('他还了我两百')).changed, isTrue);
      expect((await say('王五差了50元')).confirmAction, isTrue);
      await say('取消');
      expect(db.library.balances.containsKey('王五'), isFalse);
      expect((await say('李四还清了')).confirmAction, isTrue);
      expect(db.library.totalLoans.receivable, 50000);
      await say('确认');
      expect(db.library.totalLoans.receivable, 0);
      expect(db.library.totalLoans.payable, 30000);
      expect((await say('小陈还我10元')).changed, isFalse);
      expect((await say('我还给小陈301元')).changed, isFalse);
      expect(db.library.totalLoans.payable, 30000);
    },
  );
  test(
    'questions, invalid entries and uncertain amounts never add money',
    () async {
      for (final s in [
        '我欠小赵500元吗',
        '我不欠小赵100元',
        '下周我借给小林100元',
        '我借给小林0元',
        '我欠小林1.231元',
        '我差小林-30元',
        '如果我欠小赵20元',
        '小王欠我30元，小李欠我40元',
        '我还欠小张100元',
      ]) {
        expect((await say(s)).changed, isFalse, reason: s);
      }
      await bot.turn('小李欠我50元', queryOnly: true);
      expect(db.library.ordered, isEmpty);
    },
  );
  test(
    'private records, corrections, undo, deletion and backup restore respect balances',
    () async {
      await bot.turn('小林欠我600元', localOnly: true);
      final id = bot.focus;
      expect((await say('不对，是五百')).changed, isTrue);
      expect(bot.focus, id);
      expect(bot.current!.private, isTrue);
      await db.undo();
      expect(db.library.totalLoans.receivable, 60000);
      expect((await say('小林还我500元')).sensitive, isTrue);
      expect((await say('谁差我钱')).sensitive, isTrue);
      await expectLater(db.remove(id), throwsA(isA<MemoryError>()));
      expect(db.library.totalLoans.receivable, 10000);
      final payload = db.backupData();
      await db.undo();
      await db.restore(payload, dir);
      expect(db.library.balances['小林']!.receivable, 10000);
      await bot.close();
      await db.close();
      db = await testStore(dir);
      bot = Assistant(db, Cloud(db));
      expect((await say('我借出去多少钱')).text, contains('还没收回 100 元'));
    },
  );
  test(
    'events by date, spending and lending physical items stay out of the ledger',
    () async {
      final event = await say('帮我记个事，明天下午三点和小林在公司开会');
      expect(event.changed, isTrue);
      expect(bot.current!.item, isFalse);
      expect(bot.current!.occurred.day, 23);
      await say('记录一个事件，昨天和同事吃饭花了320元');
      await say('电钻借给小王了');
      expect(db.library.named('电钻').single.borrower, '小王');
      expect((await say('明天有什么事？')).text, contains('公司开会'));
      expect((await say('昨天有哪些事件')).text, contains('吃饭'));
      expect((await say('今天有什么安排')).text, contains('没有记录'));
      expect(db.library.balances, isEmpty);
      expect(db.library.ordered, hasLength(3));
    },
  );

  test(
    'two questions can be asked together, including a colloquial loan and repayment',
    () async {
      await say('我借了五百块给小张');
      await say('我差小张两百元');
      await say('我给小张还了一百');
      final result = await say('我借出去多少钱，我差了多少钱？');
      expect(result.text, contains('借出 500 元'));
      expect(result.text, contains('还欠 100 元'));
      expect(result.text, startsWith('你还有 500 元 没收回，你还欠 100 元。'));
      expect((await say('我借出去多少钱我差了多少钱')).text, result.text);
      expect(result.changed, isFalse);
      expect(db.library.ordered, hasLength(3));
      expect((await say('我借了小张300块')).confirmAction, isTrue);
      expect((await say('取消')).changed, isFalse);
      expect(db.library.totalLoans.payable, 10000);
    },
  );
  test(
    'a polite move request is confirmed while location questions are read-only',
    () async {
      final row = item('耳机', '床头');
      await db.save([row]);
      expect((await say('耳机移到卧室了吗？')).changed, isFalse);
      expect((await say('你可以帮我把之前的耳机移到书房吗？')).confirmAction, isTrue);
      expect(db.library.get(row.id)!.place, '床头');
      expect((await say('确认')).changed, isTrue);
      expect(db.library.get(row.id)!.place, '书房');
      await bot.turn('把耳机移到桌上', queryOnly: true);
      expect(db.library.get(row.id)!.place, '书房');
    },
  );
}
