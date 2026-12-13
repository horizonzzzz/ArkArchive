part of 'story_engine.dart';

extension _StoryEngineCharacterCommands on StoryEngine {
  Future<void> _characterSlot(StoryCommand c) async {
    final rawSlot = c.value('slot').trim();
    final seconds = scaled(c.number('duration', 0));
    if (rawSlot.isEmpty) {
      final old = state.characters.toList();
      final epoch = _epoch;
      final future =
          animate('clearCharacters', seconds, (t) {
            for (final node in old) {
              node.alpha = 1 - t;
            }
          }).then((_) {
            if (epoch == _epoch) state.characters.removeWhere(old.contains);
          });
      if (c.flag('isblock')) await future;
      return;
    }
    final slot = _slot(rawSlot);
    if (slot.isEmpty) {
      warn('第 ${c.line} 行：charslot 槽位不受支持：$rawSlot');
      return;
    }
    final end = c.value('end').trim().toLowerCase() != 'false';
    final block = c.flag('isblock') && end;
    _applyFocus(_focusSlots(c.value('focus', 'all')));
    final blockingAnimations = <Future<void>>[];
    void runAnimation(Future<void> animation) {
      if (block) {
        blockingAnimations.add(animation);
      } else {
        unawaited(animation);
      }
    }

    final name = c.value('name');
    var nodes = state.characters.where((n) => n.slot == slot).toList();
    var node = nodes.isEmpty ? null : nodes.last;
    if (name == 'char_empty') {
      state.characters.removeWhere((n) => n.slot == slot);
      _motions.remove(slot);
      return;
    }
    if (name.isNotEmpty) {
      final old = nodes;
      final afrom = double.tryParse(c.value('afrom'));
      final ato = double.tryParse(c.value('ato'));
      final alphaFrom = (afrom != null && ato != null)
          ? afrom.clamp(0.0, 1.0).toDouble()
          : 0.0;
      final alphaTo = (afrom != null && ato != null)
          ? ato.clamp(0.0, 1.0).toDouble()
          : 1.0;
      final focusSlots = _focusSlots(c.value('focus', 'all'));
      final fresh = StageCharacter(slot, name)
        ..brightness = focusSlots.contains(slot) ? 1 : .5
        ..blackStart = c.number('bstart', -1)
        ..blackEnd = c.number('bend', -1)
        ..contentAlpha = alphaFrom;
      state.characters.add(fresh);
      node = fresh;
      final next = fresh;
      final epoch = _epoch;
      final fade =
          animate('character:$slot', seconds, (t) {
            next.contentAlpha = _lerp(alphaFrom, alphaTo, t);
            for (final previous in old) {
              previous.alpha = 1 - t;
            }
          }).then((_) {
            if (epoch == _epoch) state.characters.removeWhere(old.contains);
          });
      // 槽位排队截止：阻塞时等待整段入场动画。
      if (block) {
        await fade;
      }
    }
    if (node == null) return;
    final target = node;
    final action = c.value('action').trim().toLowerCase();
    final motion = _motions[slot] ??= _Motion();
    if ((action == 'shake' || action == 'shakemove') && seconds > 0) {
      _startShake(
        slot,
        seconds * 1000,
        c.number('power', 0),
        c.number('times', 0),
        c.number('random', 10).clamp(0, 100),
        stop: c.flag('stop'),
      );
    } else if (c.flag('stop')) {
      _startShake(slot, 0, 0, 0, 0, stop: true);
      motion.jumpStartUs = -1;
      target.jumpOffsetY = 0;
    }
    if (action == 'jump' && seconds > 0) {
      _startJump(
        slot,
        c.number('power', 0),
        c.number('times', 0),
        seconds * 1000,
      );
    }
    final hasAngle = c.args.containsKey('angle');
    if (hasAngle) {
      final fromAngle = target.rotationDeg;
      final toAngle =
          (c.flag('inverse') ? -1 : 1) *
          (c.number('angle') + 360 * c.number('circles').truncate());
      runAnimation(
        animate('characterRotate:$slot', seconds, (t) {
          target.rotationDeg = _lerp(fromAngle, toAngle, t);
        }),
      );
    }
    // 位置补间：move/setpos 从 posfrom 到 posto；jump 相对位移。
    final hasPos = c.args.containsKey('posfrom') || c.args.containsKey('posto');
    if (hasPos) {
      final to = _hasPoint(c.value('posto'))
          ? _point(c.value('posto'))
          : Offset.zero;
      Offset from;
      if (action == 'jump' && seconds > 0) {
        from = Offset(target.actionX, target.actionY);
        // jump 的 posto 为相对位移。
        runAnimation(
          animate('characterMotion:$slot', seconds, (t) {
            target.actionX = _lerp(from.dx, from.dx + to.dx, _easeOutCubic(t));
            target.actionY = _lerp(from.dy, from.dy + to.dy, _easeOutCubic(t));
          }),
        );
      } else {
        from = _hasPoint(c.value('posfrom'))
            ? _point(c.value('posfrom'))
            : Offset(target.actionX, target.actionY);
        final duration = action == 'setpos' ? 0.0 : seconds;
        runAnimation(
          animate('characterMotion:$slot', duration, (t) {
            target.actionX = _lerp(from.dx, to.dx, t);
            target.actionY = _lerp(from.dy, to.dy, t);
          }),
        );
      }
    }
    // zoom：以 poszoom 为轴心缩放。
    final hasZoom =
        action == 'zoom' &&
        (c.args.containsKey('xscale') ||
            c.args.containsKey('yscale') ||
            c.args.containsKey('scale'));
    if (hasZoom) {
      final base = c.number('scale', 1);
      final sx = c.number('xscale', base), sy = c.number('yscale', base);
      final pivot = _hasPoint(c.value('poszoom'))
          ? _point(c.value('poszoom'))
          : const Offset(.5, .5);
      final artWidth = _characterSize(slot).dx,
          artHeight = _characterSize(slot).dy;
      final fromScaleX = target.scaleX, fromScaleY = target.scaleY;
      final fromShiftX = target.zoomShiftX, fromShiftY = target.zoomShiftY;
      final toShiftX =
          (.5 - pivot.dx) * sx * artWidth - (sx - 1) * artWidth / 2;
      final toShiftY =
          (.5 - pivot.dy) * sy * artHeight + (sy - 1) * artHeight / 2;
      runAnimation(
        animate('characterZoom:$slot', seconds, (t) {
          target.scaleX = _lerp(fromScaleX, sx, t);
          target.scaleY = _lerp(fromScaleY, sy, t);
          target.zoomShiftX = _lerp(fromShiftX, toShiftX, t);
          target.zoomShiftY = _lerp(fromShiftY, toShiftY, t);
        }),
      );
    }
    if (block && blockingAnimations.isNotEmpty) {
      await Future.wait(blockingAnimations);
    }
  }

