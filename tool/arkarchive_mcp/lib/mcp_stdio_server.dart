/// 纯 Dart 实现的 MCP `2025-11-25` stdio 服务端。
///
/// 该进程只做协议转换：把 MCP `tools/call` 转发到本机 AF_UNIX 宿主（桌面应用），
/// 再把宿主结果转换为 MCP 工具结果。它不直接读写草稿、不读取密钥、不启动播放器，
/// 也不对写操作做任何自动重放。
library;

import 'dart:async';
import 'dart:convert';

import 'ipc_client.dart';
import 'ipc_protocol.dart';

/// 工具结果中 `text` 字段的兜底摘要。
const String _fallbackSummary = '已完成';

/// MCP 工具定义。工具名、描述与 JSON Schema 都按 MCP `tools/list` 返回。
///
/// 只暴露获准的编辑器工具，不包含内置生图（`image_propose`）、凭据管理、
/// 配置修改或任意磁盘路径读写工具。
final List<Map<String, dynamic>> kArkarchiveTools = <Map<String, dynamic>>[
  <String, dynamic>{
    'name': 'story_status',
    'description':
        '查询桌面应用与 MCP 连接状态、接口版本、当前会话已授予的能力和限制。'
        '应用未运行或版本不匹配时也返回结构化诊断，但不返回任何作品内容。',
    'inputSchema': _inputSchema(),
    'annotations': <String, dynamic>{'readOnlyHint': true},
  },
  <String, dynamic>{
    'name': 'story_open',
    'description':
        '通过应用已授权的引用新建、复制或恢复工作副本，返回 sessionId、revision、'
        '可写范围和大纲。不能自行取得写权限；写权限只能由用户在应用内授予或移交。',
    'inputSchema': _inputSchema(
      properties: <String, dynamic>{
        'sourceRef': <String, dynamic>{
          'type': 'string',
          'description': '应用已授权的底稿、附件或作品引用；省略时由用户在应用内选择新副本',
        },
        'mode': <String, dynamic>{
          'type': 'string',
          'enum': <String>['new', 'copy', 'resume'],
          'description': 'new=新建空白副本；copy=基于已授权底稿复制；resume=恢复已授权的工作副本',
        },
        'title': <String, dynamic>{'type': 'string', 'description': '副本标题，仅用于显示'},
      },
    ),
    'annotations': <String, dynamic>{
      'readOnlyHint': false,
      'destructiveHint': false,
      'idempotentHint': false,
    },
  },
  <String, dynamic>{
    'name': 'story_read',
    'description':
        '读取已授权工作副本的幕镜大纲、分镜与指令详情、实际编译源码及行号映射，或版本差异。'
        '引用只在授权范围内有效；编译失败时仍可读取有问题的编辑项与附近源码。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'view': <String, dynamic>{
          'type': 'string',
          'enum': <String>['outline', 'detail', 'source', 'diff'],
          'description': '读取视图，默认 outline',
        },
        'range': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'sceneRef': <String, dynamic>{'type': 'string'},
            'beatRef': <String, dynamic>{'type': 'string'},
            'commandRef': <String, dynamic>{'type': 'string'},
            'fromCommandRef': <String, dynamic>{'type': 'string'},
            'toCommandRef': <String, dynamic>{'type': 'string'},
            'before': <String, dynamic>{'type': 'integer', 'minimum': 0},
            'after': <String, dynamic>{'type': 'integer', 'minimum': 0},
          },
          'additionalProperties': false,
        },
        'cursor': <String, dynamic>{'type': 'string', 'description': '上一页返回的分页游标'},
        'limit': <String, dynamic>{'type': 'integer', 'minimum': 1, 'maximum': 200},
        'compareRevision': <String, dynamic>{
          'type': 'integer',
          'minimum': 0,
          'description': 'view=diff 时用于对比的版本号',
        },
      },
    ),
    'annotations': <String, dynamic>{'readOnlyHint': true},
  },
  <String, dynamic>{
    'name': 'command_catalog',
    'description':
        '查询可编辑剧情指令的字段、类型、单位、取值范围、默认行为、配套参数、可播放与可导出程度、'
        '示例源码。未知指令只保留原文，不宣称已支持播放。',
    'inputSchema': _inputSchema(
      properties: <String, dynamic>{
        'keyword': <String, dynamic>{'type': 'string', 'description': '按名称或中文说明模糊搜索'},
        'category': <String, dynamic>{
          'type': 'string',
          'description': '指令分类，如 对白、演出、音频、画面、流程',
        },
        'command': <String, dynamic>{
          'type': 'string',
          'description': '精确指令名，如 dialog、stopmusic、delay',
        },
        'commands': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'string'},
          'description': '批量精确指令名列表，一次查齐多条指令完整定义',
        },
        'includeExamples': <String, dynamic>{
          'type': 'boolean',
          'description': '是否附带示例源码与短配方',
        },
      },
    ),
    'annotations': <String, dynamic>{'readOnlyHint': true},
  },
  <String, dynamic>{
    'name': 'asset_search',
    'description':
        '在当前作品、已授权附件、已授权导入目录和应用素材库中检索素材候选项，'
        '返回引用键、中文名、出处、差分、可用性和大小。搜索命中不代表素材已可用。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'types': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{
            'type': 'string',
            'enum': <String>['portrait', 'background', 'cg', 'prop', 'audio', 'fx'],
          },
          'description': '素材类型过滤',
        },
        'keyword': <String, dynamic>{'type': 'string'},
        'source': <String, dynamic>{
          'type': 'string',
          'enum': <String>['project', 'attachment', 'import_dir', 'library', 'all'],
          'description': '搜索范围，默认 all',
        },
        'character': <String, dynamic>{'type': 'string', 'description': '角色名或角色引用'},
        'variant': <String, dynamic>{'type': 'string', 'description': '立绘差分'},
        'cursor': <String, dynamic>{'type': 'string', 'description': '上一页返回的分页游标'},
        'limit': <String, dynamic>{'type': 'integer', 'minimum': 1, 'maximum': 100},
      },
    ),
    'annotations': <String, dynamic>{'readOnlyHint': true},
  },
  <String, dynamic>{
    'name': 'asset_preview',
    'description':
        '按素材引用读取缩略图、差分对照图或短试听，附尺寸、时长、解码状态与结构化声学特征摘要。'
        '只有用户允许图片外发且会话获准时才返回图片内容。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'assetRef': <String, dynamic>{
          'type': 'string',
          'description': 'asset_search 或 asset_import 返回的素材引用',
        },
        'assetKey': <String, dynamic>{
          'type': 'string',
          'description': '已有素材键（保留 \$ 等语法），仅在授权范围内有效',
        },
        'size': <String, dynamic>{
          'type': 'integer',
          'minimum': 32,
          'maximum': 2048,
          'description': '缩略图最长边像素',
        },
        'audioRange': <String, dynamic>{
          'type': 'object',
          'required': <String>['endMs'],
          'properties': <String, dynamic>{
            'startMs': <String, dynamic>{'type': 'integer', 'minimum': 0},
            'endMs': <String, dynamic>{'type': 'integer', 'minimum': 1},
          },
          'additionalProperties': false,
        },
      },
      anyOf: <Map<String, dynamic>>[
        <String, dynamic>{'required': <String>['assetRef']},
        <String, dynamic>{'required': <String>['assetKey']},
      ],
    ),
    'annotations': <String, dynamic>{'readOnlyHint': true},
  },
  <String, dynamic>{
    'name': 'asset_import',
    'description':
        '把用户已授权的附件、授权导入目录中的文件或用户选用的生成图导入当前会话，'
        '返回 assetRef、内容键、元数据、重复项与配额。不接受任意磁盘路径。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId', 'usage'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'attachmentRef': <String, dynamic>{
          'type': 'string',
          'description': '用户在应用内通过文件选择器选入的附件引用',
        },
        'importEntryRef': <String, dynamic>{
          'type': 'string',
          'description': '应用已授权导入目录中的文件引用',
        },
        'generatedRef': <String, dynamic>{
          'type': 'string',
          'description': '用户在应用内已选用的生成图引用',
        },
        'usage': <String, dynamic>{
          'type': 'string',
          'enum': <String>['portrait', 'background', 'cg', 'prop', 'audio'],
          'description': '素材用途，决定进入作品的资源类型',
        },
        'displayName': <String, dynamic>{'type': 'string', 'description': '作品内显示名'},
        'target': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'sceneRef': <String, dynamic>{'type': 'string'},
            'beatRef': <String, dynamic>{'type': 'string'},
          },
          'additionalProperties': false,
        },
      },
      oneOf: <Map<String, dynamic>>[
        <String, dynamic>{'required': <String>['attachmentRef']},
        <String, dynamic>{'required': <String>['importEntryRef']},
        <String, dynamic>{'required': <String>['generatedRef']},
      ],
    ),
    'annotations': <String, dynamic>{
      'readOnlyHint': false,
      'destructiveHint': false,
      'idempotentHint': false,
    },
  },
  <String, dynamic>{
    'name': 'story_patch',
    'description':
        '在 baseRevision 上原子预演或应用一批结构、指令和素材修改，返回新版本、对象引用、差异、'
        '影响范围、问题与撤销点。同一 requestId 重发返回原结果；版本冲突返回 REVISION_CONFLICT。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId', 'baseRevision', 'requestId', 'operations'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'baseRevision': _revisionProperty,
        'requestId': _requestIdProperty,
        'dryRun': <String, dynamic>{
          'type': 'boolean',
          'description': '仅预演：不推进版本，也不消耗暂存引用',
        },
        'operations': <String, dynamic>{
          'type': 'array',
          'minItems': 1,
          'maxItems': 200,
          'items': _operationSchema,
        },
      },
    ),
    'annotations': <String, dynamic>{
      'readOnlyHint': false,
      'destructiveHint': false,
      'idempotentHint': true,
    },
  },
  <String, dynamic>{
    'name': 'story_validate',
    'description': '对指定版本和范围执行编译、资源、分支与导出预检，返回分级问题及定位。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'revision': <String, dynamic>{
          'type': 'integer',
          'minimum': 0,
          'description': '省略时校验当前版本',
        },
        'range': _rangeProperty,
        'route': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'string'},
          'description': '分支选择序列；省略时按默认路线检查',
        },
        'targetFormat': <String, dynamic>{
          'type': 'string',
          'enum': <String>['playback', 'export', 'portable', 'prts'],
          'description': '目标格式，默认 playback',
        },
        'checks': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{
            'type': 'object',
            'required': <String>['kind'],
            'properties': <String, dynamic>{
              'kind': <String, dynamic>{
                'type': 'string',
                'description': '检查类型，如 durationRangeMs、dialogueExact、noDialogueAt、musicStoppedAt',
              },
            },
            'additionalProperties': true,
          },
        },
      },
    ),
    'annotations': <String, dynamic>{'readOnlyHint': true},
  },
  <String, dynamic>{
    'name': 'story_preview',
    'description':
        '创建离屏试播任务，完成后返回 reportId 与摘要。耗时操作先返回 jobId，'
        '用 story_job 查询或取消，再用 evidence_read 读取轨迹、拼图、单帧或音轨事件。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'revision': <String, dynamic>{
          'type': 'integer',
          'minimum': 0,
          'description': '要试播的版本，省略时使用当前版本',
        },
        'range': _rangeProperty,
        'route': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'string'},
          'description': '分支选择序列',
        },
        'profile': <String, dynamic>{
          'type': 'string',
          'enum': <String>['playback', 'export'],
          'description': 'playback 依据自动播放参数，export 对齐成片预设',
        },
        'samples': <String, dynamic>{
          'type': 'array',
          'maxItems': 60,
          'description': '按指令引用的毫秒偏移取样；负数需要前一镜连续上下文',
          'items': <String, dynamic>{
            'type': 'object',
            'required': <String>['commandRef', 'offsetMs'],
            'properties': <String, dynamic>{
              'commandRef': <String, dynamic>{'type': 'string'},
              'offsetMs': <String, dynamic>{
                'type': 'array',
                'minItems': 1,
                'maxItems': 20,
                'items': <String, dynamic>{'type': 'integer'},
              },
            },
            'additionalProperties': false,
          },
        },
        'evidence': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{
            'type': 'string',
            'enum': <String>[
              'trace',
              'contactSheet',
              'frames',
              'audioEvents',
              'audioFeatures',
              'checks',
            ],
          },
          'description': '请求返回的证据类型',
        },
      },
    ),
    'annotations': <String, dynamic>{
      'readOnlyHint': false,
      'destructiveHint': false,
      'idempotentHint': false,
    },
  },
  <String, dynamic>{
    'name': 'evidence_read',
    'description':
        '按报告号、时间区间、帧号或指令引用读取试播轨迹、原尺寸帧或音频事件。'
        '报告过期时只能对照，不能作为验收依据。',
    'inputSchema': _inputSchema(
      required: <String>['reportId'],
      properties: <String, dynamic>{
        'reportId': <String, dynamic>{'type': 'string', 'description': 'story_preview 返回的报告号'},
        'timeRange': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'fromMs': <String, dynamic>{'type': 'integer', 'minimum': 0},
            'toMs': <String, dynamic>{'type': 'integer', 'minimum': 0},
          },
          'additionalProperties': false,
        },
        'frameNo': <String, dynamic>{'type': 'integer', 'minimum': 0},
        'commandRef': <String, dynamic>{'type': 'string'},
        'includeImage': <String, dynamic>{
          'type': 'boolean',
          'description': '是否请求原尺寸帧图片；仍需用户允许图片外发且会话获准',
        },
      },
    ),
    'annotations': <String, dynamic>{'readOnlyHint': true},
  },
  <String, dynamic>{
    'name': 'story_job',
    'description': '按 jobId 查询或取消本会话的检查或试播长任务，完成后返回 reportId 和摘要。',
    'inputSchema': _inputSchema(
      required: <String>['jobId'],
      properties: <String, dynamic>{
        'jobId': <String, dynamic>{'type': 'string', 'description': '长任务标识'},
        'action': <String, dynamic>{
          'type': 'string',
          'enum': <String>['status', 'cancel'],
          'description': 'status=查询（默认），cancel=请求取消',
        },
        'waitMs': <String, dynamic>{
          'type': 'integer',
          'minimum': 0,
          'maximum': 30000,
          'description': '查询时最多等待的毫秒数',
        },
      },
    ),
    'annotations': <String, dynamic>{
      'readOnlyHint': false,
      'destructiveHint': false,
      'idempotentHint': true,
    },
  },
  <String, dynamic>{
    'name': 'story_undo',
    'description':
        '仅在有写权限时撤销本会话自己提交的最近一批修改（校验 baseRevision 与 requestId 归属）。'
        '不能撤销用户手动编辑或其他会话的批次；每次撤销推进版本。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId', 'baseRevision', 'requestId'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'baseRevision': _revisionProperty,
        'requestId': _requestIdProperty,
        'targetRequestId': <String, dynamic>{
          'type': 'string',
          'description': '要撤销的批次 requestId；省略时撤销本会话最近一批',
        },
      },
    ),
    'annotations': <String, dynamic>{
      'readOnlyHint': false,
      'destructiveHint': true,
      'idempotentHint': true,
    },
  },
  <String, dynamic>{
    'name': 'story_focus',
    'description':
        '可选的只读界面定位请求：建议编辑器跳转并高亮指定 sceneRef、beatRef 或 commandRef。'
        '应用在后台、未打开对应作品或用户关闭跟随时只返回状态，不抢焦点、不切换作品。',
    'inputSchema': _inputSchema(
      required: <String>['sessionId'],
      properties: <String, dynamic>{
        'sessionId': _sessionIdProperty,
        'sceneRef': <String, dynamic>{'type': 'string'},
        'beatRef': <String, dynamic>{'type': 'string'},
        'commandRef': <String, dynamic>{'type': 'string'},
      },
    ),
    'annotations': <String, dynamic>{'readOnlyHint': true},
  },
];

