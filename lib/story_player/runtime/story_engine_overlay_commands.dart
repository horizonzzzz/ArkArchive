part of 'story_engine.dart';

extension _StoryEngineOverlayCommands on StoryEngine {
  // ============ avgdisplay ============

  Future<void> _avgDisplay(StoryCommand c) async {
    // 保留参考端的数字样式名称用于诊断，不代表支持对应样式的渲染。
    const styleMap = {
      1: 'animetext',
      2: 'spine',
      3: 'effect',
      4: 'bgeffect',
      5: 'bg',
      6: 'animekv',
      7: 'character',
    };
    const slotMap = {1: 'bgover', 2: 'charover', 3: 'cgover'};
    var style = c.value('style');
    final numericStyle = int.tryParse(style);
    if (numericStyle != null && styleMap.containsKey(numericStyle)) {
      style = styleMap[numericStyle]!;
    }
    var slot = c.value('slot');
    final numericSlot = int.tryParse(slot);
    if (numericSlot != null && slotMap.containsKey(numericSlot)) {
      slot = slotMap[numericSlot]!;
    }
    if (!['bgover', 'charover', 'cgover'].contains(slot)) {
      warn('第 ${c.line} 行：avgdisplay 槽位无效：$slot');
      return;
    }
    final id = c.value('id');
    final name = c.value('name');
    final seconds = scaled(c.number('duration', style == 'bg' ? .1 : 0));
    if (name.isEmpty) {
      state.avgDisplays.remove(id);
      _changed();
      return;
    }
    if (style != 'bg') {
      warn('第 ${c.line} 行：avgdisplay 样式参考端同样不支持：$style');
      return;
    }
    final item = AvgDisplayItem(
      id,
      ['bgover', 'charover', 'cgover'].contains(slot) ? slot : 'bgover',
      name,
    );
    final from = c.args.containsKey('afrom') ? c.number('afrom') : 1.0;
    final to = c.args.containsKey('ato') ? c.number('ato') : 0.0;
    state.avgDisplays[id] = item;
    await _transition(c, 'avgdisplay:$id', seconds, (t) {
      item.alpha = _lerp(from, to, t);
    });
  }

  // ============ showitem ============

  Future<void> _showItem(StoryCommand c) async {
    final fadeMs = math.max(0.0, c.number('fadetime', .5)) * 1000;
    var style = c.value('style', 'photo');
    if (style != 'photo' && style != 'cutin') {
      if (_itemSlotInUse) {
        _itemSlotInUse = false;
        await _hideShowItems(fadeMs);
      }
      warn('第 ${c.line} 行：showitem 样式未注册：$style');
      return;
    }
    final image = c.value('image');
    var fadeStyle = c.value('fadestyle').trim().toLowerCase();
    const valid = [
      'fade',
      'horiz_expand_center',
      'horiz_expand_left2right',
      'horiz_expand_right2left',
      'vert_expand_center',
      'vert_expand_top2bottom',
      'vert_expand_bottom2top',
    ];
    if (!valid.contains(fadeStyle)) fadeStyle = 'fade';
    if (state.showItems.isNotEmpty) {
      await _hideShowItems(fadeMs);
    }
    final item = ShowItem(
      style: style,
      image: image,
      width: c.args.containsKey('width') ? c.number('width') : double.nan,
      offsetX: c.number('offsetx'),
      offsetY: c.number('offsety'),
      blackAlpha: c.number('black', .4).clamp(0.0, 1.0).toDouble(),
      fadeStyle: fadeStyle,
    );
    final expand = style == 'cutin' && fadeStyle != 'fade';
    final horiz = fadeStyle.startsWith('horiz');
    final targetW = item.width.isNaN
        ? (imageNaturalWidth?.call(image) ?? 100.0)
        : item.width;
    item.maskW = expand ? (horiz ? 0 : targetW) : 1280;
    item.maskH = expand ? (horiz ? 720 : 0) : 720;
    item.alpha = fadeMs > 0 && !expand ? 0 : 1;
    state.showItems.add(item);
    _itemSlotInUse = true;
    if (expand) {
      await animate('showItemMask', fadeMs / 1000, (t) {
        item.maskW = horiz ? _lerp(0, targetW, t) : targetW;
        item.maskH = horiz ? 720 : _lerp(0, 720, t);
      }, ease: 'OutQuad');
    } else if (item.alpha < 1) {
      await animate(
        'showItem',
        fadeMs / 1000,
        (t) => item.alpha = t,
        ease: 'OutQuad',
      );
    }
  }

