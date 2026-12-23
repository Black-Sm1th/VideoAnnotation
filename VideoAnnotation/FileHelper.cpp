#include "FileHelper.h"

#include <QDateTime>
#include <QCryptographicHash>
#include <QDesktopServices>
#include <QDir>
#include <QCoreApplication>
#include <QFileInfo>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>
#include <QStandardPaths>
#include <QSettings>
#include <QProcessEnvironment>
#include <QTemporaryFile>
#include <QUrl>

FileHelper::FileHelper(QObject *parent)
    : QObject(parent)
{
}

FileHelper::~FileHelper()
{
    QList<QProcess *> processes = m_durationProcesses;
    if (m_frameTimesProcess)
        processes.append(m_frameTimesProcess);
    if (m_masterShotProcess)
        processes.append(m_masterShotProcess);
    if (m_masterClipProcess)
        processes.append(m_masterClipProcess);
    processes.append(m_thumbnailProcesses);
    processes.append(m_previewProcesses);
    processes.append(m_playbackProbeProcesses);
    processes.append(m_playbackProcesses);
    for (QProcess *process : processes) {
        if (process && process->state() != QProcess::NotRunning) {
            disconnect(process, nullptr, this, nullptr);
            process->kill();
            process->waitForFinished(1000);
        }
    }
    for (const QString &temporaryPath : m_playbackTemporaryPaths)
        QFile::remove(temporaryPath);
    if (m_masterClipProcess)
        QFile::remove(m_masterClipProcess->property("temporaryPath").toString());
}

void FileHelper::setMediaExecutables(const QString &ffmpeg, const QString &ffprobe)
{
    m_ffmpegExecutable = ffmpeg;
    m_ffprobeExecutable = ffprobe;
}

QString FileHelper::resolveFfmpeg() const
{
    const QString appDirectory = QCoreApplication::applicationDirPath();
    const QString configured = m_ffmpegExecutable.isEmpty()
        ? QSettings().value(QStringLiteral("inference/ffmpegExecutable")).toString()
        : m_ffmpegExecutable;
    const QStringList candidates{
        configured,
        QDir(appDirectory).filePath(QStringLiteral("bin/ffmpeg.exe")),
        QDir(appDirectory).filePath(QStringLiteral("runtime/inference-env/Library/bin/ffmpeg.exe")),
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
            .filePath(QStringLiteral("inference-env/Library/bin/ffmpeg.exe"))
    };
    for (const QString &candidate : candidates) {
        if (QFileInfo(candidate).isFile())
            return candidate;
    }
    const QString configuredExecutable = QStandardPaths::findExecutable(configured);
    return configuredExecutable.isEmpty()
        ? QStandardPaths::findExecutable(QStringLiteral("ffmpeg")) : configuredExecutable;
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

void FileHelper::requestVideoPreview(const QString &path, bool background)
{
    const QFileInfo videoInfo(path);
    if (!videoInfo.isFile())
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
    if (m_previewOutputPaths.key(outputPath))
        return;
    if (QFileInfo(outputPath).size() > 0) {
        emit videoPreviewReady(videoInfo.absoluteFilePath(), QUrl::fromLocalFile(outputPath).toString());
        return;
    }
    // An album can request many covers at once. Keep the main player's preview responsive.
    if (background && m_previewProcesses.size() >= MaxBackgroundPreviews) {
        if (!m_pendingPreviewPaths.contains(videoInfo.absoluteFilePath()))
            m_pendingPreviewPaths.append(videoInfo.absoluteFilePath());
        return;
    }
    const QString ffmpeg = resolveFfmpeg();
    if (ffmpeg.isEmpty())
        return;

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
        if (exitStatus == QProcess::NormalExit && exitCode == 0 && QFileInfo(outputPath).size() > 0)
            emit videoPreviewReady(videoPath, QUrl::fromLocalFile(outputPath).toString());
        removePreviewProcess(process);
    });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            removePreviewProcess(process);
    });
    process->start();
}