/// 工具名到工具定义的索引，`tools/call` 只接受这里的工具。
final Map<String, Map<String, dynamic>> kArkarchiveToolMap =
    <String, Map<String, dynamic>>{
      for (final tool in kArkarchiveTools) tool['name']! as String: tool,
    };

const Map<String, dynamic> _sessionIdProperty = <String, dynamic>{
  'type': 'string',
  'description': 'story_open 返回的会话标识，仅对本次授权有效',
};

const Map<String, dynamic> _revisionProperty = <String, dynamic>{
  'type': 'integer',
  'minimum': 0,
  'description': '工作副本版本号；每次写入、撤销或手动编辑都会推进',
};

const Map<String, dynamic> _requestIdProperty = <String, dynamic>{
  'type': 'string',
  'minLength': 1,
  'maxLength': 128,
  'description': '请求去重键；同号不同内容会被拒绝执行',
};

const Map<String, dynamic> _rangeProperty = <String, dynamic>{
  'type': 'object',
  'properties': <String, dynamic>{
    'fromBeat': <String, dynamic>{'type': 'string'},
    'toBeat': <String, dynamic>{'type': 'string'},
  },
  'additionalProperties': false,
};

const Map<String, dynamic> _operationSchema = <String, dynamic>{
  'type': 'object',
  'required': <String>['op'],
  'properties': <String, dynamic>{
    'op': <String, dynamic>{
      'type': 'string',
      'enum': <String>[
        'set_metadata',
        'insert_scene',
        'insert_beat',
        'move',
        'duplicate',
        'remove',
        'set_marker',
        'insert_commands',
        'update_args',
        'replace_command',
        'replace_raw',
        'import_script',
        'insert_dialogues',
        'attach_asset',
        'replace_asset',
        'rename_asset',
      ],
      'description': '操作类型；其余字段按操作类型提供，由应用校验',
    },
    'sceneRef': <String, dynamic>{'type': 'string'},
    'beatRef': <String, dynamic>{'type': 'string'},
    'commandRef': <String, dynamic>{'type': 'string'},
    'before': <String, dynamic>{'type': 'string', 'description': '插入到该引用之前'},
    'after': <String, dynamic>{'type': 'string', 'description': '插入到该引用之后'},
    'ref': <String, dynamic>{'type': 'string', 'description': '要移动、复制、删除的目标引用'},
    'args': <String, dynamic>{
      'type': 'object',
      'description': '指令参数；只更新这里给出的键',
      'additionalProperties': <String, dynamic>{'type': 'string'},
    },
    'unset': <String, dynamic>{
      'type': 'array',
      'items': <String, dynamic>{'type': 'string'},
      'description': '显式移除的参数键',
    },
    'commands': <String, dynamic>{
      'type': 'array',
      'items': <String, dynamic>{
        'type': 'object',
        'required': <String>['tag'],
        'properties': <String, dynamic>{
          'tag': <String, dynamic>{'type': 'string'},
          'args': <String, dynamic>{
            'type': 'object',
            'additionalProperties': <String, dynamic>{'type': 'string'},
          },
        },
        'additionalProperties': true,
      },
      'description': '要插入的新指令；可同时传 tag 与 args',
    },
    'raw': <String, dynamic>{
      'type': 'string',
      'description': '原始指令文本；必须解析为单条指令，未知参数不能静默丢弃',
    },
    'script': <String, dynamic>{
      'type': 'string',
      'description': '批量导入的剧本正文；按段或按句拆镜',
    },
    'meta': <String, dynamic>{
      'type': 'object',
      'description': '作品或分镜元数据',
      'additionalProperties': true,
    },
    'note': <String, dynamic>{'type': 'string', 'description': '标记备注'},
    'assetRef': <String, dynamic>{'type': 'string'},
    'assetKey': <String, dynamic>{'type': 'string'},
    'assetType': <String, dynamic>{
      'type': 'string',
      'enum': <String>['portrait', 'background', 'cg', 'prop', 'audio', 'fx'],
    },
    'name': <String, dynamic>{'type': 'string', 'description': '显示名或新名称'},
    'scope': <String, dynamic>{
      'type': 'string',
      'enum': <String>['beat', 'scene', 'project'],
      'description': '修改作用范围',
    },
  },
  'additionalProperties': true,
};

