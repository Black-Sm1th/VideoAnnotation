#include "InferenceController.h"

#include <QCryptographicHash>
#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcessEnvironment>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSettings>
#include <QStandardPaths>
#include <QThread>
#include <QTemporaryDir>
#include <QUrl>
#ifdef Q_OS_WIN
#include <windows.h>
#endif
#include <algorithm>
#include <cmath>

namespace {
QString normalizedPath(const QString &path)
{
    const QString trimmed = path.trimmed();
    return trimmed.isEmpty() ? QString() : QDir::cleanPath(QDir::fromNativeSeparators(trimmed));
}

QString readTextFile(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return QString();
    return QString::fromUtf8(file.readAll()).trimmed();
}

bool readTimestampFile(const QString &path, QStringList *timestamps, QString *errorMessage)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        *errorMessage = QStringLiteral("无法读取保留的逐帧时间戳文件：%1").arg(path);
        return false;
    }
    const QStringList lines = QString::fromUtf8(file.readAll()).split(
        QRegularExpression(QStringLiteral("[\\r\\n]+")), Qt::SkipEmptyParts);
    qint64 previousMs = -1;
    for (int i = 0; i < lines.size(); ++i) {
        bool valid = false;
        const qint64 milliseconds = lines.at(i).trimmed().toLongLong(&valid);
        if (!valid || milliseconds < previousMs) {
            *errorMessage = QStringLiteral("保留的逐帧时间戳文件无效：%1").arg(path);
            return false;
        }
        previousMs = milliseconds;
        timestamps->append(QString::number(milliseconds));
    }
    return true;
}

QString stableVideoPath(const QString &path)
{
    const QFileInfo info(path);
    const QString canonical = info.canonicalFilePath();
    const QString absolute = canonical.isEmpty() ? info.absoluteFilePath() : canonical;
    return QDir::cleanPath(QDir::fromNativeSeparators(absolute)).toCaseFolded();
}

QString videoResultsRoot(const QString &videoPath)
{
    const QString appData = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    const QByteArray pathHash = QCryptographicHash::hash(
        normalizedPath(videoPath).toUtf8(), QCryptographicHash::Sha256).toHex().left(16);
    return QDir(appData).filePath(
        QStringLiteral("AIResults/%1").arg(QString::fromLatin1(pathHash)));
}

QJsonArray stringListToJson(const QStringList &values)
{
    QJsonArray result;
    for (const QString &value : values)
        result.append(value);
    return result;
}

bool jsonStringList(const QJsonValue &value, QStringList *result)
{
    if (!value.isArray())
        return false;
    const QJsonArray array = value.toArray();
    result->clear();
    result->reserve(array.size());
    for (const QJsonValue &entry : array) {
        if (!entry.isString())
            return false;
        result->append(entry.toString());
    }
    return true;
}

QString segmentationPresence(const QImage &image)
{
    // Match the 11 class colors defined by the delivered model's class_mapping.py.
    static const QRgb colors[] = {
        qRgb(0, 0, 0), qRgb(255, 51, 51), qRgb(255, 102, 51),
        qRgb(255, 153, 51), qRgb(255, 187, 51), qRgb(255, 238, 51),
        qRgb(221, 255, 51), qRgb(255, 174, 174), qRgb(170, 255, 51),
        qRgb(51, 153, 255), qRgb(153, 51, 255)
    };
    bool present[11] = {};
    const QImage rgbImage = image.convertToFormat(QImage::Format_RGB32);
    for (int y = 0; y < rgbImage.height(); ++y) {
        const QRgb *line = reinterpret_cast<const QRgb *>(rgbImage.constScanLine(y));
        for (int x = 0; x < rgbImage.width(); ++x) {
            for (int classId = 1; classId < 11; ++classId) {
                if (line[x] == colors[classId]) {
                    present[classId] = true;
                    break;
                }
            }
        }
    }
    QStringList ids;
    for (int classId = 1; classId < 11; ++classId) {
        if (present[classId])
            ids << QString::number(classId);
    }
    return ids.join(QLatin1Char(' '));
}

bool saveJsonFile(const QString &path, const QJsonObject &object)
{
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    if (file.write(QJsonDocument(object).toJson(QJsonDocument::Indented)) < 0)
        return false;
    return file.commit();
}
}

class AnalysisResultLoader : public QThread
{
public:
    explicit AnalysisResultLoader(QObject *parent = nullptr)
        : QThread(parent)
    {
    }

    QString videoPath;
    QString resultDirectory;
    QString errorMessage;
    QStringList frameUrls;
    QStringList timestamps;
    QStringList segmentationRows;
    QStringList actions;
    QStringList phases;

protected:
    void run() override
    {
        if (isInterruptionRequested())
            return;
        const QFileInfo sourceVideo(videoPath);
        const QDir runDirectory(resultDirectory);
        const QString hashDirectory = QFileInfo(runDirectory.absolutePath()).absolutePath();
        const QString appResultsRoot = QDir(QStandardPaths::writableLocation(
            QStandardPaths::AppDataLocation)).filePath(QStringLiteral("AIResults"));
        if (!sourceVideo.isFile() || !runDirectory.exists() ||
            QDir(QFileInfo(hashDirectory).absolutePath()).absolutePath() !=
                QDir(appResultsRoot).absolutePath()) {
            errorMessage = QStringLiteral("分析结果目录或原视频不可用。");
            return;
        }

        QFile manifestFile(runDirectory.filePath(QStringLiteral("analysis.json")));
        if (!manifestFile.open(QIODevice::ReadOnly)) {
            errorMessage = QStringLiteral("无法读取分析结果索引。");
            return;
        }
        QJsonParseError parseError;
        const QJsonDocument document = QJsonDocument::fromJson(manifestFile.readAll(), &parseError);
        manifestFile.close();
        if (parseError.error != QJsonParseError::NoError || !document.isObject()) {
            errorMessage = QStringLiteral("分析结果索引格式无效。");
            return;
        }
        const QJsonObject manifest = document.object();
        if (manifest.value(QStringLiteral("videoPath")).toString() !=
                stableVideoPath(videoPath) ||
            manifest.value(QStringLiteral("resultDirectory")).toString() !=
                QFileInfo(runDirectory.absolutePath()).fileName() ||
            (manifest.value(QStringLiteral("sourceVideoPath")).isString() &&
             stableVideoPath(manifest.value(QStringLiteral("sourceVideoPath")).toString()) !=
                 stableVideoPath(videoPath))) {
            errorMessage = QStringLiteral("该分析结果与所选视频不匹配。");
            return;
        }
        const QJsonValue expectedSize = manifest.value(QStringLiteral("videoSize"));
        const QJsonValue expectedModified = manifest.value(QStringLiteral("videoModifiedMs"));
        if ((expectedSize.isDouble() && expectedSize.toVariant().toLongLong() != sourceVideo.size()) ||
            (expectedModified.isDouble() && expectedModified.toVariant().toLongLong() !=
             sourceVideo.lastModified().toMSecsSinceEpoch())) {
            errorMessage = QStringLiteral("原视频已更改，此分析结果与当前文件不匹配。");
            return;
        }

        if (!jsonStringList(manifest.value(QStringLiteral("timestampsMs")), &timestamps) ||
            !jsonStringList(manifest.value(QStringLiteral("actionRows")), &actions) ||
            !jsonStringList(manifest.value(QStringLiteral("phaseRows")), &phases) ||
            timestamps.isEmpty() || timestamps.size() != actions.size() ||
            timestamps.size() != phases.size()) {
            errorMessage = QStringLiteral("分析结果中的时间戳、动作和阶段数据不完整。");
            return;
        }
        QStringList savedSegmentation;
        const bool hasSegmentation = jsonStringList(
            manifest.value(QStringLiteral("segmentationRows")), &savedSegmentation) &&
            savedSegmentation.size() == timestamps.size();
        const QString labelDirectory = runDirectory.filePath(QStringLiteral("label"));
        const QString actionDirectory = runDirectory.filePath(QStringLiteral("action"));
        const QString phaseDirectory = runDirectory.filePath(QStringLiteral("phase"));
        const QStringList labelNames = QDir(labelDirectory).entryList(
            QStringList() << QStringLiteral("*.png"), QDir::Files, QDir::Name);
        if (labelNames.size() != timestamps.size()) {
            errorMessage = QStringLiteral("分割图片数量与分析记录不一致。");
            return;
        }

        frameUrls.reserve(labelNames.size());
        segmentationRows.reserve(labelNames.size());
        for (int i = 0; i < labelNames.size(); ++i) {
            if (isInterruptionRequested()) {
                frameUrls.clear();
                segmentationRows.clear();
                return;
            }
            const QString labelPath = QDir(labelDirectory).filePath(labelNames.at(i));
            const QString stem = QFileInfo(labelNames.at(i)).completeBaseName();
            const QString actionPath = QDir(actionDirectory).filePath(stem + QStringLiteral(".txt"));
            const QString phasePath = QDir(phaseDirectory).filePath(stem + QStringLiteral(".txt"));
            const QString actionText = readTextFile(actionPath);
            const QString phaseText = readTextFile(phasePath);
            if (!QFileInfo::exists(labelPath) || actionText.isEmpty() || phaseText.isEmpty() ||
                actionText != actions.at(i) || phaseText != phases.at(i)) {
                frameUrls.clear();
                segmentationRows.clear();
                errorMessage = QStringLiteral("第 %1 帧分析文件缺失或与索引不一致。").arg(i + 1);
                return;
            }
            frameUrls << QUrl::fromLocalFile(labelPath).toString();
            // Avoid decoding hundreds of PNG masks while a user clicks a history item.
            segmentationRows << (hasSegmentation ? savedSegmentation.at(i) : QString());
        }
    }
};