void FileHelper::requestTimelineThumbnails(const QString &path, qint64 durationMs)
{
    const QFileInfo video(path);
    const QString ffmpeg = resolveFfmpeg();
    if (!video.isFile() || durationMs <= 0 || ffmpeg.isEmpty())
        return;
    const QByteArray key = QCryptographicHash::hash(
        (video.absoluteFilePath().toCaseFolded() + QLatin1Char('|') + QString::number(video.size())
         + QLatin1Char('|') + QString::number(video.lastModified().toMSecsSinceEpoch())
         + QLatin1Char('|') + QString::number(durationMs)).toUtf8(),
        QCryptographicHash::Sha256).toHex().left(24);
    const QString directory = QDir(QStandardPaths::writableLocation(QStandardPaths::TempLocation))
        .filePath(QStringLiteral("VideoAnnotation/timeline/") + QString::fromLatin1(key));
    if (!QDir().mkpath(directory))
        return;
    const auto images = [directory]() {
        QStringList urls;
        const QStringList files = QDir(directory).entryList({QStringLiteral("frame-*.jpg")}, QDir::Files, QDir::Name);
        for (const QString &file : files)
            urls.append(QUrl::fromLocalFile(QDir(directory).filePath(file)).toString());
        return urls;
    };
    if (images().size() == 12) {
        emit timelineThumbnailsReady(video.absoluteFilePath(), durationMs, images());
        return;
    }
    for (QProcess *active : m_thumbnailProcesses) {
        if (active->property("thumbnailDirectory").toString() == directory)
            return;
    }
    const QDir thumbnailDir(directory);
    const QStringList incomplete = thumbnailDir.entryList({QStringLiteral("frame-*.jpg")}, QDir::Files);
    for (const QString &file : incomplete)
        QFile::remove(thumbnailDir.filePath(file));
    auto *process = new QProcess(this);
    process->setProperty("thumbnailDirectory", directory);
    m_thumbnailProcesses.append(process);
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    QStringList paths{QFileInfo(ffmpeg).absolutePath(), runtimeFfmpegLibraryDirectory(),
                      environment.value(QStringLiteral("PATH"))};
    environment.insert(QStringLiteral("PATH"), paths.join(QDir::listSeparator()));
    process->setProcessEnvironment(environment);
    process->setProgram(ffmpeg);
    process->setArguments({QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
        QStringLiteral("-y"), QStringLiteral("-i"), video.absoluteFilePath(),
        QStringLiteral("-vf"), QStringLiteral("fps=%1,scale=200:112:force_original_aspect_ratio=decrease")
            .arg(12000.0 / durationMs, 0, 'f', 8),
        QStringLiteral("-frames:v"), QStringLiteral("12"), QStringLiteral("-q:v"), QStringLiteral("4"),
        QDir(directory).filePath(QStringLiteral("frame-%02d.jpg"))});
    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, process, images, video, durationMs](int code, QProcess::ExitStatus status) {
        m_thumbnailProcesses.removeAll(process);
        process->deleteLater();
        if (status == QProcess::NormalExit && code == 0)
            emit timelineThumbnailsReady(video.absoluteFilePath(), durationMs, images());
    });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            m_thumbnailProcesses.removeAll(process);
            process->deleteLater();
        }
    });
    process->start();
}

void FileHelper::prepareVideoForPlayback(const QString &path, bool reportErrors)
{
    const QFileInfo videoInfo(path);
    if (!videoInfo.isFile()) {
        if (reportErrors)
            emit videoPlaybackFailed(path, QStringLiteral("视频文件不存在或无法访问。"));
        return;
    }

    const QString ffprobe = resolveFfprobe();
    if (ffprobe.isEmpty() || resolveFfmpeg().isEmpty()) {
        if (reportErrors)
            emit videoPlaybackFailed(videoInfo.absoluteFilePath(),
                QStringLiteral("找不到 FFmpeg 或 FFprobe，请在运行设置中配置。"));
        return;
    }

    for (QProcess *activeProcess : m_playbackProbeProcesses) {
        if (m_playbackProbePaths.value(activeProcess) == videoInfo.absoluteFilePath()) {
            if (reportErrors)
                m_playbackProbeReportErrors[activeProcess] = true;
            return;
        }
    }

    auto *process = new QProcess(this);
    m_playbackProbeProcesses.append(process);
    m_playbackProbePaths.insert(process, videoInfo.absoluteFilePath());
    m_playbackProbeReportErrors.insert(process, reportErrors);
    process->setProgram(ffprobe);
    process->setArguments({
        QStringLiteral("-v"), QStringLiteral("error"),
        QStringLiteral("-select_streams"), QStringLiteral("v:0"),
        QStringLiteral("-show_entries"), QStringLiteral("stream=codec_name,profile,pix_fmt"),
        QStringLiteral("-of"), QStringLiteral("json"),
        videoInfo.absoluteFilePath()
    });
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    QStringList pathEntries = environment.value(QStringLiteral("PATH")).split(
        QDir::listSeparator(), Qt::SkipEmptyParts);
    const QString runtimeDirectory = runtimeFfmpegLibraryDirectory();
    if (!runtimeDirectory.isEmpty() && !pathEntries.contains(runtimeDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(runtimeDirectory);
    const QString executableDirectory = QFileInfo(ffprobe).absolutePath();
    if (!pathEntries.contains(executableDirectory, Qt::CaseInsensitive))
        pathEntries.prepend(executableDirectory);
    environment.insert(QStringLiteral("PATH"), pathEntries.join(QDir::listSeparator()));
    process->setProcessEnvironment(environment);
    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, process](int, QProcess::ExitStatus) { finishPlaybackProbe(process); });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            finishPlaybackProbe(process);
    });
    process->start();
}