  Future<void> _hideItem(StoryCommand c) async {
    final fadeMs = math.max(0.0, c.number('fadetime', .5)) * 1000;
    _itemSlotInUse = false;
    await _hideShowItems(fadeMs);
  }

  Future<void> _hideShowItems(double fadeMs) async {
    // 参考端 hideShowItem：淡出期间保持可见，结束后移除；重复隐藏为无操作。
    final old = state.showItems.where((it) => it.hideEpoch == 0).toList();
    if (old.isEmpty) return;
    if (fadeMs <= 0) {
      state.showItems.removeWhere(old.contains);
      _changed();
      return;
    }
    final epoch = _epoch;
    final futures = <Future<void>>[];
    for (final item in old) {
      final session = ++item.hideEpoch;
      final expand = item.style == 'cutin' && item.fadeStyle != 'fade';
      final horiz = item.fadeStyle.startsWith('horiz');
      Future<void> fade;
      if (expand) {
        // 展开式：遮罩收拢（压暗板随窗口展开度同步衰减，见 painter）。
        final fromW = item.maskW, fromH = item.maskH;
        fade = animate('hideItem:${item.hashCode}', fadeMs / 1000, (t) {
          if (item.hideEpoch != session) return;
          item.maskW = horiz ? fromW * (1 - t) : fromW;
          item.maskH = horiz ? fromH : fromH * (1 - t);
        }, ease: 'OutQuad');
      } else {
        // photo 参考端先重置 alpha=1；cutin+fade 从当前 alpha 续淡。
        if (item.style != 'cutin') item.alpha = 1;
        final from = item.alpha;
        fade = animate('hideItem:${item.hashCode}', fadeMs / 1000, (t) {
          if (item.hideEpoch != session) return;
          item.alpha = from * (1 - t);
        }, ease: 'OutQuad');
      }
      futures.add(
        fade.then((_) {
          if (epoch == _epoch && state.showItems.remove(item)) _changed();
        }),
      );
    }
    await Future.wait(futures);
  }

  // ============ 立绘切入 ============