InferenceController::InferenceController(QObject *parent)
    : QObject(parent)
{
    const QString appDirectory = QCoreApplication::applicationDirPath();
    const QString defaultModelRoot = QDir(appDirectory).filePath(
        QStringLiteral("model/raft_slot_end_to_end"));
    QSettings settings;
    settings.remove(QStringLiteral("inference/modelRoot"));
    const double configuredFrameRate = settings.value(
        QStringLiteral("inference/frameRate"), 1.0).toDouble();
    if (std::isfinite(configuredFrameRate) && configuredFrameRate >= 0.001 && configuredFrameRate <= 60.0)
        m_frameRate = configuredFrameRate;
    m_modelRoot = defaultModelRoot;
    const QString bundledRuntimeRoot = QDir(appDirectory).filePath(
        QStringLiteral("runtime/inference-env"));
    const QString runtimeRoot = QFileInfo::exists(
        QDir(bundledRuntimeRoot).filePath(QStringLiteral("python.exe")))
            ? bundledRuntimeRoot : QString();
    const QString defaultPython = QDir(runtimeRoot).filePath(
        QStringLiteral("python.exe"));
    const QString bundledFfmpeg = QDir(appDirectory).filePath(
        QStringLiteral("bin/ffmpeg.exe"));
    const QString bundledFfprobe = QDir(appDirectory).filePath(
        QStringLiteral("bin/ffprobe.exe"));
    const QString runtimeFfmpeg = QDir(bundledRuntimeRoot).filePath(
        QStringLiteral("Library/bin/ffmpeg.exe"));
    const QString runtimeFfprobe = QDir(bundledRuntimeRoot).filePath(
        QStringLiteral("Library/bin/ffprobe.exe"));
    const QString localRuntimeRoot = QDir(QStandardPaths::writableLocation(
        QStandardPaths::AppLocalDataLocation)).filePath(QStringLiteral("inference-env"));
    const QString localRuntimePython = QDir(localRuntimeRoot).filePath(
        QStringLiteral("python.exe"));
    // Prefer the managed inference environment over an older manually configured
    // system Python. This prevents incompatible packages (for example NumPy 2
    // with an OpenCV build compiled against NumPy 1) from breaking inference.
    const QString preferredBundledPython = QFileInfo::exists(defaultPython)
        ? defaultPython
        : (QFileInfo::exists(localRuntimePython) ? localRuntimePython : QString());
    const QString defaultFfmpeg = QDir(localRuntimeRoot).filePath(
        QStringLiteral("Library/bin/ffmpeg.exe"));
    const QString defaultFfprobe = QDir(localRuntimeRoot).filePath(
        QStringLiteral("Library/bin/ffprobe.exe"));
    m_pythonExecutable = preferredBundledPython.isEmpty()
        ? settings.value(QStringLiteral("inference/pythonExecutable"),
                         QStringLiteral("python")).toString()
        : preferredBundledPython;
    const QString preferredFfmpeg = QFileInfo::exists(bundledFfmpeg) ? bundledFfmpeg
        : (QFileInfo::exists(runtimeFfmpeg) ? runtimeFfmpeg
            : (QFileInfo::exists(defaultFfmpeg) ? defaultFfmpeg : QString()));
    const QString preferredFfprobe = QFileInfo::exists(bundledFfprobe) ? bundledFfprobe
        : (QFileInfo::exists(runtimeFfprobe) ? runtimeFfprobe
            : (QFileInfo::exists(defaultFfprobe) ? defaultFfprobe : QString()));
    const QString configuredFfmpeg = settings.value(
        QStringLiteral("inference/ffmpegExecutable")).toString();
    const QString configuredFfprobe = settings.value(
        QStringLiteral("inference/ffprobeExecutable")).toString();
    // Always prefer the copy shipped beside the application. Older settings may
    // point at a system FFmpeg or a stale top-level copy whose DLLs are missing.
    m_ffmpegExecutable = !preferredFfmpeg.isEmpty()
        ? preferredFfmpeg
        : (QFileInfo(configuredFfmpeg).isFile() ? configuredFfmpeg : QStringLiteral("ffmpeg"));
    m_ffprobeExecutable = !preferredFfprobe.isEmpty()
        ? preferredFfprobe
        : (QFileInfo(configuredFfprobe).isFile() ? configuredFfprobe : QStringLiteral("ffprobe"));

    connect(&m_process, &QProcess::readyReadStandardOutput,
            this, &InferenceController::readProcessOutput);
    connect(&m_process, &QProcess::readyReadStandardError,
            this, &InferenceController::readProcessOutput);
    connect(&m_process, &QProcess::errorOccurred,
            this, &InferenceController::handleProcessError);
    connect(&m_process,
            QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &InferenceController::handleProcessFinished);
}

void InferenceController::removeJob(InferenceController *job)
{
    if (!job || !m_jobs.removeOne(QPointer<InferenceController>(job)))
        return;
    emit activeJobCountChanged();
    if (m_jobs.isEmpty()) {
        emit runningChanged();
        setStatusText(QStringLiteral("空闲"));
    } else {
        setStatusText(QStringLiteral("正在分析 %1 个视频").arg(m_jobs.size()));
    }
    job->deleteLater();
}

InferenceController::~InferenceController()
{
    const QList<QPointer<InferenceController>> jobs = m_jobs;
    m_jobs.clear();
    for (const QPointer<InferenceController> &job : jobs) {
        if (job)
            delete job.data();
    }
    for (const QPointer<QThread> &loader : m_analysisLoadThreads) {
        if (loader && loader->isRunning()) {
            loader->requestInterruption();
            loader->wait();
        }
        if (loader)
            delete loader.data();
    }
    if (m_process.state() != QProcess::NotRunning) {
        m_process.kill();
        m_process.waitForFinished(3000);
    }
    delete m_workDir;
}

void InferenceController::setPythonExecutable(const QString &path)
{
    const QString value = path.trimmed();
    if (m_pythonExecutable == value)
        return;
    m_pythonExecutable = value;
    QSettings().setValue(QStringLiteral("inference/pythonExecutable"), value);
    emit pythonExecutableChanged();
}

void InferenceController::setFfmpegExecutable(const QString &path)
{
    const QString value = path.trimmed();
    if (m_ffmpegExecutable == value)
        return;
    m_ffmpegExecutable = value;
    QSettings().setValue(QStringLiteral("inference/ffmpegExecutable"), value);
    emit ffmpegExecutableChanged();
}

void InferenceController::setFfprobeExecutable(const QString &path)
{
    const QString value = path.trimmed();
    if (m_ffprobeExecutable == value)
        return;
    m_ffprobeExecutable = value;
    QSettings().setValue(QStringLiteral("inference/ffprobeExecutable"), value);
    emit ffprobeExecutableChanged();
}

void InferenceController::setFrameRate(double framesPerSecond)
{
    if (!std::isfinite(framesPerSecond) || framesPerSecond < 0.001 || framesPerSecond > 60.0 ||
        qFuzzyCompare(m_frameRate, framesPerSecond))
        return;
    m_frameRate = framesPerSecond;
    QSettings().setValue(QStringLiteral("inference/frameRate"), m_frameRate);
    emit frameRateChanged();
}

bool InferenceController::validateModelRoot(QString *errorMessage) const
{
    const QDir root(m_modelRoot);
    if (m_modelRoot.isEmpty() || !root.exists()) {
        *errorMessage = QStringLiteral("程序目录中的模型工程不完整，请确认 model/raft_slot_end_to_end 文件夹已随程序一起分发。");
        return false;
    }

    const QStringList requiredFiles{
        QStringLiteral("pre.py"),
        QStringLiteral("model/model.py"),
        QStringLiteral("dataset.py"),
        QStringLiteral("inference_dataset.py"),
        QStringLiteral("class_mapping.py"),
        QStringLiteral("utils.py"),
        QStringLiteral("third_party/raft/core/raft.py"),
        QStringLiteral("weights/raft-things.pth"),
        QStringLiteral("weights/resnet18-5c106cde.pth"),
        QStringLiteral("checkpoints/best_action_model.pth.tar")
    };
    QStringList missing;
    for (const QString &relativePath : requiredFiles) {
        if (!QFileInfo::exists(root.filePath(relativePath)))
            missing << relativePath;
    }
    const bool hasPhaseCheckpoint =
        QFileInfo::exists(root.filePath(QStringLiteral("checkpoints/best_phase_finetuned_stable.pth.tar"))) ||
        QFileInfo::exists(root.filePath(QStringLiteral("checkpoints/best_phase.pth.tar")));
    if (!hasPhaseCheckpoint)
        missing << QStringLiteral("checkpoints/best_phase_finetuned_stable.pth.tar (或 best_phase.pth.tar)");
    if (!QFileInfo::exists(root.filePath(QStringLiteral("checkpoints/best_model.ckpt"))))
        missing << QStringLiteral("checkpoints/best_model.ckpt");

    if (!missing.isEmpty()) {
        *errorMessage = QStringLiteral("模型工程不完整，缺少以下文件：\n%1")
                            .arg(missing.join(QStringLiteral("\n")));
        return false;
    }
    return true;
}

