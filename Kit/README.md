# Fairies 离线创作接口

这套接口让编剧、译者和录音人员分工维护同一部作品。播放器只解释数据，不执行资源包里的代码。以下示例都来自随工具附带的原创短篇《潮汐钟》。

## 先跑通一个示例

在本目录使用 Python 3.10 或更高版本。打包工具仅用标准库，Windows 上可把命令中的 python 换成 py。

```sh
python test_pack.py
python ffpack.py check Examples/Clock
python ffpack.py pack Examples/Clock Clock.ffpack
python ffpack.py verify Clock.ffpack
python ffpack.py patch Examples/Polish Polish.ffpack --project org.example.harbor --base Examples/Clock
python ffpack.py verify Polish.ffpack
```

在 App 首页导入 Clock.ffpack，阅读前两句后选择登塔。首次读到的章节标题是“钟室”。再导入 Polish.ffpack，回到同一章，标题应为“风穿过钟室”，文本随之更新。另一个选项通往渡口，内容保持不变。

## 项目和章节

```text
Clock/
  book.json
  Chapters/
    pier.json
    tower.json
    boat.json
```

book.json 中的 id 是作品身份，使用 1 至 96 个小写英文字母、数字、点、下划线或连字符，以字母或数字开头。每个独立作品都应有独立的 id。重新发布同一作品时保持该值稳定，便于匹配存档与增量更新。文件编码为 UTF-8。

```json
{
  "id": "org.example.harbor",
  "title": "潮汐钟",
  "subtitle": "THE TIDE CLOCK",
  "start": "pier",
  "chapters": ["Chapters/pier.json", "Chapters/tower.json", "Chapters/boat.json"]
}
```

每个章节文件包含 id、title 和按显示顺序排列的 lines。一个文本框对应一个全局唯一的行 ID。将完整的一句话作为一个单元，交给播放器按实际屏幕宽度换行。章节可以用 next 指向后继章，也可以用 choices 提供多个选项。两者都省略时，该章末尾即为故事终点。

```json
{
  "id": "pier",
  "title": "涨潮之前",
  "lines": [
    {"id": "p.1", "place": "旧港 · 清晨", "zh": "钟声从雾中传来。"},
    {"id": "p.2", "name": "守钟人", "zh": "你想先去哪儿？", "ja": "まずどこに行く？"}
  ],
  "choices": [
    {"label": "进塔楼检查钟摆", "target": "tower"},
    {"label": "乘渡船去对岸", "target": "boat"}
  ]
}
```

### 用一段支线练手

复制 Examples/Clock 到新的目录。在 Chapters 下写一章 tide.json，内容如下。

```json
{
  "id": "tide",
  "title": "潮汐线",
  "lines": [{"id": "tide.1", "zh": "退潮后，石阶下露出一枚铜钥匙。"}],
  "next": "tower"
}
```

在 book.json 的 chapters 数组末尾加入 "Chapters/tide.json"。在 pier.json 的 choices 中新增一项 {"label":"下到石阶边","target":"tide"}。运行 check 和 pack，导入新整包。检查新支线、原来的两个选项和旧存档。增加章节、改动分支或更换主剧本时请重新打整包。

## 单行渲染和音频

| 字段 | 数据和行为 |
|---|---|
| id、zh | 必填字符串。id 标识台词，zh 为默认显示文本。 |
| name、nameJa | 中文和日文显示名。旁白可省略。角色名也用于分配个人语音偏好。 |
| ja | 可选日文原句。缺失时显示中文，双语模式不会重复相同句子。 |
| place | 地点或时间提示。 |
| bg | 指向 Art 目录下的图片，按作品的逻辑画布等比显示。 |
| layers | 自后向前的数组。每项含 path 和可选的 x、y、width、height。原点在左上方，允许负偏移。每行都是独立快照。 |
| variant | 在指定 flag 等于 value 时，用其 bg 或 layers 覆盖该帧对应字段。 |
| effect | 可用 fade、quake 或 flash。系统开启减弱动态效果时会简化演出。 |
| voice | 无扩展名的语音键。日语放在 Voice/ja/键.m4a，中文放在 Voice/zh/键.m4a。 |
| bgm | BGM/键.m4a 的循环键。用空字符串停止。连续两行沿用同一键不会从头重播。 |
| se | SE/键.m4a 的一次性音效。空字符串停止当前效果音，省略字段则不打断正在播放的音效。 |

仅使用自己有权使用的资源。用字母、数字、点、下划线、连字符命名音频键，长度不超过 160。图片支持 PNG、JPEG、WebP、HEIC。音频使用设备可解码的 M4A，例如 AAC-LC 或 Apple Lossless。打包器会检查路径、引用、大小和摘要；解码兼容性需另做试听与显示测试。它不会生成任何语音。

## 译文与配音增量包

译文团队按稳定行 ID 编辑，不改程序计数器。Examples/Polish/Locales/zh.json 是可运行样例。中文更新用 Locales/zh.json，日文更新用 Locales/ja.json。

```json
{
  "lines": {
    "p.2": {"name": "钟楼守卫", "text": "你打算先去哪里？"}
  },
  "titles": {"pier": "潮至之前"}
}
```

lines 与 titles 任选其一或同时提供。行内可以只改 name 或 text。不同更新会逐字段累计，后来的同字段值优先。不要提交空字符串。带上 --base 能在打包阶段发现错误行号、错误章节号和项目错配。导入后若更新不合法，播放器保留上一次可用版本。安装同 ID 的新整包前，先把要保留的修订合入源工程。

