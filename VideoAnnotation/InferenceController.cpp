#include "InferenceController.h"

#include <QAtomicInt>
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
#include <QUuid>
#ifdef Q_OS_WIN
#include <windows.h>
#endif
#include <algorithm>
#include <cmath>

namespace {
const auto modelSubdirectory = QStringLiteral("model/ours_xh55_inference");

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
    // Match the 11 class colors in the XH55 model's class_mapping.py.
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
    QStringList actionNames;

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
        jsonStringList(manifest.value(QStringLiteral("actionNames")), &actionNames);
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

class HistoryCleanupThread : public QThread
{
public:
    explicit HistoryCleanupThread(const QString &path, QObject *parent = nullptr)
        : QThread(parent), directory(path) {}

    QString directory;
    bool succeeded = false;

protected:
    void run() override { succeeded = QDir(directory).removeRecursively(); }
};

// Decoding and saving the masks can take several seconds. Only the frame
// counter is read by the UI before the thread finishes.
class InferenceController::ResultWriter : public QThread
{
public:
    explicit ResultWriter(InferenceController *job)
        : QThread(job), m_videoPath(job->m_videoPath), m_inputRoot(job->m_inputRoot),
          m_outputRoot(job->m_outputRoot), m_timestampsMs(job->m_timestampsMs),
          m_frameRate(job->m_frameRate), m_modelReady(job->m_modelReady),
          m_modelValidationError(job->m_modelValidationError), m_workDir(job->m_workDir) {}

    QAtomicInt processed{0};
    QString errorMessage, resultDir;
    QStringList frameUrls, segmentationRows, actionRows, phaseRows, actionNames;

private:
    void run() override
    {
        if (m_modelReady)
            saveAnalysis();
        else
            savePreview();
        if (errorMessage.isEmpty())
            m_workDir->remove();
    }

    void saveAnalysis();
    void savePreview();
    void fail(const QString &message) { errorMessage = message; }
    bool cancelled()
    {
        if (!isInterruptionRequested())
            return false;
        fail(QStringLiteral("分析已取消。"));
        return true;
    }

    const QString m_videoPath, m_inputRoot, m_outputRoot;
    const QStringList m_timestampsMs;
    const double m_frameRate;
    const bool m_modelReady;
    const QString m_modelValidationError;
    QTemporaryDir *const m_workDir;
};

InferenceController::InferenceController(QObject *parent)
    : QObject(parent)
{
    const QString appDirectory = QCoreApplication::applicationDirPath();
    const QString defaultModelRoot = QDir(appDirectory).filePath(modelSubdirectory);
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

    m_progressTimer.setInterval(250);
    connect(&m_progressTimer, &QTimer::timeout, this, &InferenceController::updateProgress);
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
    if (m_writer) {
        m_writer->requestInterruption();
        m_writer->wait();
    }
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
    for (const QPointer<QThread> &cleanup : m_historyCleanupThreads) {
        if (cleanup && cleanup->isRunning())
            cleanup->wait();
        if (cleanup)
            delete cleanup.data();
    }
    if (m_process.state() != QProcess::NotRunning) {
        m_process.disconnect(this);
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
        *errorMessage = QStringLiteral("程序目录中的 XH55 模型工程不完整，请确认 %1 文件夹已随程序一起分发。")
                            .arg(modelSubdirectory);
        return false;
    }

    const QStringList requiredFiles{
        QStringLiteral("pre.py"),
        QStringLiteral("inference/ours_network.py"),
        QStringLiteral("inference/postprocess.py"),
        QStringLiteral("inference/sparse_flow.py"),
        QStringLiteral("model/model.py"),
        QStringLiteral("model/class_mapping.py"),
        QStringLiteral("model/label_policy.py"),
        QStringLiteral("model/label_schema.py"),
        QStringLiteral("model/ConvGRU.py"),
        QStringLiteral("model/knowledge_graph.py"),
        QStringLiteral("model/resnet.py"),
        QStringLiteral("raft_backend/core/raft.py"),
        QStringLiteral("weights/best_model.ckpt"),
        QStringLiteral("weights/best_action_joint.pth.tar"),
        QStringLiteral("weights/best_action_joint.thresholds.json"),
        QStringLiteral("weights/best_phase_finetuned_stable.pth.tar"),
        QStringLiteral("weights/raft-things.pth"),
    };
    QStringList missing;
    for (const QString &relativePath : requiredFiles) {
        if (!QFileInfo(root.filePath(relativePath)).isFile())
            missing << relativePath;
    }
    if (!missing.isEmpty()) {
        *errorMessage = QStringLiteral("XH55 模型工程不完整，缺少以下文件：\n%1")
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
    QStringList actionNames;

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
                            jsonStringList(manifest.value(QStringLiteral("actionNames")), &actionNames);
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
            QFile indexFile(QDir(runDirectory).filePath(QStringLiteral("analysis.json")));
            if (indexFile.open(QIODevice::ReadOnly)) {
                const auto manifest = QJsonDocument::fromJson(indexFile.readAll()).object();
                jsonStringList(manifest.value(QStringLiteral("actionNames")), &actionNames);
            }
            break;
        }
    }

