part of 'story_engine.dart';

extension _StoryEngineSceneCommands on StoryEngine {
  Future<void> _image(StoryCommand c) async {
    final layers = c.tag == 'image' ? state.images : state.backgrounds;
    _cancelAnimation(c.tag == 'image' ? 'imagetween' : 'backgroundtween');
    final old = layers.toList();
    final key = c.value('image');
    final seconds = scaled(c.number('fadetime'));
    if (key.isEmpty) {
      final epoch = _epoch;
      final future =
          animate(c.tag, seconds, (t) {
            for (final previous in old) {
              previous.alpha = 1 - t;
            }
          }).then((_) {
            if (epoch == _epoch) {
              layers.removeWhere(old.contains);
              _changed();
            }
          });
      if (c.flag('block')) await future;
      return;
    }
    final image = StageImage(key, cg: c.tag == 'image')
      ..x = c.number('x')
      ..y = c.number('y')
      ..scaleX = c.number('xscale', 1)
      ..scaleY = c.number('yscale', 1)
      ..widthScale = c.number('width', 1)
      ..heightScale = c.number('height', 1)
      ..tiled = c.flag('tiled');
    // 缺省 screenadapt 不缩放，参考端保持原图尺寸。
    final adapt = c.args['screenadapt'];
    image.fit = adapt is String ? adapt : '';
    layers.add(image);
    final epoch = _epoch;
    final future =
        animate(c.tag, seconds, (t) {
          image.alpha = t;
          for (final previous in old) {
            previous.alpha = 1 - t;
          }
        }).then((_) {
          if (epoch == _epoch) {
            layers.removeWhere(old.contains);
            _changed();
          }
        });
    if (c.flag('block')) await future;
  }

  Future<void> _imageTween(StoryCommand c) async {
    final layers = c.tag == 'imagetween' ? state.images : state.backgrounds;
    if (layers.isEmpty) return;
    final image = layers.last;
    final from = Offset(
      c.args.containsKey('xfrom') ? c.number('xfrom') : image.x,
      c.args.containsKey('yfrom') ? c.number('yfrom') : image.y,
    );
    final to = Offset(
      c.args.containsKey('xto') ? c.number('xto') : from.dx,
      c.args.containsKey('yto') ? c.number('yto') : from.dy,
    );
    final sxf = c.number('xscalefrom', image.scaleX),
        syf = c.number('yscalefrom', image.scaleY);
    final sxt = c.number('xscaleto', sxf), syt = c.number('yscaleto', syf);
    final loop = c.flag('loop');
    final seconds = c.number('duration');
    final ease = c.value('ease');
    if (loop && c.flag('block')) {
      warn('第 ${c.line} 行：${c.tag} 的 loop 与 block 同时为真，忽略 block');
    }
    final future = animate(
      c.tag,
      seconds,
      (t) {
        image.x = _lerp(from.dx, to.dx, t);
        image.y = _lerp(from.dy, to.dy, t);
        image.scaleX = _lerp(sxf, sxt, t);
        image.scaleY = _lerp(syf, syt, t);
      },
      ease: ease,
      loop: loop,
    );
    if (c.flag('block') && !loop) await future;
  }

  Future<void> _imageRotate(StoryCommand c) async {
    final target = c.number('angle');
    final circles = c.number('circles').truncate();
    final inverse = c.flag('inverse');
    final seconds = scaled(c.number('fadetime'));
    final current = state.imageRotation;
    var delta = target - current;
    while (delta > 180) {
      delta -= 360;
    }
    while (delta < -180) {
      delta += 360;
    }
    if (inverse) {
      if (delta < 0) delta += 360;
      delta += circles * 360.0;
    } else {
      if (delta > 0) delta -= 360;
      delta -= circles * 360.0;
    }
    await _transition(c, 'imageRotate', seconds, (t) {
      state.imageRotation = current + delta * t;
    });
  }

  // ============ 遮罩 / 幕布 / 镜头 ============

