#include "FileHelper.h"

#include <QDateTime>
#include <QCryptographicHash>
#include <QDesktopServices>
#include <QDir>
#include <QCoreApplication>
#include <QCryptographicHash>
#include <QFileInfo>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QSaveFile>
#include <QStandardPaths>
#include <QSettings>
#include <QProcessEnvironment>
#include <QUrl>

FileHelper::FileHelper(QObject *parent)
    : QObject(parent)
{
}

FileHelper::~FileHelper()
{
    QList<QProcess *> processes = m_durationProcesses;
    processes.append(m_previewProcesses);
    processes.append(m_playbackProcesses);
    for (QProcess *process : processes) {
        if (process && process->state() != QProcess::NotRunning) {
            process->kill();
            process->waitForFinished(1000);
        }
    }
}

QString FileHelper::resolveFfmpeg() const
{
    const QString appDirectory = QCoreApplication::applicationDirPath();
    const QStringList candidates{
        QDir(appDirectory).filePath(QStringLiteral("bin/ffmpeg.exe")),
        QDir(appDirectory).filePath(QStringLiteral("runtime/inference-env/Library/bin/ffmpeg.exe")),
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
            .filePath(QStringLiteral("inference-env/Library/bin/ffmpeg.exe"))
    };
    for (const QString &candidate : candidates) {
        if (QFileInfo(candidate).isFile())
            return candidate;
    }
    return QStandardPaths::findExecutable(QStringLiteral("ffmpeg"));
}

QString FileHelper::runtimeFfmpegLibraryDirectory() const
{
    const QStringList candidates{
        QDir(QCoreApplication::applicationDirPath())
            .filePath(QStringLiteral("runtime/inference-env/Library/bin")),
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
            .filePath(QStringLiteral("inference-env/Library/bin"))
    };
    for (const QString &candidate : candidates) {
        if (QFileInfo(candidate).isDir())
            return candidate;
    }
    return QString();
}

QString FileHelper::videoProbeText(const QString &program, const QStringList &arguments) const
{
    QProcess process;
    process.setProgram(program);
    process.setArguments(arguments);
    process.setProcessChannelMode(QProcess::SeparateChannels);
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    const QString executableDirectory = QFileInfo(program).absolutePath();
    const QString runtimeLibraryDirectory = runtimeFfmpegLibraryDirectory();
    if (!executableDirectory.isEmpty()) {
        QStringList pathEntries = environment.value(QStringLiteral("PATH")).split(
            QDir::listSeparator(), Qt::SkipEmptyParts);
        if (!runtimeLibraryDirectory.isEmpty()
            && !pathEntries.contains(runtimeLibraryDirectory, Qt::CaseInsensitive))
            pathEntries.prepend(runtimeLibraryDirectory);
        if (!pathEntries.contains(executableDirectory, Qt::CaseInsensitive))
            pathEntries.prepend(executableDirectory);
        environment.insert(QStringLiteral("PATH"), pathEntries.join(QDir::listSeparator()));
    }
    process.setProcessEnvironment(environment);
    process.start();
    if (!process.waitForStarted(3000) || !process.waitForFinished(10000)) {
        process.kill();
        process.waitForFinished(1000);
        return QString();
    }
    if (process.exitStatus() != QProcess::NormalExit || process.exitCode() != 0)
        return QString();
    return QString::fromLocal8Bit(process.readAllStandardOutput()).trimmed();
}

