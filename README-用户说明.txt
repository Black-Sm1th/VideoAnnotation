内镜手术智能感知系统 - Windows x64

启动：双击 VideoAnnotation.exe。模型工程会随程序分发，并从程序目录下的 model/raft_slot_end_to_end 自动加载。首次使用可在“运行设置”中确认 Python、FFmpeg 和 FFprobe。完整离线包会自动读取本目录下的 runtime/inference-env 和 bin 文件夹。

分析：导入视频后，点击“一键分析”。当前版本按每秒抽取一帧用于分割。分析结果保存在当前 Windows 用户的应用数据目录；同一视频再次导入时会自动尝试加载已有结果。

模型推理需要兼容的 PyTorch 环境。CUDA 版需要兼容的 NVIDIA 显卡驱动；CPU 模式速度会较慢。视频播放和模型读取支持的格式取决于系统解码器及随包 FFmpeg。

请勿删除程序目录内的 Qt 插件、FFmpeg 文件、模型文件或 Python 运行环境。更新版本前请备份重要结果目录。

问题排查：模型会从程序目录下的 model/raft_slot_end_to_end 自动加载，请确认分发目录中的 model 文件夹完整。其他推理环境可在“运行设置”中核对；若仍无法分析，请记录错误提示及 SHA256SUMS.txt 中对应文件的版本信息并联系软件提供方。