  Future<void> _blocker(StoryCommand c) async {
    double color(String key, double fallback) {
      final raw = c.args[key];
      if (raw == null) return fallback;
      return (double.tryParse(raw) ?? fallback).clamp(0.0, 1.0).toDouble();
    }

    final style = c.value('style', 'default');
    final isSlider = ['slider', 'verticalslider'].contains(style);
    state.blockerStyle = isSlider ? style : 'default';
    state.blockerInverse = c.flag('inverse');
    state.blockerImage = state.blockerStyle == 'default'
        ? c.value('image')
        : '';
    final hasFrom = [
      'rfrom',
      'gfrom',
      'bfrom',
      'afrom',
    ].any(c.args.containsKey);
    final fromR = color('rfrom', state.blockerColor.r),
        fromG = color('gfrom', state.blockerColor.g),
        fromB = color('bfrom', state.blockerColor.b),
        fromA = color('afrom', state.blockerAlpha);
    final toR = color('r', 0), toG = color('g', 0), toB = color('b', 0);
    final toA = c.args.containsKey('a') ? color('a', 1) : 1.0;
    final seconds = scaled(c.number('fadetime'));
    if (seconds <= 0) {
      state.blockerColor = Color.from(
        alpha: 1,
        red: toR,
        green: toG,
        blue: toB,
      );
      state.blockerAlpha = toA;
      if (toA <= 0) state.blockerImage = '';
      _changed();
      return;
    }
    final epoch = _epoch;
    final from = state.blockerAlpha;
    await _transition(c, 'blocker', seconds, (t) {
      state.blockerColor = Color.from(
        alpha: 1,
        red: _lerp(hasFrom ? fromR : fromR, toR, t),
        green: _lerp(fromG, toG, t),
        blue: _lerp(fromB, toB, t),
      );
      state.blockerAlpha = _lerp(
        c.args.containsKey('afrom') ? fromA : from,
        toA,
        t,
      );
      if (t >= 1 && toA <= 0) state.blockerImage = '';
    });
    if (epoch == _epoch && state.blockerAlpha <= 0) {
      state.blockerImage = '';
    }
  }

  Future<void> _curtain(StoryCommand c) async {
    final direction = c.number('direction', -1).toInt();
    final seconds = scaled(c.number('fadetime', .4));
    if (direction < 0) {
      final old = state.curtains.values.toList();
      final epoch = _epoch;
      unawaited(
        animate('curtain', seconds, (t) {
          final e = _easeOutQuad(t);
          for (final item in old) {
            item.fill = _lerp(item.fill, 0, e);
            item.alpha = _lerp(item.alpha, 0, e);
          }
        }).then((_) {
          if (epoch == _epoch) {
            state.curtains.removeWhere(
              (key, item) => old.contains(item) && item.fill <= 0,
            );
            _changed();
          }
        }),
      );
      return;
    }
    if (direction > 7) {
      warn('第 ${c.line} 行：curtain 方向无效：$direction');
      return;
    }
    final item = state.curtains.putIfAbsent(
      direction,
      () => CurtainState(direction),
    );
    final fillFrom = c.number('fillfrom', 1), fillTo = c.number('fillto', 0);
    final hasAlpha = c.args.containsKey('a') && c.number('a') >= 0;
    final double alphaFrom = hasAlpha ? c.number('afrom', item.alpha) : 1.0;
    final double alphaTo = hasAlpha ? c.number('a', 1) : 1.0;
    item.grad = c.flag('grad');
    final delayMs = math.max(0.0, c.number('delay')) * 1000;
    final epoch = _epoch;
    void update(double t) {
      final e = _easeOutQuad(t);
      item.fill = _lerp(fillFrom, fillTo, e);
      item.alpha = _lerp(alphaFrom, alphaTo, e);
      if (t >= 1 && item.fill <= 0) state.curtains.remove(direction);
    }

    if (delayMs > 0) {
      if (manualClock) {
        final fut = animate(
          'curtain:$direction',
          seconds,
          update,
          delay: delayMs / 1000,
        );
        if (c.flag('block')) await fut;
        return;
      }
      unawaited(
        Future<void>.delayed(Duration(milliseconds: delayMs.toInt())).then((_) {
          if (epoch == _epoch) {
            unawaited(animate('curtain:$direction', seconds, update));
          }
        }),
      );
      if (c.flag('block')) {
        await Future<void>.delayed(
          Duration(milliseconds: (delayMs + seconds * 1000).toInt()),
        );
      }
      return;
    }
    await _transition(c, 'curtain:$direction', seconds, update);
  }