  Future<void> _characterCutin(StoryCommand c) async {
    final widgetId = c.value('widgetid');
    if (widgetId.isEmpty) {
      warn('第 ${c.line} 行：charactercutin 缺少 widgetID');
      return;
    }
    final fadeMs = scaled(c.number('fadetime', .4)) * 1000;
    final name = c.value('name');
    var fadeStyle = c.value('fadestyle').trim().toLowerCase();
    const valid = [
      'fade',
      'horiz_expand_center',
      'horiz_expand_left2right',
      'horiz_expand_right2left',
      'vert_expand_center',
      'vert_expand_top2bottom',
      'vert_expand_bottom2top',
    ];
    if (!valid.contains(fadeStyle)) fadeStyle = 'fade';
    final block = c.flag('block');
    if (name.isEmpty) {
      // 参考端 hideSlot：用窗口自身 fadestyle，淡出期间保持可见，结束后才销毁。
      final existing = state.cutins[widgetId];
      if (existing == null) return;
      final session = ++existing.hideEpoch;
      Future<void> fade;
      if (existing.fadeStyle == 'fade') {
        final from = existing.alpha;
        fade = animate('cutin:$widgetId', fadeMs / 1000, (t) {
          if (existing.hideEpoch == session) existing.alpha = from * (1 - t);
        });
      } else {
        final horiz = existing.fadeStyle.startsWith('horiz');
        final fromW = existing.maskW, fromH = existing.maskH;
        fade = animate('cutin:$widgetId', fadeMs / 1000, (t) {
          if (existing.hideEpoch != session) return;
          existing.maskW = horiz ? fromW * (1 - t) : fromW;
          existing.maskH = horiz ? fromH : fromH * (1 - t);
        });
      }
      unawaited(
        fade.then((_) {
          if (existing.hideEpoch == session &&
              state.cutins[widgetId] == existing) {
            state.cutins.remove(widgetId);
            _changed();
          }
        }),
      );
      if (block) await fade;
      return;
    }
    final showCharacter = name != 'char_empty';
    final existing = state.cutins[widgetId];
    if (!showCharacter && existing == null) {
      warn('第 ${c.line} 行：charactercutin 未找到立绘 $name，仅展示空窗口');
    }
    if (existing != null) {
      final session = ++existing.hideEpoch;
      final fromX = existing.rootX, fromY = existing.rootY;
      final fromContentX = existing.contentX, fromContentY = existing.contentY;
      final fromZoom = existing.zoom, fromAlpha = existing.alpha;
      final fromMaskW = existing.maskW, fromMaskH = existing.maskH;
      final toX = c.args.containsKey('offsetx')
          ? 640 + c.number('offsetx')
          : fromX;
      final toY = c.args.containsKey('offsety')
          ? 360 - c.number('offsety')
          : fromY;
      final toContentX = c.args.containsKey('povx')
          ? -c.number('povx')
          : fromContentX;
      final toContentY = c.args.containsKey('povy')
          ? c.number('povy')
          : fromContentY;
      final toZoom = c.number('zoom', fromZoom);
      final toWidth = c.number('width', fromMaskW);
      final sameCharacter =
          showCharacter &&
          existing.characters.isNotEmpty &&
          existing.characters.last.name == name;
      final oldCharacters = sameCharacter
          ? <CutinCharacter>[]
          : existing.characters.toList();
      final next = !sameCharacter && showCharacter
          ? CutinCharacter(name, 0)
          : null;
      if (next != null) existing.characters.add(next);
      existing.fadeStyle = fadeStyle;
      existing.targetW = toWidth;
      final fade =
          animate('cutin:$widgetId', fadeMs / 1000, (t) {
            existing.alpha = _lerp(fromAlpha, 1, t);
            existing.rootX = _lerp(fromX, toX, t);
            existing.rootY = _lerp(fromY, toY, t);
            existing.contentX = _lerp(fromContentX, toContentX, t);
            existing.contentY = _lerp(fromContentY, toContentY, t);
            existing.zoom = _lerp(fromZoom, toZoom, t);
            existing.maskW = _lerp(fromMaskW, toWidth, t);
            existing.maskH = _lerp(fromMaskH, 720, t);
            for (final character in oldCharacters) {
              character.alpha = 1 - t;
            }
            if (next != null) next.alpha = t;
          }).then((_) {
            if (existing.hideEpoch == session &&
                state.cutins[widgetId] == existing) {
              existing.characters.removeWhere(oldCharacters.contains);
              _changed();
            }
          });
      if (block) await fade;
      return;
    }
    final window = CutinWindow(widgetId)
      ..fadeStyle = fadeStyle
      ..characters.addAll(showCharacter ? [CutinCharacter(name, 1)] : [])
      ..charOffsetX = c.number('charoffsetx')
      ..charOffsetY = c.number('charoffsety')
      ..rootX = 640 + c.number('offsetx')
      ..rootY = 360 - c.number('offsety')
      ..contentX = -c.number('povx')
      ..contentY = c.number('povy')
      ..zoom = c.number('zoom', 1)
      ..targetW = c.number('width', 200)
      ..targetH = 720;
    final horiz = fadeStyle.startsWith('horiz');
    window.maskW = fadeStyle == 'fade'
        ? window.targetW
        : (horiz ? 0 : window.targetW);
    window.maskH = fadeStyle == 'fade' ? 720 : (horiz ? 720 : 0);
    window.alpha = fadeStyle == 'fade' ? 0 : 1;
    state.cutins[widgetId] = window;
    if (fadeMs > 0) {
      final fade = animate('cutin:$widgetId', fadeMs / 1000, (t) {
        if (fadeStyle == 'fade') {
          window.alpha = t;
        } else if (horiz) {
          window.maskW = _lerp(0, window.targetW, t);
        } else {
          window.maskH = _lerp(0, 720, t);
        }
      });
      if (block) await fade;
    } else {
      window.alpha = 1;
      window.maskW = window.targetW;
      window.maskH = 720;
    }
  }

