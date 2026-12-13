# RimeWhale 代码审查与修复记录

对照 `README.md` 中的设计目标，对 `Sources/`、`Resources/`、`scripts/`、`Tests/` 及根目录安装脚本进行了整体代码审查，并修复了以下功能缺陷、边界安全隐患和脚本健壮性问题。

## 修复清单

### 1. 钥匙串授权交互参数被忽略（`Sources/Jev.m`）
- **问题**：`-[RWJevKeyStore readKey:allowInteraction:]` 接收了 `interactive` 参数，但内部硬编码 `authentication.interactionNotAllowed = YES;`。当 `App.m` 的 `activateSavedJev()` 在「保存并启用」或 `--activate-saved-typesafe` 流程中以 `allowInteraction:YES` 读取密钥时，macOS 无法弹出钥匙串授权窗口（例如应用重新签名升级后），与提示文案「请在 macOS 弹出的授权窗口允许鲸输入法访问」不符。
- **修改**：将 `authentication.interactionNotAllowed` 改为 `!interactive`。

### 2. 同进程设置变更引发双重通知与上下文误清空（`Sources/Jev.m`、`Sources/App.m`）
- **问题**：`RWNotifySettings` 会同时向 `NSNotificationCenter` 和 `NSDistributedNotificationCenter` 发送 `RWModelSettingsChanged`。主输入法进程在 `App.m` 中监听了分布式通知并转发回本地通知中心，导致本进程在菜单中切换「暂停学习和模型建议」或「关闭云端建议」时，会先同步触发一次 `settingsChanged:`，随后又异步收到自己发出的分布式通知并再次触发 `modelChanged` / `forgetContext`。
- **修改**：在 `RWNotifySettings` 发送分布式通知时于 `userInfo` 中附带当前进程 `pid`，在 `App.m` 监听回调中忽略来自本进程的通知。

### 3. 模型切换未取消 PG200 推理任务及边界防护（`Sources/Session.m`）
- **问题**：
  - `modelChanged` 仅取消了 `_model`（Ollama）并重置 `_jev`，漏掉了 `[_pg200 cancel]`，在非组词状态下切换模型或暂停学习时不会立即中止后台 PG200 推理。
  - `initWithClient:...` 未检查 `_engine = [RWEngine new]` 是否成功，若引擎初始化失败会返回静默不可用的会话对象。
  - `suggestedWord` 仅检查 `_modelIndex >= 0`，缺少 `_modelIndex < _choices.count` 的上界校验。
  - `handle:` 中的退格键分支 `if (key == 51)` 位于 `if (_typed.length)` 之外，仅靠前置隐式分支保证 `_typed.length > 0`，存在后续维护时触发 `substringToIndex:` 越界的风险。
  - `handle:` 每次处理非字母按键都会重新构造 13 项中英文标点映射字典 `punct`。
- **修改**：
  - 在 `modelChanged` 中补充 `[_pg200 cancel]`。
  - 在初始化阶段校验 `if (!_engine) return nil;`。
  - 为 `suggestedWord` 增加 `(NSUInteger)_modelIndex < _choices.count` 边界检查。
  - 将 `if (key == 51)` 移入 `if (_typed.length)` 分支内。
  - 使用 `static` + `dispatch_once` 缓存标点映射字典 `punct`。

### 4. `librime` 初始化空指针检查（`Sources/Engine.m`）
- **问题**：`+[RWEngine startWithData:user:]` 调用 `api = rime_get_api();` 后直接访问 `api->setup(&traits)`，未校验 `api` 是否为 `NULL`。
- **修改**：补充 `if (!api) return NO;`。

### 5. SQLite 文本列读取缺少 NULL 防护（`Sources/Learning.m`）
- **问题**：`-[RWLearning rank:code:script:cue:]` 直接使用 `@((const char *)sqlite3_column_text(stmt, 0))`。SQLite 未声明 `NOT NULL` 的主键列在异常数据下可能返回 `NULL`，直接装箱为 `NSString` 会触发异常崩溃。
- **修改**：先判断 `sqlite3_column_text` 返回值是否为 `NULL`，为空时跳过该行。