void FileHelper::finishPlaybackProbe(QProcess *process)
{
    if (!m_playbackProbePaths.contains(process))
        return;
    const QString videoPath = m_playbackProbePaths.take(process);
    const bool reportErrors = m_playbackProbeReportErrors.take(process);
    m_playbackProbeProcesses.removeAll(process);
    const QJsonDocument result = QJsonDocument::fromJson(process->readAllStandardOutput());
    const QJsonArray streams = result.object().value(QStringLiteral("streams")).toArray();
    const bool success = process->error() != QProcess::FailedToStart
        && process->exitStatus() == QProcess::NormalExit && process->exitCode() == 0
        && !streams.isEmpty();
    if (!success) {
        if (reportErrors) {
            QString reason = QString::fromLocal8Bit(process->readAllStandardError()).trimmed();
            if (reason.isEmpty())
                reason = QStringLiteral("无法读取视频编码信息，请检查 FFprobe 和视频文件。");
            emit videoPlaybackFailed(videoPath, reason);
        }
        process->deleteLater();
        return;
    }
    const QJsonObject stream = streams.first().toObject();
    const QString codec = stream.value(QStringLiteral("codec_name")).toString();
    const QString codecProfile = stream.value(QStringLiteral("profile")).toString();
    const QString pixelFormat = stream.value(QStringLiteral("pix_fmt")).toString();
    const bool nonStandardH264 = codec.compare(QStringLiteral("h264"), Qt::CaseInsensitive) == 0
        && (codecProfile.contains(QStringLiteral("High 10"), Qt::CaseInsensitive)
            || pixelFormat.contains(QStringLiteral("10")));
    if (codec.compare(QStringLiteral("hevc"), Qt::CaseInsensitive) == 0
        || codec.compare(QStringLiteral("h265"), Qt::CaseInsensitive) == 0
        || nonStandardH264) {
        startPlaybackTranscode(videoPath);
    } else if (reportErrors) {
        emit videoPlaybackFailed(videoPath, QStringLiteral("系统无法播放此视频编码：%1").arg(codec));
    }
    process->deleteLater();
}

