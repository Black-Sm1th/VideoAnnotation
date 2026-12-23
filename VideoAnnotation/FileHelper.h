#ifndef FILEHELPER_H
#define FILEHELPER_H

#include <QObject>
#include <QHash>
#include <QProcess>
#include <QList>
#include <QString>
#include <QStringList>
#include <QUrl>
#include <QVariantList>

// QML 使用的文件 / 路径辅助工具：
// - 把 FileDialog 选出的 file:// URL 转换为本地路径
// - 反之亦然
// - 创建截图保存目录
// - 在 Windows 资源管理器（或对应文件管理器）中定位文件
class FileHelper : public QObject
{
    Q_OBJECT
public:
    explicit FileHelper(QObject *parent = nullptr);
    ~FileHelper() override;
    void setMediaExecutables(const QString &ffmpeg, const QString &ffprobe);

    Q_INVOKABLE QString urlToLocalFile(const QUrl &url) const;
    Q_INVOKABLE QString urlToLocalFile(const QString &url) const;
    Q_INVOKABLE QUrl localFileToUrl(const QString &path) const;

    Q_INVOKABLE bool ensureDir(const QString &dirPath) const;
    Q_INVOKABLE bool fileExists(const QString &path) const;
    Q_INVOKABLE QString fileSizeText(const QString &path) const;
    Q_INVOKABLE void probeVideoDuration(const QString &path);
    Q_INVOKABLE QString masterShotDirectory(const QString &videoPath) const;
    Q_INVOKABLE QVariantList masterShotFolders(const QStringList &videoPaths) const;
    Q_INVOKABLE QVariantList masterShotItems(const QString &directory) const;
    Q_INVOKABLE QString renameMasterShot(const QString &path, const QString &name) const;
    Q_INVOKABLE QString deleteMasterShot(const QString &path) const;
    Q_INVOKABLE void saveMasterShot(const QString &videoPath, const QUrl &source, qint64 positionMs);
    Q_INVOKABLE void requestFrameTimes(const QUrl &source);
    Q_INVOKABLE void requestVideoPreview(const QString &path, bool background = false);
    Q_INVOKABLE void requestTimelineThumbnails(const QString &path, qint64 durationMs);
    Q_INVOKABLE void saveMasterClip(const QString &videoPath, const QUrl &source, qint64 startMs, qint64 endMs);
    Q_INVOKABLE QString cachedPlaybackUrl(const QUrl &source) const;
    Q_INVOKABLE void prepareVideoForPlayback(const QString &path, bool reportErrors);
    Q_INVOKABLE QString loadUserAnnotations(const QString &videoPath) const;
    Q_INVOKABLE bool saveUserAnnotations(const QString &videoPath, const QString &annotationsJson) const;
    Q_INVOKABLE QString loadTimelineEdits(const QString &videoPath) const;
    Q_INVOKABLE bool saveTimelineEdits(const QString &videoPath, const QString &json) const;
    Q_INVOKABLE QString loadTimelineEditsForResult(const QString &videoPath,
                                                   const QString &resultDirectory) const;
    Q_INVOKABLE bool saveTimelineEditsForResult(const QString &videoPath,
                                                const QString &resultDirectory,
                                                const QString &json) const;
    Q_INVOKABLE QStringList importedVideoPaths() const;
    Q_INVOKABLE void setImportedVideoPaths(const QStringList &paths) const;

    // 列出目录下的所有图片文件，按文件名升序，返回 file:// URL 列表（供 QML Image 使用）
    Q_INVOKABLE QStringList listImages(const QString &dirPath) const;

    Q_INVOKABLE virtual QString defaultSnapshotDir() const;
    Q_INVOKABLE QString suggestSnapshotPath(const QString &videoSource,
                                            qint64 positionMs) const;

    Q_INVOKABLE bool revealInExplorer(const QString &path) const;
    Q_INVOKABLE bool openDir(const QString &dirPath) const;

signals:
    void videoDurationReady(const QString &path, qint64 durationMs);
    void masterShotSaved(const QString &path);
    void masterShotFailed(const QString &reason);
    void frameTimesReady(const QUrl &source, const QVariantList &timestampsMs);
    void videoPreviewReady(const QString &videoPath, const QString &previewUrl);
    void timelineThumbnailsReady(const QString &videoPath, qint64 durationMs, const QStringList &urls);
    void masterClipSaved(const QString &path);
    void masterClipFailed(const QString &reason);
    void videoPlaybackPreparing(const QString &videoPath);
    void videoPlaybackReady(const QString &videoPath, const QString &playbackUrl);
    void videoPlaybackFailed(const QString &videoPath, const QString &reason);

private:
    QString resolveFfprobe() const;
    void removeDurationProbe(QProcess *process);
    QString resolveFfmpeg() const;
    QString runtimeFfmpegLibraryDirectory() const;
    void removePreviewProcess(QProcess *process);
    void finishPlaybackProbe(QProcess *process);
    void startPlaybackTranscode(const QString &path);
    void finishPlaybackTranscode(QProcess *process);

    QList<QProcess *> m_durationProcesses;
    QHash<QProcess *, QString> m_durationProbePaths;
    QProcess *m_masterShotProcess = nullptr;
    QProcess *m_masterClipProcess = nullptr;
    QList<QProcess *> m_thumbnailProcesses;
    QProcess *m_frameTimesProcess = nullptr;
    QUrl m_frameTimesSource;
    static constexpr int MaxBackgroundPreviews = 2;
    QStringList m_pendingPreviewPaths;
    QList<QProcess *> m_previewProcesses;
    QHash<QProcess *, QString> m_previewVideoPaths;
    QHash<QProcess *, QString> m_previewOutputPaths;
    QList<QProcess *> m_playbackProbeProcesses;
    QHash<QProcess *, QString> m_playbackProbePaths;
    QHash<QProcess *, bool> m_playbackProbeReportErrors;
    QList<QProcess *> m_playbackProcesses;
    QHash<QProcess *, QString> m_playbackSourcePaths;
    QHash<QProcess *, QString> m_playbackOutputPaths;
    QHash<QProcess *, QString> m_playbackTemporaryPaths;
    QHash<QProcess *, QString> m_playbackErrors;
    QString m_ffmpegExecutable;
    QString m_ffprobeExecutable;
};

#endif // FILEHELPER_H