bool InferenceController::loadExistingAnalysis(const QString &videoPath)
{
    const QString normalizedVideo = normalizedPath(videoPath);
    if (!QFileInfo(normalizedVideo).isFile())
        return false;

    const QString resultsRoot = videoResultsRoot(normalizedVideo);
    QString resultDirectory;
    QStringList frameUrls;
    QStringList timestampsMs;
    QStringList segmentationRows;
    QStringList actionRows;
    QStringList phaseRows;

    QFile latestFile(QDir(resultsRoot).filePath(QStringLiteral("latest.json")));
    if (latestFile.open(QIODevice::ReadOnly)) {
        QJsonParseError parseError;
        const QJsonDocument latest = QJsonDocument::fromJson(latestFile.readAll(), &parseError);
        latestFile.close();
        if (parseError.error == QJsonParseError::NoError && latest.isObject()) {
            const QJsonObject manifest = latest.object();
            if (manifest.value(QStringLiteral("videoPath")).toString() == stableVideoPath(normalizedVideo)) {
                const QFileInfo videoInfo(normalizedVideo);
                const QJsonValue expectedSize = manifest.value(QStringLiteral("videoSize"));
                const QJsonValue expectedModified = manifest.value(QStringLiteral("videoModifiedMs"));
                const bool sourceMatches =
                    (!expectedSize.isDouble() || expectedSize.toVariant().toLongLong() == videoInfo.size()) &&
                    (!expectedModified.isDouble() ||
                     expectedModified.toVariant().toLongLong() == videoInfo.lastModified().toMSecsSinceEpoch());
                QStringList savedTimestamps;
                QStringList savedActions;
                QStringList savedPhases;
                const QString runName = manifest.value(QStringLiteral("resultDirectory")).toString();
                if (sourceMatches && !runName.isEmpty() && QFileInfo(runName).fileName() == runName &&
                    jsonStringList(manifest.value(QStringLiteral("timestampsMs")), &savedTimestamps) &&
                    jsonStringList(manifest.value(QStringLiteral("actionRows")), &savedActions) &&
                    jsonStringList(manifest.value(QStringLiteral("phaseRows")), &savedPhases)) {
                    QStringList savedSegmentation;
                    const bool hasSavedSegmentation = jsonStringList(
                        manifest.value(QStringLiteral("segmentationRows")), &savedSegmentation);
                    const QString runDirectory = QDir(resultsRoot).filePath(runName);
                    const QString labelDirectory = QDir(runDirectory).filePath(QStringLiteral("label"));
                    const QString actionDirectory = QDir(runDirectory).filePath(QStringLiteral("action"));
                    const QString phaseDirectory = QDir(runDirectory).filePath(QStringLiteral("phase"));
                    const QStringList labelNames = QDir(labelDirectory).entryList(
                        QStringList() << QStringLiteral("*.png"), QDir::Files, QDir::Name);
                    if (!labelNames.isEmpty() && labelNames.size() == savedTimestamps.size() &&
                        labelNames.size() == savedActions.size() && labelNames.size() == savedPhases.size()) {
                        bool complete = true;
                        for (int i = 0; i < labelNames.size(); ++i) {
                            const QString stem = QFileInfo(labelNames.at(i)).completeBaseName();
                            const QString labelPath = QDir(labelDirectory).filePath(labelNames.at(i));
                            const QString actionPath = QDir(actionDirectory).filePath(stem + QStringLiteral(".txt"));
                            const QString phasePath = QDir(phaseDirectory).filePath(stem + QStringLiteral(".txt"));
                            const QImage labelImage(labelPath);
                            if (!QFileInfo::exists(labelPath) || labelImage.isNull() || !QFileInfo::exists(actionPath) ||
                                !QFileInfo::exists(phasePath) || readTextFile(actionPath) != savedActions.at(i) ||
                                readTextFile(phasePath) != savedPhases.at(i)) {
                                complete = false;
                                break;
                            }
                            frameUrls << QUrl::fromLocalFile(labelPath).toString();
                            segmentationRows << (hasSavedSegmentation && i < savedSegmentation.size()
                                                 ? savedSegmentation.at(i)
                                                 : segmentationPresence(labelImage));
                        }
                        if (complete) {
                            resultDirectory = runDirectory;
                            timestampsMs = savedTimestamps;
                            if (hasSavedSegmentation && savedSegmentation.size() == frameUrls.size())
                                segmentationRows = savedSegmentation;
                            actionRows = savedActions;
                            phaseRows = savedPhases;
                        } else {
                            frameUrls.clear();
                            segmentationRows.clear();
                        }
                    }
                }
            }
        }
    }

    // Older releases stored results in this same video-path-hash directory,
    // before they wrote latest.json. The directory key binds these runs to
    // this video, so reuse its newest complete result without scanning any
    // shared or unmarked cache directories.
    if (frameUrls.isEmpty()) {
        const QStringList runNames = QDir(resultsRoot).entryList(
            QStringList() << QStringLiteral("run_*"),
            QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
        for (int runIndex = runNames.size() - 1; runIndex >= 0; --runIndex) {
            const QString runDirectory = QDir(resultsRoot).filePath(runNames.at(runIndex));
            const QString labelDirectory = QDir(runDirectory).filePath(QStringLiteral("label"));
            const QString actionDirectory = QDir(runDirectory).filePath(QStringLiteral("action"));
            const QString phaseDirectory = QDir(runDirectory).filePath(QStringLiteral("phase"));
            const QStringList labelNames = QDir(labelDirectory).entryList(
                QStringList() << QStringLiteral("*.png"), QDir::Files, QDir::Name);
            if (labelNames.isEmpty())
                continue;

            QStringList candidateFrames;
            QStringList candidateSegmentation;
            QStringList candidateTimestamps;
            QStringList candidateActions;
            QStringList candidatePhases;
            bool complete = true;
            for (const QString &name : labelNames) {
                const QString stem = QFileInfo(name).completeBaseName();
                const QString labelPath = QDir(labelDirectory).filePath(name);
                const QString actionPath = QDir(actionDirectory).filePath(stem + QStringLiteral(".txt"));
                const QString phasePath = QDir(phaseDirectory).filePath(stem + QStringLiteral(".txt"));
                const QString actionText = readTextFile(actionPath);
                const QString phaseText = readTextFile(phasePath);
                if (!QFileInfo::exists(labelPath) || !QFileInfo::exists(actionPath) ||
                    !QFileInfo::exists(phasePath) || actionText.isEmpty() || phaseText.isEmpty()) {
                    complete = false;
                    break;
                }
                candidateFrames << QUrl::fromLocalFile(labelPath).toString();
                candidateSegmentation << segmentationPresence(QImage(labelPath));
                candidateActions << actionText;
                candidatePhases << phaseText;
            }
            if (!complete)
                continue;

            const QString timestampPath = QDir(runDirectory).filePath(
                QStringLiteral("frame_timestamps.csv"));
            if (QFileInfo::exists(timestampPath)) {
                QString timestampError;
                if (!readTimestampFile(timestampPath, &candidateTimestamps, &timestampError) ||
                    candidateTimestamps.size() != labelNames.size())
                    candidateTimestamps.clear();
            }
            resultDirectory = runDirectory;
            frameUrls = candidateFrames;
            segmentationRows = candidateSegmentation;
            timestampsMs = candidateTimestamps;
            actionRows = candidateActions;
            phaseRows = candidatePhases;
            break;
        }
    }

    if (frameUrls.isEmpty())
        return false;

    emit existingAnalysisLoaded(normalizedVideo, frameUrls, timestampsMs, segmentationRows,
                                actionRows, phaseRows, resultDirectory);
    return true;
}

QVariantList InferenceController::analysisHistory() const
{
    QVariantList history;
    const QString appData = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    const QString resultsRoot = QDir(appData).filePath(QStringLiteral("AIResults"));
    QDirIterator it(resultsRoot, QStringList() << QStringLiteral("analysis.json"),
                    QDir::Files, QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString indexPath = it.next();
        QFile file(indexPath);
        if (!file.open(QIODevice::ReadOnly))
            continue;
        QJsonParseError parseError;
        const QJsonDocument document = QJsonDocument::fromJson(file.readAll(), &parseError);
        file.close();
        if (parseError.error != QJsonParseError::NoError || !document.isObject())
            continue;
        const QJsonObject manifest = document.object();
        const QString stablePath = manifest.value(QStringLiteral("videoPath")).toString();
        const QString savedSourcePath = manifest.value(QStringLiteral("sourceVideoPath")).toString();
        const QString videoPath = savedSourcePath.isEmpty() ? stablePath : savedSourcePath;
        const QFileInfo sourceVideo(videoPath);
        const QString runName = manifest.value(QStringLiteral("resultDirectory")).toString();
        const QString runDirectory = QFileInfo(indexPath).absolutePath();
        const QString hashDirectory = QFileInfo(runDirectory).absolutePath();
        const QString appResultsRoot = QDir(appData).filePath(QStringLiteral("AIResults"));
        QFile latestFile(QDir(hashDirectory).filePath(QStringLiteral("latest.json")));
        if (!latestFile.open(QIODevice::ReadOnly))
            continue;
        QJsonParseError latestError;
        const QJsonDocument latestDocument = QJsonDocument::fromJson(
            latestFile.readAll(), &latestError);
        latestFile.close();
        if (latestError.error != QJsonParseError::NoError || !latestDocument.isObject() ||
            latestDocument.object().value(QStringLiteral("videoPath")).toString() != stablePath)
            continue;
        if (videoPath.isEmpty() || !sourceVideo.isFile() || runName.isEmpty() ||
            QFileInfo(runName).fileName() != runName || QFileInfo(runDirectory).fileName() != runName ||
            QDir(QFileInfo(hashDirectory).absolutePath()).absolutePath() !=
                QDir(appResultsRoot).absolutePath() ||
            stablePath != stableVideoPath(sourceVideo.absoluteFilePath()))
            continue;
        const qint64 expectedSize = static_cast<qint64>(
            manifest.value(QStringLiteral("videoSize")).toDouble(-1));
        const qint64 expectedModified = static_cast<qint64>(
            manifest.value(QStringLiteral("videoModifiedMs")).toDouble(-1));
        if ((expectedSize >= 0 && expectedSize != sourceVideo.size()) ||
            (expectedModified >= 0 && expectedModified !=
             sourceVideo.lastModified().toMSecsSinceEpoch()))
            continue;
        QStringList timestamps;
        QStringList actions;
        QStringList phases;
        if (!jsonStringList(manifest.value(QStringLiteral("timestampsMs")), &timestamps) ||
            !jsonStringList(manifest.value(QStringLiteral("actionRows")), &actions) ||
            !jsonStringList(manifest.value(QStringLiteral("phaseRows")), &phases) ||
            timestamps.isEmpty() || timestamps.size() != actions.size() ||
            timestamps.size() != phases.size())
            continue;
        const QString labelDirectory = QDir(runDirectory).filePath(QStringLiteral("label"));
        const QStringList labels = QDir(labelDirectory).entryList(
            QStringList() << QStringLiteral("*.png"), QDir::Files, QDir::Name);
        if (labels.size() != timestamps.size())
            continue;
        bool complete = true;
        for (const QString &labelName : labels) {
            const QString stem = QFileInfo(labelName).completeBaseName();
            const QString labelPath = QDir(labelDirectory).filePath(labelName);
            const QString actionPath = QDir(runDirectory).filePath(
                QStringLiteral("action/%1.txt").arg(stem));
            const QString phasePath = QDir(runDirectory).filePath(
                QStringLiteral("phase/%1.txt").arg(stem));
            if (!QFileInfo::exists(labelPath) || !QFileInfo::exists(actionPath) ||
                !QFileInfo::exists(phasePath)) {
                complete = false;
                break;
            }
        }
        if (!complete)
            continue;
        QVariantMap item;
        item.insert(QStringLiteral("videoPath"), sourceVideo.absoluteFilePath());
        item.insert(QStringLiteral("videoName"), sourceVideo.fileName());
        item.insert(QStringLiteral("resultDirectory"), QDir(runDirectory).absolutePath());
        item.insert(QStringLiteral("frameCount"), labels.size());
        item.insert(QStringLiteral("createdMs"),
                    static_cast<qint64>(manifest.value(QStringLiteral("createdMs")).toDouble(
                        QFileInfo(indexPath).lastModified().toMSecsSinceEpoch())));
        item.insert(QStringLiteral("frameRate"),
                    manifest.value(QStringLiteral("frameRate")).toDouble(1.0));
        history.append(item);
    }
    std::sort(history.begin(), history.end(), [](const QVariant &left, const QVariant &right) {
        return left.toMap().value(QStringLiteral("createdMs")).toLongLong() >
               right.toMap().value(QStringLiteral("createdMs")).toLongLong();
    });
    return history;
}

bool InferenceController::loadAnalysisResult(const QString &videoPath, const QString &resultDirectory)
{
    const QString normalizedVideo = normalizedPath(videoPath);
    if (normalizedVideo.isEmpty() || resultDirectory.trimmed().isEmpty())
        return false;

    // Result validation touches hundreds of files and used to decode every PNG
    // on the GUI thread. Keep all disk access off the UI thread so history clicks
    // stay responsive even for long videos.
    const quint64 requestId = ++m_analysisLoadRequestId;
    auto *loader = new AnalysisResultLoader(this);
    loader->videoPath = normalizedVideo;
    loader->resultDirectory = QDir::cleanPath(resultDirectory);
    m_analysisLoadThreads.append(loader);
    connect(loader, &QThread::finished, this, [this, loader, requestId, normalizedVideo]() {
        m_analysisLoadThreads.removeAll(QPointer<QThread>(loader));
        if (requestId == m_analysisLoadRequestId) {
            if (loader->errorMessage.isEmpty()) {
                emit existingAnalysisLoaded(normalizedVideo, loader->frameUrls, loader->timestamps,
                                            loader->segmentationRows, loader->actions, loader->phases,
                                            loader->resultDirectory);
            } else {
                emit analysisLoadFailed(loader->errorMessage);
            }
        }
        loader->deleteLater();
    });
    loader->start();
    return true;
}

QString InferenceController::resolveExecutable(const QString &configured,
                                               const QString &fallbackName) const
{
    const QString appDirectory = QCoreApplication::applicationDirPath();
    const QString appName = QFileInfo(fallbackName).fileName();
    const QStringList bundledCandidates{
        QDir(appDirectory).filePath(QStringLiteral("bin/") + appName + QStringLiteral(".exe")),
        QDir(appDirectory).filePath(QStringLiteral("runtime/inference-env/Library/bin/") + appName + QStringLiteral(".exe")),
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
            .filePath(QStringLiteral("inference-env/Library/bin/") + appName + QStringLiteral(".exe"))
    };
    for (const QString &candidate : bundledCandidates) {
        if (QFileInfo(candidate).isFile())
            return candidate;
    }

    const QString value = configured.trimmed();
    const QFileInfo info(value);
    if (!value.isEmpty()
        && !(info.isAbsolute() || value.contains(QLatin1Char('/')) || value.contains(QLatin1Char('\\')))) {
        const QString onPath = QStandardPaths::findExecutable(value);
        if (!onPath.isEmpty())
            return onPath;
    } else if (!value.isEmpty() && info.isFile()) {
        return info.absoluteFilePath();
    }

    const QStringList candidates{
        QDir(QFileInfo(m_pythonExecutable).absolutePath())
            .filePath(QStringLiteral("Library/bin/") + appName + QStringLiteral(".exe")),
        QDir(QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation))
            .filePath(QStringLiteral("inference-env/Library/bin/") + appName + QStringLiteral(".exe"))
    };
    for (const QString &candidate : candidates) {
        if (QFileInfo(candidate).isFile())
            return candidate;
    }
    return QStandardPaths::findExecutable(fallbackName);
}