namespace {
QFileInfo playbackCacheFile(const QFileInfo &videoInfo)
{
    const QByteArray hash = QCryptographicHash::hash(
        (QStringLiteral("v3|") + QDir::cleanPath(videoInfo.absoluteFilePath()).toCaseFolded() + QLatin1Char('|')
         + QString::number(videoInfo.size()) + QLatin1Char('|')
         + QString::number(videoInfo.lastModified().toMSecsSinceEpoch())).toUtf8(),
        QCryptographicHash::Sha256).toHex().left(24);
    const QString playbackDirectory = QDir(
        QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
        .filePath(QStringLiteral("playback-cache"));
    return QFileInfo(QDir(playbackDirectory), QString::fromLatin1(hash) + QStringLiteral(".mp4"));
}
}

QString FileHelper::cachedPlaybackUrl(const QUrl &source) const
{
    const QFileInfo videoInfo(source.toLocalFile());
    if (!videoInfo.isFile())
        return {};
    const QFileInfo cache = playbackCacheFile(videoInfo);
    return cache.isFile() && cache.size() > 0 ? QUrl::fromLocalFile(cache.filePath()).toString() : QString();
}

void FileHelper::startPlaybackTranscode(const QString &path)
{
    const QFileInfo videoInfo(path);
    const QString ffmpeg = resolveFfmpeg();
    if (!videoInfo.isFile() || ffmpeg.isEmpty()) {
        emit videoPlaybackFailed(path, QStringLiteral("找不到视频文件或 FFmpeg。"));
        return;
    }

    const QFileInfo cache = playbackCacheFile(videoInfo);
    if (!QDir().mkpath(cache.absolutePath())) {
        emit videoPlaybackFailed(path, QStringLiteral("无法创建视频播放缓存目录。"));
        return;
    }

    const QString outputPath = cache.filePath();
    if (cache.isFile() && cache.size() > 0) {
        emit videoPlaybackReady(videoInfo.absoluteFilePath(), QUrl::fromLocalFile(outputPath).toString());
        return;
    }
    if (cache.isFile() && !QFile::remove(outputPath)) {
        emit videoPlaybackFailed(path, QStringLiteral("无法更新视频播放缓存文件。"));
        return;
    }
    for (QProcess *activeProcess : m_playbackProcesses) {
        if (activeProcess && m_playbackOutputPaths.value(activeProcess) == outputPath) {
            emit videoPlaybackPreparing(videoInfo.absoluteFilePath());
            return;
        }
    }
    QTemporaryFile temporaryFile(outputPath + QStringLiteral(".XXXXXX.mp4"));
    temporaryFile.setAutoRemove(false);
    if (!temporaryFile.open()) {
        emit videoPlaybackFailed(path, QStringLiteral("无法创建视频播放缓存文件。"));
        return;
    }
    const QString temporaryPath = temporaryFile.fileName();
    temporaryFile.close();
    emit videoPlaybackPreparing(videoInfo.absoluteFilePath());

    auto *process = new QProcess(this);
    m_playbackProcesses.append(process);
    m_playbackSourcePaths.insert(process, videoInfo.absoluteFilePath());
    m_playbackOutputPaths.insert(process, outputPath);
    m_playbackTemporaryPaths.insert(process, temporaryPath);
    m_playbackErrors.insert(process, QString());
    process->setProgram(ffmpeg);
    process->setArguments({
        QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
        QStringLiteral("-y"), QStringLiteral("-i"), videoInfo.absoluteFilePath(),
        QStringLiteral("-map"), QStringLiteral("0:v:0"), QStringLiteral("-map"),
        QStringLiteral("0:a?"), QStringLiteral("-c:v"), QStringLiteral("libx264"),
        QStringLiteral("-preset"), QStringLiteral("veryfast"),
        QStringLiteral("-vf"), QStringLiteral("pad=ceil(iw/2)*2:ceil(ih/2)*2"),
        QStringLiteral("-crf"), QStringLiteral("23"), QStringLiteral("-pix_fmt"),
        QStringLiteral("yuv420p"), QStringLiteral("-c:a"), QStringLiteral("aac"),
        QStringLiteral("-movflags"), QStringLiteral("+faststart"), temporaryPath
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
    if (!m_playbackSourcePaths.contains(process))
        return;
    const QString sourcePath = m_playbackSourcePaths.value(process);
    const QString outputPath = m_playbackOutputPaths.value(process);
    const QString temporaryPath = m_playbackTemporaryPaths.take(process);
    QString errorText = m_playbackErrors.take(process).trimmed();
    const bool converted = process->error() != QProcess::FailedToStart
        && process->exitStatus() == QProcess::NormalExit && process->exitCode() == 0
        && QFileInfo(temporaryPath).isFile() && QFileInfo(temporaryPath).size() > 0;
    if (converted && !QFileInfo(outputPath).isFile())
        QFile::rename(temporaryPath, outputPath);
    if (converted && QFileInfo(outputPath).isFile() && QFileInfo(outputPath).size() > 0) {
        emit videoPlaybackReady(sourcePath, QUrl::fromLocalFile(outputPath).toString());
    } else {
        if (errorText.isEmpty() && process->error() == QProcess::FailedToStart)
            errorText = process->errorString();
        emit videoPlaybackFailed(sourcePath, errorText.isEmpty()
            ? QStringLiteral("FFmpeg 无法生成此视频的兼容播放副本。") : errorText);
    }
    QFile::remove(temporaryPath);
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
    m_playbackErrors.remove(process);
    process->deleteLater();
    while (!m_pendingPreviewPaths.isEmpty() && m_previewProcesses.size() < MaxBackgroundPreviews)
        requestVideoPreview(m_pendingPreviewPaths.takeFirst(), true);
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
    const QString configured = m_ffprobeExecutable.isEmpty()
        ? QSettings().value(QStringLiteral("inference/ffprobeExecutable")).toString()
        : m_ffprobeExecutable;
    const QStringList candidates{
        configured,
        QDir(appDirectory).filePath(QStringLiteral("bin/ffprobe.exe")),
        QDir(appDirectory).filePath(QStringLiteral("runtime/inference-env/Library/bin/ffprobe.exe")),
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
            .filePath(QStringLiteral("inference-env/Library/bin/ffprobe.exe"))
    };
    for (const QString &candidate : candidates) {
        if (QFileInfo(candidate).isFile())
            return candidate;
    }
    const QString configuredExecutable = QStandardPaths::findExecutable(configured);
    return configuredExecutable.isEmpty()
        ? QStandardPaths::findExecutable(QStringLiteral("ffprobe")) : configuredExecutable;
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

void FileHelper::requestFrameTimes(const QUrl &source)
{
    if (m_frameTimesProcess) {
        if (m_frameTimesSource == source)
            return;
        auto *previous = m_frameTimesProcess;
        m_frameTimesProcess = nullptr;
        disconnect(previous, nullptr, this, nullptr);
        connect(previous, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                previous, &QObject::deleteLater);
        if (previous->state() == QProcess::NotRunning)
            previous->deleteLater();
        else
            previous->kill();
    }

    const QString ffprobe = resolveFfprobe();
    if (ffprobe.isEmpty() || !QFileInfo(source.toLocalFile()).isFile()) {
        emit frameTimesReady(source, {});
        return;
    }

    auto *process = new QProcess(this);
    m_frameTimesProcess = process;
    m_frameTimesSource = source;
    process->setProgram(ffprobe);
    process->setArguments({
        QStringLiteral("-v"), QStringLiteral("error"),
        QStringLiteral("-select_streams"), QStringLiteral("v:0"),
        QStringLiteral("-show_frames"),
        QStringLiteral("-show_entries"), QStringLiteral("frame=best_effort_timestamp_time:frame_side_data="),
        QStringLiteral("-of"), QStringLiteral("default=noprint_wrappers=1:nokey=1"),
        source.toLocalFile()
    });
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    QStringList paths{QFileInfo(ffprobe).absolutePath()};
    const QString runtimePath = runtimeFfmpegLibraryDirectory();
    if (!runtimePath.isEmpty())
        paths.append(runtimePath);
    paths.append(environment.value(QStringLiteral("PATH")));
    environment.insert(QStringLiteral("PATH"), paths.join(QDir::listSeparator()));
    process->setProcessEnvironment(environment);

    auto finish = [this, source, process](bool ok) {
        QVariantList timestamps;
        if (ok) {
            const QList<QByteArray> output = process->readAllStandardOutput().split('\n');
            double first = 0.0;
            for (const auto &line : output) {
                bool valid = false;
                const double seconds = line.trimmed().toDouble(&valid);
                if (!valid)
                    continue;
                if (timestamps.isEmpty())
                    first = seconds;
                const qint64 time = qRound64((seconds - first) * 1000.0);
                if (timestamps.isEmpty() || time > timestamps.constLast().toLongLong())
                    timestamps.append(time);
            }
        }
        m_frameTimesProcess = nullptr;
        process->deleteLater();
        emit frameTimesReady(source, timestamps);
    };
    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [finish](int code, QProcess::ExitStatus status) {
        finish(status == QProcess::NormalExit && code == 0);
    });
    connect(process, &QProcess::errorOccurred, this, [finish](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart)
            finish(false);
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

QString annotationDirectoryKey(const QString &directoryPath)
{
    const QFileInfo info(directoryPath);
    const QString canonical = info.canonicalFilePath();
    return QDir::cleanPath(QDir::fromNativeSeparators(
        canonical.isEmpty() ? info.absoluteFilePath() : canonical)).toCaseFolded();
}

QString annotationFilePathForKey(const QString &videoKey, const QString &directory)
{
    const QString appData = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    const QByteArray hash = QCryptographicHash::hash(videoKey.toUtf8(),
                                                      QCryptographicHash::Sha256).toHex();
    return QDir(appData).filePath(QStringLiteral("%1/%2.json")
                                      .arg(directory, QString::fromLatin1(hash)));
}

QString resultTimelineKey(const QString &videoPath, const QString &resultDirectory)
{
    return annotationVideoKey(videoPath) + QStringLiteral("\nanalysis-result:") +
           annotationDirectoryKey(resultDirectory);
}

QString loadAnnotationDataForKey(const QString &videoKey, const QString &directory,
                                 const QString &field)
{
    if (videoKey.trimmed().isEmpty())
        return QString();
    QFile file(annotationFilePathForKey(videoKey, directory));
    if (!file.open(QIODevice::ReadOnly))
        return QString();
    QJsonParseError error;
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll(), &error);
    if (error.error != QJsonParseError::NoError || !document.isObject())
        return QString();
    const QJsonObject root = document.object();
    if (root.value(QStringLiteral("version")).toInt() != 1 ||
        root.value(QStringLiteral("videoPath")).toString() != videoKey ||
        !root.value(field).isObject())
        return QString();
    return QString::fromUtf8(QJsonDocument(root.value(field).toObject())
                                 .toJson(QJsonDocument::Compact));
}

bool saveAnnotationDataForKey(const QString &videoKey, const QString &directory,
                              const QString &field, const QString &annotationsJson)
{
    if (videoKey.trimmed().isEmpty())
        return false;
    QJsonParseError error;
    const QJsonDocument annotations = QJsonDocument::fromJson(annotationsJson.toUtf8(), &error);
    if (error.error != QJsonParseError::NoError || !annotations.isObject())
        return false;

    const QString filePath = annotationFilePathForKey(videoKey, directory);
    if (!QDir().mkpath(QFileInfo(filePath).absolutePath()))
        return false;
    QJsonObject root;
    root.insert(QStringLiteral("version"), 1);
    root.insert(QStringLiteral("videoPath"), videoKey);
    root.insert(field, annotations.object());
    QSaveFile file(filePath);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    if (file.write(QJsonDocument(root).toJson(QJsonDocument::Compact)) < 0)
        return false;
    return file.commit();
}

QString loadAnnotationData(const QString &videoPath, const QString &directory,
                           const QString &field)
{
    if (videoPath.trimmed().isEmpty())
        return QString();
    return loadAnnotationDataForKey(annotationVideoKey(videoPath), directory, field);
}

bool saveAnnotationData(const QString &videoPath, const QString &directory,
                        const QString &field, const QString &annotationsJson)
{
    if (videoPath.trimmed().isEmpty())
        return false;
    return saveAnnotationDataForKey(annotationVideoKey(videoPath), directory, field,
                                    annotationsJson);
}

}

QString FileHelper::loadUserAnnotations(const QString &videoPath) const
{
    return loadAnnotationData(videoPath, QStringLiteral("UserAnnotations"), QStringLiteral("strokesByFrame"));
}

bool FileHelper::saveUserAnnotations(const QString &videoPath, const QString &json) const
{
    return saveAnnotationData(videoPath, QStringLiteral("UserAnnotations"), QStringLiteral("strokesByFrame"), json);
}

QString FileHelper::loadTimelineEdits(const QString &videoPath) const
{
    return loadAnnotationData(videoPath, QStringLiteral("TimelineEdits"), QStringLiteral("tracks"));
}

bool FileHelper::saveTimelineEdits(const QString &videoPath, const QString &json) const
{
    return saveAnnotationData(videoPath, QStringLiteral("TimelineEdits"), QStringLiteral("tracks"), json);
}

QString FileHelper::loadTimelineEditsForResult(const QString &videoPath,
                                               const QString &resultDirectory) const
{
    if (videoPath.trimmed().isEmpty() || resultDirectory.trimmed().isEmpty())
        return loadTimelineEdits(videoPath);

    const QString edits = loadAnnotationDataForKey(resultTimelineKey(videoPath, resultDirectory),
                                                   QStringLiteral("TimelineEdits"),
                                                   QStringLiteral("tracks"));
    return edits.isEmpty() ? loadTimelineEdits(videoPath) : edits;
}

bool FileHelper::saveTimelineEditsForResult(const QString &videoPath,
                                            const QString &resultDirectory,
                                            const QString &json) const
{
    if (videoPath.trimmed().isEmpty() || resultDirectory.trimmed().isEmpty())
        return saveTimelineEdits(videoPath, json);

    return saveAnnotationDataForKey(resultTimelineKey(videoPath, resultDirectory),
                                    QStringLiteral("TimelineEdits"),
                                    QStringLiteral("tracks"), json);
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

namespace {
QString masterShotRoot(const FileHelper &helper)
{
    const QString root = QDir(helper.defaultSnapshotDir()).filePath(QStringLiteral("大师镜头"));
    // The uninstaller advances the library only on explicit data removal.
    // Existing exports stay in place, outside the new library's directory scan.
    const uint generation = QSettings().value(QStringLiteral("videoLibrary/masterShotGeneration"), 0).toUInt();
    return generation == 0 ? root : QDir(root).filePath(QStringLiteral("镜头库-%1").arg(generation));
}
}

QString FileHelper::masterShotDirectory(const QString &videoPath) const
{
    if (videoPath.isEmpty())
        return {};
    const QByteArray key = QCryptographicHash::hash(annotationVideoKey(videoPath).toUtf8(),
                                                   QCryptographicHash::Sha256).toHex().left(12);
    const QString album = QFileInfo(videoPath).completeBaseName().left(80)
        + QLatin1Char('-') + QString::fromLatin1(key);
    return QDir(masterShotRoot(*this)).filePath(album);
}

namespace {
bool isMasterShotFolder(const FileHelper &helper, const QString &path)
{
    const QFileInfo folder(path);
    const QString root = QFileInfo(masterShotRoot(helper)).canonicalFilePath();
    return folder.isDir() && !folder.isSymLink() && !root.isEmpty()
        && QString::compare(QFileInfo(folder.canonicalFilePath()).absolutePath(), root,
                            Qt::CaseInsensitive) == 0;
}

bool isMasterShotFile(const FileHelper &helper, const QFileInfo &file)
{
    const QString suffix = file.suffix().toLower();
    return file.isFile() && !file.isSymLink()
        && (suffix == QStringLiteral("png") || suffix == QStringLiteral("mp4"))
        && isMasterShotFolder(helper, file.absolutePath());
}

QString masterShotMetadataKey(const QString &path)
{
    const QByteArray key = QCryptographicHash::hash(
        QDir::cleanPath(QFileInfo(path).absoluteFilePath()).toCaseFolded().toUtf8(),
        QCryptographicHash::Sha256).toHex();
    return QStringLiteral("masterShots/") + QString::fromLatin1(key);
}

QVariantMap masterShotTiming(const QFileInfo &file)
{
    const QVariant stored = QSettings().value(masterShotMetadataKey(file.absoluteFilePath()));
    if (stored.isValid())
        return stored.toMap();

    const QString base = file.completeBaseName();
    if (file.suffix().compare(QStringLiteral("png"), Qt::CaseInsensitive) == 0) {
        static const QRegularExpression pattern(
            QStringLiteral("_(\\d+)-(\\d{2})-(\\d{2})-(\\d{3})_\\d{8}_\\d{6}(?:_\\d+)?$"));
        const QRegularExpressionMatch match = pattern.match(base);
        if (match.hasMatch()) {
            const qint64 ms = ((match.captured(1).toLongLong() * 60 + match.captured(2).toLongLong())
                               * 60 + match.captured(3).toLongLong()) * 1000
                              + match.captured(4).toLongLong();
            return {{QStringLiteral("startMs"), ms}, {QStringLiteral("endMs"), -1}};
        }
    } else {
        static const QRegularExpression pattern(QStringLiteral("_(\\d+)-(\\d+)(?:_\\d+)?$"));
        const QRegularExpressionMatch match = pattern.match(base);
        if (match.hasMatch())
            return {{QStringLiteral("startMs"), match.captured(1).toLongLong()},
                    {QStringLiteral("endMs"), match.captured(2).toLongLong()}};
    }
    return {{QStringLiteral("startMs"), -1}, {QStringLiteral("endMs"), -1}};
}
}

QVariantList FileHelper::masterShotItems(const QString &directory) const
{
    QVariantList items;
    if (!isMasterShotFolder(*this, directory))
        return items;
    const QFileInfoList files = QDir(directory).entryInfoList(QDir::Files | QDir::NoSymLinks,
                                                               QDir::Time | QDir::Name);
    for (const QFileInfo &file : files) {
        if (!isMasterShotFile(*this, file))
            continue;
        const QVariantMap timing = masterShotTiming(file);
        items.append(QVariantMap{
            {QStringLiteral("name"), file.completeBaseName()},
            {QStringLiteral("path"), file.absoluteFilePath()},
            {QStringLiteral("url"), QUrl::fromLocalFile(file.absoluteFilePath())},
            {QStringLiteral("isVideo"), file.suffix().compare(QStringLiteral("mp4"), Qt::CaseInsensitive) == 0},
            {QStringLiteral("startMs"), timing.value(QStringLiteral("startMs"), -1)},
            {QStringLiteral("endMs"), timing.value(QStringLiteral("endMs"), -1)}
        });
    }
    return items;
}

QVariantList FileHelper::masterShotFolders(const QStringList &videoPaths) const
{
    QVariantList folders;
    QSet<QString> knownDirectories;
    for (const QString &path : videoPaths) {
        if (path.isEmpty())
            continue;
        const QString directory = masterShotDirectory(path);
        const QString key = QDir::cleanPath(directory).toCaseFolded();
        if (knownDirectories.contains(key))
            continue;
        knownDirectories.insert(key);
        folders.append(QVariantMap{
            {QStringLiteral("name"), QFileInfo(path).fileName()},
            {QStringLiteral("videoPath"), path},
            {QStringLiteral("directory"), directory},
            {QStringLiteral("count"), masterShotItems(directory).size()}
        });
    }

    const QFileInfoList savedFolders = QDir(masterShotRoot(*this)).entryInfoList(
        QDir::Dirs | QDir::NoDotAndDotDot | QDir::NoSymLinks, QDir::Name);
    for (const QFileInfo &folder : savedFolders) {
        const QString directory = folder.absoluteFilePath();
        const int count = masterShotItems(directory).size();
        if (knownDirectories.contains(QDir::cleanPath(directory).toCaseFolded()) || count == 0)
            continue;
        QString name = folder.fileName();
        name.remove(QRegularExpression(QStringLiteral("-[0-9a-fA-F]{12}$")));
        folders.append(QVariantMap{{QStringLiteral("name"), name},
                                   {QStringLiteral("videoPath"), QString()},
                                   {QStringLiteral("directory"), directory},
                                   {QStringLiteral("count"), count}});
    }
    return folders;
}

QString FileHelper::renameMasterShot(const QString &path, const QString &name) const
{
    const QFileInfo source(path);
    if (!isMasterShotFile(*this, source))
        return QStringLiteral("找不到该大师镜头文件。");
    const QString trimmed = name.trimmed();
    static const QRegularExpression invalid(QStringLiteral("[\\\\/:*?\"<>|\\x00-\\x1f]"));
    static const QRegularExpression reserved(QStringLiteral("^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\\..*)?$"),
                                              QRegularExpression::CaseInsensitiveOption);
    if (trimmed.isEmpty() || trimmed == QStringLiteral(".") || trimmed == QStringLiteral("..")
            || trimmed.endsWith(QLatin1Char('.')) || invalid.match(trimmed).hasMatch()
            || reserved.match(trimmed).hasMatch())
        return QStringLiteral("请输入有效的文件名，不能包含 \\ / : * ? \" < > |。");
    const QString target = QDir(source.absolutePath()).filePath(trimmed + QLatin1Char('.') + source.suffix());
    if (source.absoluteFilePath() == target)
        return {};
    if (QFileInfo::exists(target))
        return QStringLiteral("已存在同名文件。");

    QSettings settings;
    const QString oldKey = masterShotMetadataKey(source.absoluteFilePath());
    const QString newKey = masterShotMetadataKey(target);
    settings.setValue(newKey, masterShotTiming(source));
    settings.sync();
    if (settings.status() != QSettings::NoError)
        return QStringLiteral("无法保存镜头时间信息。");
    if (!QFile::rename(source.absoluteFilePath(), target)) {
        settings.remove(newKey);
        return QStringLiteral("无法重命名文件，请检查文件是否正在使用。");
    }
    if (oldKey != newKey)
        settings.remove(oldKey);
    return {};
}

QString FileHelper::deleteMasterShot(const QString &path) const
{
    const QFileInfo file(path);
    if (!isMasterShotFile(*this, file))
        return QStringLiteral("找不到该大师镜头文件。");
    if (!QFile::remove(file.absoluteFilePath()))
        return QStringLiteral("无法删除文件，请检查文件是否正在使用。");
    QSettings().remove(masterShotMetadataKey(file.absoluteFilePath()));
    return {};
}

void FileHelper::saveMasterClip(const QString &videoPath, const QUrl &source, qint64 startMs, qint64 endMs)
{
    if (m_masterClipProcess) {
        emit masterClipFailed(QStringLiteral("已有片段正在保存。"));
        return;
    }
    const QString ffmpeg = resolveFfmpeg();
    if (videoPath.isEmpty() || !QFileInfo(source.toLocalFile()).isFile() || ffmpeg.isEmpty()
            || startMs < 0 || endMs <= startMs) {
        emit masterClipFailed(QStringLiteral("找不到视频文件、FFmpeg 或片段时间无效。"));
        return;
    }
    const QString directory = masterShotDirectory(videoPath);
    if (!QDir().mkpath(directory)) {
        emit masterClipFailed(QStringLiteral("无法创建大师镜头文件夹。"));
        return;
    }
    const QString name = QFileInfo(videoPath).completeBaseName().left(80)
        + QStringLiteral("_%1-%2").arg(startMs).arg(endMs);
    QString outputPath = QDir(directory).filePath(name + QStringLiteral(".mp4"));
    for (int i = 2; QFileInfo::exists(outputPath); ++i)
        outputPath = QDir(directory).filePath(name + QStringLiteral("_%1.mp4").arg(i));
    QTemporaryFile temporary(QDir(directory).filePath(QStringLiteral(".clip-XXXXXX.mp4")));
    if (!temporary.open()) {
        emit masterClipFailed(QStringLiteral("无法创建片段文件。"));
        return;
    }
    const QString temporaryPath = temporary.fileName();
    temporary.setAutoRemove(false);
    temporary.close();
    auto *process = new QProcess(this);
    m_masterClipProcess = process;
    process->setProperty("temporaryPath", temporaryPath);
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    QStringList paths{QFileInfo(ffmpeg).absolutePath(), runtimeFfmpegLibraryDirectory(),
                      environment.value(QStringLiteral("PATH"))};
    environment.insert(QStringLiteral("PATH"), paths.join(QDir::listSeparator()));
    process->setProcessEnvironment(environment);
    process->setProgram(ffmpeg);
    process->setArguments({QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
        QStringLiteral("-y"), QStringLiteral("-ss"), QString::number(startMs / 1000.0, 'f', 3),
        QStringLiteral("-i"), source.toLocalFile(), QStringLiteral("-t"), QString::number((endMs - startMs) / 1000.0, 'f', 3),
        QStringLiteral("-map"), QStringLiteral("0:v:0"), QStringLiteral("-map"), QStringLiteral("0:a:0?"),
        QStringLiteral("-vf"), QStringLiteral("pad=ceil(iw/2)*2:ceil(ih/2)*2"),
        QStringLiteral("-c:v"), QStringLiteral("libx264"), QStringLiteral("-pix_fmt"), QStringLiteral("yuv420p"),
        QStringLiteral("-c:a"), QStringLiteral("aac"), QStringLiteral("-movflags"), QStringLiteral("+faststart"), temporaryPath});
    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, process, temporaryPath, outputPath](int code, QProcess::ExitStatus status) {
        m_masterClipProcess = nullptr;
        process->deleteLater();
        if (status == QProcess::NormalExit && code == 0 && QFileInfo(temporaryPath).size() > 0
                && QFile::rename(temporaryPath, outputPath)) {
            emit masterClipSaved(QDir::toNativeSeparators(outputPath));
        } else {
            QFile::remove(temporaryPath);
            emit masterClipFailed(QStringLiteral("无法导出视频片段，请检查 FFmpeg 和磁盘空间。"));
        }
    });
    connect(process, &QProcess::errorOccurred, this, [this, process, temporaryPath](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            m_masterClipProcess = nullptr;
            QFile::remove(temporaryPath);
            process->deleteLater();
            emit masterClipFailed(QStringLiteral("无法启动 FFmpeg。"));
        }
    });
    process->start();
}

void FileHelper::saveMasterShot(const QString &videoPath, const QUrl &source, qint64 positionMs)
{
    if (m_masterShotProcess)
        return;

    const QString ffmpeg = resolveFfmpeg();
    if (videoPath.isEmpty() || !QFileInfo(source.toLocalFile()).isFile() || ffmpeg.isEmpty()) {
        emit masterShotFailed(QStringLiteral("找不到视频文件或 FFmpeg。"));
        return;
    }

    const QString directory = masterShotDirectory(videoPath);
    if (!QDir().mkpath(directory)) {
        emit masterShotFailed(QStringLiteral("无法创建大师镜头文件夹。"));
        return;
    }
    const QString suggested = QFileInfo(suggestSnapshotPath(videoPath, positionMs)).completeBaseName();
    QString outputPath = QDir(directory).filePath(suggested + QStringLiteral(".png"));
    for (int i = 2; QFileInfo::exists(outputPath); ++i)
        outputPath = QDir(directory).filePath(suggested + QStringLiteral("_%1.png").arg(i));

    auto *process = new QProcess(this);
    m_masterShotProcess = process;
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    QStringList paths{QFileInfo(ffmpeg).absolutePath()};
    const QString runtimePath = runtimeFfmpegLibraryDirectory();
    if (!runtimePath.isEmpty())
        paths.append(runtimePath);
    paths.append(environment.value(QStringLiteral("PATH")));
    environment.insert(QStringLiteral("PATH"), paths.join(QDir::listSeparator()));
    process->setProcessEnvironment(environment);
    process->setProgram(ffmpeg);
    process->setArguments({
        QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
        QStringLiteral("-ss"), QString::number(qMax<qint64>(0, positionMs * 1000 - 500) / 1000000.0, 'f', 6),
        QStringLiteral("-i"), source.toLocalFile(),
        QStringLiteral("-map"), QStringLiteral("0:v:0"),
        QStringLiteral("-frames:v"), QStringLiteral("1"),
        QStringLiteral("-c:v"), QStringLiteral("png"),
        QStringLiteral("-f"), QStringLiteral("image2pipe"), QStringLiteral("pipe:1")
    });
    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, process, outputPath](int code, QProcess::ExitStatus status) {
        const QByteArray png = process->readAllStandardOutput();
        m_masterShotProcess = nullptr;
        process->deleteLater();
        if (status != QProcess::NormalExit || code != 0 || !png.startsWith("\x89PNG\r\n\x1a\n")) {
            emit masterShotFailed(QStringLiteral("无法解码当前帧。"));
            return;
        }
        QSaveFile output(outputPath);
        if (!output.open(QIODevice::WriteOnly) || output.write(png) != png.size() || !output.commit()) {
            emit masterShotFailed(QStringLiteral("无法写入大师镜头图片。"));
            return;
        }
        emit masterShotSaved(QDir::toNativeSeparators(outputPath));
    });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            m_masterShotProcess = nullptr;
            process->deleteLater();
            emit masterShotFailed(QStringLiteral("无法启动 FFmpeg。"));
        }
    });
    process->start();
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