  Future<void> _legacyCharacter(StoryCommand c) async {
    final first = c.value('name'), second = c.value('name2');
    final seconds = scaled(c.number('fadetime', .15));
    if (first.isEmpty && second.isEmpty) {
      await _characterSlot(
        StoryCommand(
          'charslot',
          {'duration': seconds.toString()},
          '',
          c.line,
          c.raw,
        ),
      );
      return;
    }
    final focus = c.number('focus').toInt();
    final transtype = c.number('transtype').toInt();
    final enter = c.value('enter'), enter2 = c.value('enter2');
    final blackStart = c.number('blackstart', -1),
        blackEnd = c.number('blackend', -1);
    final blackStart2 = c.number('blackstart2', -1),
        blackEnd2 = c.number('blackend2', -1);
    state.characters.removeWhere(
      (n) => second.isEmpty ? n.slot != 'm' : n.slot == 'm',
    );
    final entries = [
      (second.isEmpty ? 'm' : 'l', first, enter, blackStart, blackEnd, '1'),
      ('r', second, enter2, blackStart2, blackEnd2, '2'),
    ];
    for (final (slot, name, enterDir, bStart, bEnd, index) in entries) {
      if (name.isEmpty) {
        state.characters.removeWhere((n) => n.slot == slot);
        continue;
      }
      final old = state.characters.where((n) => n.slot == slot).toList();
      final node = StageCharacter(slot, name)
        ..blackStart = bStart
        ..blackEnd = bEnd
        ..brightness = slot == 'r'
            ? !(focus == 0 || focus == 2)
                  ? .5
                  : 1
            : (focus > 1 ? .5 : 1);
      // 入场方向：先摆到屏幕外，再滑入。
      if (enterDir == 'left' ||
          enterDir == 'right' ||
          enterDir == 'up' ||
          enterDir == 'down') {
        final base = slot == 'l'
            ? 200.0
            : slot == 'r'
            ? -200.0
            : 0.0;
        node.actionX = switch (enterDir) {
          'left' => base - 1152,
          'right' => base + 1152,
          _ => 0,
        };
        node.actionY = enterDir == 'up'
            ? 1072
            : enterDir == 'down'
            ? -1072
            : 0;
        if (c.args.containsKey('xpos$index') &&
            c.args.containsKey('ypos$index')) {
          node.actionX = c.number('xpos$index').truncateToDouble();
          node.actionY = c.number('ypos$index').truncateToDouble();
        }
      }
      state.characters.add(node);
      final next = node;
      final hasEnter =
          enterDir == 'left' ||
          enterDir == 'right' ||
          enterDir == 'up' ||
          enterDir == 'down';
      final startAlpha = hasEnter && transtype == 0 ? 0.0 : 1.0;
      final startX = node.actionX, startY = node.actionY;
      final epoch = _epoch;
      unawaited(
        animate('character:$slot', seconds, (t) {
          next.contentAlpha = startAlpha > 0 ? 1 : t;
          for (final previous in old) {
            previous.alpha = 1 - t;
          }
          if (hasEnter) {
            final e = _easeOutCubic(t);
            next.actionX = _lerp(startX, 0, e);
            next.actionY = _lerp(startY, 0, e);
          }
        }).then((_) {
          if (epoch == _epoch) state.characters.removeWhere(old.contains);
        }),
      );
    }
    _changed();
  }