  // ============ 旁白 / 贴纸 / 印章 ============

  String _alignment(String value) {
    final raw = value.trim().toLowerCase();
    return ['left', 'center', 'right'].contains(raw) ? raw : 'left';
  }

  void _logOverlay(StoryCommand c) {
    final raw = c.value('text');
    final text = translate(raw);
    if (c.flag('hidelog') || text.isEmpty) return;
    final rawText = translate(raw, keepNickname: true);
    _flushMultiline();
    _resetMultiline();
    if (c.flag('multi') &&
        _overlayLogSource == c.tag &&
        state.history.isNotEmpty) {
      final previous = state.history.last;
      state.history[state.history.length - 1] = DialogueLine(
        '',
        previous.text + text,
        c.line,
        rawSpeaker: '',
        rawText: previous.templateText + rawText,
      );
    } else {
      state.history.add(
        DialogueLine('', text, c.line, rawSpeaker: '', rawText: rawText),
      );
    }
    _overlayLogSource = c.flag('multi') ? c.tag : null;
  }

  Future<void> _subtitle(StoryCommand c) async {
    final raw = c.value('text');
    final text = translate(raw);
    if (text.isEmpty) {
      state.subtitle = null;
      _changed();
      return;
    }
    final rawText = translate(raw, keepNickname: true);
    final x = c.number('x'), y = c.number('y');
    if (x < 0 || x > 1280 || y < 0 || y > 720) return;
    final width = math.min(c.number('width', 1280), 1280 - x);
    final overlay =
        OverlayText(
            'subtitle',
            x: x,
            y: y,
            width: width,
            size: c.number('size', 24),
            alignment: _alignment(c.value('alignment')),
          )
          ..text = text
          ..rawText = rawText
          ..alpha = 1
          ..visible = true
          ..typingMs = currentSpeed.typingMs
          ..typingTime = 0
          ..revealed = 0;
    state.subtitle = overlay;
    _changed();
    _waitingInput = true;
  }

  Future<void> _sticker(StoryCommand c) async {
    final id = c.value('id');
    if (id.isEmpty) {
      warn('第 ${c.line} 行：sticker 缺少 id');
      return;
    }
    final multi = c.flag('multi');
    final existing = state.stickers[id];
    final duration = c.number('duration', -1);
    final fadeMs = (duration > 0 ? duration : .15) * 1000;
    final block = c.flag('block', existing == null);
    if (existing != null && !multi) {
      // 参考端 hideSticker：池淡出期间保持可见，从当前 alpha 续淡到 0。
      state.stickers.remove(id);
      state.stickers['#fading:$id'] = existing;
      final epoch = _epoch;
      final from = existing.alpha;
      unawaited(
        animate('stickerFade:$id', fadeMs / 1000, (t) {
          existing.alpha = from * (1 - t);
        }).then((_) {
          if (epoch == _epoch && state.stickers['#fading:$id'] == existing) {
            state.stickers.remove('#fading:$id');
            _changed();
          }
        }),
      );
      _changed();
      if (block) _waitingInput = true;
      return;
    }
    final raw = c.value('text');
    final text = translate(raw);
    final rawText = translate(raw, keepNickname: true);
    final x = c.number('x'), y = c.number('y');
    if (existing != null && multi) {
      existing.text += text;
      existing.rawText = existing.templateText + rawText;
      existing.typingTime = existing.revealed * existing.typingMs;
      _changed();
      if (block) _waitingInput = true;
      return;
    }
    if (x < 0 || x > 1280 || y < 0 || y > 720 || text.isEmpty) return;
    if (state.stickers.length >= 20) {
      warn('第 ${c.line} 行：sticker 数量达到上限 20');
    }
    final delay = double.tryParse(c.value('delay'));
    final overlay =
        OverlayText(
            id,
            x: x,
            y: y,
            width: math.min(c.number('width', 1280), 1280 - x),
            size: c.number('size', 24),
            alignment: _alignment(c.value('alignment')),
          )
          ..text = text
          ..rawText = rawText
          ..alpha = 0
          ..visible = true
          ..typingMs =
              (delay == null ? 1 : delay / (baseTypingMs / 1000)) *
              currentSpeed.typingMs
          ..typingTime = 0
          ..revealed = 0;
    state.stickers[id] = overlay;
    unawaited(
      animate('stickerIn:$id', fadeMs / 1000, (t) => overlay.alpha = t),
    );
    _changed();
    if (block) _waitingInput = true;
  }

