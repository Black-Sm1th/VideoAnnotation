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
DisableDirPage=no
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#InstallerOutput}
OutputBaseFilename=VideoAnnotationSetup-1.0.0-x64
SetupLogging=yes
Compression=none
SolidCompression=no
DiskSpanning=no
WizardStyle=modern
Uninstallable=yes
UninstallFilesDir={app}
UninstallDisplayIcon={app}\VideoAnnotation.exe
ExtraDiskSpaceRequired=6442450944

[Languages]
Name: "chinesesimp"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Messages]
ConfirmUninstall=确定要卸载 %1 和随附的推理环境吗？%n%n请先关闭客户端。下一步可选择是否删除用户数据，默认保留。

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "快捷方式："
Name: "installvcredist"; Description: "安装或修复 Microsoft Visual C++ 运行库（可选）"; GroupDescription: "附加组件："; Flags: unchecked

[Run]
Filename: "{app}\vc_redist.x64.exe"; Parameters: "/install /passive /norestart"; StatusMsg: "正在安装 Microsoft Visual C++ 运行库..."; Flags: runhidden waituntilterminated skipifsilent; Check: WizardIsTaskSelected('installvcredist')
Filename: "{app}\VideoAnnotation.exe"; Description: "启动内镜手术智能感知系统"; WorkingDir: "{app}"; Flags: postinstall nowait skipifsilent; Check: CanLaunchClient

[Files]
Source: "{#AppStage}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\内镜手术智能感知系统"; Filename: "{app}\VideoAnnotation.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\内镜手术智能感知系统"; Filename: "{app}\VideoAnnotation.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[UninstallDelete]
Type: filesandordirs; Name: "{app}\runtime\inference-env"
Type: dirifempty; Name: "{app}\runtime"

[Code]
const
  VideoLibraryKey = 'Software\VideoAnnotation\VideoAnnotation\videoLibrary';
  MasterShotsKey = 'Software\VideoAnnotation\VideoAnnotation\masterShots';

var
  RuntimeReady: Boolean;
  DeleteUserData: Boolean;
  ContinueButton: TNewButton;

procedure DataChoiceChanged(Sender: TObject);
begin
  if TNewCheckBox(Sender).Checked then
    ContinueButton.Caption := '卸载并删除数据'
  else
    ContinueButton.Caption := '继续卸载';
end;

procedure ChooseUninstallOptions;
var
  Options: TSetupForm;
  DeleteCheck: TNewCheckBox;
  Details: TNewStaticText;
  CancelButton: TNewButton;
begin
  Options := CreateCustomForm(448, 166, True, True);
  try
    Options.Caption := '卸载选项 · 内镜手术智能感知系统';
    DeleteCheck := TNewCheckBox.Create(Options);
    DeleteCheck.Parent := Options;
    DeleteCheck.SetBounds(ScaleX(18), ScaleY(14), ScaleX(412), ScaleY(22));
    DeleteCheck.Caption := '同时删除当前用户的数据（无法撤销）';
    DeleteCheck.Checked := False;

    Details := TNewStaticText.Create(Options);
    Details.Parent := Options;
    Details.AutoSize := False;
    Details.WordWrap := True;
    Details.SetBounds(ScaleX(36), ScaleY(41), ScaleX(394), ScaleY(74));
    Details.Caption := '勾选后会清除视频导入记录、播放缓存、缩略图、分析结果、' + #13#10 +
      '手绘标注、时间轴编辑记录和“大师镜头”记录。' + #13#10#13#10 +
      '原始视频、截图和导出片段会保留在原位置。';

    ContinueButton := TNewButton.Create(Options);
    ContinueButton.Parent := Options;
    ContinueButton.SetBounds(ScaleX(222), ScaleY(124), ScaleX(120), ScaleY(26));
    ContinueButton.ModalResult := mrOk;
    ContinueButton.Default := True;
    DeleteCheck.OnClick := @DataChoiceChanged;
    DataChoiceChanged(DeleteCheck);

    CancelButton := TNewButton.Create(Options);
    CancelButton.Parent := Options;
    CancelButton.SetBounds(ScaleX(350), ScaleY(124), ScaleX(80), ScaleY(26));
    CancelButton.Caption := '取消卸载';
    CancelButton.ModalResult := mrCancel;
    CancelButton.Cancel := True;

    if Options.ShowModal <> mrOk then Abort;
    DeleteUserData := DeleteCheck.Checked;
  finally
    Options.Free;
  end;
end;

function GetDataAttributes(Path: String): Integer;
  external 'GetFileAttributesW@kernel32.dll stdcall uninstallonly';

