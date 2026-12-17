# Windows 分发说明

## 推荐方式

当前客户端依赖 Qt Quick/Multimedia、FFmpeg 和新华 XH55 模型。单独分发 VideoAnnotation.exe 不能满足视频播放、抽帧和模型推理。推荐先制作可解压运行的 x64 文件夹，在干净 Windows 虚拟机验证后再制作安装程序。

## 打包内容

- Release 输出和 Qt 运行依赖：Qt DLL、QML 模块、平台插件、Windows Media Foundation 媒体插件、Qt Multimedia FFmpeg 57 DLL，以及 MSVC x64 CRT DLL。打包脚本也会附上 Microsoft Visual C++ 2015–2022 x64 Redistributable 安装程序。
- FFmpeg 工具：与部署目录配套的 ffmpeg.exe、ffprobe.exe 及它们需要的 DLL。客户端用它们按用户设定的帧率抽帧并读取媒体时间信息。默认每秒 1 帧，参数范围为 0.001 到 60 帧/秒，输出不会重复填充超出源视频帧率的帧。
- 模型目录 `model/ours_xh55_inference` 约 272 MB，包含 `pre.py`、`requirements.txt`、`inference/`、`model/`、`raft_backend/` 和 `weights/`。权重目录包括分割、动作、阶段、RAFT 光流权重及与动作权重匹配的阈值 JSON。打包脚本按清单复制推理文件。
- Python 3.10 和匹配的 PyTorch 推理环境。开发机现有环境约 5.15 GB，含 PyTorch 2.2.1 + CUDA 12.1；完整离线包会超过 5 GB。
- 正式发布必须使用组织持有的、受目标 Windows 信任的 Authenticode 代码签名证书。对解压推理环境中可安全签名的 DLL、Pyd、EXE 和 PowerShell 启动脚本签名，再重新封装归档；Conda 元数据标记为重定位可变的文件需保持原样。其余 EXE（包括 conda-unpack.exe）要签名。应用目录中的 Qt、FFmpeg、Python 和主程序原生二进制及启动脚本也需签名。仅签 Setup 安装器不能消除解压后加载未签名 PyTorch DLL 时的策略拦截。
- 用户说明和第三方许可证/NOTICE。商业分发前应核实 Qt、FFmpeg 构建选项（当前 FFmpeg 包含 GPL 编码器）、PyTorch、CUDA 以及第三方代码和权重各自的分发条款。

默认包目录示意：

```text
VideoAnnotation/
  VideoAnnotation.exe
  Qt5*.dll、Qt QML 模块和插件
  avcodec-57.dll 等 Qt Multimedia DLL
  bin/ffmpeg.exe、bin/ffprobe.exe 和配套 DLL
  model/ours_xh55_inference/（新华 XH55 推理文件）
  runtime/inference-env.tar（已签名的 Conda 可重定位环境）
  Start-VideoAnnotation.cmd（运行解包脚本）
  Start-VideoAnnotation.ps1（首次启动时展开并重定位 Python 环境）
  README-用户说明.txt
  DISTRIBUTION-NOTICE.txt
  LICENSES/
```

客户端优先从程序目录查找 `model/ours_xh55_inference`、解包后的 runtime/inference-env、bin/ffmpeg.exe 和 bin/ffprobe.exe。完整复制整个目录后可以放到其他盘符；随包运行时中的 FFmpeg 和 FFprobe 及其 DLL 会作为默认路径。

## 制作 Release 目录

从仓库根目录运行 scripts/package-windows.ps1。默认创建新的带时间戳目录 dist/VideoAnnotation-时间戳，不覆盖已有目录。脚本用与程序匹配的 Qt 5.15.2 MSVC 2019 x64 运行 windeployqt 并复制模型文件。

打包默认从 `x64/Debug/model/ours_xh55_inference` 读取模型，也可以用 `-ModelRoot` 指定 `OURS_XH55_INFERENCE` 的交付目录。直接运行本地构建时，`model/ours_xh55_inference` 应位于 EXE 所在目录下。

开发机的 Conda Python 环境不能仅凭目录复制就视作可搬移。安装 conda-pack 后先生成可重定位归档，例如 conda-pack -p "C:\path\to\inference-env" -o "E:\VideoAnnotation\dist\inference-env.tar.gz"，再以 RuntimeArchive 和组织代码签名证书指纹 SigningCertificateThumbprint 传给打包脚本。运行示例：