Map<String, dynamic> _inputSchema({
  List<String> required = const <String>[],
  Map<String, dynamic> properties = const <String, dynamic>{},
  List<Map<String, dynamic>>? anyOf,
  List<Map<String, dynamic>>? oneOf,
}) {
  return <String, dynamic>{
    'type': 'object',
    if (required.isNotEmpty) 'required': required,
    'properties': properties,
    'anyOf': ?anyOf,
    'oneOf': ?oneOf,
    'additionalProperties': false,
  };
}

/// 按错误码给出默认建议动作；宿主给出 `hint`/`suggestedAction` 时优先使用宿主文本。
String suggestedActionForError(String code, {String? hostHint}) {
  if (hostHint != null && hostHint.trim().isNotEmpty) return hostHint.trim();
  switch (code) {
    case ArkErrorCode.appNotRunning:
      return '请启动「方舟档案室」桌面应用，在「创作设置 → 外部 Agent（MCP）」中启用服务并确认客户端配置，然后重试。';
    case ArkErrorCode.versionMismatch:
      return '请把桌面应用与 arkarchive-mcp 更新到匹配版本；版本不匹配时仅允许调用 story_status 诊断。';
    case ArkErrorCode.unauthorized:
      return '请在桌面应用内重新授权本客户端，并从应用复制最新配置（含配对令牌）。';
    case ArkErrorCode.hostDisconnected:
      return '请确认应用仍在运行。写操作不会自动重放，重连后请先用 story_read 核对最新版本。';
    case ArkErrorCode.hostTimeout:
      return '可用 story_status 检查应用状态；结果未知的写操作不要自动重放，请先读取最新版本核对。';
    case ArkErrorCode.revisionConflict:
      return '请先用 story_read 读取最新版本，再基于新版本重新规划修改。';
    case ArkErrorCode.assetMissing:
      return '请重新用 asset_search 选择可用素材，或让用户在应用内导入素材。';
    case ArkErrorCode.routeUnreachable:
      return '请核对分支路线与决策引用，确认目标分镜在当前版本可达。';
    case ArkErrorCode.notAuthorized:
      return '当前会话缺少该操作的授权；请让用户在应用内扩大授权范围或以可写会话重新打开副本。';
    case ArkErrorCode.sessionNotFound:
      return '请先调用 story_open 获取会话，或让用户在应用内重新授权并移交工作副本。';
    case ArkErrorCode.jobNotFound:
      return '请检查 jobId；任务可能已完成或已被取消。';
    case ArkErrorCode.reportStale:
      return '报告已过期，只能用于对照；请对最新版本重新执行 story_preview。';
    case ArkErrorCode.cancelled:
      return '请求已取消；如需继续，请重新读取最新版本后再发起。';
    default:
      return '请根据错误码与详情修正请求后重试；涉及版本时先用 story_read 读取最新版本。';
  }
}

