# 杜比全景+解码器（PKJ110 / Mountify 版）

[![CI](https://github.com/Andrea-lyz/dolby-PKJ110-fix/actions/workflows/ci.yml/badge.svg)](https://github.com/Andrea-lyz/dolby-PKJ110-fix/actions/workflows/ci.yml)
[![Release](https://github.com/Andrea-lyz/dolby-PKJ110-fix/actions/workflows/release.yml/badge.svg)](https://github.com/Andrea-lyz/dolby-PKJ110-fix/actions/workflows/release.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

面向 **Find X8 UItra（PKJ110）· Android 17（ColorOS 17）· KernelSU + Mountify** 的杜比全景声模块修复、二进制补丁与构建源码。

当前版本：`1.5.4`（`versionCode 133`）。原模块作者：科比；修复与增强：Andrea-lyz。

> **免责声明与版权说明**：本仓库 Git 源码树包含原创的补丁代码、脚本、测试工具与文档，以及 `module/hrir/` 下的第三方头部模型数据（SADIE II：Apache 2.0；FABIAN：CC BY-NC-SA 4.0，仅限非商业使用，详见 [`module/hrir/NOTICE.txt`](module/hrir/NOTICE.txt)）；**不包含**签名私钥、OEM 系统库及 OPLUS 原厂空间音频数据（头部模型在手机上以原厂文件为底拼接）。科比原模块底包另附于 [upstream-base Release](https://github.com/Andrea-lyz/dolby-PKJ110-fix/releases/tag/upstream-base) 供本地复现构建使用，版权归原作者及杜比/OEM 厂商所有。

---

## 和官方杜比机相比

以一加 11（PHB110，原生杜比）为参照，在 PKJ110 上用耳机听全景声：

| 项目 | 官方杜比机（一加 11） | 本模块（PKJ110） |
|---|---|---|
| AC4 有对象（A-JOC） | 只解成双声道 | **解成 7.1.4** 交给手机空间音频按位置渲染，转头有效 |
| AC4 IMS（QQ音乐、Amazon Music） | 识别，可转头 | 默认原样送出杜比做好的双耳声；可改为交给空间音频（转头有效），另有 IMS 调音 |
| E-AC3 JOC（DD+ 全景声） | 没对比 | 对象按位置渲染成 7.1.4 进空间音频，转头有效（声道检查片实测：四个顶部声道各自单独出声） |
| 双声道 E-AC3 | 没对比 | 只有解码器一层虚拟环绕，不与空间音频叠加 |
| 游戏全景声（三角洲行动） | 杜比游戏音效（GameDAP）渲染成双声道 | 同一条官方链路（`ATMOS_GAME=3`） |
| 耳机空间音频头部模型 | 固定 | 可换 SADIE II KU100 / KEMAR、FABIAN |

- **结论**：除下面列出的没测项外，体验与官方持平；**AC4 全景声出 7.1.4 超过官方**，已到当前音频栈的上限（空间音频最多接 7.1.4，到不了 9.1.6）。
- AC4 的 7.1.4 由模块自带的渲染器生成：杜比解码核心不能改，只能在外层取出对象和位置元数据自己渲染，这是唯一可行的做法；E-AC3 JOC 用的是杜比解码器自己的渲染。
- 44.1 / 88.2 kHz 被转成 48 kHz 是系统的兼容策略（低于 96 kHz 的直通改走混音），不算本模块的缺口。
- 没测过：有线（USB-C）耳机；QQ音乐里 AC4 播放中换声道；流媒体视频应用（Netflix、Disney+ 等）是否下发全景声音轨。
- 作为 KernelSU 模块自行适配，实测覆盖的机型和耳机有限，但各项都能按自己的耳机和喜好调（头部模型、IMS 调音、游戏档位等，见 `module/config.conf` 和杜比 App「高级」页）。

---

## 主要修改与技术亮点

1. **AC-4 真 7.1.4（12 声道）全景声对象实时渲染**（`patch/hook_ac4.c`）
   - 杜比移动端 AC-4 解码核心自带的声道混音最高只到 5.1，但对象输出模式（`max=0x2fff, endp=0x2f00`）可完整解出全部 20 个动态对象 + LFE 与每帧 OAMD 三维坐标元数据。
   - **不修改杜比解码核心本身**：仅在包装层 `.text` 末尾空白（`0x2e25c0..0x2e4000`，占用 6,712 / 6,720 字节，零重定位、零 `.data`/`.bss`）嵌入纯整数 Q14 OAMD 解析器 + Dolby 房间盒恒功率 7.1.4 渲染器（支持床声道、三维坐标与高度、5/7 点恒功率声场扩散、样本级渐变与软限幅），输出 7.1.4（`0x2d63f`）给手机空间音频做头部追踪。
   - 播放中切换耳机/扬声器自动在 7.1.4 与双声道间热切换；支持 `debug.mio.dolby.ac4mc` 动态控制（开机由 `config.conf` 的 `AC4_MC` 控制）。
   - 没有对象的 AC-4（如 QQ音乐、Amazon Music 的 IMS 预渲染双耳立体声）：第一帧解完看 OAMD，只有前左右两个床时由 `config.conf` 的 `AC4_IMS`（默认 `0`）决定这首怎么交（从第一帧起定下，不中途切换，避免播放器炸音）——`0` 只交 2 声道，原样送出杜比做好的双耳声，不做二次虚拟化；`1` 交 12 声道、左右放在前左右，由手机空间音频渲染成两只前方虚拟音箱（转头有效）。
   - **AC-4 IMS 实时内置调音**（`config.conf` 的 `AC4_TUNE`，默认 `2`）：仅对没有对象的 AC-4（IMS）生效，不影响有对象的 7.1.4 A-JOC；在软限幅前对左右声道施加完全一致的 48 kHz 双级 Q28 整数 Biquad EQ（`0` 关 / `1` 清澈均衡 +6 dB / `2` 贴近杜比动态 EQ +7.5 dB / `3` 高响厚实 +9 dB），补偿 Atmos `-18 LUFS` 响度与绕过杜比 DAP 的低频/去闷差异，100% 保持原双耳 ILD/ITD 声像。`AC4_IMS` 与 `AC4_TUNE` 均可在杜比 App「高级」页实时切换（并同步持久化到 `config.conf`）。
2. **修复 AC-4 解码服务随机崩溃**（`build.py` / `AC4DEC_FIX`）
   - 修复 `libcodec2_soft_ac4dec_dolby.so` 误调 E-AC-3 同名符号 `initexecparams` / `displaybanner` 导致越界写坏内存的问题。
3. **配合系统空间音频与 AC-3 / E-AC-3 支持**（`patch/nuplayer.S`、`patch/hook_dms.c`、`patch/hook.c`、`module/player.sh`、`module/spat.sh`）
   - 耳机空间音频开启时，多声道 E-AC-3 以 12 声道输出给 Spatializer；空间音频正在处理时解码器自动停用自身虚拟环绕，避免双重环绕。
   - 蓝牙设备切换时同步通知杜比音效核心与解码器。
4. **Mountify 零新建目录与开机保护体系**（`module/`）
   - 早期分步校验 + 启动前切换 Mountify 规则，开机后无残留挂载；开机失败或系统更新自动停用。
   - 不新建 `/system_ext/lib64/dolbyaidl`、`/vendor/etc/dolby`、`/system_ext/priv-app/LunarisDolby` 等目录，避免上级目录链接数异常。
   - 崩溃自动存档（`crash.sh`、`codeclog.sh`）。
5. **杜比 App 修复与实时音频信息通知**（`app/src/`、`app/helper/audioinfo.c`）
   - 修复切场景与“按设备记忆音效”把未修改项覆盖为“关”、破坏场景出厂调音的问题。
   - 新增“通知显示音频信息”（蓝牙编码、解码器、声道、位深、采样率、空间音频/杜比状态及当前音效场景）：原生编号 / 解码器名单 / 活跃拆轨 / 在动文件几份证据由同一条合成路径产出，通知与 App 显示一致；只归因证据明确的解码器与独占系统播放器的应用，避免把资源列表顺序或已停用的解码器当成当前音源，也不显示别的应用暂停着的歌。
   - 子类型只在证据确凿时报：AC4 IMS 限 dac4 里 v2 + 带编号 + 立体声 + 预虚拟化（常配同编号 v1 立体声兜底），AC4 A-JOC 取 `b_ajoc` 且对象数全篇无矛盾才报数，E-AC3 JOC 由 dec3 扩展标记或原生编号 `0x0a000001` 认定；按 ISO-BMFF 结构走进 `stsd` 的 `ac-4`/`ec-3` 条目读配置，结构截断、版本混杂、条目歧义或加密（`enca`）一律回落通用 AC4/E-AC3，通用杜比解码器只按证据加细、具体子格式绝不降级。读不到文件头时（如 Amazon 的加密在线流、应用把歌复制到私有目录再播），改看解码器自己的证据：杜比解码核心每解一帧都会报告输入节目的类型（对象内容 / IMS / 普通声道），模块只改原厂外层的一条指令（`build.py` 的 `AC4_KIND_LOG`），让它在每个解码器的第一帧、以及中途换了类型时把这个值打进日志，后台小程序读到后回给 App；当前应用用的是唯一在解码的杜比 AC4 解码器时，就按它显示 AC4 IMS / AC4 A-JOC（没有文件头就没有对象数）/ AC4，扬声器和耳机都一样，文件头和它对不上时以解码器为准。只有旧的解码库不报类型时，才退回“第一帧没有对象”的推断，并在通知的解码器行注明「推断」。`AC4_IMS=1` 时声道行显示 `2 → 7.1.4 → 空间音频 → 2`。
   - 系统播放器正在读哪个文件按实际读取位置判断：有的音乐应用（如欢太音乐）会一直开着前几首歌的文件，不再因此读错文件头、把 AC4 A-JOC / E-AC3 JOC 写成通用 AC4 / E-AC3。FLAC 由系统解析后以 `audio/raw` 交给 `c2.android.raw.decoder`，显示为 FLAC 而不是 PCM。
   - 参考：[audio-hal-enums.h](https://android.googlesource.com/platform/system/media/+/refs/heads/main/audio/include/system/audio-hal-enums.h)、[ResourceManagerService.cpp](https://android.googlesource.com/platform/frameworks/av/+/refs/heads/main/services/mediaresourcemanager/ResourceManagerService.cpp)、[AC4Parser.cpp](https://android.googlesource.com/platform/frameworks/av/+/refs/heads/main/media/module/extractors/mp4/AC4Parser.cpp)、[Dolby AC-4 IMS](https://ott.dolby.com/OnDelKits/AC-4/Dolby_AC-4_Online_Delivery_Kit_1.5/Documentation/Specs/AC4_DASH/help_files/topics/ac4_dash_c_signal_IMS.html)、[DDP Atmos ISOBMFF](https://ott.dolby.com/OnDelKits/DDP/Dolby_Digital_Plus_Online_Delivery_Kit_v1.5/Documentation/Playback/SDM/help_files/topics/c_id_ddp_atmos_isobmff_2.html)。
   - **高级页新增「AC4 全景声（IMS）」实时设置卡片**（`Ac4SettingsRow.java`）：提供「IMS 交给空间音频」开关（默认关，切歌生效）与「IMS 调音」4 档分段切换（关闭 / `1 清澈` / `2 杜比` / `3 浓郁`，默认 `2`，播放中约 0.5 秒实时生效）；经 `audioinfo` 新增的固定命令 `ac4cfg`、`set_ac4ims <0|1>`、`set_ac4tune <0|1|2|3>`（仅认杜比 App UID）即时 `setprop` 并原子持久化到 `config.conf`。
   - 按应用切换音效改看正在播放的应用：切到后台继续放不再退回默认；停止播放后回到可设置的「默认音效」。
   - 修复主页音效轮播上下滑动时把音效改回“动态”；均衡器曲线改为长按控制点后拖动，避免滚动时误触。
6. **头部追踪 3D 可视化页**（`app/src/org/lunaris/dolby/headtrack/`、`app/src/org/lunaris/dolby/info/SpatialBridge.java`）
   - 系统空间音频头部追踪开着时，底栏自动出现第 4 页「追踪」（高级页可设为始终显示）：3D 人头 + 双层斐波那契球面点阵 + 按当前声道格式摆放的声道胶囊，转头时对应方向的点阵实时高亮。
   - Root 原生桥（由 `audioinfo` 按需拉起）注册系统 `HeadToSoundStage` 姿态回调，60Hz 直读真实姿态；「归中校准」同步调用系统 `recenterHeadTracker()`；支持「三轴双向主动校准」（左右摇头 / 上下点头 / 左右歪头 + Kabsch 最小二乘求解，按耳机保存）消除 TWS 耳机入耳倾角导致的歪斜串轴。
   - 「同步驱动耳机听感」：手动拖拽、自动演示或点击声道胶囊锁定方位时，通过 `setSpatializerGlobalTransform` 实时转动耳机里的真实声场；离开页面、退后台或进程退出时自动清零复原。
   - 用法、数据链路与实现细节见下方 [头部追踪 3D 可视化页](#头部追踪-3d-可视化页)。
7. **耳机空间音频换用 SADIE II / FABIAN 头部模型**（详见下方 [耳机空间音频头部模型](#耳机空间音频头部模型)）（`module/hrir.sh`、`tools/spatializer/sofa2room.py`、`HrirRow.java`）
   - 把手机自带空间音频房间模型里的直达声 HRIR（250 个方向）换成 [SADIE II](https://www.york.ac.uk/sadie-project/database.html)（University of York，Apache 2.0，doi:10.3390/app8112029）的 KU100（D1）、KEMAR（D2），或 TU Berlin 的 [FABIAN](https://doi.org/10.14279/depositonce-5718)（CC BY-NC-SA 4.0，仅限非商业使用）实测数据，早期反射与混响仍是原厂；默认 D2，转头时声像变化更平滑（相邻 5° 频谱跳变中位数由 3.17 dB 降到 1.32 dB）。
   - 仓库只含上述数据（出处与许可见 `module/hrir/NOTICE.txt`），手机上以原厂文件为底拼接并校验；通过 Mountify 路径规则生效，不改系统文件、不挂载。`config.conf` 的 `HRIR`（`0` 原厂 / `1` D1 / `2` D2 / `3` FABIAN）或杜比 App「高级」页切换，**换完断开再连上耳机生效**。
8. **游戏杜比全景声（三角洲行动等）**（详见下方 [游戏杜比全景声](#游戏杜比全景声)）（`module/atmosgame.sh`、`patch/hook_gdp.c`）
   - 三角洲行动等用 Wwise 杜比插件的游戏，要系统能建 5.1.2 播放器才开「杜比全景声」；PKJ110 上被 OPLUS 在 `libwilhelm.so` 里加的检查拦下（音效类型是 `audiox` 就拒绝）。
   - 默认走**官方做法**（`ATMOS_GAME=3`），和一加 11 等原生杜比机一致：游戏的 5.1.2 由杜比游戏音效 `DAP_game` 在 AudioFlinger 混音时渲染成双声道。模块补齐了游戏音效、它的 AIDL 外壳（补成 8 进 2 出）、一加 11 的 `libgameextimpl.so`，并改掉 AudioFlinger 里“音效类型是 dolby 才用游戏音效”的判断。真机对局实测：方位清楚、0 次欠载。
   - 也可选交给手机自带空间音频渲染（`1`，可转头）或只打开不渲染（`2`）。全部开机时以原厂文件为底改字节、校验后用 Mountify 规则替换，不改系统文件，不碰游戏进程。

完整技术演进与真机测试记录见 [CHANGELOG.md](CHANGELOG.md)。

---

## 头部追踪 3D 可视化页

杜比 App 底栏的第 4 页「追踪」，把手机自带空间音频的头部追踪实时画成 3D：人头 + 入耳式耳机居中，周围是双层斐波那契球面点阵，声道按当前播放格式摆成胶囊（没有播放时显示 7.1.4 参考布局）。转头时，正对着的方向点阵外凸、变色、发光，其余点退后。

### 使用

- **入口**：系统设置里打开空间音频和头部追踪后，底栏自动出现「追踪」；关掉头追时如果正停在这一页，会自动回到首页。想在没有耳机时预览，可在“高级”→“头部追踪可视化”打开「始终显示头部追踪页」。
- **需要**：Root（模块自带的 `audioinfo` 以 root 运行）；耳机支持头部追踪（系统里有 `android.sensor.head_tracker` 传感器）。没有头追传感器时自动进入手动模拟。
- **画面操作**：

| 操作 | 效果 |
|---|---|
| 单指拖动 | 未开模拟时转动观察视角；开了「手动拖拽模拟转头」时模拟转头。两种情况都是“朝向你的那一面跟着手指走”，任何视角一致 |
| 双击画面 | 视角复位；模拟中同时把头转回正前方 |
| 点声道胶囊 | 锁定该方位：画面中的头转向这个声道并停住，从头部中心引出射线；再点一次解除。LFE 没有方向，只高亮不锁定 |
| 右上角「归中」 | 画面归零，并调用系统 `recenterHeadTracker()`，耳机里的声场一起归正 |
| 左上角「轴向校准」 | 播放音频时可用；3 秒准备倒计时后依次完成「左右摇头 → 上下点头 → 左右歪头」双向动作，按耳机保存 Kabsch 校准矩阵，修正入耳佩戴倾角导致的点头歪斜（支持随时重测或恢复默认） |
| 右上角「切换视角」，或控制卡片里的三段切换 | 正面中置（相机在中置声道一侧，正对听者）/ 后上听音 / 顶视雷达 |

- **开关**：

| 开关 | 说明 |
|---|---|
| 手动拖拽模拟转头 | 用手指代替真实转头 |
| 自动环视摆头演示 | 自动左右环视、轻微抬头低头；和上一个开关互相独立，都开时拖动会临时接管，停手约 1.4 秒后演示从当前角度接着走 |
| 同步驱动耳机听感（Root） | 默认开。模拟、演示或锁定声道时，耳机里的真实声场跟着画面转（例如锁定 L，左声道转到正前方）；实时追踪下锁定也生效，真实转头叠加在上面 |
| 固定声场（头动点阵不动） | 默认是头固定、点阵随头转；打开后反过来，声场不动、头模转 |

### 数据链路

```
系统 Spatializer（audioserver）
   │  ISpatializerHeadToSoundStagePoseCallback：每帧 HeadToSoundStage 姿态（含系统自动回正）
   ▼
SpatialBridge（root，app_process + quiet.dex）
   │  一行一帧 "P rx ry rz"  ←→  App 指令：R 回正 / G rx ry rz 转动声场 / C 清零 / Q 退出
   ▼
audioinfo（抽象 socket，只认杜比 App 的 uid） ── spatial_bridge 命令 fork 出 SpatialBridge，连接直接交给它
   ▼
杜比 App：HeadTrackController → HeadTrackPageView / HeadTrack3DView
```

- **实时姿态**：优先走上面的原生桥，约 60Hz，和耳机里听到的声场同一份数据。桥不可用时依次退回：App 直接注册 `TYPE_HEAD_TRACKER` 传感器 → 通过 `audioinfo headpose` 轮询 `dumpsys sensorservice`。
- **状态**：`audioinfo spatial` 摘取 `dumpsys media.audio_policy` 的 Spatializer 段（级别、头追期望/实际模式、自动回正阈值、最近一次系统回正），用来决定底栏是否显示“追踪”，并让画面跟着系统自动回正；声道格式与编码和“音频信息”通知走同一条合成路径（`PlaybackReader`，每 2 秒一轮、单线程上轮完了才排下一轮，页面切走即作废旧结果）；AC4 用 `audioinfo ac4` 去掉只是备着、不在解码的解码器（按当前播放特征缓存，约 2 秒一轮内不重复问）。
- **耗电**：只有这一页可见且 App 在前台时才拉起原生桥、注册传感器和轮询；切走、退后台立即全部停掉。
- **声场复原**：`spatial_bridge` 是 `audioinfo` 里唯一会改动系统声场的命令。关开关、离开页面、退后台、连接断开、桥进程收到 SIGTERM 或退出时，都会把 `GlobalTransform` 清零并注销回调；桥重连后自动补回当前锁定/模拟的角度。
- **坐标系**：系统头追按 AOSP libheadtracking 约定（+X 前、+Y 左、+Z 上），画面世界系为 +X 右耳、+Y 头顶、-Z 正前；两者互转在 `QuatMath.fromHeadTrackerVec` / `toHeadTrackerVec`，由 `tests/java/HeadTrackTest.java` 覆盖（含“锁定后被锁声道正对鼻尖”“推给系统的变换往返一致”）。

### 实现位置

| 文件 | 作用 |
|---|---|
| `app/src/org/lunaris/dolby/headtrack/HeadTrackNav.java` | 被 smali 补丁调用的入口：页数（3/4）、页码↔路由、第 4 页内容、底栏第 4 个图标、读取 Compose 动态配色 |
| `app/src/org/lunaris/dolby/headtrack/HeadTrackController.java` | 全局单例：空间音频状态、底栏显隐、原生桥会话（带会话编号防竞争）、传感器/轮询兜底、耳机声场姿态保持与重发 |
| `app/src/org/lunaris/dolby/headtrack/HeadTrackPageView.java` | 页面布局、开关、状态胶囊与提示文字，决定何时驱动耳机声场 |
| `app/src/org/lunaris/dolby/headtrack/HeadTrack3DView.java` | Canvas 3D 渲染（`drawVertices` 头模 + 点阵 + 声道胶囊）、拖动/点击/锁定、自动演示 |
| `HeadMesh.java` / `ChannelLayout.java` / `QuatMath.java` / `SpatialStatus.java` | 头模网格、声道摆位与锁定角度、四元数数学、`dumpsys` 解析（都不依赖安卓类，可在电脑上单测） |
| `app/src/org/lunaris/dolby/info/SpatialBridge.java` | root 侧原生桥（打包进 `quiet.dex`） |
| `app/helper/audioinfo.c` | `spatial` / `headpose` / `spatial_bridge` 三条命令 |
| `build_app.py` 的 `SMALI` 表 | 改 `NavigationKt`（页数、路由、第 4 页、切页协程）与 `FloatingNavToolbarKt`（第 4 个图标、公开 `NavToolbarItemBridge`） |

---

## 耳机空间音频头部模型

手机自带的耳机空间音频（OPLUS Spatializer，`libOplusSpatializerAidl_DKY.so` + `liboplus_audiox.so`）把多声道渲染成双耳声时，直达声用的头部模型（HRIR）来自 `/odm/etc/spatializer/SPAT_AUDIOX_ROOMMODEL_{MUSIC,MOVIE}.bin`。1.4.0 起可以把它换成公开的实测人工头数据。

### 四档预置

| `HRIR` | App 按钮 | 数据 | 特点 | 水平面相邻 5° 频谱跳变（中位） | 许可 |
|---|---|---|---|---|---|
| `0` | 原厂 | 手机自带 | 高频偏暗（16 kHz 约 −6 dB），转头时音色一格一格地跳 | 3.17 dB | — |
| `1` | KU100 | SADIE II D1（Neumann KU100） | 录音棚人工头，无躯干；音色自然，前后分得清 | 1.83 dB | Apache 2.0 |
| `2`（默认） | KEMAR | SADIE II D2（KEMAR） | 成年人平均体型，带躯干，最通用；转头最平滑 | 1.32 dB | Apache 2.0 |
| `3` | FABIAN | TU Berlin FABIAN（头正对躯干） | 真人头型取模，带躯干；上下方向感更像真人，8 kHz 附近稍暗 | 1.95 dB | CC BY-NC-SA 4.0（仅限非商业） |

真机试听（PKJ110 · 蓝牙耳机）：静听时几档差别很小；差别主要在**转头**——相邻方向衔接越顺，声像越"钉"在原位。

### 使用

- 杜比 App →「高级」→「空间音频头部模型」点选即可，或改 `config.conf` 的 `HRIR`（`0`–`3`，升级模块时保留）。
- **换完要断开再连上耳机**：空间音频只在耳机连上、音效新建时读一次这个文件，只开关空间音频不一定会重读。
- 模块「操作」状态页会显示当前生效的头部模型；设置和实际不同时会提示。
- 重启手机后由 `service.sh` 按设置重新生效；停用或卸载模块即回到原厂。

### 原理

- **只换直达声 HRIR**：房间模型文件（429,420 字节，int16，无校验）里依次是早期反射 BRIR（16×2×1024）、左右耳直达声 HRIR（各 250 方向 × 256 点，`0x10010` 起共 256,008 字节）、左右附加延迟、球面快速查表（12,602 个格点 × 三角形 + 3 个权重）和三角剖分。只替换 HRIR 那一段，早期反射、混响、查表全部保持原厂。
- **250 个方向**由查表反推：规整经纬网，0° 圈 72 个（每 5°）、±15° 各 36、±30° 各 24、±45° 各 12、±60° 各 10、±75° 各 6、两极各 1；方位以左为正、仰角以上为正（已用左右耳时间差和频谱核对，并以"左右耳 HRIR 对调后 5.1 测试音整体左右对调"真机证实文件确实被使用）。
- **转换**（`tools/spatializer/sofa2room.py`）：每个方向取 SOFA 里同方向实测；没有正好同方向的，取最近 3 个测量点按角距离反比加权（FABIAN 最远差 1°）。可先卷积扩散场均衡滤波器，非 48 kHz 的重采样到 48 kHz；再整体平移让直达声起点对齐原厂、按 200 Hz–1 kHz 能量对齐原厂电平。SADIE II 直接用其已扩散场均衡的 48 kHz 256 点版本；FABIAN 先卷积库内 `FABIAN_CTF_measured_inverted_smoothed`。
- **不放原厂数据、不改系统文件**：仓库和模块只带第三方 HRIR 段（`module/hrir/*.hrir`）。`module/hrir.sh` 在手机上以原厂房间模型为底拼出完整文件，拼前核对原厂 SHA-256、拼后核对结果 SHA-256（与试听版逐字节一致），原厂文件变了（如系统更新）就不替换；再用 Mountify 路径规则（`nm rule add`）把两个路径指向拼好的文件，不挂载、规则只在内存里。
- App 经 `audioinfo` 的固定命令 `hrircfg`、`set_hrir <0|1|2|3>`（仅认杜比 App UID）调 `hrir.sh`，成功才写入 `config.conf`。

### 换成自己的 SOFA 头部模型

```bash
pip install numpy h5py scipy
# 原厂房间模型从手机取（exec-out 不转换换行，二进制安全）。先在 App 里切到「原厂」，
# 否则读到的是路径规则指向的预置文件；取完核对 SHA-256 应等于 hrir.sh 的 STOCK_SHA：
adb exec-out su -c 'cat /odm/etc/spatializer/SPAT_AUDIOX_ROOMMODEL_MUSIC.bin' > stock_room.bin
python3 tools/spatializer/sofa2room.py stock_room.bin 你的.sofa out.bin [扩散场均衡滤波器.sofa]
```

- 要求 SOFA 为 `SimpleFreeFieldHRIR`、球坐标（方位以左为正）；最好已做扩散场均衡，否则传入均衡滤波器。
- 试听：把 `out.bin` 放到 `/dev` 下（tmpfs，读过会更新访问时间，便于确认音效确实重读了），`chcon u:object_r:vendor_configs_file:s0`，再 `nm rule add` 两个路径指向它，断开重连耳机；`stat` 看访问时间即可确认被读取。
- 做成预置：取 `out.bin` 的 `0x10010` 起 256,008 字节存为 `module/hrir/<名>.hrir`，在 `hrir.sh` 里加一档（`OUT_SHA<n>` / `SRC<n>`），并同步 `audioinfo.c`、`AudioDump.parseHrirCfg`、`HrirRow.java` 与 `config.conf`。
- `tools/spatializer/hp_bin.py` 可读写同目录的 `HP_*.bin` 参数表（输入增益、早期反射 / 混响湿声、7.1.4 虚拟音箱方位等），目前未在模块里使用。

---

## 游戏杜比全景声

### 使用

1. 刷入模块后重启（默认 `ATMOS_GAME=3`，不用改）。
2. 进游戏设置把音效 / 音质里的「杜比全景声」打开（以三角洲行动为例）。
3. 戴耳机进对局即可；扬声器下同样生效。

> ⚠️ **不要把游戏排除在模块之外**：在 Mountify 里排除了游戏（隐藏 / 排除名单），或在 SukiSU / KernelSU 的 App Profile 里给游戏开了「卸载模块」，游戏就看不到本模块改好的系统库，杜比全景声照样打不开（开机自检仍会显示通过，因为自检以 root 身份运行）。想开全景声，就得让这个游戏能看到模块；反作弊方面的风险请自行权衡。


| `ATMOS_GAME` | 做法 | 谁来渲染 5.1.2 | 转头 | 改动 |
|---|---|---|---|---|
| `0` | 不改 | —（游戏里开不了全景声） | — | 无 |
| `1` | 交给空间音频 | 手机自带空间音频（OPLUS Spatializer） | 跟着转（需开耳机空间音频） | `libwilhelm.so` 12 字节 |
| `2` | 只打开 | 系统按固定方式混成双声道 | 不转 | `libwilhelm.so` 8 字节 |
| `3`（默认） | 官方做法 | 杜比游戏音效 `DAP_game` | 不转（原生杜比机也是如此） | 见下方原理 |

- 改 `config.conf` 后要**重启手机**：游戏进程从 zygote 分出，zygote 开机就加载了 `libwilhelm.so`。
- 模块「操作」状态页显示 `游戏杜比全景声：设置为…，已生效`；没生效时会附上开机日志里的原因（如系统更新后原厂库变了）。
- 枪战游戏一般更适合 `3`：声场固定在屏幕方向，转头不会让枪声方位跟着偏。

### 原理

游戏里的杜比插件（`libDolbyAtmosRenderer.so`）用 OpenSL ES 建一个 8 声道、48 kHz、float、5.1.2（`0xC003F`）的播放器，建得出来才开全景声。PKJ110 上有四道关：

| 关卡 | 原因 | 档位 3 的做法 |
|---|---|---|
| ① `libwilhelm.so` 的 `checkAtmosGameSupport` | `ro.oplus.audio.effect.type` 含 `audiox`（本机 `audiox_merge`）就拒绝；否则问 `libgameextimpl.so` | `0x21600` 一条 `cbnz` 改成 `b`：跳过 `audiox` 判断，照官方流程交给 `libgameextimpl.so` |
| ② 本机没有 `libgameextimpl.so` | ColorOS 只给原生杜比机带 | 挂上一加 11（PHB110）的原厂 `/system_ext/lib64/libgameextimpl.so`（接口偏移与本机一致）。它看系统里注册了 `DAP_game` 就说支持，并在混音时建游戏音效 |
| ③ 系统没有杜比游戏音效 | 只带了普通杜比音效 | 模块带上 `libswgamedap.so`（放成 `/vendor/lib64/soundfx/libswgdp.so`）和它要的 `libspatializerparamstorage.so`，在 `/odm/etc/audio_effects_config.xml` 登记 `gamedap`（uuid `3783c334-…`，type `12ea851f-…`）。PKJ110 的音效 HAL 是 AIDL，所以由杜比音效的 AIDL 外壳 `libswdapaidl.so` 改出一份 `libswgdpaidl.so`（三处同长字符串 + `patch/hook_gdp.c`） |
| ④ AudioFlinger 不让用游戏音效 | `PlaybackThread` 构造时读 `ro.oplus.audio.effect.type`，等于 `dolby` 才置位（对象 `+0x43fc`） | 不改属性（音频策略、音效中心也在读），把 `libaudioflinger.so` 读这一位的三处 `b.ne` 改成 `nop`（`0x14a464`、`0x14d0cc`、`0x151cbc`） |

**8 进 2 出外壳补丁**（`patch/hook_gdp.c`）：原外壳只会“进几个声道出几个声道”——配置杜比库时输出照抄输入，处理量取输入、输出两边可用量的较小值，5.1.2 进、双声道出时只处理四分之一，音轨卡住。补丁三处：

- `applyConfig`：输入、输出声道直接用 AIDL 给的布局（位定义与老接口一致），杜比库得到 `0xC003F → 0x3`。
- `EffectImpl::process`：输出可写量按「输入帧大小 / 输出帧大小」换算成输入样本数。
- `effectProcessImpl`：每次读 N 帧 × 8 声道、写 N 帧 × 2 声道，经栈上缓冲分块转写（只会写到已读过的输入上）；输入输出声道相同时和原来完全一样。

**生效方式**：游戏音效（③）随模块平时加载，没人用时不建；①②④由 `module/atmosgame.sh` 在 post-fs-data（zygote 和 audioserver 启动前）按档位处理——核对原厂 SHA-256，以手机上的原厂文件为底改字节，校验结果后用 Mountify 路径规则替换。任何一样对不上就整档不开，其他功能照常。规则只在内存里，改成 `0` 或停用模块重启即恢复。

### 自检

**开机自检（不用开游戏）**：开机确认稳定后，模块自动跑一次 `module/atmoscheck.sh`。它用模块自带的探针 `atmosprobe`（`app/helper/atmosprobe.c`），按游戏杜比插件同样的参数建一个 5.1.2 播放器，放 3 秒静音（不抢音频焦点），再看这段时间的系统日志，逐关判断。结论显示在模块「操作」页的「游戏杜比自检」一行，探针输出和相关日志附在下面「—— 游戏杜比自检」一节：

| 结论 | 卡在哪 | 常见原因 |
|---|---|---|
| 通过：游戏能开全景声，5.1.2 由杜比游戏音效渲染成双声道 | — | 系统这边全通。游戏仍开不了时，先查游戏是否在 Mountify 里被排除、或开了「卸载模块」（见下），再查是否冷启动、游戏版本 |
| 没通过：开机时没换上系统库 | 开机替换 | 系统更新后原厂库变了，附 `post-fs-data` 日志原因 |
| 没通过：游戏会被拒——系统里找不到杜比游戏音效（DAP_game） | ②③ | 音效配置被别的音频模块覆盖，或游戏音效库没加载 |
| 没通过：游戏会被拒——系统建不出 5.1.2 播放器 | ① | `libwilhelm` 检查没放行 |
| 没通过：5.1.2 音轨卡住 | 外壳 / 混音 | 3 秒应放约 300 个缓冲 |
| 没通过：AudioFlinger 没交给杜比游戏音效 | ④ | `libaudioflinger` 判断没改上 |
| 没通过：杜比游戏音效没按 5.1.2 进、双声道出建起来 | ③ 外壳 | 外壳补丁不对 |

想手动再跑一次：`su -c 'sh /data/adb/modules/dolby_PKJ110_fix/atmoscheck.sh'`。

**自检通过、游戏里仍打不开**：冷启动游戏进到大厅后运行 `su -c 'logcat -d | grep -iE "gameext|DA4MG|Atmos"'`。正常时游戏进程会依次打出 `loadExtlib: successed to dlopen lib: libgameextimpl.so`、`GameExtImpl: … Found effect "DAP_game"`、`Device can support 5.1.2 Atmos Game`；如果只有 `Do not support Atmos game content` 和 `Device does not support Atmos Game`、一条 `GameExtImpl` 都没有，说明游戏看不到模块——几乎都是在 Mountify 里排除了游戏，或给游戏开了「卸载模块」。

**手动排查**：

```bash
# 状态：atmosgame <设置> <现在>，两个数字相同即生效
adb shell su -c 'sh /data/adb/modules/dolby_PKJ110_fix/atmosgame.sh status'
# 进对局后应看到：找到 DAP_game、建出游戏音效、5.1.2 进双声道出
adb logcat -d | grep -E 'isSupportAtmosGame|Atmos Game|GAMEEXT|DlbDapBufferAdapter: configure|DlbGameDap2Process: process'
# 5.1.2 音轨（000C003F，用途 e=游戏）在混音线程上，Underruns 为 0
adb shell dumpsys media.audio_flinger | grep -E 'Output thread|000C003F'
```

想听声音：`tests/slprobe/slprobe.c` 按游戏同样的参数建 OpenSL ES 播放器，可在任一声道放提示音（NDK 编译后推到 `/data/local/tmp`，`slprobe [秒数] [声道 0-7]`）。

游戏只在有声音经过全景声通道时才往这条音轨送数据，安静时 AudioFlinger 会报 `playing mute data`，属正常。

---

## 目录结构

| 目录 / 文件 | 说明 |
|---|---|
| `patch/` | ARM64 独立 C/汇编补丁（`hook.c`、`hook_dms.c`、`hook_ac4.c`、`hook_gdp.c`、`nuplayer.S`）、链接脚本、ELF 补丁器（`patch_libs.py`）、AArch64 指令级解释器（`a64sim.py`）及单测（`run_hook_*.py`、`test_hook*.c`） |
| `module/` | KernelSU / Mountify 模块脚本、开机保护、空间音频监控、头部模型切换（`hrir.sh`、`hrir/` 第三方 HRIR 数据与 `NOTICE.txt`）、游戏杜比全景声与开机自检（`atmosgame.sh`、`atmoscheck.sh`）、日志存档与 `config.conf` |
| `app/` | 杜比 App 增量 Java 修复源码（`app/src`，含 `info/` 音频信息通知、AC4 IMS 实时设置与空间音频头部模型卡片、`headtrack/` 头部追踪可视化页、`fix/` 场景与应用音效修复）、编译用占位类（`app/stubs`）与原生辅助程序（`app/helper/audioinfo.c`、游戏杜比自检探针 `app/helper/atmosprobe.c`） |
| `tools/spatializer/` | 空间音频参数工具：SOFA 头部模型转房间模型（`sofa2room.py`）、`HP_*.bin` 参数读写（`hp_bin.py`） |
| `tests/` | 完整模拟刷机/开机测试（`simulate.sh`）、Java 单测（`run_java.py`，含头部追踪 `HeadTrackTest`）、`audioinfo` 单测（`test_audioinfo.py`）、真机解码探测工具（`probe/`、`ac4core/`）、OpenSL ES 5.1.2 探针（`slprobe/`） |
| `build.py` / `build_app.py` | 模块与 App 增量打包脚本 |
| `.github/workflows/` | GitHub Actions 持续集成（`ci.yml`）与自动发布（`release.yml`） |

---

## 本地构建与测试

### 1. 仅编译与测试开源部分（无需闭源二进制）

```bash
# 编译 ARM64 补丁代码（需 Android NDK 29，可设置 NDK_BIN 或 ANDROID_NDK_HOME）
bash patch/build_hook.sh

# 运行 C 宿主单测与 audioinfo 单测
gcc -O2 -o /tmp/test_hook patch/test_hook.c && /tmp/test_hook
gcc -O2 -o /tmp/test_hook_dms patch/test_hook_dms.c && /tmp/test_hook_dms
python3 tests/test_audioinfo.py app/helper/audioinfo.c

# 运行 Java 单测（需 JDK 21、Android SDK、kotlin-stdlib）
python3 tests/run_java.py
```

### 2. 生成完整可刷入的 KernelSU 模块包

需自行准备以下外部文件并放在对应位置（`build.py` 会严格校验 SHA-256）：

| 路径 | 说明 | SHA-256 |
|---|---|---|
| `Find X8 UItra官方c17103杜比全景+解码器_KSU_1.zip` | 科比原模块安装包（[Releases 下载](https://github.com/Andrea-lyz/dolby-PKJ110-fix/releases/download/upstream-base/op13_c17103_dolby_ksu_orig.zip)） | `6a3af66bb7e6a013d1feb50f9495186587e403e641ee98c4b7daa06c6b6eb86d` |
| `stock/liboplusmediaplayerservice.so` | PKJ110 原系统 `/system_ext/lib64` 库（仅校验，不进包） | `a5ecaec1d3215f08ed62989806ba81c3562b504f6b359fb8d82ee31a0f67ac1c` |
| `stock/libmediaplayerservice.so` | PKJ110 原系统 `/system/lib64` 库（仅校验，不进包） | `d451f3702175cbc4ca218b00e54042cedbacaf7860437900fbc2ca7659d3bcc0` |
| `stock/gamedap/libswgamedap.so` | 杜比游戏音效核心，取自 [hardware_dolby_OP13](https://github.com/Andrea-lyz/hardware_dolby_OP13) `proprietary/vendor/lib64/soundfx/` | `fc13739ce7a61e811d64e7f3c600456605e42e3cebfab64d5a4ab8679cb34302` |
| `stock/gamedap/libspatializerparamstorage.so` | 同上 `proprietary/vendor/lib64/` | `6b839d1793930fed6da6a36c163be1f0e1b24322105af7ae73526c508c4d9b88` |
| `stock/gamedap/libgameextimpl.so` | 一加 11（PHB110）原系统 `/system_ext/lib64` 库 | `31a368f979d6b36df3241ada2acb27f74bf3a8926910250a948eb34db175754c` |

```bash
# 下载科比原模块底包到仓库根目录
curl -fL -o "Find X8 UItra官方c17103杜比全景+解码器_KSU_1.zip" \
  https://github.com/Andrea-lyz/dolby-PKJ110-fix/releases/download/upstream-base/op13_c17103_dolby_ksu_orig.zip

python3 build_app.py          # 生成 app/out/（首次会生成本地签名或使用 KEYSTORE_PATH）
python3 build.py              # 生成 dist/dolby_PKJ110_fix-1.5.4.zip
python3 patch/run_hook_ac4.py # AC-4 补丁逐条指令仿真（1555 项，100% 指令覆盖）
bash tests/simulate.sh        # 全套模拟刷机与开机保护测试（190 项）
```

---

## 使用 GitHub Actions 自动发布 Release

推送 `v*` 标签（如 `git tag v1.5.4 && git push origin v1.5.4`）或在 Actions 页面手动触发 **Release** 即可自动创建 GitHub Release 并附带 `CHANGELOG.md` 对应章节和 `SHA256SUMS.txt`：

- **默认模式（不配 Secrets）**：自动验证全部开源补丁与单测，并发布 `dolby-PKJ110-fix-patches-<tag>.tar.gz`；完整模块包可手动附到 Release 页面。
- **全自动打包模式（可选 Secrets）**：在仓库 `Settings → Secrets and variables → Actions` 配置私有底包访问凭证与签名后，Actions 会在构建环境里自动拉取、校验、跑完 1,555 + 190 项测试并发布完整 `dolby_PKJ110_fix-<version>.zip`：
  - **推荐（私有资产仓库）**：
    - `ASSETS_TOKEN`：仅对私有资产仓（默认 `<owner>/<repo>-assets`、标签 `base-v1`）有 `Contents: Read-only` 权限的 Fine-grained PAT。该 Release 需含 `orig_dolby_ksu.zip`、`liboplusmediaplayerservice.so`、`libmediaplayerservice.so`，以及游戏杜比的 `libswgamedap.so`、`libspatializerparamstorage.so`、`libgameextimpl.so`（同名平铺上传）
    - `APK_KEYSTORE_B64`：`base64` 编码的 PKCS12 签名密钥库（可选配 `APK_KEYSTORE_PASS` / `APK_KEY_ALIAS`）
    - `ASSETS_REPO` / `ASSETS_TAG`（可选）：覆盖默认私有资产仓库名和 Release 标签
  - **备选（外部直链）**：也可改为提供 `ORIG_ZIP_URL`、`STOCK_PLAYER_URL`、`STOCK_NUPLAYER_URL`（及可选 `ASSETS_AUTH_HEADER` / `PATCHED_APK_URL`）；此方式目前不下载游戏杜比的三个文件，需自行在 `release.yml` 补上，否则 `build.py` 会因缺文件失败

---

## 移植适配其他机型与系统版本

本工程把所有依赖特定机型/ROM 的校验值和偏移量集中在少数几个位置。你可以直接用下面的 **AI 自动适配提示词** 让 AI 只读检测你的手机并生成对应机型与元模块的版本，也可以按后面的三档手工清单自行移植。

### 快速方式：交给 AI 只读手机自动适配（推荐）

**准备条件**：
1. 电脑已克隆本仓库，并准备好底包 `Find X8 UItra官方c17103杜比全景+解码器_KSU_1.zip`（或你要移植的同系列杜比底包）、`adb`、Python 3、JDK 21 与 Android NDK 29。
2. 手机已开启 USB 调试连上电脑，且已获取 Root 权限（KernelSU / APatch / Magisk）。
3. 用任意支持终端工具的 AI 编程助手打开本仓库目录，**完整复制下方提示词发给 AI**（全程先只读采集，未经你确认不会修改手机或刷入任何文件）：

```text
请帮我把当前仓库的「杜比全景+解码器」模块移植适配到我现在通过 ADB 连接的这台手机。

【硬性安全规则】
1. 采集与分析阶段对手机严格【只读】：只允许执行 `adb shell` 只读查询与 `adb pull` 拉取系统文件到电脑本地工作区，严禁写入/修改手机任何分区、严禁修改系统属性、严禁刷入模块或重启手机。
2. 严禁修改杜比 AC-4 解码核心本身的代码段或 `.rodata`（核心有自校验，改动会导致静音或崩溃），所有补丁只允许落在包装层或独立代码段空白区。
3. 必须完整保留 `early.sh` / `gate.sh` / `service.sh` 的开机计数、版本指纹锁定与失败自动停用保护，防止变砖或卡开机。
4. 在改动仓库代码前，必须先给我一份清晰的适配诊断报告并让我确认方案（尤其是元模块适配方式与底包选择）。

【第 1 步：只读采集手机环境（通过 adb shell su）】
请依次只读检查以下信息并汇总：
1. 设备与系统：`ro.product.model`、`ro.product.device`、`ro.build.version.sdk`、`ro.build.version.release`、`ro.build.fingerprint`、`ro.boot.slot_suffix`。
2. Root 与当前元模块（支持按我当前元模块自动适配）：
   - 检测 Root 方案（KernelSU / APatch / Magisk），检查 `/data/adb/ksud initrc --help` 与 `/data/adb/ksu/bin/busybox` 是否可用。
   - 读取 `/data/adb/metamodule` 指向路径及其 `module.prop`（以及 `/data/adb/modules/` 下的挂载类元模块，如 Mountify、meta-overlayfs、magic_mount / meta-magic_mount、meta-hybrid、Mountify 等），识别我当前正在使用的元模块与版本。
3. 原厂 VINTF 清单与音效配置（计算 SHA-256 并检查路径是否存在、是否已含杜比声明）：
   - `/system_ext/etc/vintf/manifest.xml`
   - `/vendor/etc/vintf/manifest/android.hardware.drm-service.clearkey.xml`（若不存在，排查 `/vendor/etc/vintf/manifest/` 下实际清单文件）
   - `/odm/etc/audio_effects_config.xml` 及 `/vendor/etc/audio/**/audio_effects_config*.xml`
   - `/odm/etc/dolby/dax-default.xml`、`/vendor/etc/dolby/`、OPLUS 音效中心包名是否存在。
4. 文件冲突排查：对比本模块 `files.tsv`（或 `build.py` 产出的目标路径），检查手机 `/system_ext/lib64/`、`/vendor/lib64/`、`/system_ext/priv-app/` 是否已存在同名文件。
5. 系统播放器库（可选补丁）：检查 `/system_ext/lib64/liboplusmediaplayerservice.so` 与 `/system/lib64/libmediaplayerservice.so` 是否存在并拉取到本仓库 `stock/` 目录，计算 SHA-256。
6. 游戏杜比全景声：`ro.oplus.audio.effect.type` 的值；`/system/lib64/libwilhelm.so`、`/system/lib64/libaudioflinger.so` 的 SHA-256（拉取到电脑 `stock/`）；`/system_ext/lib64/libgameextimpl.so` 是否已存在；`dumpsys media.audio_flinger` 里有没有 `DAP_game`。
7. 空间音频与音频服务格式：只读抓取 `dumpsys media.audio_flinger`、`dumpsys media.audio_policy`（Spatializer 段）、`dumpsys sensorservice`（head_tracker 段）、`dumpsys bluetooth_manager`（`mCodecConfig` 行），并检查当前系统空间音频日志 tag（是否仍为 `OplusSpatEffect_AIDL`）。

【第 2 步：输出适配诊断报告并让我确认】
基于只读结果，向我汇报：
1. 属于 README 中的哪一档移植（OTA 小更新 / 同系新机型 / 不同版本杜比库），列出全部差异与潜在冲突。
2. **元模块适配选项**（按我手机当前检测到的元模块给出推荐方案并让我确认）：
   - 若当前是 **Mountify**：沿用 `Mountify` 校验、`gate.sh` 的 `nm rule add` 换接与零新建目录防检测布局，按需更新 `NM_DIR` / `NM_MIN`。
   - 若当前是 **meta-overlayfs / magic_mount / meta-hybrid / Magisk 等其他元模块**（或我想切换到其他元模块）：说明如何移除/替换 `common.sh` 中的 `Mountify_problem`、`customize.sh` 中的 `nm rule list` 校验，以及 `gate.sh` 中如何跳过 `nm rule add` 换接（保留 `early.sh` 只读 bind mount 或按目标元模块机制安全挂载），同时保留 `files.tsv` 到位检查与防变砖回退。
   - 若不是 KernelSU（无 `initrc`）：说明 `initrc/dolby.rc` 服务启动方式的替代方案或限制。
3. VINTF / `audio_effects_config.xml` 合并方案、系统播放器补丁（定位新偏移或暂安全跳过）、`spat.sh` / `audioinfo` 格式适配项。
4. 游戏杜比全景声：按 README「移植」各场景里的游戏杜比清单判断能用哪一档、需要重定位哪些偏移；不确定时先让 `ATMOS_GAME` 默认 `0`。

【第 3 步：等我确认后，在本地新建分支完成适配与全量离线测试】
1. 新建适配分支（如 `port/<model>-sdk<sdk>`），按确认的方案修改 `build.py`、`module/`、`patch/`、`app/` 及对应测试，确保 `module/` 下全部文件为 LF 换行。
2. 若需重定位 `libwilhelm.so` / `libaudioflinger.so`（`module/atmosgame.sh`）或 `liboplusmediaplayerservice.so` / `libmediaplayerservice.so`，用 NDK `llvm-objdump` 反汇编精确定位并同步更新 `build.py` 与 `patch/nuplayer.ld`；不确定时先安全跳过，绝不盲猜偏移。
3. 在电脑上跑通全部离线构建与回归测试并汇报结果：
   - `bash patch/build_hook.sh`（确认 0 重定位、无 `.data`/`.bss`/`.got`、`hook_ac4.bin <= 6720` 字节）
   - `python3 build_app.py` 与 `python3 build.py`
   - `python3 patch/run_hook_ac4.py` 与 `python3 patch/run_hook_dms.py`（0 失败且 100% 指令覆盖）
   - `python3 tests/test_audioinfo.py app/helper/audioinfo.c` 与 `python3 tests/run_java.py`
   - `bash tests/simulate.sh`（同步更新测试中的机型、校验值与元模块断言）

【第 4 步：交付】
测试全绿后告诉我生成好的 `dist/*.zip` 路径、SHA-256、具体改动清单以及刷入后的真机验收步骤；未经我明确同意不要执行刷入或重启。
```

### 场景一：同一机型系统 OTA 小更新（PKJ110 / ColorOS 17）

若仅升级了系统小版本（指纹变化，杜比库本身不变）：

1. **检查 3 个原厂配置文件是否变动**：
   - `/system_ext/etc/vintf/manifest.xml`
   - `/vendor/etc/vintf/manifest/android.hardware.drm-service.clearkey.xml`
   - `/odm/etc/audio_effects_config.xml`
   - 若 SHA-256 变化，需基于新系统原文件重新合入杜比声明，并更新 `build.py` 的 `STOCK` 校验表。
2. **检查两个系统播放器库是否变动**：
   - 从新系统提取 `/system_ext/lib64/liboplusmediaplayerservice.so` 与 `/system/lib64/libmediaplayerservice.so` 放入 `stock/`。
   - 若 SHA-256 变化，用 `llvm-objdump` 重新定位 `build.py` 中的 `PLAYER_FIX`（2 处 `cbz` 跳转）以及 `NUPLAYER_AT`（同步 `patch/nuplayer.ld`）和 `NUPLAYER_CALL`（`ldrb w8, [x27, #0x241]`），更新 `PLAYER_SHA` / `NUPLAYER_SHA`。
   - 注：若暂未适配这两个库，模块安装与开机时会自动跳过系统播放器补丁，不影响杜比音效与 AC-4 7.1.4 解码。
3. **检查空间音频房间模型是否变动**：
   - 对比 `/odm/etc/spatializer/SPAT_AUDIOX_ROOMMODEL_MUSIC.bin` 的 SHA-256 与 `module/hrir.sh` 的 `STOCK_SHA`。
   - 变了时头部模型会自动保持原厂（不报错）；要继续用预置，先确认文件大小仍为 429,420 字节、`0x10008` 处头部仍为 `(250, 1, 256, 1)`，再用 `sofa2room.py` 以新原厂文件重新生成，更新 `STOCK_SHA` 与各档 `OUT_SHA<n>`（`.hrir` 数据本身不用变）。
4. **检查游戏杜比全景声用到的两个系统库是否变动**（`module/atmosgame.sh`）：
   - 对比 `/system/lib64/libwilhelm.so` 与 `STOCK_SHA`、`/system/lib64/libaudioflinger.so` 与 `AF_STOCK`。变了时开机日志记 `ATMOS_GAME 3 fail …和适配的版本不同`，游戏全景声不开，其他功能照常。
   - 要继续用：`libwilhelm.so` 里按字符串 `audiox` / `dirac` 和 `libgameextimpl.so` 找到初始化函数里 `strstr` 之后的 `cbnz`（当前 `0x21600`），改成直接 `b` 到 `dlopen` 那一段；档位 1/2 还要找 `checkAtmosGameSupport` 开头（`0x1e468`）与 `mov w8,#0x8000`（`0x1f0bc`）。`libaudioflinger.so` 里找 `PlaybackThread` 构造中 `property_get` 后与 `"dolby"`（`0x626c6f64` + `y`）比较、`strb` 到某偏移的那段，记下偏移，再找所有 `ldrb` 这个偏移后 `cmp #1; b.ne` 且紧跟 `setParameter(GAMEEXT…)`（`mov w3, #0x4401`）的三处。
   - 更新 `atmosgame.sh` 的原厂 / 结果校验值和十进制偏移（代码段文件偏移等于地址），并在真机上按 [自检](#自检) 核对。
5. **重编并重刷**：运行 `python3 build.py` 与 `bash tests/simulate.sh` 验证通过后重刷即可（`early.sh` 依赖 `customize.sh` 写入的 `WANT_FINGERPRINT`）。

### 场景二：移植到其他一加 / ColorOS 机型（复用同一套杜比库）

在场景一基础上，还需核对以下位置：

1. **机型与安卓版本白名单**：
   - `module/customize.sh`：修改 `ro.product.model`（当前 `PKJ110`）与 `ro.build.version.sdk`（当前 `37`）；`module/early/early.sh` 会自动读取安装时写入的 `build.conf`，无需硬编码。
   - `module/common.sh`：如目标系统使用不同的元模块或 `Mountify` 版本，按需调整 `NM_DIR` / `NM_MIN` 与 `BASE_DESC`。
2. **目录冲突与配置路径**：
   - 核对目标机型 `/system_ext/lib64/` 下是否存在与本模块同名的杜比/Codec2 库（`customize.sh` 检测到同名文件会拒绝安装）。
   - 核对 `/odm/etc/dolby/dax-default.xml` 是否存在，否则需调整 `build.py` 中 `TEXT_FIX` 的配置路径。
3. **空间音频与音频状态日志格式**：
   - `module/spat.sh` 通过监听 `vendor.audio-hal-aidl` 的 `OplusSpatEffect_AIDL` 日志维护 `debug.mio.dolby.spat`（`0/1/2/3`）；若目标系统的 Spatializer 服务或日志格式不同，需同步调整 `spat.sh` 的匹配规则。
   - `app/helper/audioinfo.c` 与 `app/src/org/lunaris/dolby/info/` 解析 `dumpsys media.audio_flinger` / 蓝牙状态，不同 Android 大版本下如格式变动可跑 `python3 tests/test_audioinfo.py` 与 `python3 tests/run_java.py` 回归测试。
4. **游戏杜比全景声**：
   - `ro.oplus.audio.effect.type` 已是 `dolby`（原生杜比机）：系统本来就走官方链路，通常无需本功能，建议默认 `ATMOS_GAME=0`。
   - 已有 `/system_ext/lib64/libgameextimpl.so`：档位 3 会拒绝覆盖（开机日志 `系统已有 libgameextimpl.so`）；先确认它的接口和一加 11 一致（工厂 `+0x38` getDescriptor、`+0x60` createEffect，效果 `+0x50` command），再决定是否改用系统自带的。
   - 音效 HAL 若是 HIDL（不是 AIDL），`libswgamedap.so` 可直接登记，无需 `libswgdpaidl.so` 外壳。
   - 目标机 `/vendor/lib64/libspatializerparamstorage.so` 若已存在，要核对是否与游戏音效要求的版本兼容，不能直接覆盖。
5. **头部追踪可视化页**：
   - `audioinfo` 的 `spatial` / `headpose` 依赖 `dumpsys media.audio_policy` 的 Spatializer 段与 `dumpsys sensorservice` 的头追传感器格式；`SpatialStatus.parse` 同理，格式变动时一并调整并回归上面两套测试。
   - `SpatialBridge` 通过反射调用 `IAudioService` 的隐藏接口 `registerHeadToSoundstagePoseCallback`、`setSpatializerGlobalTransform`、`recenterHeadTracker`（Android 13 起提供）；找不到时页面自动退回传感器/轮询，只是不能驱动耳机声场。
   - 杜比 App 版本不同时，`build_app.py` 里改 `NavigationKt` / `FloatingNavToolbarKt` 的 smali 补丁（按方法名和指令片段匹配）需要重新核对，每处必须恰好匹配一次，否则构建直接报错退出。

### 场景三：将 AC-4 7.1.4 / 音效补丁移植到其他版本的杜比闭源库

如果目标机型/ROM 使用**不同版本**的 `libcodec2_soft_ac4dec_dolby.so`、`libswdapaidl.so` 或 `libdmshal_dolby.so`，请按以下清单重新定位：

1. **先验证核心是否支持对象输出**：
   - 使用 `tests/ac4core/` 直接在目标机 `/data/local/tmp` 调用目标 `libcodec2_soft_ac4dec_dolby.so`，测试 `max=0x2fff, endp=0x2f00, q8=0` 是否能正常解出多路对象与每帧 OAMD（2360 字节左右）。
   - **关键约束**：杜比 AC-4 解码核心受自校验/签名保护，**切勿修改核心代码段或 `.rodata`**，所有补丁必须只落在非核心包装层（`ac4dec_wrapper_*`、`Ac4DecClient`、`C2SoftAc4Dec`）及 `.text` 末尾空闲区。
2. **重定位 `libcodec2_soft_ac4dec_dolby.so`（`patch/hook_ac4.*` & `build.py`）**：
   - 确认 `.text` 末尾有足够空闲字节（当前 `hook_ac4.bin` 占 6,712 字节），同步修改 `patch/hook_ac4.ld` 起始地址与 `build.py` 的 `AC4_HOOK_AT`。
   - 更新 `patch/hook_ac4.ld` 中的 10 个外部符号地址（`sys_prop_get`、`log_print`、`orig_query_mem`、`orig_decode`、`orig_get_oamd`、`orig_processac4output`、`client_open`、`client_close`、`memcpy`、`memset`）。
   - 更新 `build.py` 的 `AC4_MC`（8 处入口表跳转）、`AC4_ROOM`（64 KB 输出缓冲余量放大到 53,521 字节）、`AC4_CLIENT_FIX`（声道指针表扩容到 128 字节及 `processac4output` 栈帧偏移）、`AC4_KIND_LOG`（`ac4dec_wrapper_decode` 里记录输入节目类型的那条 `mov w21, #1`）以及 `AC4DEC_FIX`（如目标库也存在与 E-AC-3 同名符号冲突）。
   - 核对 `patch/hook_ac4.c` 顶部的结构体偏移宏（`C2_EXT`、`C2_CLIENT`、`C2_EXEC`、`EXEC_WRAP`、`BASE_FRAMER`、`BASE_ENDP`、`BASE_CH`、`EXT_CH`、`EXT_OUT_CH`、`EXT_OUTCFG`、`EXT_STATE`、`CL_CHANGED`/`CL_SKIP`/`CL_FADE`）。
3. **重定位 `libswdapaidl.so` / `libdmshal_dolby.so`**：
   - 同步更新 `patch/hook.ld`、`patch/hook_dms.ld` 与 `patch/patch_libs.py` 中的代码段空白位置、虚表槽位和原函数地址。
   - 游戏音效外壳同样由 `libswdapaidl.so` 改出：更新 `build.py` 的 `GDP_STR`（三处字符串位置）、`GDP_AT`（同步 `patch/hook_gdp.ld`）、`GDP_CALLS`（`effectProcessImpl` 开头、`applyConfig` 里 `mov w9,#4`、`EffectImpl::process` 里 `lsr x8,x0,#2`）及 `hook_gdp.c` 顶部的结构体偏移（`EFF_CTX`、`CTX_IN_FS`、`CTX_OUT_FS`、`CTX_HANDLE`、`CTX_IN_CH`）和 `hook_cfg` 里 `Parameter::Common` / 栈上配置的偏移。
4. **移植后必跑验证**：
   - `bash patch/build_hook.sh`：确认每个 `.elf` 满足 `R_AARCH64 == 0`、无 `.data`/`.bss`/`.got`、体积未越界。
   - `python3 patch/run_hook_ac4.py`：在电脑上逐条仿真执行新库的补丁机器码，确保 `失败 0` 且 `没跑到的 []`。
   - `bash tests/simulate.sh`：验证完整打包、校验表与开机保护逻辑。
   - 真机播放全景声 AC-4 后，检查 `dumpsys media.audio_flinger` 中 `SPATIALIZER` 线程对 A-JOC 的声道掩码为 `0002D63F`（7.1.4 12 声道、不受 `ac4tune` 影响）且 `Underruns = 0`，确认 IMS 可在杜比 App「高级」页实时切换 `AC4_IMS` 与 `AC4_TUNE`（并持久化到 `config.conf`），并在模块“操作”日志中确认服务稳定；游戏杜比按 [自检](#自检) 确认 `configure(… inChannelMask = 0xC003F, outChannelMask = 0x3)` 且处理次数随时间实时增长。

---

## 致谢

- 科比：原「Find X8 UItra官方c17103杜比全景+解码器」KSU 模块
- [hardware_dolby_OP13](https://github.com/Andrea-lyz/hardware_dolby_OP13) / LunarisDolby 上游参考
- [SADIE II Database](https://www.york.ac.uk/sadie-project/database.html)（University of York，Apache 2.0）：KU100、KEMAR 头部模型。C. Armstrong, L. Thresh, D. Murphy, G. Kearney, "A Perceptual Evaluation of Individual and Non-Individual HRTFs: A Case Study of the SADIE II Database", *Applied Sciences* 8(11), 2029, 2018. [doi:10.3390/app8112029](https://doi.org/10.3390/app8112029)
- [The FABIAN head-related transfer function data base](https://doi.org/10.14279/depositonce-5718)（TU Berlin，CC BY-NC-SA 4.0）：FABIAN 头部模型。F. Brinkmann, A. Lindau, S. Weinzierl 等，2017。本仓库 `module/hrir/fabian.hrir` 为其改编，同样以 CC BY-NC-SA 4.0 提供，仅限非商业使用
- [SOFA（AES69）](https://www.sofaconventions.org/) 空间声学数据格式