  Future<void> _cameraEffect(StoryCommand c) async {
    final effect = c.value('effect');
    final keep = c.flag('keep');
    final seconds = scaled(c.number('fadetime', .4));
    if (effect == 'Chaos') {
      warn('第 ${c.line} 行：cameraeffect Chaos 参考端同样不支持，跳过');
      return;
    }
    if (effect == 'Colorinverse') {
      state.inverse = keep ? 1 : 0;
      _changed();
      return;
    }
    if (effect != 'Grayscale') return;
    final target = c.number('amount', 1);
    final hasInit =
        c.args.containsKey('initamount') && c.number('initamount') >= 0;
    final from = hasInit ? c.number('initamount') : state.grayscale;
    state.grayscale = from;
    final epoch = _epoch;
    final future = animate('camerafx', seconds, (t) {
      final eased = 1 - (1 - t) * (1 - t);
      state.grayscale = t >= 1
          ? (keep ? target : 0)
          : _lerp(from, target, eased);
    });
    if (c.flag('block')) await future;
    if (epoch != _epoch) return;
  }

  Future<void> _cameraShake(StoryCommand c) async {
    if (c.flag('stop')) {
      _cancelShake();
      _changed();
      return;
    }
    final scaledDuration = c.number('duration', -1) * currentSpeed.animateRatio;
    final infinite = scaledDuration < 0;
    final durationMs = infinite
        ? 10000.0
        : math.max(0.0, scaledDuration * 1000);
    if (_rebuilding && !infinite) {
      _cancelShake();
      return;
    }
    if (durationMs <= 0) {
      _cancelShake();
      _changed();
      return;
    }
    _cancelShake();
    _shakePath = buildShakePath(
      durationMs: durationMs,
      vibrato: c.number('vibrato', 10),
      randomness: c.number('randomness', 90),
      xStrength: c.number('xstrength', 1),
      yStrength: c.number('ystrength', 0),
      fadeOut: c.flag('fadeout'),
      vectorBased: true,
      random: _random,
    );
    _shakeStartUs = _nowUs();
    _shakeDurationMs = durationMs;
    _shakeInfinite = infinite;
    _changed();
    if (c.flag('block') && !_rebuilding) {
      if (infinite) {
        _shakeWaiter = Completer<void>();
        await _shakeWaiter!.future;
      } else if (manualClock) {
        await animate('cameraShakeWait', durationMs / 1000, (_) {});
      } else {
        await Future<void>.delayed(Duration(milliseconds: durationMs.toInt()));
      }
    }
  }

  Future<void> _focusOut(StoryCommand c) async {
    final type = c.value('type');
    final id = c.value('id');
    if (!['char', 'bg', 'cg', 'lbg'].contains(type) &&
        !(type == 'cgitem' && id.isNotEmpty)) {
      warn('第 ${c.line} 行：未支持的 focusout 类型：$type');
      return;
    }
    final key = type == 'cgitem' ? 'cgitem:$id' : type;
    final fromArg = double.tryParse(c.value('from'));
    final from = fromArg != null && fromArg >= 0
        ? fromArg
        : (state.focus[key] ?? 0);
    final to = c.number('to', 0);
    final seconds = c.number('duration');
    await _transition(c, 'focus:$key', seconds, (t) {
      state.focus[key] = _lerp(from, to, _smoothstep(t));
    });
  }