{ Only fixed client-owned subdirectories are eligible. Never follow a link in
  an application path. Inno Setup's DelTree skips nested reparse targets. }
function RemoveDataFolder(const Root, RelativePath: String): Boolean;
var
  Base, Target, Current: String;
  Attributes, ErrorCode: Integer;
begin
  Result := False;
  if not PathIsRooted(Root) then Exit;
  Base := RemoveBackslashUnlessRoot(ExpandFileName(Root));
  Target := ExpandFileName(AddBackslash(Base) + RelativePath);
  if PathSame(Target, Base) or not PathStartsWith(Target, AddBackslash(Base), True) then Exit;
  Current := Target;
  while not PathSame(Current, Base) do
  begin
    Attributes := GetDataAttributes(Current);
    if Attributes = -1 then
    begin
      ErrorCode := DLLGetLastError;
      Result := (ErrorCode = 2) or (ErrorCode = 3);  { File or path not found }
      Exit;
    end;
    if (Attributes and FILE_ATTRIBUTE_DIRECTORY = 0) or
       (Attributes and FILE_ATTRIBUTE_REPARSE_POINT <> 0) then Exit;
    Current := ExtractFileDir(Current);
  end;
  Result := DelTree(Target, True, True, True);
end;

procedure CleanFolder(const Root, RelativePath: String; var Failed: String);
begin
  if not RemoveDataFolder(Root, RelativePath) then
    Failed := Failed + #13#10 + AddBackslash(Root) + RelativePath;
end;

procedure ResetMasterShots(var Failed: String);
var
  Generation: Cardinal;
begin
  { FileHelper also discovers shots by scanning exported files. Switch to a
    fresh library without deleting or moving anything in the Pictures folder. }
  Generation := 0;
  if RegValueExists(HKCU, VideoLibraryKey, 'masterShotGeneration') and
     not RegQueryDWordValue(HKCU, VideoLibraryKey, 'masterShotGeneration', Generation) then
    Failed := Failed + #13#10 + '大师镜头列表'
  else if not RegWriteDWordValue(HKCU, VideoLibraryKey, 'masterShotGeneration', Generation + 1) then
    Failed := Failed + #13#10 + '大师镜头列表';
  if RegKeyExists(HKCU, MasterShotsKey) then
    if not RegDeleteKeyIncludingSubkeys(HKCU, MasterShotsKey) then
      Failed := Failed + #13#10 + '大师镜头时间信息';
end;

procedure CleanUserData;
var
  Failed: String;
begin
  Failed := '';
  { Qt's organization and application names are both VideoAnnotation. }
  CleanFolder(ExpandConstant('{userappdata}'), 'VideoAnnotation\VideoAnnotation\AIResults', Failed);
  CleanFolder(ExpandConstant('{userappdata}'), 'VideoAnnotation\VideoAnnotation\UserAnnotations', Failed);
  CleanFolder(ExpandConstant('{userappdata}'), 'VideoAnnotation\VideoAnnotation\TimelineEdits', Failed);
  CleanFolder(ExpandConstant('{localappdata}'), 'VideoAnnotation\VideoAnnotation\playback-cache', Failed);
  CleanFolder(GetTempDir, 'VideoAnnotation\previews', Failed);
  CleanFolder(GetTempDir, 'VideoAnnotation\timeline', Failed);
  ResetMasterShots(Failed);
  { Drop the list without ever treating its contents as deletion targets. }
  if RegValueExists(HKCU, VideoLibraryKey, 'importedPaths') then
    if not RegDeleteValue(HKCU, VideoLibraryKey, 'importedPaths') then
      Failed := Failed + #13#10 + '视频导入记录';
  if Failed <> '' then
  begin
    Log('User data cleanup incomplete:' + Failed);
    MsgBox('以下数据未能完全清理，请关闭客户端并检查文件占用、权限或目录链接。' + #13#10 +
      Failed, mbError, MB_OK);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if UninstallSilent then Exit;
  if CurUninstallStep = usUninstall then
    ChooseUninstallOptions
  else if (CurUninstallStep = usPostUninstall) and DeleteUserData then
    CleanUserData;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if DirExists(ExpandConstant('{app}\runtime\inference-env')) and
     not FileExists(ExpandConstant('{app}\VideoAnnotation.exe')) then
    Result := '该目录已有其他推理环境。请选择一个空文件夹安装。';
end;

procedure RuntimeOutput(const S: String; const Error, FirstLine: Boolean);
begin
  Log('Runtime: ' + S);
  if Pos('Extracting the inference runtime', S) = 1 then
    WizardForm.StatusLabel.Caption := '正在解压推理环境，可能需要几分钟…'
  else if Pos('Preparing Python', S) = 1 then
    WizardForm.StatusLabel.Caption := '正在配置 Python、PyTorch 和 FFmpeg…'
  else if Pos('Checking the inference runtime', S) = 1 then
    WizardForm.StatusLabel.Caption := '正在验证推理环境…';
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  ExitCode: Integer;
  Params: String;
begin
  if CurStep <> ssPostInstall then Exit;

  WizardForm.StatusLabel.Caption := '正在准备离线推理环境，可能需要几分钟…';
  WizardForm.FilenameLabel.Caption := '';
  WizardForm.ProgressGauge.Style := npbstMarquee;
  Params := '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ' +
    AddQuotes(ExpandConstant('{app}\Start-VideoAnnotation.ps1')) + ' -PrepareOnly';
  try
    if ExecAndLogOutputWithNativeSysDir(
         ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'), Params,
         ExpandConstant('{app}'), SW_HIDE, ewWaitUntilTerminated, ExitCode, @RuntimeOutput) then
      RuntimeReady := (ExitCode = 0) and
        FileExists(ExpandConstant('{app}\runtime\inference-env\python.exe')) and
        FileExists(ExpandConstant('{app}\runtime\inference-env\.distribution-runtime-sha256'));
    Log('Runtime preparation exit code: ' + IntToStr(ExitCode));
  except
    Log('Runtime preparation error: ' + GetExceptionMessage);
  end;
  WizardForm.ProgressGauge.Style := npbstNormal;
end;

function CanLaunchClient: Boolean;
begin
  Result := RuntimeReady;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpFinished) and not RuntimeReady then
  begin
    WizardForm.RunList.Visible := False;
    WizardForm.FinishedHeadingLabel.Caption := '推理环境初始化失败';
    WizardForm.FinishedLabel.Caption := '程序文件已复制，但推理环境尚未就绪。请查看安装日志，解决问题后重新运行安装程序。' + #13#10#13#10 +
      ExpandConstant('{log}');
    WizardForm.FinishedLabel.AdjustHeight;
  end;
end;

function GetCustomSetupExitCode: Integer;
begin
  if RuntimeReady then Result := 0 else Result := 10;
end;