  Future<void> _characterAction(StoryCommand c) async {
    final type = c.value('type');
    if (!['exit', 'jump', 'move', 'shake', 'zoom'].contains(type)) {
      warn('第 ${c.line} 行：characteraction 类型无效：$type');
      return;
    }
    final nameArg = c.value('name');
    var slot = switch (nameArg) {
      'left' => 'l',
      'right' => 'r',
      'middle' => 'm',
      _ => type == 'exit' ? 'm' : 'l',
    };
    final node = state.characters.lastWhereOrNull((n) => n.slot == slot);
    if (node == null) {
      warn('第 ${c.line} 行：characteraction 目标槽位无立绘：$slot');
      return;
    }
    var action = type;
    final defaultDuration = type == 'exit' || type == 'zoom' ? 1.0 : .5;
    var seconds = scaled(c.number('fadetime', defaultDuration));
    if ((action == 'jump' || action == 'shake') && seconds <= 0) {
      action = 'move';
    }
    final hasX = c.args.containsKey('xpos'), hasY = c.args.containsKey('ypos');
    final xOffset = action == 'zoom' ? 0.0 : c.number('xpos', 0);
    final yOffset = action == 'zoom' ? 0.0 : c.number('ypos', 0);
    final block = c.flag('isblock');
    switch (action) {
      case 'move':
        final fromX = node.actionX, fromY = node.actionY;
        final move = animate('characterMotion:$slot', seconds, (t) {
          final e = _easeOutCubic(t);
          node.actionX = _lerp(fromX, fromX + xOffset, e);
          node.actionY = _lerp(fromY, fromY + yOffset, e);
        });
        if (c.flag('isblock', c.flag('block', true))) await move;
      case 'jump':
        _startJump(
          slot,
          c.number('power', 10),
          c.number('times', 3),
          seconds * 1000,
        );
        final fromX = node.actionX, fromY = node.actionY;
        final move = animate('characterMotion:$slot', seconds, (t) {
          node.actionX = _lerp(fromX, fromX + xOffset, _easeOutCubic(t));
          node.actionY = _lerp(
            fromY,
            fromY + yOffset,
            _easeOutQuad(_easeOutCubic(t)),
          );
        });
        if (block && seconds > 0) await move;
      case 'shake':
        _startShake(
          slot,
          seconds * 1000,
          c.number('power', 10),
          c.number('times', 3),
          c.number('random', 10),
          stop: c.flag('stop'),
        );
        if (block && !c.flag('stop')) {
          if (manualClock) {
            await animate('characterShakeWait:$slot', seconds, (_) {});
          } else {
            await Future<void>.delayed(
              Duration(milliseconds: (seconds * 1000).toInt()),
            );
          }
        }
      case 'zoom':
        final pivotX = c.number('xpos', .5), pivotY = c.number('ypos', .5);
        if (pivotX < 0 || pivotX > 1 || pivotY < 0 || pivotY > 1) {
          warn('第 ${c.line} 行：characteraction zoom 轴心越界：$pivotX,$pivotY');
          return;
        }
        final base = c.number('scale', 1);
        final sx = c.number('xscale', base), sy = c.number('yscale', base);
        final artWidth = _characterSize(slot).dx,
            artHeight = _characterSize(slot).dy;
        final fromScaleX = node.scaleX, fromScaleY = node.scaleY;
        final fromShiftX = node.zoomShiftX, fromShiftY = node.zoomShiftY;
        final toShiftX =
            (.5 - pivotX) * sx * artWidth - (sx - 1) * artWidth / 2;
        final toShiftY =
            (.5 - pivotY) * sy * artHeight + (sy - 1) * artHeight / 2;
        await animate('characterZoom:$slot', seconds, (t) {
          node.scaleX = _lerp(fromScaleX, sx, t);
          node.scaleY = _lerp(fromScaleY, sy, t);
          node.zoomShiftX = _lerp(fromShiftX, toShiftX, t);
          node.zoomShiftY = _lerp(fromShiftY, toShiftY, t);
        });
      case 'exit':
        Offset target;
        if (hasX && hasY) {
          target = Offset(c.number('xpos'), c.number('ypos'));
        } else {
          final dir = c.value('direction').isEmpty
              ? 'left'
              : c.value('direction');
          target = switch ((slot, dir)) {
            ('l', 'left') => const Offset(-952, 0),
            ('l', 'right') => const Offset(1352, 0),
            ('m', 'left') => const Offset(-1152, 0),
            ('m', 'right') => const Offset(1152, 0),
            ('r', 'left') => const Offset(-1352, 0),
            ('r', 'right') => const Offset(952, 0),
            (_, 'up') => const Offset(0, 1072),
            (_, 'down') => const Offset(0, -1072),
            _ => Offset.zero,
          };
        }
        final fromX = node.actionX, fromY = node.actionY;
        await animate('characterMotion:$slot', seconds, (t) {
          final e = _easeOutCubic(t);
          node.actionX = _lerp(fromX, target.dx, e);
          node.actionY = _lerp(fromY, target.dy, e);
        });
    }
  }
}