bool InferenceController::start(const QString &videoPath)
{
    if (m_isWorker) {
        return startSingleJob(videoPath);
    }

    const QString normalizedVideo = normalizedPath(videoPath);
    if (normalizedVideo.isEmpty() || !QFileInfo(normalizedVideo).isFile()) {
        emit inferenceFailed(QStringLiteral("找不到所选视频文件：%1").arg(videoPath));
        return false;
    }
    for (const QPointer<InferenceController> &job : m_jobs) {
        if (job && job->m_jobVideoPath == normalizedVideo) {
            emit inferenceFailed(QStringLiteral("该视频已经在分析中。"));
            return false;
        }
    }

    auto *job = new InferenceController(this);
    job->m_isWorker = true;
    job->m_jobVideoPath = normalizedVideo;
    job->m_frameRate = m_frameRate;
    job->m_pythonExecutable = m_pythonExecutable;
    job->m_ffmpegExecutable = m_ffmpegExecutable;
    job->m_ffprobeExecutable = m_ffprobeExecutable;
    m_jobs.append(job);
    emit activeJobCountChanged();
    if (m_jobs.size() == 1)
        emit runningChanged();
    emit taskStatusChanged(normalizedVideo, QStringLiteral("正在准备分析…"));

    connect(job, &InferenceController::statusTextChanged, this, [this, job]() {
        if (!job) return;
        emit taskStatusChanged(job->m_jobVideoPath, job->statusText());
        setStatusText(QStringLiteral("正在分析 %1 个视频：%2")
                          .arg(m_jobs.size())
                          .arg(QFileInfo(job->m_jobVideoPath).fileName() + QStringLiteral(" — ") + job->statusText()));
    });
    connect(job, &InferenceController::analysisHistoryChanged, this, [this]() {
        emit analysisHistoryChanged();
    });
    connect(job, &InferenceController::diagnosticPathChanged, this, [this, job]() {
        if (!job) return;
        m_diagnosticPath = job->diagnosticPath();
        emit diagnosticPathChanged();
    });
    connect(job, &InferenceController::inferenceSucceeded, this,
            [this, job](const QString &path, const QStringList &frames, const QStringList &timestamps,
                        const QStringList &segmentation, const QStringList &actions,
                        const QStringList &phases, const QString &resultDirectory) {
        emit inferenceSucceeded(path, frames, timestamps, segmentation, actions, phases, resultDirectory);
        removeJob(job);
    });
    connect(job, &InferenceController::inferenceTaskFailed, this,
            [this, job](const QString &, const QString &message) {
        emit inferenceTaskFailed(job ? job->m_jobVideoPath : QString(), message);
        removeJob(job);
    });
    connect(job, &InferenceController::inferenceFailed, this,
            [this, job](const QString &message) {
        emit inferenceTaskFailed(job ? job->m_jobVideoPath : QString(), message);
        removeJob(job);
    });
    connect(job, &InferenceController::resultFolderReady, this,
            [this, job](const QString &resultDirectory, const QString &previewUrl,
                        int frameCount, const QString &summary) {
        emit inferenceTaskPreviewReady(job ? job->m_jobVideoPath : QString(),
                                       resultDirectory, previewUrl, frameCount, summary);
        removeJob(job);
    });
    connect(job, &InferenceController::inferenceTaskPreviewReady, this,
            [this, job](const QString &, const QString &resultDirectory, const QString &previewUrl,
                        int frameCount, const QString &summary) {
        emit inferenceTaskPreviewReady(job ? job->m_jobVideoPath : QString(),
                                       resultDirectory, previewUrl, frameCount, summary);
        removeJob(job);
    });

    return job->startSingleJob(normalizedVideo);
}