### 6. Ollama 请求任务引用未及时释放与候选数量未截断（`Sources/Reranker.m`）
- **问题**：
  - `post:` 和 `listLocalModels:` 的完成回调未将 `self->_task = nil;`，导致已完成的 `NSURLSessionDataTask` 在下一次请求前一直被强引用。
  - `request:` 未按 `RWModelCandidateLimit`（16）截断外部传入的候选数组，与文档说明及 `tev1` 字母选项编码假设不一致。
- **修改**：在两个完成回调中清空 `self->_task = nil;`；在 `request:` 入口将超出 `RWModelCandidateLimit` 的候选截断。

### 7. 无可用屏幕时的候选窗布局防护（`Sources/Panel.m`）
- **问题**：当 `NSScreen.mainScreen` 为 `nil` 且 `NSScreen.screens` 为空时，`visible` 为 `NSZeroRect`，导致 `width` 为 `0`，子视图 frame 出现负宽度。
- **修改**：回退到 `NSScreen.screens.firstObject`，若仍无有效屏幕或可见区域宽高 `<= 0` 则隐藏面板并直接返回。

### 8. 词典与音节集合过滤空字符串（`Sources/English.m`）
- **问题**：按换行/空白拆分词典和 `syllables.txt` 时，文件末尾换行会向 `words` 和 `syllables` 集合中引入空字符串 `""`。
- **修改**：加载完成后移除 `""` 并保存不可变副本。

### 9. 安装脚本与构建/评测脚本健壮性修复（`安装鲸输入法.command`、`scripts/build.sh`、`scripts/evaluate.py`）
- **问题**：
  - `安装鲸输入法.command` 的 `EXIT` trap 使用 `rmdir "$stage"`，若复制后校验或移动失败导致临时目录非空，会在 `~/Library/Input Methods/` 残留临时目录；此外创建 `~/Applications/鲸输入法设置.app` 软链接时未修复已存在的悬空软链接。
  - `scripts/build.sh` 的前置依赖检查循环遗漏了 `librime-octagram.dylib`。
  - `scripts/evaluate.py` 的 `evaluate_jev` 未捕获 `TypeError`（服务端返回非字典 JSON 如 `null`/列表时会导致整批评测崩溃），且 `urllib.request.urlopen` 未使用 `with` 上下文管理器关闭连接。
- **修改**：
  - `安装鲸输入法.command`：trap 改为 `rm -rf "$stage"`，并增加对悬空软链接的 `ln -sfn` 自动修复。
  - `scripts/build.sh`：将 `$squirrel/Frameworks/rime-plugins/librime-octagram.dylib` 加入依赖检查列表。
  - `scripts/evaluate.py`：异常捕获补充 `TypeError`，下载语料改为 `with urllib.request.urlopen(...) as response:`；并在 `Tests/test_jev_benchmark.py` 中新增非字典 JSON 响应的回退单元测试。

## 验证结果

- 脚本语法检查：`bash -n 安装鲸输入法.command`、`bash -n scripts/build.sh` 通过。
- 编译与签名：使用 `build/native-b11632` 静态库重新编译 `Sources/*.m` 与 `Tests/*.m` 生成 `build/RimeWhale.app`，零告警通过，`codesign --verify --deep --strict` 校验通过。
- 自动化测试：
  - `python3 -m unittest Tests/test_jev_benchmark.py`：5/5 通过。
  - `RimeWhale --self-test`：通过（含词典、简繁、个人词频、上下文学习、删除扣分、纠错别名、SQLite 持久化）。
  - `RimeWhale --typing-test`：29/29 全部命中。
  - `RimeWhale --offline-test`：通过。
  - `RimeWhale --jev-test`：通过。
