#ifndef INFERENCECONTROLLER_H
#define INFERENCECONTROLLER_H

#include <QObject>
#include <QProcess>
#include <QPointer>
#include <QStringList>
#include <QThread>
#include <QTimer>
#include <QVariantList>

class QTemporaryDir;

// Runs the delivered Python inference pipeline without blocking the Qt UI.
class InferenceController : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool running READ running NOTIFY runningChanged)
    Q_PROPERTY(QString statusText READ statusText NOTIFY statusTextChanged)
    Q_PROPERTY(QString diagnosticPath READ diagnosticPath NOTIFY diagnosticPathChanged)
    Q_PROPERTY(QString pythonExecutable READ pythonExecutable WRITE setPythonExecutable NOTIFY pythonExecutableChanged)
    Q_PROPERTY(QString ffmpegExecutable READ ffmpegExecutable WRITE setFfmpegExecutable NOTIFY ffmpegExecutableChanged)
    Q_PROPERTY(QString ffprobeExecutable READ ffprobeExecutable WRITE setFfprobeExecutable NOTIFY ffprobeExecutableChanged)
    Q_PROPERTY(double frameRate READ frameRate WRITE setFrameRate NOTIFY frameRateChanged)
    Q_PROPERTY(QVariantList analysisHistory READ analysisHistory NOTIFY analysisHistoryChanged)
    Q_PROPERTY(int activeJobCount READ activeJobCount NOTIFY activeJobCountChanged)

public:
    explicit InferenceController(QObject *parent = nullptr);
    ~InferenceController() override;

    bool running() const { return m_isWorker ? m_running : !m_jobs.isEmpty(); }
    QString statusText() const { return m_statusText; }
    QString diagnosticPath() const { return m_diagnosticPath; }
    QString pythonExecutable() const { return m_pythonExecutable; }
    QString ffmpegExecutable() const { return m_ffmpegExecutable; }
    QString ffprobeExecutable() const { return m_ffprobeExecutable; }
    double frameRate() const { return m_frameRate; }
    int activeJobCount() const { return m_isWorker ? (m_running ? 1 : 0) : m_jobs.size(); }

    void setPythonExecutable(const QString &path);
    void setFfmpegExecutable(const QString &path);
    void setFfprobeExecutable(const QString &path);
    void setFrameRate(double framesPerSecond);

    Q_INVOKABLE bool start(const QString &videoPath);
    Q_INVOKABLE bool loadExistingAnalysis(const QString &videoPath);
    Q_INVOKABLE QVariantList analysisHistory() const;
    Q_INVOKABLE QString deleteAnalysisHistory(const QString &resultDirectory);
    Q_INVOKABLE bool loadAnalysisResult(const QString &videoPath, const QString &resultDirectory);
    Q_INVOKABLE void cancel();

signals:
    void runningChanged();
    void statusTextChanged();
    void diagnosticPathChanged();
    void pythonExecutableChanged();
    void ffmpegExecutableChanged();
    void ffprobeExecutableChanged();
    void frameRateChanged();
    void analysisHistoryChanged();
    void historyCleanupFailed(const QString &directory);
    void activeJobCountChanged();
    void taskStatusChanged(const QString &videoPath, const QString &status,
                           int percent, const QString &detail);
    void analysisLoadFailed(const QString &message);
    void inferenceSucceeded(const QString &videoPath,
                            const QStringList &frameUrls,
                            const QStringList &timestampsMs,
                            const QStringList &segmentationRows,
                            const QStringList &actionRows,
                            const QStringList &phaseRows,
                            const QString &resultDirectory,
                            const QStringList &actionNames);
    void inferenceFailed(const QString &message);
    void existingAnalysisLoaded(const QString &videoPath,
                                const QStringList &frameUrls,
                                const QStringList &timestampsMs,
                                const QStringList &segmentationRows,
                                const QStringList &actionRows,
                                const QStringList &phaseRows,
                                const QString &resultDirectory,
                                const QStringList &actionNames);
    void resultFolderReady(const QString &resultDirectory,
                           const QString &previewUrl,
                           int frameCount,
                           const QString &summary);
    void inferenceTaskFailed(const QString &videoPath, const QString &message);
    void inferenceTaskPreviewReady(const QString &videoPath,
                                   const QString &resultDirectory,
                                   const QString &previewUrl,
                                   int frameCount,
                                   const QString &summary);

private slots:
    void readProcessOutput();
    void handleProcessError(QProcess::ProcessError error);
    void handleProcessFinished(int exitCode, QProcess::ExitStatus exitStatus);

private:
    class ResultWriter;
    enum Stage { Idle, ExtractingFrames, RunningInference, SavingResults };

    bool validateModelRoot(QString *errorMessage) const;
    QString resolveExecutable(const QString &configured, const QString &fallbackName) const;
    void launchInference();
    void saveResults();
    void updateProgress();
    void reportProgress(const QString &status, int percent, const QString &detail = QString());
    void finishFailure(const QString &message);
    void setRunning(bool value);
    void setStatusText(const QString &text);
    void appendLog(const QByteArray &bytes);
    bool startSingleJob(const QString &videoPath);
    void removeJob(InferenceController *job);

    QProcess m_process;
    QTimer m_progressTimer;
    ResultWriter *m_writer = nullptr;
    double m_videoDuration = 0;
    int m_predictedFrames = 0;
    int m_percent = -1;
    QString m_progressDetail;
    Stage m_stage = Idle;
    bool m_running = false;
    bool m_cancelRequested = false;
    bool m_modelReady = false;
    QString m_statusText;
    QString m_diagnosticPath;
    QString m_modelRoot;
    QString m_pythonExecutable;
    QString m_ffmpegExecutable;
    QString m_ffprobeExecutable;
    double m_frameRate = 1.0;
    QString m_videoPath;
    QString m_pythonPath;
    QString m_ffmpegPath;
    QString m_modelValidationError;
    QString m_inputRoot;
    QString m_outputRoot;
    QString m_workPath;
    QByteArray m_log;
    QByteArray m_extractionOutput;
    QList<double> m_extractedPts;
    QStringList m_timestampsMs;
    QTemporaryDir *m_workDir = nullptr;
    QList<QPointer<QThread>> m_analysisLoadThreads;
    QList<QPointer<QThread>> m_historyCleanupThreads;
    quint64 m_analysisLoadRequestId = 0;
    bool m_isWorker = false;
    QString m_jobVideoPath;
    QList<QPointer<InferenceController>> m_jobs;
};

#endif // INFERENCECONTROLLER_H