/// MCP stdio 服务端。读取字节流中的 JSON-RPC 消息，只向输出流写 JSON-RPC 消息。
class McpStdioServer {
  McpStdioServer({
    required ArkarchiveIpcClient client,
    required Stream<List<int>> input,
    required StreamSink<List<int>> output,
    void Function(String message)? log,
    Duration clockSyncTimeout = const Duration(seconds: 30),
  }) : _client = client, // ignore: prefer_initializing_formals
       _input = input, // ignore: prefer_initializing_formals
       _output = output, // ignore: prefer_initializing_formals
       _logSink = log,
       _requestTimeout = clockSyncTimeout;

  final ArkarchiveIpcClient _client;
  final Stream<List<int>> _input;
  final StreamSink<List<int>> _output;
  final Duration _requestTimeout;
  final void Function(String message)? _logSink;

  final JsonFrameDecoder _decoder = JsonFrameDecoder();
  final Completer<void> _done = Completer<void>();
  final Map<String, String> _inflight = <String, String>{};
  final Set<String> _cancelled = <String>{};
  StreamSubscription<List<int>>? _subscription;
  int _requestCounter = 0;
  bool _stopped = false;

  /// 输入流结束时完成；CLI 主程序用它决定何时关闭客户端。
  Future<void> get done => _done.future;