  Future<void> _focusParam(StoryCommand c) {
    state.focusBlur = c.flag('blur', true);
    final effect = c.value('effect');
    state.focusColor = ['Grayscale', 'Colorinverse'].contains(effect)
        ? effect
        : 'None';
    _changed();
    return Future.value();
  }

  // ============ 立绘 ============

  void _applyFocus(Set<String> slots) {
    for (final node in state.characters) {
      node.brightness = slots.contains(node.slot) ? 1 : .5;
    }
  }

  Set<String> _focusSlots(String value) {
    final raw = value.trim().toLowerCase();
    if (raw.isEmpty || raw == 'all') return {'l', 'm', 'r'};
    return raw.split(',').map(_slot).where((s) => s.isNotEmpty).toSet();
  }

  Future<void> _gridScene(StoryCommand c) async {
    final isImage = c.tag == 'largeimg';
    final group = c.value('imagegroup').isNotEmpty
        ? c.value('imagegroup')
        : c.value('cggroup');
    final cgKind =
        c.value('cggroup').isNotEmpty ||
        (isImage && c.value('imagegroup').isEmpty);
    final seconds = c.tag == 'largeimg'
        ? math.max(0.0, c.number('fadetime', .15))
        : math.max(0.0, c.number('fadetime'));
    final block = isImage
        ? c.flag('blok') || c.flag('isblock') || c.flag('block')
        : seconds > 0 && c.flag('block');
    final layers = isImage ? state.largeImages : state.largeScenes;
    _cancelAnimation(isImage ? 'largeimgtween' : 'largebgtween');
    if (group.isEmpty) {
      final old = layers.toList();
      final epoch = _epoch;
      final future =
          animate(c.tag, seconds, (t) {
            for (final scene in old) {
              scene.alpha = 1 - t;
            }
          }).then((_) {
            if (epoch == _epoch) {
              layers.removeWhere(old.contains);
              _changed();
            }
          });
      if (block) await future;
      return;
    }
    final keys = group.split('/').where((s) => s.trim().isNotEmpty).toList();
    final solidWidths = _numbers(c.value('solidwidth'));
    final solidHeights = _numbers(c.value('solidheight'));
    String layout;
    if (c.tag == 'gridbg') {
      layout = 'grid';
      if (keys.length != 4 ||
          solidWidths.length != 2 ||
          solidHeights.length != 2) {
        warn('第 ${c.line} 行：gridbg 需要 4 图与 2×2 尺寸，实际 ${keys.length} 图');
        return;
      }
    } else if (c.tag == 'verticalbg') {
      layout = 'vertical';
      if (keys.isEmpty ||
          keys.length > 4 ||
          solidWidths.length != 1 ||
          solidHeights.length != keys.length) {
        warn(
          '第 ${c.line} 行：verticalbg 需要 width_count*height_count===image_count',
        );
        return;
      }
    } else {
      layout = 'large';
      if (keys.length != 2 || solidWidths.length != 2) {
        warn('第 ${c.line} 行：largebg 需要 2 图横向拼接');
        return;
      }
    }
    final scene =
        LargeScene(
            tiles: [for (final key in keys) StageImage(key, cg: cgKind)],
            solidWidths: List<double>.from(solidWidths),
            solidHeights: List<double>.from(
              layout == 'large' ? [c.number('solidheight', 0)] : solidHeights,
            ),
            layout: layout,
            initPositionMode: c.value('initposmode', 'default'),
          )
          ..x = c.number('x')
          ..y = c.number('y')
          ..scaleX = c.number('xscale', 1)
          ..scaleY = c.number('yscale', 1);
    layers.clear();
    scene.alpha = seconds > 0 ? 0 : 1;
    layers.add(scene);
    final future = animate(c.tag, seconds, (t) => scene.alpha = t);
    if (block) await future;
  }