~~~powershell
powershell -ExecutionPolicy Bypass -File scripts/package-windows.ps1 -RuntimeArchive E:\VideoAnnotation\dist\inference-env.tar.gz -SigningCertificateThumbprint 证书SHA1指纹
~~~

脚本从原始归档解包并读取 Conda 重定位元数据，签署可安全签名的原生二进制后重新封装。随后它从签名归档解包到验证目录，运行 Conda 重定位，并验证签名及 Torch、torchvision、OpenCV 导入；应用目录中的原生二进制和 PowerShell 启动脚本也会签名，最后才生成 SHA-256 清单。Conda 元数据标记为重定位可变的文件保持原样，其余 EXE（含 conda-unpack.exe）会签名；首次启动时由已签名 conda-unpack.exe 完成重定位。私钥不要放进源码仓库或交付包。

编译 Inno Setup 安装器后，还要对最终 VideoAnnotationSetup-1.0.0-x64.exe 使用同一发布证书签名并校验，例如：

~~~powershell
powershell -ExecutionPolicy Bypass -File scripts/sign-windows.ps1 -Path dist\VideoAnnotationSetup-1.0.0-x64.exe -CertificateThumbprint 证书SHA1指纹
~~~

编译安装器时将 AppStage 指向刚生成的已签名目录，避免使用 iss 文件中的旧示例目录：

~~~powershell
ISCC.exe /DAppStage=新生成的完整目录 /DInstallerOutput=安装包输出目录 scripts/VideoAnnotationSetup.iss
~~~

安装器升级时会清除程序目录中上次解压的 inference-env，删除失败时中止升级。便携目录启动器会将已解压环境与运行时归档的 SHA-256 对照；归档变更后自动删除并重新解压，保留旧版解压目录时不会继续误用旧 DLL。

此签名发生在分卷生成后；如果重新编译安装器，必须重新签名。普通自签名证书不代表 Smart App Control 会信任应用。Authenticode 签名是消除本次“未签名 DLL”拦截的必要发布修复，但 Smart App Control 信誉与企业 WDAC/代码完整性规则仍由目标 Windows 的信任策略决定；组织策略管理设备可能还需要管理员部署发布者规则。只有本机试验时才可对打包脚本增加 AllowUnsignedPackage；该选项生成的包不能交付给启用应用控制策略的用户。

当前完整包约 5.9 GB，首次解包后约占用 12 GB 磁盘空间。CUDA 加速需要兼容的 NVIDIA GPU 和驱动；推理脚本会在 CUDA 不可用时回退到 CPU，因此 AMD 显卡设备可在签名 DLL 策略问题修复后使用 CPU 推理。若要减小安装包体积，可构建并验证独立的 CPU PyTorch 归档；CPU 归档内会被加载的 PyTorch DLL 仍须签名。

Qt 部署使用 windeployqt --release --compiler-runtime --qmldir。即使工具成功运行，也必须检查 platforms/qwindows.dll、mediaservice/wmfengine.dll、所用 QML imports 和 Qt Multimedia 插件是否在包中。打包脚本还会复制 Qt Multimedia 所需的 avcodec-57 DLL 和 FFmpeg 工具运行时 DLL，并放入 Qt 许可证目录和关于当前 FFmpeg GPL 构建的分发提示。对外分发前仍需为实际随包的 Qt、Conda/PyTorch/CUDA 和全部模型文件补齐完整适用许可、NOTICE 及必要源码/书面要约；简短提示文件不能代替这些义务。

## 发布前验证

1. 在未安装 Qt、Python、源码的 Windows x64 虚拟机中解压并启动。
2. 验证视频播放、每秒抽帧、FFprobe、Torch 导入、CUDA/CPU 推理和分割图例。
3. 再导入已处理视频，确认缓存结果可以恢复。
4. 把目录移到含空格和中文的路径后重测。
5. 为最终文件生成 SHA-256 清单，并附上用户说明和全部适用许可证。不要把开发机 AppData 下的用户缓存打入安装包。

未通过干净虚拟机验证前，该目录应视为测试包，不是正式发布版。