  Future<void> _stickerTween(StoryCommand c) async {
    final id = c.value('id');
    final sticker = state.stickers[id];
    if (id.isEmpty || sticker == null) return;
    final isend = c.flag('isend');
    final queue = _stickerTweens.putIfAbsent(id, () => []);
    final hasPos = _hasPoint(c.value('pto'));
    final posFrom = _hasPoint(c.value('pfrom'))
        ? _point(c.value('pfrom'))
        : Offset(sticker.x, sticker.y);
    final posTo = hasPos ? _point(c.value('pto')) : posFrom;
    if (hasPos) {
      queue.add(
        _StickerStep(
          'position',
          math.max(0.0, c.number('pduration')) * 1000,
          c.flag('join'),
          posFrom,
          posTo,
        ),
      );
    }
    if (c.args.containsKey('rto')) {
      queue.add(
        _StickerStep(
          'rotation',
          math.max(0.0, c.number('rduration')) * 1000,
          c.flag('join'),
          null,
          null,
          from: c.number('rfrom', 0),
          to: c.number('rto', 0),
        ),
      );
    }
    if (c.args.containsKey('ato')) {
      queue.add(
        _StickerStep(
          'alpha',
          math.max(0.0, c.number('aduration')) * 1000,
          c.flag('join'),
          null,
          null,
          from: c.number('afrom', 0),
          to: c.number('ato', 0),
        ),
      );
    }
    if (!isend) return;
    _stickerTweens.remove(id);
    // join 步骤与上一步并行，否则顺序执行。
    var start = 0.0;
    final steps = <(double start, _StickerStep step)>[];
    var prevEnd = 0.0;
    for (final step in queue) {
      if (!step.join) {
        start = math.max(start, prevEnd);
        prevEnd = start;
      }
      steps.add((start, step));
      prevEnd = math.max(prevEnd, start + step.durationMs);
    }
    final totalMs = steps.fold<double>(
      0,
      (a, s) => math.max(a, s.$1 + s.$2.durationMs),
    );
    final epoch = _epoch;
    final future =
        animate('stickerTween:$id', math.max(totalMs, 1) / 1000, (t) {
          final now = t * totalMs;
          for (final (startAt, step) in steps) {
            if (now < startAt) continue;
            final local = step.durationMs <= 0
                ? 1.0
                : ((now - startAt) / step.durationMs).clamp(0.0, 1.0);
            switch (step.kind) {
              case 'position':
                sticker.x = _lerp(step.fromPos!.dx, step.toPos!.dx, local);
                sticker.y = _lerp(step.fromPos!.dy, step.toPos!.dy, local);
              case 'rotation':
                sticker.rotation = _lerp(step.from, step.to, local);
              case 'alpha':
                sticker.alpha = _lerp(step.from, step.to, local);
            }
          }
        }).then((_) {
          if (epoch == _epoch) _changed();
        });
    if (c.flag('block') && isend) await future;
  }