void FileHelper::requestVideoPreview(const QString &path)
{
    const QFileInfo videoInfo(path);
    if (!videoInfo.isFile())
        return;
    const QString ffmpeg = resolveFfmpeg();
    if (ffmpeg.isEmpty())
        return;

    const QByteArray hash = QCryptographicHash::hash(
        (QDir::cleanPath(videoInfo.absoluteFilePath()).toCaseFolded() + QLatin1Char('|') +
         QString::number(videoInfo.size()) + QLatin1Char('|') +
         QString::number(videoInfo.lastModified().toMSecsSinceEpoch())).toUtf8(),
        QCryptographicHash::Sha256).toHex().left(20);
    const QString previewDirectory = QDir(
        QStandardPaths::writableLocation(QStandardPaths::TempLocation))
        .filePath(QStringLiteral("VideoAnnotation/previews"));
    if (!QDir().mkpath(previewDirectory))
        return;
    const QString outputPath = QDir(previewDirectory).filePath(
        QString::fromLatin1(hash) + QStringLiteral(".jpg"));
    if (QFileInfo(outputPath).isFile()) {
        emit videoPreviewReady(videoInfo.absoluteFilePath(), QUrl::fromLocalFile(outputPath).toString());
        return;
    }
    for (QProcess *activeProcess : m_previewProcesses) {
        if (activeProcess && m_previewOutputPaths.value(activeProcess) == outputPath)
            return;
    }

    auto *process = new QProcess(this);
    m_previewProcesses.append(process);
    m_previewVideoPaths.insert(process, videoInfo.absoluteFilePath());
    m_previewOutputPaths.insert(process, outputPath);
    process->setProgram(ffmpeg);
    m_playbackErrors.insert(process, QString());
    connect(process, &QProcess::readyReadStandardError, this, [this, process]() {
        QString &error = m_playbackErrors[process];
        error += QString::fromLocal8Bit(process->readAllStandardError());
        if (error.size() > 8000)
            error = error.right(8000);
    });
    process->setArguments({
        QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
        QStringLiteral("-y"), QStringLiteral("-ss"), QStringLiteral("0"),
        QStringLiteral("-i"), videoInfo.absoluteFilePath(),
        QStringLiteral("-frames:v"), QStringLiteral("1"),
        QStringLiteral("-vf"), QStringLiteral("scale=960:540:force_original_aspect_ratio=decrease"),
        QStringLiteral("-q:v"), QStringLiteral("3"), outputPath
    });
    process->setProcessChannelMode(QProcess::SeparateChannels);
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    const QString ffmpegDirectory = QFileInfo(ffmpeg).absolutePath();
    QStringList pathEntries = environment.value(QStringLiteral("PATH")).split(
        QDir::listSeparator(), Qt::SkipEmptyParts);
    const QString appBinDirectory = QDir(QCoreApplication::applicationDirPath())
        .filePath(QStringLiteral("bin"));
    const QString runtimeLibraryDirectory = runtimeFfmpegLibraryDirectory();
    if (!runtimeLibraryDirectory.isEmpty()
        && !pathEntries.contains(runtimeLibraryDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(runtimeLibraryDirectory);
    if (QFileInfo(appBinDirectory).isDir()
        && !pathEntries.contains(appBinDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(appBinDirectory);
    if (!pathEntries.contains(ffmpegDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(ffmpegDirectory);
    environment.insert(QStringLiteral("PATH"), pathEntries.join(QDir::listSeparator()));
    process->setProcessEnvironment(environment);

    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, process](int exitCode, QProcess::ExitStatus exitStatus) {
        const QString videoPath = m_previewVideoPaths.value(process);
        const QString outputPath = m_previewOutputPaths.value(process);
        if (exitStatus == QProcess::NormalExit && exitCode == 0 && QFileInfo(outputPath).isFile())
            emit videoPreviewReady(videoPath, QUrl::fromLocalFile(outputPath).toString());
        removePreviewProcess(process);
    });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            removePreviewProcess(process);
    });
    process->start();
}

void FileHelper::prepareVideoForPlayback(const QString &path)
{
    const QFileInfo videoInfo(path);
    if (!videoInfo.isFile())
        return;

    const QString ffprobe = resolveFfprobe();
    const QString ffmpeg = resolveFfmpeg();
    if (ffprobe.isEmpty() || ffmpeg.isEmpty())
        return;

    const QString streamDetails = videoProbeText(ffprobe, {
        QStringLiteral("-v"), QStringLiteral("error"),
        QStringLiteral("-select_streams"), QStringLiteral("v:0"),
        QStringLiteral("-show_entries"), QStringLiteral("stream=codec_name,profile,pix_fmt"),
        QStringLiteral("-of"), QStringLiteral("csv=p=0"),
        videoInfo.absoluteFilePath()
    });
    if (streamDetails.isEmpty())
        return;
    const QStringList streamFields = streamDetails.split(QLatin1Char(','));
    const QString codec = streamFields.value(0).trimmed();
    const QString codecProfile = streamFields.value(1).trimmed();
    const QString pixelFormat = streamFields.value(2).trimmed();
    const bool nonStandardH264 = codec.compare(QStringLiteral("h264"), Qt::CaseInsensitive) == 0
        && (codecProfile.contains(QStringLiteral("High 10"), Qt::CaseInsensitive)
            || pixelFormat.contains(QStringLiteral("10")));
    if (codec.compare(QStringLiteral("hevc"), Qt::CaseInsensitive) != 0
        && codec.compare(QStringLiteral("h265"), Qt::CaseInsensitive) != 0
        && !nonStandardH264)
        return;

    const QByteArray hash = QCryptographicHash::hash(
        (QDir::cleanPath(videoInfo.absoluteFilePath()).toCaseFolded() + QLatin1Char('|')
         + QString::number(videoInfo.size()) + QLatin1Char('|')
         + QString::number(videoInfo.lastModified().toMSecsSinceEpoch())).toUtf8(),
        QCryptographicHash::Sha256).toHex().left(24);
    const QString playbackDirectory = QDir(
        QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
        .filePath(QStringLiteral("playback-cache"));
    if (!QDir().mkpath(playbackDirectory))
        return;

    const QString outputPath = QDir(playbackDirectory).filePath(
        QString::fromLatin1(hash) + QStringLiteral(".mp4"));
    if (QFileInfo(outputPath).isFile() && QFileInfo(outputPath).size() > 0) {
        emit videoPlaybackReady(videoInfo.absoluteFilePath(), QUrl::fromLocalFile(outputPath).toString());
        return;
    }
    for (QProcess *activeProcess : m_playbackProcesses) {
        if (activeProcess && m_playbackOutputPaths.value(activeProcess) == outputPath)
            return;
    }
    emit videoPlaybackPreparing(videoInfo.absoluteFilePath());

    auto *process = new QProcess(this);
    m_playbackProcesses.append(process);
    m_playbackSourcePaths.insert(process, videoInfo.absoluteFilePath());
    m_playbackOutputPaths.insert(process, outputPath);
    m_playbackErrors.insert(process, QString());
    process->setProgram(ffmpeg);
    process->setArguments({
        QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
        QStringLiteral("-y"), QStringLiteral("-i"), videoInfo.absoluteFilePath(),
        QStringLiteral("-map"), QStringLiteral("0:v:0"), QStringLiteral("-map"),
        QStringLiteral("0:a?"), QStringLiteral("-c:v"), QStringLiteral("libx264"),
        QStringLiteral("-preset"), QStringLiteral("veryfast"),
        QStringLiteral("-crf"), QStringLiteral("23"), QStringLiteral("-pix_fmt"),
        QStringLiteral("yuv420p"), QStringLiteral("-c:a"), QStringLiteral("aac"),
        QStringLiteral("-movflags"), QStringLiteral("+faststart"), outputPath
    });
    process->setProcessChannelMode(QProcess::SeparateChannels);
    connect(process, &QProcess::readyReadStandardError, this, [this, process]() {
        QString &error = m_playbackErrors[process];
        error += QString::fromLocal8Bit(process->readAllStandardError());
        if (error.size() > 8000)
            error = error.right(8000);
    });
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    const QString ffmpegDirectory = QFileInfo(ffmpeg).absolutePath();
    QStringList pathEntries = environment.value(QStringLiteral("PATH")).split(
        QDir::listSeparator(), Qt::SkipEmptyParts);
    const QString appBinDirectory = QDir(QCoreApplication::applicationDirPath())
        .filePath(QStringLiteral("bin"));
    const QString runtimeLibraryDirectory = runtimeFfmpegLibraryDirectory();
    if (!runtimeLibraryDirectory.isEmpty()
        && !pathEntries.contains(runtimeLibraryDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(runtimeLibraryDirectory);
    if (QFileInfo(appBinDirectory).isDir()
        && !pathEntries.contains(appBinDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(appBinDirectory);
    if (!pathEntries.contains(ffmpegDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(ffmpegDirectory);
    environment.insert(QStringLiteral("PATH"), pathEntries.join(QDir::listSeparator()));
    process->setProcessEnvironment(environment);
    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, process](int, QProcess::ExitStatus) {
        finishPlaybackTranscode(process);
    });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            finishPlaybackTranscode(process);
    });
    process->start();
}

void FileHelper::finishPlaybackTranscode(QProcess *process)
{
    const QString sourcePath = m_playbackSourcePaths.value(process);
    const QString outputPath = m_playbackOutputPaths.value(process);
    const QString errorText = m_playbackErrors.take(process).trimmed();
    if (process && process->exitStatus() == QProcess::NormalExit && process->exitCode() == 0
        && QFileInfo(outputPath).isFile() && QFileInfo(outputPath).size() > 0) {
        emit videoPlaybackReady(sourcePath, QUrl::fromLocalFile(outputPath).toString());
    } else if (!outputPath.isEmpty()) {
        QFile::remove(outputPath);
        emit videoPlaybackFailed(sourcePath, errorText.isEmpty()
            ? QStringLiteral("FFmpeg 无法生成此视频的兼容播放副本。") : errorText);
    }
    m_playbackSourcePaths.remove(process);
    m_playbackOutputPaths.remove(process);
    m_playbackProcesses.removeAll(process);
    if (process)
        process->deleteLater();
}

void FileHelper::removePreviewProcess(QProcess *process)
{
    m_previewVideoPaths.remove(process);
    m_previewOutputPaths.remove(process);
    m_previewProcesses.removeAll(process);
    process->deleteLater();
}

QString FileHelper::urlToLocalFile(const QUrl &url) const
{
    if (url.isLocalFile()) {
        return QDir::toNativeSeparators(url.toLocalFile());
    }
    // 兜底：可能是本地相对路径
    return url.toString();
}

QString FileHelper::urlToLocalFile(const QString &url) const
{
    return urlToLocalFile(QUrl(url));
}

QUrl FileHelper::localFileToUrl(const QString &path) const
{
    return QUrl::fromLocalFile(path);
}

bool FileHelper::ensureDir(const QString &dirPath) const
{
    if (dirPath.isEmpty()) {
        return false;
    }
    QDir dir(dirPath);
    if (dir.exists()) {
        return true;
    }
    return dir.mkpath(QStringLiteral("."));
}

bool FileHelper::fileExists(const QString &path) const
{
    return !path.isEmpty() && QFileInfo::exists(path);
}

QString FileHelper::fileSizeText(const QString &path) const
{
    const QFileInfo info(path);
    if (!info.isFile())
        return QStringLiteral("--");

    const double bytes = static_cast<double>(info.size());
    const double kibibyte = 1024.0;
    const double mebibyte = kibibyte * 1024.0;
    const double gibibyte = mebibyte * 1024.0;
    if (bytes >= gibibyte)
        return QStringLiteral("%1 GB").arg(QString::number(bytes / gibibyte, 'f', 2));
    if (bytes >= mebibyte)
        return QStringLiteral("%1 MB").arg(QString::number(bytes / mebibyte, 'f', 2));
    if (bytes >= kibibyte)
        return QStringLiteral("%1 KB").arg(QString::number(bytes / kibibyte, 'f', 2));
    return QStringLiteral("%1 B").arg(info.size());
}

QString FileHelper::resolveFfprobe() const
{
    const QString appDirectory = QCoreApplication::applicationDirPath();
    const QStringList candidates{
        QDir(appDirectory).filePath(QStringLiteral("bin/ffprobe.exe")),
        QDir(appDirectory).filePath(QStringLiteral("runtime/inference-env/Library/bin/ffprobe.exe")),
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
            .filePath(QStringLiteral("inference-env/Library/bin/ffprobe.exe"))
    };
    for (const QString &candidate : candidates) {
        if (QFileInfo(candidate).isFile())
            return candidate;
    }
    return QStandardPaths::findExecutable(QStringLiteral("ffprobe"));
}

void FileHelper::probeVideoDuration(const QString &path)
{
    const QFileInfo videoInfo(path);
    if (!videoInfo.isFile())
        return;
    const QString ffprobe = resolveFfprobe();
    if (ffprobe.isEmpty())
        return;

    auto *process = new QProcess(this);
    m_durationProcesses.append(process);
    m_durationProbePaths.insert(process, videoInfo.absoluteFilePath());
    process->setProgram(ffprobe);
    process->setArguments({
        QStringLiteral("-v"), QStringLiteral("error"),
        QStringLiteral("-show_entries"), QStringLiteral("format=duration"),
        QStringLiteral("-of"), QStringLiteral("default=noprint_wrappers=1:nokey=1"),
        videoInfo.absoluteFilePath()
    });
    process->setProcessChannelMode(QProcess::SeparateChannels);
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    const QString ffprobeDirectory = QFileInfo(ffprobe).absolutePath();
    QStringList pathEntries = environment.value(QStringLiteral("PATH")).split(
        QDir::listSeparator(), Qt::SkipEmptyParts);
    const QString appBinDirectory = QDir(QCoreApplication::applicationDirPath())
        .filePath(QStringLiteral("bin"));
    if (QFileInfo(appBinDirectory).isDir()
        && !pathEntries.contains(appBinDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(appBinDirectory);
    if (!pathEntries.contains(ffprobeDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(ffprobeDirectory);
    environment.insert(QStringLiteral("PATH"), pathEntries.join(QDir::listSeparator()));
    process->setProcessEnvironment(environment);

    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, process](int exitCode, QProcess::ExitStatus exitStatus) {
        const QString videoPath = m_durationProbePaths.value(process);
        bool valid = false;
        const double seconds = QString::fromLocal8Bit(process->readAllStandardOutput()).trimmed()
                                   .toDouble(&valid);
        if (exitStatus == QProcess::NormalExit && exitCode == 0 && valid && seconds > 0.0)
            emit videoDurationReady(videoPath, qRound64(seconds * 1000.0));
        removeDurationProbe(process);
    });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            removeDurationProbe(process);
    });
    process->start();
}

void FileHelper::removeDurationProbe(QProcess *process)
{
    m_durationProbePaths.remove(process);
    m_durationProcesses.removeAll(process);
    process->deleteLater();
}

QStringList FileHelper::importedVideoPaths() const
{
    return QSettings().value(QStringLiteral("videoLibrary/importedPaths")).toStringList();
}

void FileHelper::setImportedVideoPaths(const QStringList &paths) const
{
    QSettings().setValue(QStringLiteral("videoLibrary/importedPaths"), paths);
}

namespace {
QString annotationVideoKey(const QString &videoPath)
{
    const QFileInfo info(videoPath);
    const QString canonical = info.canonicalFilePath();
    const QString stablePath = QDir::cleanPath(QDir::fromNativeSeparators(
        canonical.isEmpty() ? info.absoluteFilePath() : canonical)).toCaseFolded();
    return stablePath;
}

QString annotationFilePath(const QString &videoPath)
{
    const QString appData = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    const QByteArray hash = QCryptographicHash::hash(annotationVideoKey(videoPath).toUtf8(),
                                                      QCryptographicHash::Sha256).toHex();
    return QDir(appData).filePath(QStringLiteral("UserAnnotations/%1.json")
                                      .arg(QString::fromLatin1(hash)));
}
}

QString FileHelper::loadUserAnnotations(const QString &videoPath) const
{
    if (videoPath.trimmed().isEmpty())
        return QString();
    QFile file(annotationFilePath(videoPath));
    if (!file.open(QIODevice::ReadOnly))
        return QString();
    QJsonParseError error;
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll(), &error);
    if (error.error != QJsonParseError::NoError || !document.isObject())
        return QString();
    const QJsonObject root = document.object();
    if (root.value(QStringLiteral("version")).toInt() != 1 ||
        root.value(QStringLiteral("videoPath")).toString() != annotationVideoKey(videoPath) ||
        !root.value(QStringLiteral("strokesByFrame")).isObject())
        return QString();
    return QString::fromUtf8(QJsonDocument(root.value(QStringLiteral("strokesByFrame")).toObject())
                                 .toJson(QJsonDocument::Compact));
}

bool FileHelper::saveUserAnnotations(const QString &videoPath, const QString &annotationsJson) const
{
    if (videoPath.trimmed().isEmpty())
        return false;
    QJsonParseError error;
    const QJsonDocument annotations = QJsonDocument::fromJson(annotationsJson.toUtf8(), &error);
    if (error.error != QJsonParseError::NoError || !annotations.isObject())
        return false;

    const QString filePath = annotationFilePath(videoPath);
    if (!QDir().mkpath(QFileInfo(filePath).absolutePath()))
        return false;
    QJsonObject root;
    root.insert(QStringLiteral("version"), 1);
    root.insert(QStringLiteral("videoPath"), annotationVideoKey(videoPath));
    root.insert(QStringLiteral("strokesByFrame"), annotations.object());
    QSaveFile file(filePath);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    if (file.write(QJsonDocument(root).toJson(QJsonDocument::Compact)) < 0)
        return false;
    return file.commit();
}

QStringList FileHelper::listImages(const QString &dirPath) const
{
    QStringList result;
    if (dirPath.isEmpty()) {
        return result;
    }

    QString localDir = dirPath;
    if (localDir.startsWith(QStringLiteral("file:"))) {
        localDir = QUrl(dirPath).toLocalFile();
    }

    QDir dir(localDir);
    if (!dir.exists()) {
        return result;
    }

    const QStringList filters{
        QStringLiteral("*.png"), QStringLiteral("*.jpg"),
        QStringLiteral("*.jpeg"), QStringLiteral("*.bmp"),
        QStringLiteral("*.webp")
    };
    dir.setNameFilters(filters);
    dir.setFilter(QDir::Files);
    // 按文件名升序排序（分割结果通常以帧序号命名，保证时间顺序）
    dir.setSorting(QDir::Name);

    const QFileInfoList files = dir.entryInfoList();
    result.reserve(files.size());
    for (const QFileInfo &fi : files) {
        result << QUrl::fromLocalFile(fi.absoluteFilePath()).toString();
    }
    return result;
}

QString FileHelper::defaultSnapshotDir() const
{
    const QString picturesDir =
        QStandardPaths::writableLocation(QStandardPaths::PicturesLocation);
    const QString target = picturesDir.isEmpty()
                               ? QDir::homePath() + QStringLiteral("/VideoAnnotation")
                               : picturesDir + QStringLiteral("/VideoAnnotation");
    return QDir::toNativeSeparators(target);
}

QString FileHelper::suggestSnapshotPath(const QString &videoSource,
                                        qint64 positionMs) const
{
    QString baseName = QStringLiteral("snapshot");
    if (!videoSource.isEmpty()) {
        QString local = videoSource;
        if (local.startsWith(QStringLiteral("file:"))) {
            local = QUrl(videoSource).toLocalFile();
        }
        const QFileInfo fi(local);
        if (!fi.completeBaseName().isEmpty()) {
            baseName = fi.completeBaseName();
        }
    }

    // 把毫秒转成 hh-mm-ss-zzz 形式，便于在文件名中辨识帧位置
    const qint64 totalMs = positionMs < 0 ? 0 : positionMs;
    const int ms = static_cast<int>(totalMs % 1000);
    const int seconds = static_cast<int>((totalMs / 1000) % 60);
    const int minutes = static_cast<int>((totalMs / 60000) % 60);
    const int hours = static_cast<int>(totalMs / 3600000);
    const QString stamp = QString::asprintf("%02d-%02d-%02d-%03d",
                                            hours, minutes, seconds, ms);

    const QString date =
        QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss"));

    const QString fileName = QStringLiteral("%1_%2_%3.png")
                                 .arg(baseName, stamp, date);

    return QDir::toNativeSeparators(defaultSnapshotDir() + QStringLiteral("/") + fileName);
}

bool FileHelper::revealInExplorer(const QString &path) const
{
    if (path.isEmpty()) {
        return false;
    }

    const QFileInfo fi(path);
    if (!fi.exists()) {
        // 如果文件不存在，至少打开它所在目录
        return openDir(fi.absolutePath());
    }

#ifdef Q_OS_WIN
    const QString native = QDir::toNativeSeparators(fi.absoluteFilePath());
    const QStringList args{ QStringLiteral("/select,"), native };
    return QProcess::startDetached(QStringLiteral("explorer.exe"), args);
#else
    return QDesktopServices::openUrl(QUrl::fromLocalFile(fi.absolutePath()));
#endif
}

bool FileHelper::openDir(const QString &dirPath) const
{
    if (dirPath.isEmpty()) {
        return false;
    }
    QDir dir(dirPath);
    if (!dir.exists()) {
        dir.mkpath(QStringLiteral("."));
    }
    return QDesktopServices::openUrl(QUrl::fromLocalFile(dir.absolutePath()));
}