语音团队可以在独立目录下只放 Voice/zh/ 和录音文件。譬如给自己的剧本字段 voice 设值为 harbor_001，原声保留在 Voice/ja/harbor_001.m4a，录好的普通话放在 Voice/zh/harbor_001.m4a。使用 patch 命令将这个目录打成单独的更新包。没有对应语音键的录音不会自动绑定到剧情。

播放器的语言与字幕分开设置。选中中文配音时，缺录的句子回退到日语。角色音调跟随实际播放的语言，调节范围为上下 4 个半音，每次 0.1 个半音。调节语音不会同时改变配乐和音效。对比试听时，先确认发音清楚、四声准确，再听角色的语气和节奏。单独调整音高无法得到新的中文录音。

## 画布、横屏和主题

book.json 可用 "canvas" 指定原画宽高。默认宽 1280、高 720，每边不超过 8192，整幅不超过 16,777,216 像素。画面使用原始坐标等比显示，导出时重新合成源尺寸的 PNG。导出只绘制当前分支的背景和图层，不含台词和按钮。App 仅在用户主动存图时请求添加照片权限。

theme.style 可选 original、classic、default。使用 original 时从 theme.sprites 的键定位 UI 图集。title、dialogue、place、time、slots、slotsLoad、selBody、history 分别对应标题、文本框、地点、时段、存读档底图、选项和历史底图。主题素材缺失时使用内置绘制。backdrops 指向场景背景图，tracks 为音轨键，titleBgm 是标题音乐键。只有打包清单里引用的素材会随作品交付。

宽屏上的侧栏可显示直排对白，点击台词进入全屏回看，点击画面或右侧下页推进。点击隐藏，再点边栏可以恢复。长按隐藏后的边栏保存图片。手动存档按需增页，自动进度按作品隔离。下次启动时原画主题会先把上次进度保留到独立档位。

## 系统级图形选项

在 iOS 的“设置 → App → 作品名”选择渲染分辨率、MetalFX 空间超分、色彩处理模式、HDR 显示、帧率、预读、Metal HUD 和简易帧率计数器。切回应用时读取设置。系统 HUD 初次启用时可能需要重启应用。设备不支持 MetalFX 或目标不大于原图时走普通 Metal。色彩处理模式对应 Apple 的 perceptual、linear、hdr，SDR 源文件保留原本的动态范围。单独打开 HDR 显示后，支持 EDR 的屏幕按实时可用余量增强高光，最多为参考白的 1.6 倍。配置影响场景绘制，字幕、按钮与 PNG 导出都独立处理。

高帧率模式向屏幕请求不超过 120 帧。自适应模式在呈现新内容后切回按需更新，低电量和高温状态限制持续绘制。系统最终决定刷新率。模拟器仅验证渲染提交，真机的计数器用 Metal 实际呈现时间采样。

## 可选流程指令

普通故事直接使用 next 和 choices。需要状态判断的独立作品可以在 book.json 中加入 "useFlowFile": true，并在同级放一个 flow.json。整包生成时它会成为 story.json 的 flow 字段。起点 start 和 entries 的值都是从 0 开始的指令下标。additional 可指定独立的附加剧情入口。

下例配合 Examples/Clock 的三个原始章节，在分支后分别设置标志 1 的值并到达不同的结局。

```json
{
  "start": 0,
  "entries": {"pier": 0, "tower": 4, "boat": 7},
  "code": [
    {"line":"p.1"},
    {"line":"p.2"},
    {"choices":[{"label":"登塔","target":3},{"label":"乘船","target":6}]},
    {"set":1,"value":1},
    {"line":"t.1"},
    {"end":true},
    {"set":1,"value":2},
    {"line":"b.1"},
    {"end":true}
  ]
}
```

每个指令对象只含一个操作。line 引用稳定行 ID。set、add 配整数 value，缺省标志值为 0。target 是跳转下标，可以使用 tests 数组，例如 [{"flag":1,"op":"==","value":2}]。所有条件成立才跳转，不成立时继续下一条。op 支持 ==、!=、<、<=、>、>=。选项也可带 tests，务必保证至少一个选项可见。end 是结局。unavailable 为 true 时在本段结束页停止，不视为结局。未开放的章节可设 available 为 false，lines 使用空数组，不放入 entries。

播放器不执行字符串表达式。没有可显示内容的连续指令超过 32,768 步时终止解析。校验器检查引用和字段，无法证明任意自定义脚本的所有运行路径都可达。发布前还应逐条验证选择、回退、读档和结束。

## FFPACK01 容器

1. 写入 8 个 ASCII 字节 FFPACK01。
2. 写入 8 字节小端无符号整数，表示紧接着的 UTF-8 JSON 清单长度。
3. 清单包含 mode（full 或 patch）、project 与 files 数组。每个条目标注 path、size 和小写十六进制 sha256。
4. 依清单顺序连续写入各个文件的原始字节，不加分隔符。文件数据长度必须与清单一致。

单文件上限 512 MiB，story.json 上限 192 MiB，清单上限 32 MiB，单语言增量文件小于 64 MiB，每包最多 120,000 项。路径相对包根目录、使用正斜杠。禁止绝对路径、路径穿越、符号链接与大小写冲突。SHA-256 用于发现损坏，不能证明作者身份。请只导入来源可信的资源包。