bool InferenceController::startSingleJob(const QString &videoPath)
{
    if (m_running || m_process.state() != QProcess::NotRunning)
        return false;

    if (!std::isfinite(m_frameRate) || m_frameRate < 0.001 || m_frameRate > 60.0) {
        emit inferenceFailed(QStringLiteral("抽帧频率必须在 0.001 到 60 帧/秒之间。"));
        return false;
    }

    m_videoPath = normalizedPath(videoPath);
    if (!QFileInfo(m_videoPath).isFile()) {
        emit inferenceFailed(QStringLiteral("找不到所选视频文件：%1").arg(videoPath));
        return false;
    }

    QString validationError;
    const bool modelReady = validateModelRoot(&validationError);
    m_modelReady = modelReady;
    m_modelValidationError = validationError;
    m_pythonPath = resolveExecutable(m_pythonExecutable, QStringLiteral("python"));
    m_ffmpegPath = resolveExecutable(m_ffmpegExecutable, QStringLiteral("ffmpeg"));
    if (m_ffmpegPath.isEmpty()) {
        emit inferenceFailed(QStringLiteral("找不到 FFmpeg。请在“运行设置”中配置 ffmpeg.exe。%1")
                                 .arg(modelReady ? QString() : QStringLiteral("\n当前模型工程也不完整：\n") + validationError));
        return false;
    }
    m_ffprobePath = resolveExecutable(m_ffprobeExecutable, QStringLiteral("ffprobe"));
    if (m_ffprobePath.isEmpty()) {
        emit inferenceFailed(QStringLiteral("找不到 FFprobe。请在“运行设置”中配置 ffprobe.exe。%1")
                                 .arg(modelReady ? QString() : QStringLiteral("\n当前模型工程也不完整：\n") + validationError));
        return false;
    }
    if (modelReady && m_pythonPath.isEmpty()) {
        emit inferenceFailed(QStringLiteral("找不到 Python。请在“运行设置”中配置已安装 PyTorch 依赖的 python.exe。"));
        return false;
    }
#ifdef Q_OS_WIN
    const QString bundledMediaDllPath = QDir(QCoreApplication::applicationDirPath())
        .filePath(QStringLiteral("bin"));
    if (QFileInfo::exists(QDir(bundledMediaDllPath).filePath(QStringLiteral("avcodec-57.dll"))))
        SetDllDirectoryW(reinterpret_cast<LPCWSTR>(QDir::toNativeSeparators(bundledMediaDllPath).utf16()));
#endif
    delete m_workDir;
    m_workDir = new QTemporaryDir(QDir::tempPath() + QStringLiteral("/VideoAnnotation-XXXXXX"));
    if (!m_workDir->isValid()) {
        delete m_workDir;
        m_workDir = nullptr;
        emit inferenceFailed(QStringLiteral("无法创建临时推理目录，请检查系统临时目录的可用空间和权限。"));
        return false;
    }
    m_workPath = m_workDir->path();
    const QByteArray pathHash = QCryptographicHash::hash(
        m_videoPath.toUtf8(), QCryptographicHash::Sha256).toHex().left(16);
    const QString caseName = QStringLiteral("case_%1").arg(QString::fromLatin1(pathHash));
    m_inputRoot = QDir(m_workPath).filePath(QStringLiteral("rgb/%1").arg(caseName));
    m_outputRoot = QDir(m_workPath).filePath(QStringLiteral("results"));
    if (!QDir().mkpath(m_inputRoot) || !QDir().mkpath(m_outputRoot)) {
        finishFailure(QStringLiteral("无法创建 RGB 帧或模型输出目录。"));
        return false;
    }

    m_log.clear();
    m_probeOutput.clear();
    m_timestampsMs.clear();
    m_lastSelectedElapsedSeconds = -1.0;
    m_workDir->setAutoRemove(false); // Preserve failed runs and their inputs for diagnosis.
    if (!m_diagnosticPath.isEmpty()) {
        m_diagnosticPath.clear();
        emit diagnosticPathChanged();
    }
    m_cancelRequested = false;
    m_stage = ProbingVideo;
    setRunning(true);
    if (!m_isWorker)
        emit taskStatusChanged(m_videoPath, QStringLiteral("正在读取视频逐帧时间戳…"));
    const QStringList arguments{
        QStringLiteral("-v"), QStringLiteral("error"),
        QStringLiteral("-select_streams"), QStringLiteral("v:0"),
        QStringLiteral("-show_frames"),
        QStringLiteral("-show_entries"), QStringLiteral("frame=best_effort_timestamp_time:frame_side_data="),
        QStringLiteral("-of"), QStringLiteral("default=noprint_wrappers=1:nokey=1"), m_videoPath
    };
    setStatusText(modelReady ? QStringLiteral("正在读取视频逐帧时间戳…")
                             : QStringLiteral("模型工程缺少文件，先抽取视频帧作为效果预览…"));
    m_process.setProgram(m_ffprobePath);
    m_process.setArguments(arguments);
    m_process.setWorkingDirectory(m_workPath);
    if (QFileInfo(m_ffprobePath).isAbsolute()) {
        QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
        QStringList pathEntries = environment.value(QStringLiteral("PATH")).split(
            QDir::listSeparator(), Qt::SkipEmptyParts);
        const QString executableDirectory = QFileInfo(m_ffprobePath).absolutePath();
        if (!pathEntries.contains(executableDirectory, Qt::CaseInsensitive))
            pathEntries.prepend(executableDirectory);
        const QString runtimeLibraryBin = QFileInfo(m_pythonPath).isAbsolute()
            ? QDir(QFileInfo(m_pythonPath).absolutePath()).filePath(QStringLiteral("Library/bin"))
            : QString();
        const QString appRuntimeLibraryBin = QDir(QCoreApplication::applicationDirPath())
            .filePath(QStringLiteral("runtime/inference-env/Library/bin"));
        if (QFileInfo(runtimeLibraryBin).isDir()
            && !pathEntries.contains(runtimeLibraryBin, Qt::CaseInsensitive))
            pathEntries.prepend(runtimeLibraryBin);
        if (QFileInfo(appRuntimeLibraryBin).isDir()
            && !pathEntries.contains(appRuntimeLibraryBin, Qt::CaseInsensitive))
            pathEntries.prepend(appRuntimeLibraryBin);
        environment.insert(QStringLiteral("PATH"), pathEntries.join(QDir::listSeparator()));
        m_process.setProcessEnvironment(environment);
    }
    m_process.start();
    return true;
}

