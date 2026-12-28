# 第三方组件

本机开发版复用了以下引擎和数据。许可证文本随程序放在 `Contents/Resources/Licenses`。

| 组件 | 本版用途 | 上游 |
| --- | --- | --- |
| librime、librime-octagram | 拼音解码、词典、统计语言模型。动态库取自本机 Squirrel 安装包，C 接口头文件对应 librime 1.16.0 | [librime](https://github.com/rime/librime)、[octagram](https://github.com/lotem/librime-octagram)、[Squirrel](https://github.com/rime/squirrel) |
| 雾凇拼音 | 编译后的词典和拼音索引，从 8105 字表提取合法拼音音节，按拼音索引 41448 大字表的补充单字，从基础词库生成本地联想索引 | [rime-ice](https://github.com/iDvel/rime-ice) |
| 白霜词库 | 以简体基础和扩展词表补充全拼、简拼和后续词 | [rime-frost](https://github.com/gaboolic/rime-frost/tree/f0f40f031ab9d1d3feff8c6dedfe9de6e1168098/cn_dicts) |
| Lokey Frost Pack | 中文对话搭配统计 | [lokey-frost-pack](https://github.com/Kianuni/lokey-frost-pack/tree/79184faa14edd4df25b5beb8cfeb70929dd02223/data) |
| 万象语法模型 | 本地整句组词，按需下载 `wanxiang-lts-zh-hans.gram`，模型文件内容沿用上游 | [RIME-LMDG](https://github.com/amzxyz/RIME-LMDG/tree/wanxiang) |
| OpenCC | 简体转通用繁体的配置和字词数据 | [OpenCC](https://github.com/BYVoid/OpenCC) |
| llama.cpp b11632 | 随应用静态链接的 CPU 推理核心 | [llama.cpp](https://github.com/ggml-org/llama.cpp/tree/b11632) |
| Suzu-UER6-PG200 | 用户单独从官方仓库安装的候选模型及词表。上游尚未明确预训练权重的再分发许可 | [官方模型卡](https://huggingface.co/IzumiThe3rd/Suzu-UER6-PG200) |
| RimeJev | 0.5.1 参考其简拼候选范围、双模型展示与缓存校验，在鲸输入法会话层独立实现。评测使用同一提交的公开合成集 | [v0.5.1 原生实现](https://github.com/IIIIOvOIIII/RimeJev/tree/b4cc7c25de7212d817e81f3578b5c0403dbed9b8/native)、[评估数据](https://github.com/IIIIOvOIIII/RimeJev/tree/b4cc7c25de7212d817e81f3578b5c0403dbed9b8/evaluation) |
| afm-ime | 0.6.0 参考其端侧模型异步选词、整句与中英翻译的用途。鲸输入法使用自己的会话、提示词、排序及候选窗实现 | [afm-ime 模型实现](https://github.com/Bemly/afm-ime/blob/b1092296a68619c82213549d992d32b644af480c/Sources/IMECore/FMReranker.swift) |

英文词表读取 macOS 本机的 `/usr/share/dict/words`。可选的 Ollama 通过本机 HTTP 接口运行。模型权重由用户自行管理。

进程内评分、光标语境和首选保护的设计参考了 Suzu。鲸输入法使用自己的模型接入、会话处理、排序与面板实现。[Suzu 原生推理后端](https://github.com/1zumiii/suzu-ime/blob/939da1a07bafd0c2358fa9bf137a4fabbb66dc99/input-core/src/ai/inproc_backend.cpp)

0.6.2 的组词中修改拼音和小写中英混输参考了 Nova 的交互及选词条件，在鲸输入法会话层独立实现。[Nova 中英混输实现](https://github.com/nova-ime/nova-macos/blob/281a01722c4f273f15961357d7559ac1a36a1089/nova-schema/lua/nova_english.lua)

按需下载的 Nova v1 本地 GPT-2 权重来自 nova-ime/nova-model，许可证为 GPL-3.0。鲸输入法用既有 llama.cpp 推理后端读取模型内置的字符词表，计算候选续句的逐字对数概率，并结合原排序与个人词频保护。为适配后端，生成下载文件时从 GGUF 移除了独立的实体和分词分类头，保留语言模型原始张量。构建脚本、转换器和许可文本随应用放在 `Contents/Resources/Licenses`。[原模型及校验值](https://github.com/nova-ime/nova-model/releases/tag/v1) · [模型说明与许可](https://github.com/nova-ime/nova-model)

智能英文使用 HallelujahIM 的离线 SQLite 词典（含词频、释义、音标和拼音反查表）、近音词索引与 Phonex 编码脚本。资源取自本机 Hallelujah 安装包，以原文件随包提供。项目采用 GPL-3.0，许可全文见 nova-model-GPL-3.0.txt。编码脚本源自 Talisman，采用 MIT 许可，见 Hallelujah-phonex.txt。 [HallelujahIM](https://github.com/dongyuwei/hallelujahIM) · [Talisman](https://github.com/Yomguithereal/talisman)

## 中文补充词表与会话搭配

[鲸输入法源代码](https://github.com/felixwangjc/RimeWhale) 中的 `Vendor/Frost` 保存上述固定版本的 `base.dict.yaml`、`ext.dict.yaml`、`conversational-bigrams.tsv` 和 `conversational-assoc-v2.tsv` 的无损 gzip 副本。白霜词库和 Lokey 项目使用 GPL-3.0，全文见 nova-model-GPL-3.0.txt。上游来源及许可说明见 Lokey-THIRD_PARTY_NOTICES.txt，适用本版的条目为第 1 和第 4 节。

搭配表包含来自 UD Chinese GSDSimp v2.16 的统计数据。感谢 Peng Qi、Koichi Yasuoka 和中文 Google Universal Dependency Treebank 的贡献者。详见 Lokey-UD-Chinese-GSDSimp.txt。鲸输入法用 `scripts/index-continuations.py` 对搭配做过滤、去重和排序，搭配改编数据沿用 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)。本版没有打包 Lokey 客户端、编译器或其整包语法模型。