  Future<void> _timerSticker(StoryCommand c) async {
    final limit = c.args.containsKey('time') ? c.number('time').round() : -1;
    final overlay =
        TimerSticker(
            x: c.number('x'),
            y: c.number('y'),
            width: c.number('width', 1280),
            size: c.number('size', 24),
          )
          ..limitSeconds = limit
          ..alpha = c.number('afrom', 0)
          ..visible = true
          ..elapsedSeconds = 0;
    if (limit > 0) overlay.startMicros = _nowUs();
    state.timer = overlay;
    final durationMs = math.max(0.0, c.number('duration', 1)) * 1000;
    final to = c.number('ato', 1);
    final from = overlay.alpha;
    unawaited(
      animate(
        'timer',
        (durationMs <= 0 ? 130.0 : durationMs) / 1000,
        (t) => overlay.alpha = _lerp(from, to, t),
      ),
    );
    _changed();
  }

  Future<void> _timerClear(StoryCommand c) async {
    final timer = state.timer;
    if (timer == null) return;
    final durationMs = math.max(0.0, c.number('duration', .13)) * 1000;
    final from = timer.alpha;
    final epoch = _epoch;
    final future =
        animate(
          'timerOut',
          durationMs / 1000,
          (t) => timer.alpha = from * (1 - t),
        ).then((_) {
          if (epoch == _epoch) {
            if (state.timer == timer) state.timer = null;
            _changed();
          }
        });
    unawaited(future);
  }

  Future<void> _stickerClear(StoryCommand c) async {
    // 参考端 clearStickers(150)：池淡出期间保持可见，结束后移除；计时器立即清除。
    final epoch = _epoch;
    final old = state.stickers.entries
        .where((entry) => !entry.key.startsWith('#fading:'))
        .map((entry) => entry.value)
        .toList();
    state.stickers.removeWhere((key, _) => !key.startsWith('#fading:'));
    state.timer = null;
    _stickerTweens.clear();
    final futures = <Future<void>>[];
    for (final sticker in old) {
      final fadeKey = '#fading:${sticker.id}';
      state.stickers[fadeKey] = sticker;
      final from = sticker.alpha;
      futures.add(
        animate('stickerFade:${sticker.id}', .15, (t) {
          sticker.alpha = from * (1 - t);
        }).then((_) {
          if (epoch == _epoch && state.stickers[fadeKey] == sticker) {
            state.stickers.remove(fadeKey);
            _changed();
          }
        }),
      );
    }
    _changed();
    if (c.flag('block')) await Future.wait(futures);
  }

  List<String> _stampSegments(String content) {
    final segments = <String>['', ''];
    final regex = RegExp(r'<p\s*=\s*(\d+)>(.*?)(?:</>|$)', dotAll: true);
    var matched = false;
    for (final match in regex.allMatches(content)) {
      matched = true;
      final index = (int.tryParse(match[1] ?? '') ?? 1) - 1;
      if (index >= 0 && index < segments.length) {
        segments[index] = (match[2] ?? '').trim();
      }
    }
    if (!matched) segments[0] = content.trim();
    return segments;
  }

  Future<void> _animText(StoryCommand c) async {
    final name = c.value('name');
    if (name != 'group_location_stamp') {
      warn('第 ${c.line} 行：animtext 名称参考端同样不支持：$name');
      return;
    }
    final pos = _point(c.value('pos'));
    final stamp = LocationStamp(
      Offset(pos.dx, -pos.dy),
      _stampSegments(c.text),
      c.value('style'),
    );
    state.stamps.add(stamp);
    _changed();
    if (c.flag('block')) {
      await animate('stamp:${state.stamps.length}', 5, (_) {});
    }
  }

  // ============ interlude 通讯窗口 ============

  static const _interludeSizes = {
    'group_interclude_vertical_common': (320.0, 760.0),
    'group_interclude_square_common': (300.0, 300.0),
    'ui_cutin_mask_vertical': (337.3, 788.5),
    'ui_cutin_mask_horizon': (1689.2, 335.27),
    'interlude_dialog_left': (550.0, 570.0),
    'interlude_dialog_right': (620.0, 590.0),
  };