void InferenceController::launchInference()
{
    const QDir frameDir(m_inputRoot);
    const QStringList imageNames = frameDir.entryList(
        QStringList() << QStringLiteral("*.jpg"), QDir::Files, QDir::Name);
    if (imageNames.size() < 3) {
        finishFailure(QStringLiteral("视频抽取到 %1 帧；模型至少需要 3 帧。请确认视频包含有效画面。")
                          .arg(imageNames.size()));
        return;
    }
    if (imageNames.size() != m_timestampsMs.size()) {
        finishFailure(QStringLiteral("抽取到 %1 帧，但视频时间戳有 %2 条，无法保证标注与视频帧对应。")
                          .arg(imageNames.size()).arg(m_timestampsMs.size()));
        return;
    }

    m_stage = RunningInference;
    setStatusText(QStringLiteral("已抽取 %1 帧，正在运行 RAFT-Slot 推理…").arg(imageNames.size()));
    const QStringList arguments{
        QStringLiteral("-u"), QDir(m_modelRoot).filePath(QStringLiteral("pre.py")),
        QStringLiteral("--root"), m_inputRoot,
        QStringLiteral("--ckpt_dir"), QDir(m_modelRoot).filePath(QStringLiteral("checkpoints")),
        QStringLiteral("--save_root"), m_outputRoot,
        QStringLiteral("--raft-root"), QDir(m_modelRoot).filePath(QStringLiteral("third_party/raft")),
        QStringLiteral("--raft-checkpoint"), QDir(m_modelRoot).filePath(QStringLiteral("weights/raft-things.pth"))
    };
    m_process.setProgram(m_pythonPath);
    m_process.setArguments(arguments);
    m_process.setWorkingDirectory(m_modelRoot);
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    environment.insert(QStringLiteral("PYTHONUNBUFFERED"), QStringLiteral("1"));
    environment.insert(QStringLiteral("PYTHONIOENCODING"), QStringLiteral("utf-8"));
    if (QFileInfo(m_pythonPath).isAbsolute()) {
        QStringList pathEntries = environment.value(QStringLiteral("PATH")).split(
            QDir::listSeparator(), Qt::SkipEmptyParts);
        const QString runtimeLibraryBin = QDir(QFileInfo(m_pythonPath).absolutePath())
            .filePath(QStringLiteral("Library/bin"));
        if (QFileInfo::exists(runtimeLibraryBin)
            && !pathEntries.contains(runtimeLibraryBin, Qt::CaseInsensitive))
            pathEntries.prepend(runtimeLibraryBin);
        const QString appRuntimeLibraryBin = QDir(QCoreApplication::applicationDirPath())
            .filePath(QStringLiteral("runtime/inference-env/Library/bin"));
        if (QFileInfo(appRuntimeLibraryBin).isDir()
            && !pathEntries.contains(appRuntimeLibraryBin, Qt::CaseInsensitive))
            pathEntries.prepend(appRuntimeLibraryBin);
        environment.insert(QStringLiteral("PATH"), pathEntries.join(QDir::listSeparator()));
    }
    m_process.setProcessEnvironment(environment);
    m_process.start();
}

void InferenceController::readProcessOutput()
{
    const QByteArray standardOutput = m_process.readAllStandardOutput();
    if (m_stage == ProbingVideo)
        m_probeOutput += standardOutput;
    else
        appendLog(standardOutput);
    appendLog(m_process.readAllStandardError());
    if (m_stage == RunningInference) {
        const QStringList lines = QString::fromUtf8(m_log).split(
            QRegularExpression(QStringLiteral("[\r\n]+")), Qt::SkipEmptyParts);
        if (!lines.isEmpty()) {
            QString status = lines.constLast().trimmed();
            if (status.size() > 180)
                status = status.right(180);
            setStatusText(status);
        }
    }
}

void InferenceController::handleProcessError(QProcess::ProcessError error)
{
    if (error == QProcess::FailedToStart)
        finishFailure(QStringLiteral("无法启动外部程序：%1").arg(m_process.errorString()));
}

void InferenceController::handleProcessFinished(int exitCode, QProcess::ExitStatus exitStatus)
{
    if (!m_running || m_stage == Idle)
        return;
    readProcessOutput();
    if (m_cancelRequested) {
        finishFailure(QStringLiteral("推理已取消。"));
        return;
    }
    if (exitStatus != QProcess::NormalExit || exitCode != 0) {
        const QString stageName = m_stage == ProbingVideo
                                      ? QStringLiteral("视频时间戳读取")
                                      : (m_stage == ExtractingFrames
                                             ? QStringLiteral("视频帧抽取")
                                             : QStringLiteral("模型推理"));
        QString message = QStringLiteral("%1失败（退出码 %2）。")
                              .arg(stageName).arg(exitCode);
        const QString detail = logTail();
        if (!detail.isEmpty())
            message += QStringLiteral("\n") + detail;
        finishFailure(message);
        return;
    }

    if (m_stage == ProbingVideo) {
        const QStringList timestampLines = QString::fromLatin1(m_probeOutput)
                                               .split(QRegularExpression(QStringLiteral("[\\r\\n]+")), Qt::SkipEmptyParts);
        if (timestampLines.size() < 3) {
            finishFailure(QStringLiteral("无法读取至少 3 个视频帧时间戳。请检查视频文件和 FFprobe 输出。"));
            return;
        }
        bool firstValid = false;
        const QString firstValue = timestampLines.constFirst().section(QLatin1Char(','), 0, 0).trimmed();
        const double firstSeconds = firstValue.toDouble(&firstValid);
        if (!firstValid) {
            finishFailure(QStringLiteral("视频首帧时间戳无效：%1").arg(firstValue));
            return;
        }
        qint64 previousMs = -1;
        QStringList timestampFileLines;
        timestampFileLines.reserve(timestampLines.size());
        for (int i = 0; i < timestampLines.size(); ++i) {
            bool valid = false;
            const QString timestampValue = timestampLines.at(i).section(QLatin1Char(','), 0, 0).trimmed();
            const double seconds = timestampValue.toDouble(&valid);
            if (!valid) {
                finishFailure(QStringLiteral("第 %1 帧时间戳无效：%2").arg(i + 1).arg(timestampValue));
                return;
            }
            const qint64 milliseconds = qMax<qint64>(0, qRound64((seconds - firstSeconds) * 1000.0));
            if (milliseconds < previousMs) {
                finishFailure(QStringLiteral("视频逐帧时间戳不是非递减顺序，拒绝错配分割结果。"));
                return;
            }
            previousMs = milliseconds;
            const double elapsedSeconds = qMax(0.0, seconds - firstSeconds);
            const double intervalSeconds = 1.0 / m_frameRate;
            const bool selectFrame = m_timestampsMs.isEmpty() ||
                elapsedSeconds - m_lastSelectedElapsedSeconds >= intervalSeconds - 1e-9;
            if (selectFrame) {
                m_timestampsMs << QString::number(milliseconds);
                timestampFileLines << QString::number(milliseconds);
                m_lastSelectedElapsedSeconds = elapsedSeconds;
            }
        }
        if (m_timestampsMs.size() < 3) {
            finishFailure(QStringLiteral("按当前帧率仅能抽取 %1 帧，至少需要 3 帧。请提高帧率（帧/秒）。")
                               .arg(m_timestampsMs.size()));
            return;
        }
        QFile timestampFile(QDir(m_workPath).filePath(QStringLiteral("frame_timestamps.csv")));
        if (!timestampFile.open(QIODevice::WriteOnly | QIODevice::Text) ||
            timestampFile.write((timestampFileLines.join(QLatin1Char('\n')) + QLatin1Char('\n')).toUtf8()) < 0) {
            finishFailure(QStringLiteral("无法临时保存逐帧时间戳。"));
            return;
        }
        timestampFile.close();
        const QString framePattern = QDir(m_inputRoot).filePath(QStringLiteral("%012d.jpg"));
        const QStringList arguments{
            QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
            QStringLiteral("-y"), QStringLiteral("-i"), m_videoPath,
            QStringLiteral("-map"), QStringLiteral("0:v:0"),
            QStringLiteral("-fps_mode"), QStringLiteral("passthrough"),
            // Use the same timestamp selection as the probe pass, without duplicating source frames.
            QStringLiteral("-vf"),
            QStringLiteral("select='isnan(prev_selected_t)+gte(t-prev_selected_t\\,%1)',scale=960:540")
                .arg(QString::number(1.0 / m_frameRate, 'g', 12)),
            QStringLiteral("-q:v"), QStringLiteral("2"), framePattern
        };
        m_stage = ExtractingFrames;
        setStatusText(QStringLiteral("正在按 %1 帧/秒抽取视频帧…")
                          .arg(QString::number(m_frameRate, 'g', 6)));
        m_process.setProgram(m_ffmpegPath);
        m_process.setArguments(arguments);
        if (QFileInfo(m_ffmpegPath).isAbsolute()) {
            QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
            QStringList pathEntries = environment.value(QStringLiteral("PATH")).split(
                QDir::listSeparator(), Qt::SkipEmptyParts);
            const QString executableDirectory = QFileInfo(m_ffmpegPath).absolutePath();
            if (!pathEntries.contains(executableDirectory, Qt::CaseInsensitive))
                pathEntries.prepend(executableDirectory);
            const QString runtimeLibraryBin = QFileInfo(m_pythonPath).isAbsolute()
                ? QDir(QFileInfo(m_pythonPath).absolutePath()).filePath(QStringLiteral("Library/bin"))
                : QString();
            const QString appRuntimeLibraryBin = QDir(QCoreApplication::applicationDirPath())
                .filePath(QStringLiteral("runtime/inference-env/Library/bin"));
            if (QFileInfo(runtimeLibraryBin).isDir()
                && !pathEntries.contains(runtimeLibraryBin, Qt::CaseInsensitive))
                pathEntries.prepend(runtimeLibraryBin);
            if (QFileInfo(appRuntimeLibraryBin).isDir()
                && !pathEntries.contains(appRuntimeLibraryBin, Qt::CaseInsensitive))
                pathEntries.prepend(appRuntimeLibraryBin);
            environment.insert(QStringLiteral("PATH"), pathEntries.join(QDir::listSeparator()));
            m_process.setProcessEnvironment(environment);
        }
        m_process.start();
        return;
    }

    if (m_stage == ExtractingFrames) {
        const QStringList sampledFrames = QDir(m_inputRoot).entryList(
            QStringList() << QStringLiteral("*.jpg"), QDir::Files, QDir::Name);
        if (sampledFrames.isEmpty()) {
            finishFailure(QStringLiteral("每秒抽帧没有生成任何视频帧。"));
            return;
        }
        if (sampledFrames.size() != m_timestampsMs.size()) {
            finishFailure(QStringLiteral("按所选帧率提取到 %1 帧，但时间戳匹配到 %2 帧。")
                              .arg(sampledFrames.size()).arg(m_timestampsMs.size()));
            return;
        }

        QFile timestampFile(QDir(m_workPath).filePath(QStringLiteral("frame_timestamps.csv")));
        if (!timestampFile.open(QIODevice::WriteOnly | QIODevice::Text)) {
            finishFailure(QStringLiteral("无法保存每秒抽帧对应的时间戳。"));
            return;
        }
        for (const QString &timestamp : m_timestampsMs)
            timestampFile.write((timestamp + QLatin1Char('\n')).toUtf8());
        timestampFile.close();
        if (!m_modelReady) {
            finishFramePreview();
            return;
        }
        launchInference();
        return;
    }
    if (m_stage == RunningInference)
        finishSuccess();
}

