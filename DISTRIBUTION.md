# Windows 分发说明

## 推荐方式

当前客户端依赖 Qt Quick/Multimedia、FFmpeg 和 RAFT-Slot 模型。单独分发 VideoAnnotation.exe 不能满足视频播放、抽帧和模型推理。推荐先制作可解压运行的 x64 文件夹，在干净 Windows 虚拟机验证后再制作安装程序。

## 打包内容

- Release 输出和 Qt 运行依赖：Qt DLL、QML 模块、平台插件、Windows Media Foundation 媒体插件、Qt Multimedia FFmpeg 57 DLL，以及 MSVC x64 CRT DLL。打包脚本也会附上 Microsoft Visual C++ 2015–2022 x64 Redistributable 安装程序。
- FFmpeg 工具：与部署目录配套的 ffmpeg.exe、ffprobe.exe 及它们需要的 DLL。客户端用它们按用户设定的帧率抽帧并读取媒体时间信息。默认每秒 1 帧，参数范围为 0.001 到 60 帧/秒，输出不会重复填充超出源视频帧率的帧。
- 模型目录 model/raft_slot_end_to_end：pre.py、class_mapping.py、dataset.py、inference_dataset.py、losses.py、utils.py、model/、third_party/raft/、checkpoints/、weights/。随包模型目录约 92 MB。不要包含训练数据 data/、推理输出 results/、cache、IDE 设置或 Python 缓存。
- Python 3.10 和匹配的 PyTorch 推理环境。开发机现有环境约 5.15 GB，含 PyTorch 2.2.1 + CUDA 12.1；完整离线包会超过 5 GB。
- 用户说明和第三方许可证/NOTICE。商业分发前应核实 Qt、FFmpeg 构建选项（当前 FFmpeg 包含 GPL 编码器）、PyTorch、CUDA 以及第三方代码和权重各自的分发条款。

默认包目录示意：

```text
VideoAnnotation/
  VideoAnnotation.exe
  Qt5*.dll、Qt QML 模块和插件
  avcodec-57.dll 等 Qt Multimedia DLL
  bin/ffmpeg.exe、bin/ffprobe.exe 和配套 DLL
  model/raft_slot_end_to_end/（模型推理所需文件）
  runtime/inference-env.tar（Conda 可重定位环境）
  Start-VideoAnnotation.cmd（运行解包脚本）
  Start-VideoAnnotation.ps1（首次启动时展开并重定位 Python 环境）
  README-用户说明.txt
  DISTRIBUTION-NOTICE.txt
  LICENSES/
```

客户端优先从程序目录查找 model/raft_slot_end_to_end、解包后的 runtime/inference-env、bin/ffmpeg.exe 和 bin/ffprobe.exe。完整复制整个目录后可以放到其他盘符；随包运行时中的 FFmpeg 和 FFprobe 及其 DLL 会作为默认路径。

## 制作 Release 目录

从仓库根目录运行 scripts/package-windows.ps1。默认创建新的带时间戳目录 dist/VideoAnnotation-时间戳，不覆盖已有目录。脚本用与程序匹配的 Qt 5.15.2 MSVC 2019 x64 运行 windeployqt 并复制模型文件。

开发机的 Conda Python 环境不能仅凭目录复制就视作可搬移。安装 conda-pack 后先生成可重定位归档，例如 conda-pack -p "C:\path\to\inference-env" -o "E:\VideoAnnotation\dist\inference-env.tar"，再以 -RuntimeArchive 参数传给打包脚本。脚本会在临时目录展开并检查依赖，成品只放入可重定位归档。用户解压整个包后，首次启动 Start-VideoAnnotation.cmd 会在最终安装位置展开环境、运行 conda-unpack 并检查 Torch、torchvision、OpenCV 和 CUDA。当前完整包约 5.9 GB，首次解包后约占用 12 GB 磁盘空间。用户机器运行 CUDA 推理需要兼容的 NVIDIA 驱动。若计划提供 CPU 推理，需制作和测试独立的 CPU PyTorch 环境。

Qt 部署使用 windeployqt --release --compiler-runtime --qmldir。即使工具成功运行，也必须检查 platforms/qwindows.dll、mediaservice/wmfengine.dll、所用 QML imports 和 Qt Multimedia 插件是否在包中。打包脚本还会复制 Qt Multimedia 所需的 avcodec-57 DLL 和 FFmpeg 工具运行时 DLL，并放入 Qt 许可证目录和关于当前 FFmpeg GPL 构建的分发提示。对外分发前仍需为实际随包的 Qt、Conda/PyTorch/CUDA 和全部模型文件补齐完整适用许可、NOTICE 及必要源码/书面要约；简短提示文件不能代替这些义务。

## 发布前验证

1. 在未安装 Qt、Python、源码的 Windows x64 虚拟机中解压并启动。
2. 验证视频播放、每秒抽帧、FFprobe、Torch 导入、CUDA/CPU 推理和分割图例。
3. 再导入已处理视频，确认缓存结果可以恢复。
4. 把目录移到含空格和中文的路径后重测。
5. 为最终文件生成 SHA-256 清单，并附上用户说明和全部适用许可证。不要把开发机 AppData 下的用户缓存打入安装包。

未通过干净虚拟机验证前，该目录应视为测试包，不是正式发布版。