  InterludeElement _interludeElement(InterludeFrame frame, StoryCommand c) {
    final type = c.number('type').toInt();
    String key;
    if (type == 2) {
      key = 'bg';
    } else if (type == 3) {
      key = 'avatar';
    } else {
      key = _slot(c.value('slot'));
      if (key.isEmpty) key = 'm';
    }
    return frame.elements.putIfAbsent(key, () {
      final element = InterludeElement(key);
      // 参考端 ensureElement：r 槽位默认摆位 (-140, -63)，除非显式 pfrom/pto 覆盖。
      if (key == 'r') element.offset = const Offset(-140, -63);
      return element;
    });
  }

  Future<void> _interlude(StoryCommand c) async {
    final channelArg = c.value('channel');
    final channel = channelArg.isEmpty ? '-1' : channelArg;
    if (c.flag('clear')) {
      // 参考端 clear→hide：dialog 模板按 ato/aduration 淡出（缺省 0/500ms），
      // 其余模板按 tsto/tsduration 比例收拢窗口；淡出期间保持可见，结束后移除。
      final targets = channel == '-1'
          ? state.interludes.values.toList()
          : state.interludes.containsKey(channel)
          ? [state.interludes[channel]!]
          : <InterludeFrame>[];
      if (targets.isEmpty) return;
      final epoch = _epoch;
      final futures = <Future<void>>[];
      for (final frame in targets) {
        frame.voiceActive = false;
        final session = ++frame.hideEpoch;
        final isDialog =
            frame.maskId == 'interlude_dialog_left' ||
            frame.maskId == 'interlude_dialog_right';
        Future<void> fade;
        if (isDialog) {
          final double alphaTo = c.number('ato', -1) >= 0 ? c.number('ato') : 0;
          final scaled = c.number('aduration') * currentSpeed.animateRatio;
          final seconds = scaled > 0 ? scaled : .5;
          final from = frame.alpha;
          fade = animate(
            'interludeClear:${frame.channel}',
            math.max(0.0, seconds),
            (t) {
              if (frame.hideEpoch == session) {
                frame.alpha = _lerp(from, alphaTo, t);
              }
            },
          );
        } else {
          final to = _hasPoint(c.value('tsto'))
              ? _point(c.value('tsto'))
              : Offset.zero;
          final from = frame.templateScale;
          final scaled = c.number('tsduration') * currentSpeed.animateRatio;
          fade = animate(
            'interludeClear:${frame.channel}',
            math.max(0.0, scaled),
            (t) {
              if (frame.hideEpoch != session) return;
              frame.templateScale = Offset.lerp(from, to, t)!;
            },
          );
        }
        futures.add(
          fade.then((_) {
            if (epoch == _epoch &&
                frame.hideEpoch == session &&
                state.interludes[frame.channel] == frame) {
              state.interludes.remove(frame.channel);
              _changed();
            }
          }),
        );
      }
      if (c.flag('block')) await Future.wait(futures);
      return;
    }
    if (channel == '-1') {
      warn('第 ${c.line} 行：interlude 缺少 channel');
      return;
    }
    final existing = state.interludes[channel];
    final InterludeFrame frame;
    if (existing != null) {
      frame = existing;
      frame.hideEpoch++;
      if (_animations.containsKey('interludeClear:$channel')) {
        _cancelAnimation('interludeClear:$channel');
        frame.alpha = 1;
        frame.templateScale = const Offset(1, 1);
      }
    } else {
      frame = InterludeFrame(channel)
        ..alpha = 1
        ..visible = true;
      state.interludes[channel] = frame;
    }
    final maskId = c.value('maskid');
    if (maskId.isNotEmpty) frame.maskId = maskId;
    frame.type = c.number('type').toInt();
    frame.style = c.value('style');
    frame.slot = c.value('slot');
    if (c.args.containsKey('char')) frame.charName = c.value('char');
    if (c.args.containsKey('size')) {
      final size = _point(c.value('size'));
      frame.size = size;
    }
    if (c.args.containsKey('offset')) frame.offset = _point(c.value('offset'));
    final name = c.value('name');
    if (name.isNotEmpty) {
      frame.name = name;
      if (frame.type == 3) frame.avatar = name;
    }
    // 通话浮层由 clear 关闭；脚本中的 switch=false 只表示发言权切换。
    if (c.args.containsKey('switch')) {
      final keepTerminalOpen =
          frame.maskId == 'group_interclude_square_common' &&
          frame.charName.isNotEmpty &&
          !c.flag('switch');
      if (!keepTerminalOpen) frame.visible = c.flag('switch');
    }
    if (c.args.containsKey('icharpos')) {
      frame.dialogCharOffset = _point(c.value('icharpos'));
    }
    if (c.args.containsKey('icharscale')) {
      frame.dialogCharScale = _point(c.value('icharscale'));
    }
    // 模板尺寸：size 为 0 时用模板默认值。
    if (frame.size == Offset.zero) {
      final preset = _interludeSizes[frame.maskId];
      frame.size = preset == null
          ? const Offset(300, 300)
          : Offset(preset.$1, preset.$2);
    }
    // 元素：type=1 切入图 / type=2 背景图 / type=3 头像立绘。
    if (frame.type >= 1 && frame.type <= 3 && frame.name.isNotEmpty) {
      final element = _interludeElement(frame, c);
      element.image = frame.name;
      element.visible = frame.type != 3 || frame.avatar.isNotEmpty;
      final double alphaFrom = math.max(0.0, c.number('afrom', -1));
      final double alphaTo = c.number('ato', -1) >= 0 ? c.number('ato') : 1.0;
      final alphaDuration =
          math.max(0.0, c.number('aduration')) * currentSpeed.animateRatio;
      final hasPos = _hasPoint(c.value('pfrom')) && _hasPoint(c.value('pto'));
      final hasScale = _hasPoint(c.value('sfrom')) && _hasPoint(c.value('sto'));
      final duration =
          math.max(0.0, c.number('duration')) * currentSpeed.animateRatio;
      final futures = <Future<void>>[];
      if (alphaDuration > 0) {
        futures.add(
          animate('interlude:$channel:a', alphaDuration, (t) {
            element.alpha = _lerp(alphaFrom, alphaTo, t);
          }),
        );
      } else {
        element.alpha = alphaTo;
      }
      if (hasPos) {
        final from = _point(c.value('pfrom')), to = _point(c.value('pto'));
        futures.add(
          animate('interlude:$channel:p', duration, (t) {
            element.offset = Offset(
              _lerp(from.dx, to.dx, t),
              -_lerp(from.dy, to.dy, t),
            );
          }),
        );
      }
      if (hasScale) {
        final from = _point(c.value('sfrom')), to = _point(c.value('sto'));
        futures.add(
          animate(
            'interlude:$channel:s',
            math.max(0.0, c.number('sduration')) * currentSpeed.animateRatio,
            (t) {
              element.scale = Offset.lerp(from, to, t)!;
            },
          ),
        );
      }
      if (c.flag('block') && futures.isNotEmpty) await Future.wait(futures);
    }
    // 模板比例动画（参考端 startScaleEntry）：style 0/2 且 tsto 有效时从 tsfrom（缺省 0）展开。
    final tsto = _hasPoint(c.value('tsto')) ? _point(c.value('tsto')) : null;
    if ((frame.style.isEmpty || frame.style == '0' || frame.style == '2') &&
        tsto != null &&
        (tsto.dx > 0 || tsto.dy > 0)) {
      final from = _hasPoint(c.value('tsfrom'))
          ? _point(c.value('tsfrom'))
          : Offset.zero;
      final duration =
          math.max(0.0, c.number('tsduration')) * currentSpeed.animateRatio;
      unawaited(
        animate('interlude:$channel:ts', duration, (t) {
          frame.templateScale = Offset.lerp(from, tsto, t)!;
        }),
      );
    }
    _changed();
  }
}