    if (frameUrls.isEmpty())
        return false;

    emit existingAnalysisLoaded(normalizedVideo, frameUrls, timestampsMs, segmentationRows,
                                actionRows, phaseRows, resultDirectory, actionNames);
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

QString InferenceController::deleteAnalysisHistory(const QString &resultDirectory)
{
    // Accept only a currently listed run directly below the application's results root.
#ifdef Q_OS_WIN
    constexpr Qt::CaseSensitivity pathCase = Qt::CaseInsensitive;
#else
    constexpr Qt::CaseSensitivity pathCase = Qt::CaseSensitive;
#endif
    const QVariantList history = analysisHistory();
    const QString requested = QDir::cleanPath(QFileInfo(resultDirectory).absoluteFilePath());
    QVariantMap selected;
    for (const QVariant &value : history) {
        const QVariantMap item = value.toMap();
        if (QString::compare(QDir::cleanPath(item.value(QStringLiteral("resultDirectory")).toString()),
                             requested, pathCase) == 0) {
            selected = item;
            break;
        }
    }
    if (selected.isEmpty())
        return QStringLiteral("该历史记录已不存在或无法删除，请刷新后重试。");

    const QFileInfo runInfo(requested);
    const QFileInfo hashInfo(runInfo.absolutePath());
    const QDir resultsRoot(QDir(QStandardPaths::writableLocation(
        QStandardPaths::AppDataLocation)).filePath(QStringLiteral("AIResults")));
    const QString rootCanonical = QFileInfo(resultsRoot.absolutePath()).canonicalFilePath();
    const QString hashCanonical = hashInfo.canonicalFilePath();
    const QString runCanonical = runInfo.canonicalFilePath();
    if (rootCanonical.isEmpty() || hashCanonical.isEmpty() || runCanonical.isEmpty() ||
        hashInfo.isSymLink() || runInfo.isSymLink() || !runInfo.isDir() ||
        QString::compare(QFileInfo(hashCanonical).absolutePath(), rootCanonical, pathCase) != 0 ||
        QString::compare(QFileInfo(runCanonical).absolutePath(), hashCanonical, pathCase) != 0)
        return QStringLiteral("分析结果目录无效，已取消删除。");

    const QString latestPath = QDir(hashCanonical).filePath(QStringLiteral("latest.json"));
    QFile latestFile(latestPath);
    if (!latestFile.open(QIODevice::ReadOnly))
        return QStringLiteral("无法读取分析结果索引，已取消删除。");
    QJsonParseError error;
    const QJsonDocument latestDocument = QJsonDocument::fromJson(latestFile.readAll(), &error);
    latestFile.close();
    if (error.error != QJsonParseError::NoError || !latestDocument.isObject())
        return QStringLiteral("分析结果索引无效，已取消删除。");

    const QString runName = runInfo.fileName();
    const bool isLatest = latestDocument.object().value(QStringLiteral("resultDirectory")).toString() == runName;
    QJsonObject replacement;
    if (isLatest) {
        // History is newest first and contains only complete, compatible runs.
        for (const QVariant &value : history) {
            const QString candidate = value.toMap().value(QStringLiteral("resultDirectory")).toString();
            if (QString::compare(candidate, requested, pathCase) == 0 ||
                QString::compare(QFileInfo(candidate).absolutePath(), hashInfo.absoluteFilePath(),
                                 pathCase) != 0)
                continue;
            QFile candidateFile(QDir(candidate).filePath(QStringLiteral("analysis.json")));
            if (!candidateFile.open(QIODevice::ReadOnly))
                continue;
            const QJsonDocument candidateDocument = QJsonDocument::fromJson(candidateFile.readAll());
            if (candidateDocument.isObject()) {
                replacement = candidateDocument.object();
                break;
            }
        }
    }

    const QString pendingName = QStringLiteral("deleted_%1").arg(
        QUuid::createUuid().toString(QUuid::WithoutBraces));
    QDir hashDir(hashCanonical);
    if (!hashDir.rename(runName, pendingName))
        return QStringLiteral("无法移除分析结果，请检查文件是否被占用。");

    if (isLatest && !(replacement.isEmpty() ? QFile::remove(latestPath)
                                            : saveJsonFile(latestPath, replacement))) {
        if (!hashDir.rename(pendingName, runName)) {
            emit analysisHistoryChanged();
            return QStringLiteral("更新结果索引失败，结果暂存于：%1")
                .arg(hashDir.filePath(pendingName));
        }
        return QStringLiteral("无法更新分析结果索引，已取消删除。");
    }

    const QFileInfo pendingInfo(hashDir.filePath(pendingName));
    const QString pendingCanonical = pendingInfo.canonicalFilePath();
    emit analysisHistoryChanged();
    if (pendingCanonical.isEmpty() || pendingInfo.isSymLink() ||
        QString::compare(QFileInfo(pendingCanonical).absolutePath(), hashCanonical,
                         pathCase) != 0) {
        emit historyCleanupFailed(hashDir.filePath(pendingName));
        return QString();
    }
    auto *cleanup = new HistoryCleanupThread(pendingCanonical, this);
    m_historyCleanupThreads.append(cleanup);
    connect(cleanup, &QThread::finished, this, [this, cleanup]() {
        m_historyCleanupThreads.removeAll(QPointer<QThread>(cleanup));
        if (!cleanup->succeeded)
            emit historyCleanupFailed(cleanup->directory);
        cleanup->deleteLater();
    });
    cleanup->start();
    return QString();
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
                                            loader->resultDirectory, loader->actionNames);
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
    connect(job, &InferenceController::taskStatusChanged, this, &InferenceController::taskStatusChanged);
    connect(job, &InferenceController::statusTextChanged, this, [this, job]() {
        if (!job) return;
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
                        const QStringList &phases, const QString &resultDirectory, const QStringList &actionNames) {
        emit inferenceSucceeded(path, frames, timestamps, segmentation, actions, phases, resultDirectory, actionNames);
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
    m_extractionOutput.clear();
    m_extractedPts.clear();
    m_timestampsMs.clear();
    m_workDir->setAutoRemove(false); // Preserve failed runs and their inputs for diagnosis.
    if (!m_diagnosticPath.isEmpty()) {
        m_diagnosticPath.clear();
        emit diagnosticPathChanged();
    }
    m_cancelRequested = false;
    m_videoDuration = 0;
    m_predictedFrames = 0;
    m_stage = ExtractingFrames;
    setRunning(true);
    updateProgress();
    m_progressTimer.start();
    const QString framePattern = QDir(m_inputRoot).filePath(QStringLiteral("%012d.jpg"));
    const QStringList arguments{
        QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("info"),
        QStringLiteral("-y"), QStringLiteral("-i"), m_videoPath,
        QStringLiteral("-map"), QStringLiteral("0:v:0"),
        QStringLiteral("-fps_mode"), QStringLiteral("passthrough"),
        // Keep the first source frame in each time bucket. The decoder supplies
        // timestamps even for raw HEVC whose FFprobe frame PTS are absent.
        QStringLiteral("-vf"),
        QStringLiteral("settb=AVTB,select='isnan(prev_selected_t)+gt(floor((t-start_t)*%1+0.0001),floor((prev_selected_t-start_t)*%1+0.0001))',scale=960:540,showinfo")
            .arg(QString::number(m_frameRate, 'g', 12)),
        QStringLiteral("-q:v"), QStringLiteral("2"), framePattern
    };
    m_process.setProgram(m_ffmpegPath);
    m_process.setArguments(arguments);
    m_process.setWorkingDirectory(m_workPath);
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
    return true;
}

void InferenceController::launchInference()
{
    const QDir frameDir(m_inputRoot);
    const QStringList imageNames = frameDir.entryList(
        QStringList() << QStringLiteral("*.jpg"), QDir::Files, QDir::Name);
    if (imageNames.size() != m_timestampsMs.size()) {
        finishFailure(QStringLiteral("抽取到 %1 帧，但视频时间戳有 %2 条，无法保证标注与视频帧对应。")
                          .arg(imageNames.size()).arg(m_timestampsMs.size()));
        return;
    }

    m_stage = RunningInference;
    updateProgress();
    const QStringList arguments{
        QStringLiteral("-B"), QStringLiteral("-u"), QDir(m_modelRoot).filePath(QStringLiteral("pre.py")),
        QStringLiteral("--input"), m_inputRoot,
        QStringLiteral("--save-root"), m_outputRoot,
        QStringLiteral("--profile"), QStringLiteral("XH55"),
        QStringLiteral("--pad-start"),
        QStringLiteral("--postprocess")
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

void InferenceController::reportProgress(const QString &status, int percent, const QString &detail)
{
    if (m_statusText == status && m_percent == percent && m_progressDetail == detail)
        return;
    m_percent = percent;
    m_progressDetail = detail;
    setStatusText(status);
    emit taskStatusChanged(m_videoPath, status, percent, detail);
}

void InferenceController::updateProgress()
{
    if (m_cancelRequested)
        return;

    // Stage weights describe work completed, not elapsed time. Reserve 100
    // for a successfully committed result. -1 means unknown duration.
    constexpr int inferenceStart = 10;
    constexpr int savingStart = 90;
    if (m_stage == ExtractingFrames) {
        int percent = -1;
        const int count = m_extractedPts.size();
        if (m_videoDuration > 0 && count > 0) {
            const double elapsed = m_extractedPts.last() - m_extractedPts.first();
            const int nextStage = m_modelReady ? inferenceStart : savingStart;
            percent = int(qBound(0.0, elapsed / m_videoDuration, 1.0) * nextStage);
        }
        reportProgress(m_modelReady ? QStringLiteral("正在提取视频画面") : QStringLiteral("正在生成视频预览"),
                       percent, m_modelReady ? QStringLiteral("已提取 %1 帧").arg(count)
                                             : QStringLiteral("模型不可用，仅生成预览，已提取 %1 帧").arg(count));
        return;
    }

    const int total = m_timestampsMs.size();
    if (total <= 0)
        return;
    if (m_stage == RunningInference) {
        // pre.py writes one mask per input in order, but only logs every 25
        // frames. Probe the next file instead of rescanning the entire folder.
        const QDir labels(QDir(m_outputRoot).filePath(QDir(m_inputRoot).dirName() + QStringLiteral("/label")));
        while (m_predictedFrames < total) {
            const QString name = QStringLiteral("%1.png").arg(m_predictedFrames + 1, 12, 10, QLatin1Char('0'));
            if (QFileInfo(labels.filePath(name)).size() <= 0)
                break;
            ++m_predictedFrames;
        }
        if (m_predictedFrames == 0) {
            reportProgress(QStringLiteral("正在启动视频分析"), inferenceStart,
                           QStringLiteral("已提取 %1 帧，正在加载模型").arg(total));
        } else if (m_predictedFrames < total) {
            const double fraction = double(m_predictedFrames) / total;
            const int percent = inferenceStart + int((savingStart - inferenceStart) * fraction);
            reportProgress(QStringLiteral("正在分析视频画面"), percent,
                           QStringLiteral("已分析 %1 / %2 帧").arg(m_predictedFrames).arg(total));
        } else {
            reportProgress(QStringLiteral("正在整理分析结果"), savingStart,
                           QStringLiteral("已分析全部 %1 帧").arg(total));
        }
    } else if (m_stage == SavingResults && m_writer) {
        const int processed = m_writer->processed.loadRelaxed();
        const double steps = m_modelReady ? 2.0 * total : total;
        const int percent = qMin(99, savingStart + int((100 - savingStart) * (processed / steps)));
        if (m_modelReady && processed < total) {
            reportProgress(QStringLiteral("正在检查分析结果"), percent,
                           QStringLiteral("已检查 %1 / %2 帧").arg(processed).arg(total));
        } else {
            const int saved = m_modelReady ? processed - total : processed;
            reportProgress(m_modelReady ? QStringLiteral("正在保存分析结果") : QStringLiteral("正在保存预览画面"),
                           percent, QStringLiteral("已保存 %1 / %2 帧").arg(saved).arg(total));
        }
    }
}

void InferenceController::readProcessOutput()
{
    appendLog(m_process.readAllStandardOutput());
    const QByteArray standardError = m_process.readAllStandardError();
    if (m_stage == ExtractingFrames) {
        m_extractionOutput += standardError;
        // Parse showinfo line by line to keep memory bounded even for long
        // videos extracted at high frame rates.
        static const QRegularExpression ptsExpression(QStringLiteral("\\bpts:\\s*(-?\\d+)"));
        static const QRegularExpression durationExpression(
            QStringLiteral("Duration:\\s*(\\d+):(\\d+):(\\d+(?:\\.\\d+)?)"));
        auto collectPtsFromLine = [this](const QByteArray &line) {
            if (m_videoDuration <= 0 && line.contains("Duration:")) {
                const auto duration = durationExpression.match(QString::fromLatin1(line));
                if (duration.hasMatch())
                    m_videoDuration = duration.captured(1).toDouble() * 3600
                        + duration.captured(2).toDouble() * 60 + duration.captured(3).toDouble();
            }
            const QRegularExpressionMatch match = ptsExpression.match(QString::fromLatin1(line));
            if (!match.hasMatch())
                return;
            bool valid = false;
            const qint64 microseconds = match.captured(1).toLongLong(&valid);
            if (valid)
                m_extractedPts.append(microseconds / 1000000.0);
        };
        int newline = -1;
        while ((newline = m_extractionOutput.indexOf('\n')) >= 0) {
            collectPtsFromLine(m_extractionOutput.left(newline));
            m_extractionOutput.remove(0, newline + 1);
        }
        if (m_extractionOutput.size() > 65536)
            m_extractionOutput = m_extractionOutput.right(65536);
        if (m_process.state() == QProcess::NotRunning && !m_extractionOutput.isEmpty()) {
            collectPtsFromLine(m_extractionOutput);
            m_extractionOutput.clear();
        }
    }
    appendLog(standardError);
}

void InferenceController::handleProcessError(QProcess::ProcessError error)
{
    if (error == QProcess::FailedToStart) {
        appendLog(m_process.errorString().toUtf8());
        finishFailure(m_stage == ExtractingFrames
                          ? QStringLiteral("无法启动视频读取工具，请在“运行设置”中检查 FFmpeg 路径。")
                          : QStringLiteral("无法启动分析程序，请在“运行设置”中检查 Python 路径。"));
    }
}

void InferenceController::handleProcessFinished(int exitCode, QProcess::ExitStatus exitStatus)
{
    if (!m_running || m_stage == Idle)
        return;
    readProcessOutput();
    if (m_cancelRequested) {
        finishFailure(QStringLiteral("分析已取消。"));
        return;
    }
    if (exitStatus != QProcess::NormalExit || exitCode != 0) {
        appendLog("\nProcess exit code: " + QByteArray::number(exitCode) + "\n");
        finishFailure(m_stage == ExtractingFrames
                          ? QStringLiteral("无法提取视频画面，请确认原视频能正常播放，并检查磁盘剩余空间。")
                          : QStringLiteral("视频分析中断，请重试。如果问题持续，请将诊断日志交给技术人员。"));
        return;
    }

    if (m_stage == ExtractingFrames) {
        const QStringList sampledFrames = QDir(m_inputRoot).entryList(
            QStringList() << QStringLiteral("*.jpg"), QDir::Files, QDir::Name);
        if (sampledFrames.isEmpty()) {
            finishFailure(QStringLiteral("每秒抽帧没有生成任何视频帧。"));
            return;
        }
        if (m_extractedPts.size() != sampledFrames.size()) {
            finishFailure(QStringLiteral("按所选帧率提取到 %1 帧，但 FFmpeg 记录到 %2 个对应时间戳。")
                              .arg(sampledFrames.size()).arg(m_extractedPts.size()));
            return;
        }
        m_timestampsMs.clear();
        m_timestampsMs.reserve(m_extractedPts.size());
        const double firstExtractedPts = m_extractedPts.constFirst();
        qint64 previousMs = -1;
        for (double pts : m_extractedPts) {
            const qint64 milliseconds = qMax<qint64>(
                0, qRound64((pts - firstExtractedPts) * 1000.0));
            if (milliseconds < previousMs) {
                finishFailure(QStringLiteral("FFmpeg 输出的视频帧时间戳顺序异常，无法安全关联分割结果。"));
                return;
            }
            m_timestampsMs << QString::number(milliseconds);
            previousMs = milliseconds;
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
        if (m_modelReady) {
            launchInference();
            return;
        }
    }
    saveResults();
}

void InferenceController::saveResults()
{
    m_stage = SavingResults;
    auto *writer = new ResultWriter(this);
    m_writer = writer;
    updateProgress();
    connect(writer, &QThread::finished, this, [this, writer]() {
        m_progressTimer.stop();
        m_writer = nullptr;
        writer->deleteLater();
        if (!writer->errorMessage.isEmpty()) {
            finishFailure(writer->errorMessage);
            return;
        }
        m_stage = Idle;
        setRunning(false);
        delete m_workDir;
        m_workDir = nullptr;
        const int count = writer->frameUrls.size();
        if (!m_modelReady) {
            reportProgress(QStringLiteral("预览已保存"), 100, QStringLiteral("共 %1 帧，未运行分析").arg(count));
            emit inferenceTaskPreviewReady(m_videoPath, writer->resultDir, writer->frameUrls.value(0), count,
                                           QStringLiteral("已提取视频画面，模型不可用，未进行分析"));
            return;
        }
        reportProgress(QStringLiteral("分析完成"), 100, QStringLiteral("已保存全部 %1 帧").arg(count));
        emit analysisHistoryChanged();
        emit inferenceSucceeded(m_videoPath, writer->frameUrls, m_timestampsMs, writer->segmentationRows,
                                writer->actionRows, writer->phaseRows, writer->resultDir, writer->actionNames);
    });
    writer->start();
}

void InferenceController::ResultWriter::saveAnalysis()
{
    const QDir outputCase(QDir(m_outputRoot).filePath(QDir(m_inputRoot).dirName()));
    const auto summary = QJsonDocument::fromJson(
        readTextFile(outputCase.filePath(QStringLiteral("DONE.json"))).toUtf8()).object();
    const int frameCount = m_timestampsMs.size();
    if (summary.value(QStringLiteral("profile")).toString() != QStringLiteral("XH55") ||
        summary.value(QStringLiteral("sampled_frames")).toInt() != frameCount ||
        summary.value(QStringLiteral("predicted_frames")).toInt() != frameCount ||
        summary.value(QStringLiteral("postprocess")).toObject().value(QStringLiteral("status")).toString() !=
            QStringLiteral("applied") ||
        !jsonStringList(summary.value(QStringLiteral("action_names")), &actionNames) || actionNames.size() != 9) {
        fail(QStringLiteral("XH55 完成记录（DONE.json）不完整，无法确认推理结果与抽帧匹配。"));
        return;
    }

    const QString labelDir = outputCase.filePath(QStringLiteral("label"));
    const QString actionDir = outputCase.filePath(QStringLiteral("action"));
    const QString phaseDir = outputCase.filePath(QStringLiteral("phase"));
    const QStringList labelNames = QDir(labelDir).entryList(
        QStringList() << QStringLiteral("*.png"), QDir::Files, QDir::Name);
    const QStringList inputNames = QDir(m_inputRoot).entryList(
        QStringList() << QStringLiteral("*.jpg"), QDir::Files, QDir::Name);
    if (labelNames.size() != inputNames.size() || labelNames.size() != frameCount) {
        fail(QStringLiteral("分析结果与视频画面数量不一致，无法将标注对齐到视频时间轴。"));
        return;
    }
    for (int i = 0; i < labelNames.size(); ++i) {
        if (QFileInfo(labelNames.at(i)).completeBaseName() != QFileInfo(inputNames.at(i)).completeBaseName()) {
            fail(QStringLiteral("模型输出帧名与输入帧序号不一致（%1 对 %2），拒绝加载错位结果。")
                     .arg(labelNames.at(i), inputNames.at(i)));
            return;
        }
    }

    segmentationRows.reserve(labelNames.size());
    actionRows.reserve(labelNames.size());
    phaseRows.reserve(labelNames.size());
    const QRegularExpression actionPattern(QStringLiteral("^[01](?:\\s+[01]){8}$"));
    const QRegularExpression phasePattern(QStringLiteral("^[0-6]$"));
    for (const QString &name : labelNames) {
        if (cancelled()) return;
        const QString stem = QFileInfo(name).completeBaseName();
        const QString actionText = readTextFile(
            QDir(actionDir).filePath(stem + QStringLiteral(".txt")));
        const QString phaseText = readTextFile(
            QDir(phaseDir).filePath(stem + QStringLiteral(".txt")));
        if (!actionPattern.match(actionText).hasMatch() || !phasePattern.match(phaseText).hasMatch()) {
            fail(QStringLiteral("帧 %1 的动作或阶段结果缺失或格式无效。").arg(stem));
            return;
        }
        const QImage labelImage(QDir(labelDir).filePath(name));
        if (labelImage.isNull()) {
            fail(QStringLiteral("无法读取模型分割图片：%1").arg(name));
            return;
        }
        segmentationRows << segmentationPresence(labelImage);
        actionRows << actionText;
        phaseRows << phaseText;
        ++processed;
    }

    const QString resultsRoot = videoResultsRoot(m_videoPath);
    const QString runPrefix = QStringLiteral("run_%1_").arg(
        QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss_zzz")));
    for (int suffix = 0; suffix < 1000; ++suffix) {
        const QString runName = runPrefix + QString::number(suffix);
        const QString candidate = QDir(resultsRoot).filePath(runName);
        if (!QFileInfo::exists(candidate) && QDir().mkpath(candidate)) {
            resultDir = candidate;
            break;
        }
    }
    if (resultDir.isEmpty()) {
        fail(QStringLiteral("无法为本次推理创建不冲突的结果目录。"));
        return;
    }
    const QString savedLabelDir = QDir(resultDir).filePath(QStringLiteral("label"));
    const QString savedActionDir = QDir(resultDir).filePath(QStringLiteral("action"));
    const QString savedPhaseDir = QDir(resultDir).filePath(QStringLiteral("phase"));
    if (!QDir().mkpath(savedLabelDir) || !QDir().mkpath(savedActionDir) ||
        !QDir().mkpath(savedPhaseDir)) {
        fail(QStringLiteral("无法创建 AI 结果缓存目录。"));
        return;
    }

    frameUrls.reserve(labelNames.size());
    for (const QString &name : labelNames) {
        if (cancelled()) return;
        const QString stem = QFileInfo(name).completeBaseName();
        QImage image(QDir(labelDir).filePath(name));
        if (image.isNull()) {
            fail(QStringLiteral("无法读取模型分割图片：%1").arg(name));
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
            fail(QStringLiteral("无法缓存模型分割图片：%1").arg(savedPath));
            return;
        }
        frameUrls << QUrl::fromLocalFile(savedPath).toString();
        const QString actionSource = QDir(actionDir).filePath(stem + QStringLiteral(".txt"));
        const QString phaseSource = QDir(phaseDir).filePath(stem + QStringLiteral(".txt"));
        if (!QFile::copy(actionSource, QDir(savedActionDir).filePath(stem + QStringLiteral(".txt")))) {
            fail(QStringLiteral("无法保存动作结果：%1").arg(stem));
            return;
        }
        if (!QFile::copy(phaseSource, QDir(savedPhaseDir).filePath(stem + QStringLiteral(".txt")))) {
            fail(QStringLiteral("无法保存阶段结果：%1").arg(stem));
            return;
        }
        ++processed;
    }

    if (cancelled()) return;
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
    manifest.insert(QStringLiteral("actionNames"), stringListToJson(actionNames));
    manifest.insert(QStringLiteral("modelProfile"), summary.value(QStringLiteral("profile")));
    if (!saveJsonFile(QDir(resultDir).filePath(QStringLiteral("analysis.json")), manifest) ||
        !saveJsonFile(QDir(resultsRoot).filePath(QStringLiteral("latest.json")), manifest)) {
        fail(QStringLiteral("推理结果已生成，但保存结果索引失败；本次结果仍在：%1").arg(resultDir));
        return;
    }
}

void InferenceController::ResultWriter::savePreview()
{
    const QStringList frameNames = QDir(m_inputRoot).entryList(
        QStringList() << QStringLiteral("*.jpg"), QDir::Files, QDir::Name);
    if (frameNames.size() < 3) {
        fail(QStringLiteral("视频只抽取到 %1 帧，至少需要 3 帧才能进入分析流程。")
                 .arg(frameNames.size()));
        return;
    }

    const QString cacheRoot = videoResultsRoot(m_videoPath);
    if (!QDir().mkpath(cacheRoot)) {
        fail(QStringLiteral("无法创建分析结果目录。"));
        return;
    }
    const QString stamp = QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss_zzz"));
    resultDir = QDir(cacheRoot).filePath(
        QStringLiteral("frames_only_%1").arg(stamp));
    const QString savedFramesDir = QDir(resultDir).filePath(QStringLiteral("frames"));
    if (!QDir().mkpath(savedFramesDir)) {
        fail(QStringLiteral("无法创建视频帧结果子目录。"));
        return;
    }

    frameUrls.reserve(frameNames.size());
    for (const QString &name : frameNames) {
        if (cancelled()) return;
        const QString sourcePath = QDir(m_inputRoot).filePath(name);
        const QString destinationPath = QDir(savedFramesDir).filePath(name);
        if (!QFile::copy(sourcePath, destinationPath)) {
            fail(QStringLiteral("无法复制抽取的视频帧：%1").arg(name));
            return;
        }
        frameUrls << QUrl::fromLocalFile(destinationPath).toString();
        ++processed;
    }

    QFile timestampFile(QDir(resultDir).filePath(QStringLiteral("frame_timestamps.csv")));
    if (!timestampFile.open(QIODevice::WriteOnly | QIODevice::Text)) {
        fail(QStringLiteral("无法保存视频帧时间戳列表。"));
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
}

void InferenceController::finishFailure(const QString &message)
{
    m_progressTimer.stop();
    if (m_process.state() != QProcess::NotRunning) {
        m_process.kill();
        m_process.waitForFinished(1000);
    }
    m_stage = Idle;
    setRunning(false);
    setStatusText(QStringLiteral("分析未完成"));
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
    reportProgress(QStringLiteral("正在取消分析"), m_percent);
    if (m_writer) {
        m_writer->requestInterruption();
        return;
    }
    if (m_process.state() == QProcess::NotRunning) {
        finishFailure(QStringLiteral("分析已取消。"));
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