  Future<void> _largeTween(StoryCommand c) async {
    final layers = c.tag == 'largeimgtween'
        ? state.largeImages
        : state.largeScenes;
    if (layers.isEmpty) return;
    final scene = layers.last;
    final fromX = c.args.containsKey('xfrom')
        ? c.number('xfrom')
        : (c.args.containsKey('x') ? c.number('x') : scene.x);
    final fromY = c.args.containsKey('yfrom')
        ? c.number('yfrom')
        : (c.args.containsKey('y') ? c.number('y') : scene.y);
    final toX = c.args.containsKey('xto') ? c.number('xto') : fromX;
    final toY = c.args.containsKey('yto') ? c.number('yto') : fromY;
    final fromScaleX = c.args.containsKey('xscalefrom')
        ? c.number('xscalefrom')
        : (c.args.containsKey('xscale') ? c.number('xscale') : scene.scaleX);
    final fromScaleY = c.args.containsKey('yscalefrom')
        ? c.number('yscalefrom')
        : (c.args.containsKey('yscale') ? c.number('yscale') : scene.scaleY);
    final toScaleX = c.args.containsKey('xscaleto')
        ? c.number('xscaleto')
        : fromScaleX;
    final toScaleY = c.args.containsKey('yscaleto')
        ? c.number('yscaleto')
        : fromScaleY;
    final loop = c.flag('loop');
    final seconds = c.number('duration');
    final ease = c.value('ease');
    final future = animate(
      c.tag,
      seconds,
      (t) {
        scene.x = _lerp(fromX, toX, t);
        scene.y = _lerp(fromY, toY, t);
        scene.scaleX = _lerp(fromScaleX, toScaleX, t);
        scene.scaleY = _lerp(fromScaleY, toScaleY, t);
      },
      ease: ease,
      loop: loop,
    );
    if (loop && c.flag('block')) {
      warn('第 ${c.line} 行：${c.tag} 的 loop 与 block 同时为真，忽略 block');
    }
    if (c.flag('block') && !loop) await future;
  }

  // ============ CG 道具 ============

