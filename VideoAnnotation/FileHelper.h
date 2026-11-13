#ifndef FILEHELPER_H
#define FILEHELPER_H

#include <QObject>
#include <QHash>
#include <QProcess>
#include <QList>
#include <QString>
#include <QStringList>
#include <QUrl>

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

    Q_INVOKABLE QString urlToLocalFile(const QUrl &url) const;
    Q_INVOKABLE QString urlToLocalFile(const QString &url) const;
    Q_INVOKABLE QUrl localFileToUrl(const QString &path) const;

    Q_INVOKABLE bool ensureDir(const QString &dirPath) const;
    Q_INVOKABLE bool fileExists(const QString &path) const;
    Q_INVOKABLE QString fileSizeText(const QString &path) const;
    Q_INVOKABLE void probeVideoDuration(const QString &path);
    Q_INVOKABLE void requestVideoPreview(const QString &path);
    Q_INVOKABLE void prepareVideoForPlayback(const QString &path);
    Q_INVOKABLE QString loadUserAnnotations(const QString &videoPath) const;
    Q_INVOKABLE bool saveUserAnnotations(const QString &videoPath, const QString &annotationsJson) const;
    Q_INVOKABLE QStringList importedVideoPaths() const;
    Q_INVOKABLE void setImportedVideoPaths(const QStringList &paths) const;

    // 列出目录下的所有图片文件，按文件名升序，返回 file:// URL 列表（供 QML Image 使用）
    Q_INVOKABLE QStringList listImages(const QString &dirPath) const;

    Q_INVOKABLE QString defaultSnapshotDir() const;
    Q_INVOKABLE QString suggestSnapshotPath(const QString &videoSource,
                                            qint64 positionMs) const;

    Q_INVOKABLE bool revealInExplorer(const QString &path) const;
    Q_INVOKABLE bool openDir(const QString &dirPath) const;

signals:
    void videoDurationReady(const QString &path, qint64 durationMs);
    void videoPreviewReady(const QString &videoPath, const QString &previewUrl);
    void videoPlaybackPreparing(const QString &videoPath);
    void videoPlaybackReady(const QString &videoPath, const QString &playbackUrl);
    void videoPlaybackFailed(const QString &videoPath, const QString &reason);

private:
    QString resolveFfprobe() const;
    void removeDurationProbe(QProcess *process);
    QString resolveFfmpeg() const;
    QString runtimeFfmpegLibraryDirectory() const;
    void removePreviewProcess(QProcess *process);
    QString videoProbeText(const QString &program, const QStringList &arguments) const;
    void finishPlaybackTranscode(QProcess *process);

    QList<QProcess *> m_durationProcesses;
    QHash<QProcess *, QString> m_durationProbePaths;
    QList<QProcess *> m_previewProcesses;
    QHash<QProcess *, QString> m_previewVideoPaths;
    QHash<QProcess *, QString> m_previewOutputPaths;
    QList<QProcess *> m_playbackProcesses;
    QHash<QProcess *, QString> m_playbackSourcePaths;
    QHash<QProcess *, QString> m_playbackOutputPaths;
    QHash<QProcess *, QString> m_playbackErrors;
};

#endif // FILEHELPER_H