  void start() {
    _subscription ??= _input.listen(
      _handleBytes,
      onError: (Object error) {
        _log('stdin 读取失败：$error');
        _finish();
      },
      onDone: _finish,
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    await _client.close();
    if (!_done.isCompleted) _done.complete();
  }

  void _finish() {
    if (!_done.isCompleted) _done.complete();
  }

  void _log(String message) => _logSink?.call(message);

  void _handleBytes(List<int> bytes) {
    for (final event in _decoder.add(bytes)) {
      switch (event) {
        case JsonFrameMessage(:final message):
          _handleMessage(message);
        case JsonFrameMalformed(:final error):
          _sendError(null, -32700, 'Parse error: $error');
      }
    }
  }

  void _handleMessage(Map<String, dynamic> message) {
    final hasId = message.containsKey('id');
    final id = message['id'];
    if (message['jsonrpc'] != '2.0') {
      if (hasId) _sendError(id, -32600, 'Invalid Request: jsonrpc 必须为 "2.0"');
      return;
    }
    final method = message['method'];
    if (method is! String) {
      if (hasId) _sendError(id, -32600, 'Invalid Request: method 必须为字符串');
      return;
    }
    if (!hasId) {
      _handleNotification(method, message['params']);
      return;
    }
    unawaited(_handleRequest(id, method, message['params']));
  }

  Future<void> _handleRequest(Object? id, String method, Object? params) async {
    switch (method) {
      case 'initialize':
        _sendResult(id, _initializeResult());
        return;
      case 'ping':
        _sendResult(id, const <String, dynamic>{});
        return;
      case 'tools/list':
        _sendResult(id, <String, dynamic>{'tools': kArkarchiveTools});
        return;
      case 'tools/call':
        await _handleToolsCall(id, params);
        return;
      default:
        _sendError(id, -32601, 'Method not found: $method');
        return;
    }
  }

  Map<String, dynamic> _initializeResult() {
    return <String, dynamic>{
      'protocolVersion': kMcpProtocolVersion,
      'capabilities': <String, dynamic>{
        'tools': <String, dynamic>{'listChanged': false},
      },
      'serverInfo': <String, dynamic>{
        'name': kServerName,
        'version': kServerVersion,
      },
    };
  }

  Future<void> _handleToolsCall(Object? id, Object? params) async {
    if (params is! Map) {
      _sendError(id, -32602, 'Invalid params: tools/call 需要对象参数');
      return;
    }
    final name = params['name'];
    if (name is! String || name.isEmpty) {
      _sendError(id, -32602, 'Invalid params: name 必须是非空字符串');
      return;
    }
    if (!kArkarchiveToolMap.containsKey(name)) {
      _sendError(id, -32602, 'Unknown tool: $name');
      return;
    }
    final rawArguments = params['arguments'];
    if (rawArguments != null && rawArguments is! Map) {
      _sendError(id, -32602, 'Invalid params: arguments 必须是对象');
      return;
    }
    final arguments = rawArguments is Map
        ? Map<String, dynamic>.from(rawArguments)
        : <String, dynamic>{};
    final idKey = _idKey(id);
    final ipcRequestId = 'mcp-${++_requestCounter}';
    _inflight[idKey] = ipcRequestId;
    try {
      final result = await _invokeTool(
        name,
        arguments,
        ipcRequestId: ipcRequestId,
      );
      if (_cancelled.remove(idKey)) return;
      _sendResult(id, result);
    } on Object catch (error, stackTrace) {
      _log('tool $name 执行异常：$error\n$stackTrace');
      if (_cancelled.remove(idKey)) return;
      _sendError(id, -32603, 'Internal error: $error');
    } finally {
      _inflight.remove(idKey);
      _cancelled.remove(idKey);
    }
  }

  Future<Map<String, dynamic>> _invokeTool(
    String name,
    Map<String, dynamic> arguments, {
    required String ipcRequestId,
  }) async {
    IpcHandshake handshake;
    try {
      handshake = await _client.ensureConnected();
    } on IpcException catch (error) {
      return _errorResult(name, error);
    } on Object catch (error) {
      return _errorResult(
        name,
        IpcException(
          ArkErrorCode.internalError,
          '连接本机服务时发生未预期错误：$error',
          retryable: true,
        ),
      );
    }
    if (!handshake.isVersionCompatible) {
      return _versionMismatchResult(name, handshake);
    }
    try {
      final result = await _client.call(
        name,
        arguments,
        requestId: ipcRequestId,
        timeout: _requestTimeout,
      );
      return _formatHostResult(result);
    } on IpcException catch (error) {
      return _errorResult(name, error);
    } on Object catch (error) {
      return _errorResult(
        name,
        IpcException(
          ArkErrorCode.internalError,
          '调用桌面应用时发生未预期错误：$error',
          retryable: true,
        ),
      );
    }
  }

  void _handleNotification(String method, Object? params) {
    switch (method) {
      case 'notifications/initialized':
        return;
      case 'notifications/cancelled':
        if (params is! Map) return;
        final requestId = params['requestId'];
        final key = _idKey(requestId);
        final ipcRequestId = _inflight[key];
        if (ipcRequestId == null) return;
        _cancelled.add(key);
        _client.cancel(ipcRequestId);
        _log('已按客户端取消通知中止本机请求 $ipcRequestId');
        return;
      default:
        // 未知通知按协议忽略，不回包。
        return;
    }
  }

  Map<String, dynamic> _formatHostResult(Map<String, dynamic> result) {
    final looksLikeEnvelope =
        result.containsKey('text') ||
        result.containsKey('structured') ||
        result.containsKey('images') ||
        result.containsKey('isError');
    final String text;
    final Map<String, dynamic> structured;
    final List<dynamic> images;
    final bool isError;
    if (looksLikeEnvelope) {
      final rawStructured = result['structured'];
      if (rawStructured is Map) {
        structured = Map<String, dynamic>.from(rawStructured);
      } else if (rawStructured == null) {
        structured = <String, dynamic>{};
      } else {
        structured = <String, dynamic>{'value': rawStructured};
      }
      final rawText = result['text'];
      if (rawText is String && rawText.trim().isNotEmpty) {
        text = rawText;
      } else if (structured.isEmpty) {
        text = _fallbackSummary;
      } else {
        text = jsonEncode(structured);
      }
      final rawImages = result['images'];
      images = rawImages is List ? rawImages : const <dynamic>[];
      isError = result['isError'] == true;
    } else {
      // 宿主直接返回结构化负载时，整个结果作为 structuredContent。
      structured = Map<String, dynamic>.from(result);
      text = jsonEncode(result);
      images = const <dynamic>[];
      isError = false;
    }
    final content = <Map<String, dynamic>>[
      <String, dynamic>{'type': 'text', 'text': text},
    ];
    for (final image in images) {
      if (image is! Map) continue;
      final data = image['data'];
      final mimeType = image['mimeType'] ?? image['mime'];
      if (data is! String || data.isEmpty) continue;
      if (mimeType != 'image/png') continue;
      content.add(<String, dynamic>{
        'type': 'image',
        'data': data,
        'mimeType': mimeType,
      });
    }
    return <String, dynamic>{
      'content': content,
      'structuredContent': structured,
      'isError': isError,
    };
  }

  Map<String, dynamic> _errorResult(
    String tool,
    IpcException error, {
    Map<String, dynamic> extra = const <String, dynamic>{},
  }) {
    final suggestedAction = suggestedActionForError(error.code, hostHint: error.hint);
    final structured = <String, dynamic>{
      'ok': false,
      'errorCode': error.code,
      'message': error.message,
      'retryable': error.retryable,
      'suggestedAction': suggestedAction,
      'tool': tool,
      if (error.details != null) 'details': error.details,
      ...extra,
    };
    return <String, dynamic>{
      'content': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'text',
          'text': '[$tool] ${error.code}: ${error.message}\n建议操作：$suggestedAction',
        },
      ],
      'structuredContent': structured,
      'isError': true,
    };
  }

  Map<String, dynamic> _versionMismatchResult(
    String tool,
    IpcHandshake handshake,
  ) {
    final hostApiVersion = handshake.apiVersion.isEmpty ? null : handshake.apiVersion;
    final extra = <String, dynamic>{
      'clientVersion': kServerVersion,
      'clientApiVersion': kIpcApiVersion,
      'hostApiVersion': ?hostApiVersion,
      if (handshake.hostVersion != null) 'hostVersion': handshake.hostVersion,
      if (handshake.hostName != null) 'hostName': handshake.hostName,
      if (handshake.sessionId != null) 'hostSessionId': handshake.sessionId,
      'versionCompatible': false,
      if (tool == 'story_status') 'running': true,
    };
    if (tool == 'story_status') {
      // 版本不匹配时只放行诊断：返回可直接展示的版本信息与建议动作。
      return _errorResult(
        tool,
        IpcException(
          ArkErrorCode.versionMismatch,
          hostApiVersion == null
              ? '桌面应用未返回本机接口版本，无法确认兼容性。'
              : '桌面应用接口版本不兼容：客户端为 $kIpcApiVersion，宿主为 $hostApiVersion。',
          hint: handshake.mismatchMessage,
          details: <String, dynamic>{
            'hostApiVersion': ?hostApiVersion,
            'clientApiVersion': kIpcApiVersion,
            if (handshake.mismatchMessage != null) 'hostMessage': handshake.mismatchMessage,
          },
        ),
        extra: extra,
      );
    }
    return _errorResult(
      tool,
      const IpcException(
        ArkErrorCode.versionMismatch,
        '接口版本不匹配时仅允许调用 story_status 诊断，已拒绝该工具的写操作或读取请求。',
        hint: '接口版本不匹配时仅允许调用 story_status 诊断；请把桌面应用与 arkarchive-mcp 更新到匹配版本。',
      ),
      extra: extra,
    );
  }

  void _sendResult(Object? id, Map<String, dynamic> result) {
    _send(<String, dynamic>{'jsonrpc': '2.0', 'id': id, 'result': result});
  }

  void _sendError(Object? id, int code, String message) {
    _send(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'error': <String, dynamic>{'code': code, 'message': message},
    });
  }

  void _send(Map<String, dynamic> message) {
    try {
      _output.add(encodeNdjsonFrame(message));
    } on Object catch (error) {
      _log('写入 stdout 失败：$error');
    }
  }

  static String _idKey(Object? id) {
    if (id is String) return 's:$id';
    return 'n:$id';
  }
}
