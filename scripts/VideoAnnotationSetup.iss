#ifndef AppStage
  #define AppStage "E:\VideoAnnotation\dist\VideoAnnotation-20261104-182713"
#endif
#ifndef InstallerOutput
  #define InstallerOutput "E:\VideoAnnotation\dist"
#endif

[Setup]
AppId={{4F539A26-4B4B-49D8-B35B-52D7990F5382}
AppName=内镜手术智能感知系统
AppVersion=1.0.0
AppPublisher=VideoAnnotation
DefaultDirName={localappdata}\Programs\VideoAnnotation
DefaultGroupName=内镜手术智能感知系统
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
OutputDir={#InstallerOutput}
OutputBaseFilename=VideoAnnotationSetup-1.0.0-x64
SetupLogging=yes
Compression=none
SolidCompression=no
DiskSpanning=yes
DiskSliceSize=2000000000
WizardStyle=modern
UninstallDisplayIcon={app}\VideoAnnotation.exe
ExtraDiskSpaceRequired=6442450944
InfoBeforeFile={#AppStage}\DISTRIBUTION-NOTICE.txt

[Messages]
InfoBeforeLabel=请阅读以下分发与许可提示，然后继续安装。
InfoBeforeDesc=此安装介质包含约 6 GB 的多个分卷。请将安装程序和全部数据卷放在同一文件夹，再运行安装程序。

[Languages]
Name: "chinesesimp"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "快捷方式："; Flags: unchecked
Name: "installvcredist"; Description: "安装或修复 Microsoft Visual C++ 运行库（可选）"; GroupDescription: "附加组件："; Flags: unchecked

[Run]
Filename: "{app}\vc_redist.x64.exe"; Parameters: "/install /passive /norestart"; StatusMsg: "正在安装 Microsoft Visual C++ 运行库..."; Flags: runhidden waituntilterminated skipifsilent; Check: IsTaskSelected('installvcredist')
Filename: "{app}\Start-VideoAnnotation.cmd"; Description: "启动内镜手术智能感知系统"; WorkingDir: "{app}"; Flags: postinstall nowait skipifsilent

[Files]
Source: "{#AppStage}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\内镜手术智能感知系统"; Filename: "{app}\Start-VideoAnnotation.cmd"; WorkingDir: "{app}"
Name: "{autodesktop}\内镜手术智能感知系统"; Filename: "{app}\Start-VideoAnnotation.cmd"; WorkingDir: "{app}"; Tasks: desktopicon