  Future<void> _cgItem(StoryCommand c) async {
    final image = c.value('image');
    final id = c.value('id');
    final key = id.isNotEmpty ? '${image}_$id' : image;
    final style = c.value('style', 'cg');
    if (style == 'blocker') {
      warn('第 ${c.line} 行：cgitem style=blocker 为原生专用精灵，参考端同样跳过');
      return;
    }
    if (style != 'cg') {
      warn('第 ${c.line} 行：cgitem style 未注册：$style');
      return;
    }
    if (image.isEmpty) {
      warn('第 ${c.line} 行：cgitem 缺少 image');
      return;
    }
    state.cgItems.remove(key);
    final item = CgItem(key, image)
      ..width = c.number('width').truncateToDouble()
      ..height = c.number('height').truncateToDouble();
    state.cgItems[key] = item;
    // 参考端 showCgItem：时长/延迟均以秒书写、毫秒执行，且不随播放速度缩放；
    // 时长<=0 时忽略延迟、直接置终值；时长>0 时先落初值，延迟期间保持初值。
    double dur(String k) => math.max(0.0, c.number(k));
    final hasPos = _hasPoint(c.value('pfrom')) && _hasPoint(c.value('pto'));
    final cfrom = _color(c.value('cfrom')), cto = _color(c.value('cto'));
    final hasColor = cfrom != null && cto != null;
    final alphaFrom = c.number('afrom', 1), alphaTo = c.number('ato', 1);
    final scaleFrom = c.number('sfrom', 1), scaleTo = c.number('sto', 1);
    final rfrom = c.number('rfrom', -1), rto = c.number('rto', 0);
    final ease = c.value('ease');
    final futures = <Future<void>>[];
    if (hasPos) {
      final from = _point(c.value('pfrom')), to = _point(c.value('pto'));
      final d = dur('pduration');
      if (d > 0) {
        item.x = from.dx;
        item.y = from.dy;
        futures.add(
          animate(
            'cgitem:$key:pos',
            d,
            (t) {
              item.x = _lerp(from.dx, to.dx, t);
              item.y = _lerp(from.dy, to.dy, t);
            },
            ease: ease,
            delay: dur('pdelay'),
          ),
        );
      } else {
        item.x = to.dx;
        item.y = to.dy;
      }
    }
    // 参考端按 sfrom/sto 数值比较判定是否缩放（缺省各为 1）。
    if (scaleFrom != scaleTo) {
      final d = dur('sduration');
      if (d > 0) {
        item.scale = scaleFrom;
        futures.add(
          animate(
            'cgitem:$key:scale',
            d,
            (t) {
              item.scale = _lerp(scaleFrom, scaleTo, t);
            },
            ease: ease,
            delay: dur('sdelay'),
          ),
        );
      } else {
        item.scale = scaleTo;
      }
    }
    if (hasColor) {
      final (fr, fg, fb, fa) = cfrom;
      final (tr, tg, tb, ta) = cto;
      final d = dur('aduration');
      if (d > 0) {
        item.tint = Color.from(alpha: 1, red: fr, green: fg, blue: fb);
        item.tintAlpha = fa;
        futures.add(
          animate(
            'cgitem:$key:color',
            d,
            (t) {
              item.tint = Color.from(
                alpha: 1,
                red: _lerp(fr, tr, t),
                green: _lerp(fg, tg, t),
                blue: _lerp(fb, tb, t),
              );
              item.tintAlpha = _lerp(fa, ta, t);
            },
            ease: ease,
            delay: dur('adelay'),
          ),
        );
      } else {
        item.tint = Color.from(alpha: 1, red: tr, green: tg, blue: tb);
        item.tintAlpha = ta;
      }
    } else if (alphaFrom != alphaTo) {
      final d = dur('aduration');
      if (d > 0) {
        item.alpha = alphaFrom;
        futures.add(
          animate(
            'cgitem:$key:alpha',
            d,
            (t) {
              item.alpha = _lerp(alphaFrom, alphaTo, t);
            },
            ease: ease,
            delay: dur('adelay'),
          ),
        );
      } else {
        item.alpha = alphaTo;
      }
    }
    if (rfrom <= 0) {
      final d = dur('rduration');
      if (d > 0) {
        futures.add(
          animate('cgitem:$key:rot', d, (t) {
            item.rotation = _lerp(rfrom, rto, t);
          }, ease: ease),
        );
      } else {
        item.rotation += rto;
      }
    }
    if (c.flag('block')) await Future.wait(futures);
  }

  Future<void> _hideCgItem(StoryCommand c) async {
    final image = c.value('image'), id = c.value('id');
    final key = image.isNotEmpty || id.isNotEmpty
        ? (id.isNotEmpty ? '${image}_$id' : image)
        : null;
    final double seconds = c.args.containsKey('duration')
        ? c.number('duration')
        : c.number('fadetime', .13);
    final targets = key == null
        ? state.cgItems.values.toList()
        : state.cgItems.containsKey(key)
        ? [state.cgItems[key]!]
        : <CgItem>[];
    if (targets.isEmpty) return;
    final epoch = _epoch;
    final ease = c.value('ease');
    final futures = <Future<void>>[];
    for (final item in targets) {
      // 参考端 hide：淡出期间保持可见（root 仍在图层），结束后才销毁。
      final session = ++item.hideEpoch;
      final from = item.alpha;
      final fade = animate('cgitemHide:${item.key}', math.max(0.0, seconds), (
        t,
      ) {
        item.alpha = _lerp(from, 0, t);
      }, ease: ease);
      futures.add(
        fade.then((_) {
          if (epoch == _epoch &&
              item.hideEpoch == session &&
              state.cgItems[item.key] == item) {
            state.cgItems.remove(item.key);
            _changed();
          }
        }),
      );
    }
    if (c.flag('block')) await Future.wait(futures);
  }
}