void InferenceController::finishSuccess()
{
    if (!m_isWorker)
        emit taskStatusChanged(m_videoPath, QStringLiteral("正在整理分析结果…"));
    QStringList labelDirs;
    QDirIterator it(m_outputRoot, QStringList() << QStringLiteral("label"),
                    QDir::Dirs | QDir::NoDotAndDotDot, QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString path = it.next();
        if (!QDir(path).entryList(QStringList() << QStringLiteral("*.png"), QDir::Files).isEmpty())
            labelDirs << path;
    }
    if (labelDirs.size() != 1) {
        finishFailure(labelDirs.isEmpty()
                          ? QStringLiteral("推理结束，但没有找到 label 分割结果目录。")
                          : QStringLiteral("本次推理产生了多个病例结果目录，无法自动匹配当前视频。"));
        return;
    }

    const QString labelDir = labelDirs.constFirst();
    const QString outputCaseDir = QFileInfo(labelDir).dir().absolutePath();
    const QString actionDir = QDir(outputCaseDir).filePath(QStringLiteral("action"));
    const QString phaseDir = QDir(outputCaseDir).filePath(QStringLiteral("phase"));
    const QStringList labelNames = QDir(labelDir).entryList(
        QStringList() << QStringLiteral("*.png") << QStringLiteral("*.jpg") << QStringLiteral("*.jpeg"),
        QDir::Files, QDir::Name);
    if (labelNames.isEmpty()) {
        finishFailure(QStringLiteral("推理没有生成任何分割图片。"));
        return;
    }
    const QStringList inputNames = QDir(m_inputRoot).entryList(
        QStringList() << QStringLiteral("*.jpg"), QDir::Files, QDir::Name);
    if (labelNames.size() != inputNames.size()) {
        finishFailure(QStringLiteral("模型输出 %1 帧，但输入为 %2 帧，不能将标注安全地对齐到视频时间轴。")
                          .arg(labelNames.size()).arg(inputNames.size()));
        return;
    }
    for (int i = 0; i < labelNames.size(); ++i) {
        if (QFileInfo(labelNames.at(i)).completeBaseName() != QFileInfo(inputNames.at(i)).completeBaseName()) {
            finishFailure(QStringLiteral("模型输出帧名与输入帧序号不一致（%1 对 %2），拒绝加载错位结果。")
                              .arg(labelNames.at(i), inputNames.at(i)));
            return;
        }
    }

    QStringList segmentationRows;
    QStringList actionRows;
    QStringList phaseRows;
    segmentationRows.reserve(labelNames.size());
    actionRows.reserve(labelNames.size());
    phaseRows.reserve(labelNames.size());
    for (const QString &name : labelNames) {
        const QString stem = QFileInfo(name).completeBaseName();
        const QString actionText = readTextFile(
            QDir(actionDir).filePath(stem + QStringLiteral(".txt")));
        const QString phaseText = readTextFile(
            QDir(phaseDir).filePath(stem + QStringLiteral(".txt")));
        if (actionText.isEmpty() || phaseText.isEmpty()) {
            finishFailure(QStringLiteral("推理生成了分割图，但帧 %1 缺少 action 或 phase TXT 结果。")
                              .arg(stem));
            return;
        }
        const QImage labelImage(QDir(labelDir).filePath(name));
        if (labelImage.isNull()) {
            finishFailure(QStringLiteral("无法读取模型分割图片：%1").arg(name));
            return;
        }
        segmentationRows << segmentationPresence(labelImage);
        actionRows << actionText;
        phaseRows << phaseText;
    }

    const QString resultsRoot = videoResultsRoot(m_videoPath);
    const QString runPrefix = QStringLiteral("run_%1_").arg(
        QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss_zzz")));
    QString resultDir;
    for (int suffix = 0; suffix < 1000; ++suffix) {
        const QString runName = runPrefix + QString::number(suffix);
        const QString candidate = QDir(resultsRoot).filePath(runName);
        if (!QFileInfo::exists(candidate) && QDir().mkpath(candidate)) {
            resultDir = candidate;
            break;
        }
    }
    if (resultDir.isEmpty()) {
        finishFailure(QStringLiteral("无法为本次推理创建不冲突的结果目录。"));
        return;
    }
    const QString savedLabelDir = QDir(resultDir).filePath(QStringLiteral("label"));
    const QString savedActionDir = QDir(resultDir).filePath(QStringLiteral("action"));
    const QString savedPhaseDir = QDir(resultDir).filePath(QStringLiteral("phase"));
    if (!QDir().mkpath(savedLabelDir) || !QDir().mkpath(savedActionDir) ||
        !QDir().mkpath(savedPhaseDir)) {
        finishFailure(QStringLiteral("无法创建 AI 结果缓存目录。"));
        return;
    }

    QStringList frameUrls;
    frameUrls.reserve(labelNames.size());
    for (const QString &name : labelNames) {
        const QString stem = QFileInfo(name).completeBaseName();
        QImage image(QDir(labelDir).filePath(name));
        if (image.isNull()) {
            finishFailure(QStringLiteral("无法读取模型分割图片：%1").arg(name));
            return;
        }
        image = image.convertToFormat(QImage::Format_ARGB32);
        for (int y = 0; y < image.height(); ++y) {
            QRgb *line = reinterpret_cast<QRgb *>(image.scanLine(y));
            for (int x = 0; x < image.width(); ++x) {
                if (qRed(line[x]) == 0 && qGreen(line[x]) == 0 && qBlue(line[x]) == 0)
                    line[x] = qRgba(0, 0, 0, 0);
            }
        }
        const QString savedPath = QDir(savedLabelDir).filePath(name);
        if (!image.save(savedPath, "PNG")) {
            finishFailure(QStringLiteral("无法缓存模型分割图片：%1").arg(savedPath));
            return;
        }
        frameUrls << QUrl::fromLocalFile(savedPath).toString();
        const QString actionSource = QDir(actionDir).filePath(stem + QStringLiteral(".txt"));
        const QString phaseSource = QDir(phaseDir).filePath(stem + QStringLiteral(".txt"));
        if (!QFile::copy(actionSource, QDir(savedActionDir).filePath(stem + QStringLiteral(".txt")))) {
            finishFailure(QStringLiteral("无法保存动作结果：%1").arg(stem));
            return;
        }
        if (!QFile::copy(phaseSource, QDir(savedPhaseDir).filePath(stem + QStringLiteral(".txt")))) {
            finishFailure(QStringLiteral("无法保存阶段结果：%1").arg(stem));
            return;
        }
    }

    QJsonObject manifest;
    manifest.insert(QStringLiteral("version"), 1);
    manifest.insert(QStringLiteral("videoPath"), stableVideoPath(m_videoPath));
    const QFileInfo sourceVideo(m_videoPath);
    manifest.insert(QStringLiteral("sourceVideoPath"), sourceVideo.absoluteFilePath());
    manifest.insert(QStringLiteral("videoSize"), static_cast<double>(sourceVideo.size()));
    manifest.insert(QStringLiteral("videoModifiedMs"),
                    static_cast<double>(sourceVideo.lastModified().toMSecsSinceEpoch()));
    manifest.insert(QStringLiteral("resultDirectory"), QFileInfo(resultDir).fileName());
    manifest.insert(QStringLiteral("frameCount"), frameUrls.size());
    manifest.insert(QStringLiteral("createdMs"), QDateTime::currentMSecsSinceEpoch());
    manifest.insert(QStringLiteral("frameRate"), m_frameRate);
    manifest.insert(QStringLiteral("timestampsMs"), stringListToJson(m_timestampsMs));
    manifest.insert(QStringLiteral("segmentationRows"), stringListToJson(segmentationRows));
    manifest.insert(QStringLiteral("actionRows"), stringListToJson(actionRows));
    manifest.insert(QStringLiteral("phaseRows"), stringListToJson(phaseRows));
    if (!saveJsonFile(QDir(resultDir).filePath(QStringLiteral("analysis.json")), manifest) ||
        !saveJsonFile(QDir(resultsRoot).filePath(QStringLiteral("latest.json")), manifest)) {
        finishFailure(QStringLiteral("推理结果已生成，但保存结果索引失败；本次结果仍在：%1").arg(resultDir));
        return;
    }

    const QString video = m_videoPath;
    m_stage = Idle;
    if (!m_isWorker)
        emit taskStatusChanged(video, QStringLiteral("推理完成，正在保存结果…"));
    setStatusText(QStringLiteral("推理完成：%1 帧").arg(frameUrls.size()));
    if (m_workDir) {
        m_workDir->remove();
        delete m_workDir;
        m_workDir = nullptr;
    }
    emit analysisHistoryChanged();
    emit inferenceSucceeded(video, frameUrls, m_timestampsMs, segmentationRows,
                            actionRows, phaseRows, resultDir);
}

void InferenceController::finishFramePreview()
{
    const QStringList frameNames = QDir(m_inputRoot).entryList(
        QStringList() << QStringLiteral("*.jpg"), QDir::Files, QDir::Name);
    if (frameNames.size() < 3) {
        finishFailure(QStringLiteral("视频只抽取到 %1 帧；至少需要 3 帧才能进入分析流程。")
                          .arg(frameNames.size()));
        return;
    }

    const QString cacheRoot = videoResultsRoot(m_videoPath);
    if (!QDir().mkpath(cacheRoot)) {
        finishFailure(QStringLiteral("无法创建分析结果目录。"));
        return;
    }
    const QString stamp = QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss_zzz"));
    const QString resultDir = QDir(cacheRoot).filePath(
        QStringLiteral("frames_only_%1").arg(stamp));
    const QString savedFramesDir = QDir(resultDir).filePath(QStringLiteral("frames"));
    if (!QDir().mkpath(savedFramesDir)) {
        finishFailure(QStringLiteral("无法创建视频帧结果子目录。"));
        return;
    }

    QStringList frameUrls;
    frameUrls.reserve(frameNames.size());
    for (const QString &name : frameNames) {
        const QString sourcePath = QDir(m_inputRoot).filePath(name);
        const QString destinationPath = QDir(savedFramesDir).filePath(name);
        if (!QFile::copy(sourcePath, destinationPath)) {
            finishFailure(QStringLiteral("无法复制抽取的视频帧：%1").arg(name));
            return;
        }
        frameUrls << QUrl::fromLocalFile(destinationPath).toString();
    }

    QFile timestampFile(QDir(resultDir).filePath(QStringLiteral("frame_timestamps.csv")));
    if (!timestampFile.open(QIODevice::WriteOnly | QIODevice::Text)) {
        finishFailure(QStringLiteral("无法保存视频帧时间戳列表。"));
        return;
    }
    for (const QString &timestamp : m_timestampsMs)
        timestampFile.write((timestamp + QLatin1Char('\n')).toUtf8());
    timestampFile.close();

    const QString missing = m_modelValidationError.isEmpty()
                                ? QStringLiteral("尚未配置完整模型工程。")
                                : m_modelValidationError;
    QFile noteFile(QDir(resultDir).filePath(QStringLiteral("README.txt")));
    if (noteFile.open(QIODevice::WriteOnly | QIODevice::Text)) {
        noteFile.write(QStringLiteral("本次按 %1 帧/秒抽取 RGB 视频帧，分辨率为 960x540。\n")
                           .arg(QString::number(m_frameRate, 'g', 6)).toUtf8());
        noteFile.write("模型推理尚未执行，请补齐/配置模型工程后再次点击一键分析。\n\n");
        noteFile.write("模型检查缺项：\n");
        noteFile.write(missing.toUtf8());
        noteFile.close();
    }

    const QString video = m_videoPath;
    m_stage = Idle;
    if (!m_isWorker)
        emit taskStatusChanged(video, QStringLiteral("正在保存抽帧结果…"));
    setStatusText(QStringLiteral("%1：已抽取 %2 帧；模型未运行")
                      .arg(QFileInfo(video).fileName()).arg(frameNames.size()));
    if (m_workDir) {
        m_workDir->remove();
        delete m_workDir;
        m_workDir = nullptr;
    }
    const QString summary = QStringLiteral("仅完成抽帧，尚未运行模型；详情见 README.txt");
    if (m_isWorker)
        emit inferenceTaskPreviewReady(video, resultDir,
                                       frameUrls.isEmpty() ? QString() : frameUrls.constFirst(),
                                       frameUrls.size(), summary);
    else
        emit resultFolderReady(resultDir, frameUrls.isEmpty() ? QString() : frameUrls.constFirst(),
                               frameUrls.size(), summary);
}

void InferenceController::finishFailure(const QString &message)
{
    if (m_process.state() != QProcess::NotRunning) {
        m_process.kill();
        m_process.waitForFinished(1000);
    }
    m_stage = Idle;
    if (m_isWorker)
        setRunning(false);
    else
        emit taskStatusChanged(m_videoPath, QStringLiteral("推理未完成"));
    setStatusText(m_isWorker ? QStringLiteral("推理未完成")
                             : (m_jobs.isEmpty()
                                    ? QStringLiteral("推理未完成")
                                    : QStringLiteral("正在分析 %1 个视频").arg(m_jobs.size())));
    QString diagnosticPath;
    if (m_workDir) {
        diagnosticPath = m_workDir->path();
        m_workDir->setAutoRemove(false);
        QFile diagnosticFile(QDir(diagnosticPath).filePath(QStringLiteral("inference-diagnostics.txt")));
        if (diagnosticFile.open(QIODevice::WriteOnly | QIODevice::Text)) {
            diagnosticFile.write("video: ");
            diagnosticFile.write(m_videoPath.toUtf8());
            diagnosticFile.write("\nstatus: ");
            diagnosticFile.write(message.toUtf8());
            diagnosticFile.write("\n\nprocess output (tail):\n");
            diagnosticFile.write(m_log);
            diagnosticFile.write("\n\nffprobe output (tail):\n");
            diagnosticFile.write(m_probeOutput.right(60000));
            diagnosticFile.close();
        }
        delete m_workDir; // Keep failed input frames and diagnostics for troubleshooting.
        m_workDir = nullptr;
    }
    if (m_diagnosticPath != diagnosticPath) {
        m_diagnosticPath = diagnosticPath;
        emit diagnosticPathChanged();
    }
    QString reportedMessage = message;
    if (!diagnosticPath.isEmpty())
        reportedMessage += QStringLiteral("\n\n临时帧和诊断日志已保留：%1").arg(diagnosticPath);
    if (m_isWorker)
        emit inferenceTaskFailed(m_jobVideoPath, reportedMessage);
    else
        emit inferenceFailed(reportedMessage);
}

void InferenceController::cancel()
{
    if (!m_isWorker) {
        const QList<QPointer<InferenceController>> jobs = m_jobs;
        for (const QPointer<InferenceController> &job : jobs) {
            if (job)
                job->cancel();
        }
        return;
    }
    if (!m_running)
        return;
    m_cancelRequested = true;
    setStatusText(QStringLiteral("正在取消…"));
    emit taskStatusChanged(m_jobVideoPath, m_statusText);
    if (m_process.state() == QProcess::NotRunning) {
        finishFailure(QStringLiteral("推理已取消。"));
        return;
    }
    m_process.kill();
}

void InferenceController::setRunning(bool value)
{
    if (m_running == value)
        return;
    m_running = value;
    emit runningChanged();
}

void InferenceController::setStatusText(const QString &text)
{
    if (m_statusText == text)
        return;
    m_statusText = text;
    emit statusTextChanged();
}

void InferenceController::appendLog(const QByteArray &bytes)
{
    if (bytes.isEmpty())
        return;
    m_log += bytes;
    const int maxBytes = 60000;
    if (m_log.size() > maxBytes)
        m_log = m_log.right(maxBytes);
}

QString InferenceController::logTail() const
{
    QStringList lines = QString::fromUtf8(m_log)
                            .split(QRegularExpression(QStringLiteral("[\r\n]+")), Qt::SkipEmptyParts);
    while (!lines.isEmpty() && lines.constLast().trimmed().isEmpty())
        lines.removeLast();
    if (lines.size() > 8)
        lines = lines.mid(lines.size() - 8);
    return lines.join(QStringLiteral("\n"));
}
