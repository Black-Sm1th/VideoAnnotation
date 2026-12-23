#include "InferenceController.h"
#include "FileHelper.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QFont>
#include <QGuiApplication>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickItemGrabResult>
#include <QQuickWindow>
#include <QSettings>
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QTest>

class TestFileHelper : public QObject
{
    Q_OBJECT
public:
    QVariantList savedPaths;
    Q_INVOKABLE QVariantList importedVideoPaths() const { return savedPaths; }
    Q_INVOKABLE void setImportedVideoPaths(const QVariantList &paths) { savedPaths = paths; }
    Q_INVOKABLE bool fileExists(const QString &) const { return true; }
    Q_INVOKABLE QUrl localFileToUrl(const QString &path) const { return QUrl::fromLocalFile(path); }
    Q_INVOKABLE QString urlToLocalFile(const QUrl &url) const { return url.toLocalFile(); }
    Q_INVOKABLE QString fileSizeText(const QString &) const { return QStringLiteral("1 KB"); }
    Q_INVOKABLE void probeVideoDuration(const QString &) {}
    Q_INVOKABLE QString loadTimelineEdits(const QString &) const { return QStringLiteral("{}"); }
};

class MasterShotTestFileHelper : public FileHelper
{
public:
    QString snapshotDirectory;
    QString defaultSnapshotDir() const override { return snapshotDirectory; }
};

class DeletionTests : public QObject
{
    Q_OBJECT
private:
    QString appData;
    int fixtureId = 0;

    bool writeFile(const QString &path, const QByteArray &contents)
    {
        QFile file(path);
        return file.open(QIODevice::WriteOnly) && file.write(contents) == contents.size();
    }

    QJsonObject makeRun(const QString &video, const QString &hashDir, const QString &name, int created)
    {
        const QDir run(QDir(hashDir).filePath(name));
        QDir().mkpath(run.filePath(QStringLiteral("label")));
        QDir().mkpath(run.filePath(QStringLiteral("action")));
        QDir().mkpath(run.filePath(QStringLiteral("phase")));
        QImage image(1, 1, QImage::Format_RGB32);
        image.fill(Qt::black);
        if (!image.save(run.filePath(QStringLiteral("label/0001.png"))) ||
            !writeFile(run.filePath(QStringLiteral("action/0001.txt")), "0 0 0 0 0 0 0 0 0") ||
            !writeFile(run.filePath(QStringLiteral("phase/0001.txt")), "0"))
            return QJsonObject();
        const QFileInfo videoInfo(video);
        QJsonObject manifest{
            {QStringLiteral("videoPath"), QDir::cleanPath(videoInfo.canonicalFilePath()).toCaseFolded()},
            {QStringLiteral("sourceVideoPath"), videoInfo.absoluteFilePath()},
            {QStringLiteral("videoSize"), static_cast<double>(videoInfo.size())},
            {QStringLiteral("videoModifiedMs"), static_cast<double>(videoInfo.lastModified().toMSecsSinceEpoch())},
            {QStringLiteral("resultDirectory"), name},
            {QStringLiteral("createdMs"), created},
            {QStringLiteral("timestampsMs"), QJsonArray{QStringLiteral("0")}},
            {QStringLiteral("segmentationRows"), QJsonArray{QStringLiteral("")}},
            {QStringLiteral("actionRows"), QJsonArray{QStringLiteral("0 0 0 0 0 0 0 0 0")}},
            {QStringLiteral("phaseRows"), QJsonArray{QStringLiteral("0")}}
        };
        if (!writeFile(run.filePath(QStringLiteral("analysis.json")), QJsonDocument(manifest).toJson()))
            return QJsonObject();
        return manifest;
    }

    void createFixture(QString *video, QString *hashDir, QString *oldRun, QString *newRun)
    {
        *video = QDir(appData).filePath(QStringLiteral("video%1.mp4").arg(++fixtureId));
        QVERIFY(QDir().mkpath(appData));
        QVERIFY(writeFile(*video, "source video"));
        const QByteArray hash = QCryptographicHash::hash(
            QDir::cleanPath(*video).toUtf8(), QCryptographicHash::Sha256).toHex().left(16);
        *hashDir = QDir(appData).filePath(QStringLiteral("AIResults/") + QString::fromLatin1(hash));
        *oldRun = QDir(*hashDir).filePath(QStringLiteral("run_old"));
        *newRun = QDir(*hashDir).filePath(QStringLiteral("run_new"));
        QVERIFY(!makeRun(*video, *hashDir, QStringLiteral("run_old"), 1).isEmpty());
        const QJsonObject latest = makeRun(*video, *hashDir, QStringLiteral("run_new"), 2);
        QVERIFY(!latest.isEmpty());
        QVERIFY(writeFile(QDir(*hashDir).filePath(QStringLiteral("latest.json")),
                          QJsonDocument(latest).toJson()));
    }

    bool popupIsCentered(QObject *popup, QQuickWindow *window) const
    {
        auto *background = popup->property("background").value<QQuickItem *>();
        if (!popup->property("opened").toBool() || !background || !background->isVisible() ||
            background->window() != window || background->boundingRect().isEmpty()) return false;
        const auto center = background->mapToScene(background->boundingRect().center());
        return qAbs(center.x() - window->width() / 2.0) <= 1.0 &&
               qAbs(center.y() - window->height() / 2.0) <= 1.0;
    }

private slots:
    void timelineEditsAreIsolatedPerAnalysisResult()
    {
        QVERIFY(QDir().mkpath(appData));
        QTemporaryDir directory(QDir(appData).filePath(QStringLiteral("timeline-XXXXXX")));
        QVERIFY(directory.isValid());
        const QString video = QDir(directory.path()).filePath(QStringLiteral("source.mp4"));
        QVERIFY(writeFile(video, "source video"));

        FileHelper helper;
        const QString sourceEdits = QString::fromUtf8(QJsonDocument(QJsonObject{
            {QStringLiteral("phase"), QJsonArray{QJsonObject{
                {QStringLiteral("start"), 0}, {QStringLiteral("end"), 1000},
                {QStringLiteral("value"), QStringLiteral("2")}}}}
        }).toJson(QJsonDocument::Compact));
        const QString firstResultEdits = QString::fromUtf8(QJsonDocument(QJsonObject{
            {QStringLiteral("phase"), QJsonArray{QJsonObject{
                {QStringLiteral("start"), 0}, {QStringLiteral("end"), 1000},
                {QStringLiteral("value"), QStringLiteral("4")}}}}
        }).toJson(QJsonDocument::Compact));

        QVERIFY(helper.loadTimelineEdits(QString()).isEmpty());
        QVERIFY(!helper.saveTimelineEdits(QString(), sourceEdits));
        QVERIFY(helper.saveTimelineEdits(video, sourceEdits));
        QCOMPARE(helper.loadTimelineEditsForResult(video, QStringLiteral("run-one")), sourceEdits);
        QVERIFY(helper.saveTimelineEditsForResult(video, QStringLiteral("run-one"), firstResultEdits));
        QCOMPARE(helper.loadTimelineEdits(video), sourceEdits);
        QCOMPARE(helper.loadTimelineEditsForResult(video, QStringLiteral("run-one")), firstResultEdits);
        QCOMPARE(helper.loadTimelineEditsForResult(video, QStringLiteral("run-two")), sourceEdits);
    }

    void masterShotFilesRemainUsableAfterRename()
    {
        QVERIFY(QDir().mkpath(appData));
        QTemporaryDir directory(QDir(appData).filePath(QStringLiteral("master-XXXXXX")));
        QVERIFY(directory.isValid());
        MasterShotTestFileHelper helper;
        helper.snapshotDirectory = directory.path();
        const QString source = QDir(directory.path()).filePath(QStringLiteral("source/video.mp4"));
        const QString secondSource = QDir(directory.path()).filePath(QStringLiteral("other/video.mp4"));
        const QString album = helper.masterShotDirectory(source);
        QVERIFY(QDir().mkpath(album));
        const QString image = QDir(album).filePath(QStringLiteral("video_00-01-02-345_20261214_120000.png"));
        const QString clip = QDir(album).filePath(QStringLiteral("video_1234-5678.mp4"));
        QVERIFY(writeFile(image, "image"));
        QVERIFY(writeFile(clip, "clip"));

        QVariantList folders = helper.masterShotFolders({source, source, secondSource});
        QCOMPARE(folders.size(), 2);
        QCOMPARE(folders.at(0).toMap().value(QStringLiteral("count")).toInt(), 2);
        QCOMPARE(folders.at(1).toMap().value(QStringLiteral("count")).toInt(), 0);
        QVariantList items = helper.masterShotItems(album);
        QCOMPARE(items.size(), 2);
        QVariantMap imageEntry;
        QVariantMap clipEntry;
        for (const QVariant &item : items) {
            const QVariantMap entry = item.toMap();
            if (entry.value(QStringLiteral("isVideo")).toBool()) clipEntry = entry;
            else imageEntry = entry;
        }
        QCOMPARE(imageEntry.value(QStringLiteral("startMs")).toLongLong(), qint64(62345));
        QCOMPARE(clipEntry.value(QStringLiteral("startMs")).toLongLong(), qint64(1234));
        QCOMPARE(clipEntry.value(QStringLiteral("endMs")).toLongLong(), qint64(5678));
        QVERIFY(helper.renameMasterShot(image, QStringLiteral("自定义名称")).isEmpty());
        const QString renamed = QDir(album).filePath(QStringLiteral("自定义名称.png"));
        QVERIFY(QFileInfo::exists(renamed));
        items = helper.masterShotItems(album);
        for (const QVariant &item : items) {
            const QVariantMap entry = item.toMap();
            if (!entry.value(QStringLiteral("isVideo")).toBool())
                QCOMPARE(entry.value(QStringLiteral("startMs")).toLongLong(), qint64(62345));
        }
        QVERIFY(!helper.renameMasterShot(clip, QStringLiteral("bad/name")).isEmpty());
        QVERIFY(!helper.deleteMasterShot(QDir(directory.path()).filePath(QStringLiteral("unrelated.png"))).isEmpty());
        QVERIFY(helper.deleteMasterShot(renamed).isEmpty());
        QVERIFY(helper.renameMasterShot(clip, QStringLiteral("手术片段")).isEmpty());
        const QVariantMap renamedClip = helper.masterShotItems(album).first().toMap();
        QCOMPARE(renamedClip.value(QStringLiteral("startMs")).toLongLong(), qint64(1234));
        QCOMPARE(renamedClip.value(QStringLiteral("endMs")).toLongLong(), qint64(5678));
        folders = helper.masterShotFolders({});
        QCOMPARE(folders.size(), 1);
        QVERIFY(folders.first().toMap().value(QStringLiteral("videoPath")).toString().isEmpty());
        QCOMPARE(folders.first().toMap().value(QStringLiteral("count")).toInt(), 1);
    }

    void uninstallResetKeepsExportsOutOfReinstalledMasterShotLibrary()
    {
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        MasterShotTestFileHelper helper;
        helper.snapshotDirectory = directory.path();
        const QString source = directory.filePath(QStringLiteral("原片.mp4"));
        QVERIFY(writeFile(source, "original"));
        const QString legacyAlbum = helper.masterShotDirectory(source);
        QVERIFY(QDir().mkpath(legacyAlbum));
        const QString image = QDir(legacyAlbum).filePath(QStringLiteral("旧截图.png"));
        const QString clip = QDir(legacyAlbum).filePath(QStringLiteral("旧片段.mp4"));
        QVERIFY(writeFile(image, "image"));
        QVERIFY(writeFile(clip, "clip"));
        QCOMPARE(helper.masterShotFolders({}).size(), 1);
        QCOMPARE(helper.masterShotItems(legacyAlbum).size(), 2);

        QSettings settings;
        const QString key = QStringLiteral("videoLibrary/masterShotGeneration");
        settings.setValue(key, 1);
        MasterShotTestFileHelper reinstalled;
        reinstalled.snapshotDirectory = directory.path();
        QVERIFY(reinstalled.masterShotFolders({}).isEmpty());
        QVERIFY(reinstalled.masterShotItems(legacyAlbum).isEmpty());
        QCOMPARE(reinstalled.masterShotFolders({source}).first().toMap().value("count").toInt(), 0);
        QVERIFY(!reinstalled.deleteMasterShot(image).isEmpty());
        QVERIFY(!reinstalled.renameMasterShot(clip, QStringLiteral("changed")).isEmpty());

        const QString newAlbum = reinstalled.masterShotDirectory(source);
        QVERIFY(newAlbum != legacyAlbum);
        QVERIFY(QDir().mkpath(newAlbum));
        const QString newImage = QDir(newAlbum).filePath(QStringLiteral("新截图.png"));
        QVERIFY(writeFile(newImage, "new image"));
        QCOMPARE(reinstalled.masterShotFolders({}).size(), 1);
        QCOMPARE(reinstalled.masterShotItems(newAlbum).size(), 1);
        settings.setValue(key, 2);
        QVERIFY(reinstalled.masterShotFolders({}).isEmpty());
        QVERIFY(reinstalled.masterShotItems(newAlbum).isEmpty());
        for (const QString &file : {source, image, clip, newImage})
            QVERIFY(QFileInfo::exists(file));
        settings.remove(key);
    }

    void masterShotTabOpensSavedFiles()
    {
        QVERIFY(QDir().mkpath(appData));
        QTemporaryDir directory(QDir(appData).filePath(QStringLiteral("master-ui-XXXXXX")));
        QVERIFY(directory.isValid());
        MasterShotTestFileHelper helper;
        helper.snapshotDirectory = directory.path();
        const QString source = QDir(directory.path()).filePath(QStringLiteral("source.mp4"));
        const QString sampleVideo = qEnvironmentVariable("VIDEOANNOTATION_TEST_VIDEO");
        if (sampleVideo.isEmpty()) {
            QVERIFY(writeFile(source, "test video"));
        } else {
            QVERIFY(QFile::copy(sampleVideo, source));
            helper.setMediaExecutables(qEnvironmentVariable("VIDEOANNOTATION_TEST_FFMPEG"),
                                       qEnvironmentVariable("VIDEOANNOTATION_TEST_FFPROBE"));
        }
        const QString album = helper.masterShotDirectory(source);
        QVERIFY(QDir().mkpath(album));
        QImage image(16, 16, QImage::Format_RGB32);
        image.fill(Qt::red);
        QVERIFY(image.save(QDir(album).filePath(QStringLiteral("source_00-00-01-234_20261214_120000.png"))));
        helper.setImportedVideoPaths({source});

        InferenceController controller;
        QQmlEngine engine;
        engine.rootContext()->setContextProperty(QStringLiteral("fileHelper"), &helper);
        engine.rootContext()->setContextProperty(QStringLiteral("inferenceController"), &controller);
        engine.rootContext()->setContextProperty(QStringLiteral("appFontFamily"), QStringLiteral("Microsoft YaHei"));
        QQmlComponent component(&engine, QUrl(QStringLiteral("qrc:/qml/main.qml")));
        QScopedPointer<QObject> root(component.create());
        QVERIFY2(root, qPrintable(component.errorString()));
        auto *window = qobject_cast<QQuickWindow *>(root.data());
        QVERIFY(window);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_TEST_NATIVE_PLATFORM"))
            window->setOpacity(0);
        window->setWidth(1280);
        window->setHeight(800);
        QTRY_COMPARE_WITH_TIMEOUT(root->property("masterFolders").toList().size(), 1, 3000);
        QObject *tabs = root->findChild<QObject *>(QStringLiteral("libraryTabsRepeater"));
        QVERIFY(tabs);
        QQuickItem *tab = nullptr;
        QVERIFY(QMetaObject::invokeMethod(tabs, "itemAt", Q_RETURN_ARG(QQuickItem *, tab), Q_ARG(int, 1)));
        QVERIFY(tab);
        const QPoint point = tab->mapToScene(QPointF(tab->width() / 2, tab->height() / 2)).toPoint();
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, point);
        QObject *folders = root->findChild<QObject *>(QStringLiteral("masterFoldersRepeater"));
        QVERIFY(folders);
        QTRY_COMPARE(folders->property("count").toInt(), 1);
        QQuickItem *folder = nullptr;
        QVERIFY(QMetaObject::invokeMethod(folders, "itemAt", Q_RETURN_ARG(QQuickItem *, folder), Q_ARG(int, 0)));
        QVERIFY(folder);
        const QPoint folderPoint = folder->mapToScene(QPointF(folder->width() / 2, folder->height() / 2)).toPoint();
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, folderPoint);
        QTRY_VERIFY(root->property("masterViewVisible").toBool());
        auto *view = root->findChild<QQuickItem *>(QStringLiteral("masterShotView"));
        QVERIFY(view);
        QTRY_COMPARE(view->property("items").toList().size(), 1);
        QObject *cards = view->findChild<QObject *>(QStringLiteral("masterCardsRepeater"));
        QVERIFY(cards);
        QTRY_COMPARE(cards->property("count").toInt(), 1);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_MASTER_SCREENSHOT")) {
            const auto grab = window->contentItem()->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_MASTER_SCREENSHOT")));
        }
        QQuickItem *card = nullptr;
        QVERIFY(QMetaObject::invokeMethod(cards, "itemAt", Q_RETURN_ARG(QQuickItem *, card), Q_ARG(int, 0)));
        QVERIFY(card);
        QObject *actions = card->findChild<QObject *>(QStringLiteral("masterCardActions"));
        QVERIFY(actions);
        QQuickItem *renameButton = nullptr;
        QVERIFY(QMetaObject::invokeMethod(actions, "itemAt", Q_RETURN_ARG(QQuickItem *, renameButton), Q_ARG(int, 1)));
        QVERIFY(renameButton);
        QVERIFY(QMetaObject::invokeMethod(renameButton, "clicked"));
        QObject *renameDialog = view->findChild<QObject *>(QStringLiteral("renameMasterDialog"));
        QObject *renameField = view->findChild<QObject *>(QStringLiteral("renameMasterField"));
        QObject *renameFooter = view->findChild<QObject *>(QStringLiteral("renameMasterFooter"));
        QVERIFY(renameDialog && renameField && renameFooter);
        QVERIFY(renameDialog->property("visible").toBool());
        QVERIFY(renameField->setProperty("text", QStringLiteral("示例镜头")));
        QVERIFY(QMetaObject::invokeMethod(renameFooter, "accepted"));
        QTRY_VERIFY(QFileInfo::exists(QDir(album).filePath(QStringLiteral("示例镜头.png"))));
        QTRY_COMPARE(view->property("items").toList().first().toMap().value(QStringLiteral("startMs")).toInt(), 1234);
        QVERIFY(QMetaObject::invokeMethod(cards, "itemAt", Q_RETURN_ARG(QQuickItem *, card), Q_ARG(int, 0)));
        QVERIFY(card);
        QObject *library = root->findChild<QObject *>(QStringLiteral("videoLibrary"));
        QVERIFY(library);
        const int originalPosition = library->property("activePositionMs").toInt();
        QSignalSpy locateRequests(view, SIGNAL(locateRequested(QVariant)));
        QVERIFY(locateRequests.isValid());
        const QPoint cardPoint = card->mapToScene(QPointF(card->width() / 2, 50)).toPoint();
        QTest::mouseDClick(window, Qt::LeftButton, Qt::NoModifier, cardPoint);
        auto *photo = view->findChild<QQuickItem *>("masterShotImage");
        QVERIFY(photo && photo->isVisible() && view->isVisible());
        QTRY_COMPARE(photo->property("status").toInt(), 1); // Image.Ready
        const QUrl savedImage = QUrl::fromLocalFile(QDir(album).filePath(QStringLiteral("示例镜头.png")));
        QCOMPARE(photo->property("source").toUrl(), savedImage);
        QVERIFY(photo->width() > card->width());
        QVERIFY(!view->findChild<QObject *>("masterClipPlayer"));
        QCOMPARE(library->property("activePositionMs").toInt(), originalPosition);
        QCOMPARE(locateRequests.count(), 0);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_IMAGE_SCREENSHOT")) {
            const auto grab = view->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_IMAGE_SCREENSHOT")));
        }
        auto *back = view->findChild<QQuickItem *>("masterBackButton");
        QVERIFY(back && back->isVisible());
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          back->mapToScene(back->boundingRect().center()).toPoint());
        QTRY_VERIFY(card->isVisible() && !view->findChild<QObject *>("masterShotImage"));
        actions = card->findChild<QObject *>(QStringLiteral("masterCardActions"));
        QQuickItem *openButton = nullptr;
        QVERIFY(actions && QMetaObject::invokeMethod(actions, "itemAt", Q_RETURN_ARG(QQuickItem *, openButton), Q_ARG(int, 0)));
        QVERIFY(openButton && openButton->isVisible());
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          openButton->mapToScene(openButton->boundingRect().center()).toPoint());
        photo = view->findChild<QQuickItem *>("masterShotImage");
        QVERIFY(photo && photo->isVisible());
        QCOMPARE(photo->property("source").toUrl(), savedImage);
        QCOMPARE(locateRequests.count(), 0);
        auto *locate = view->findChild<QQuickItem *>("masterLocateSourceButton");
        QVERIFY(locate && locate->isVisible());
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          locate->mapToScene(locate->boundingRect().center()).toPoint());
        QCOMPARE(locateRequests.count(), 1);
        QTRY_VERIFY(!root->property("masterViewVisible").toBool());
        QTRY_VERIFY(!view->findChild<QObject *>("masterShotImage"));
        if (!sampleVideo.isEmpty()) {
            QTRY_VERIFY_WITH_TIMEOUT(qAbs(library->property("activePositionMs").toInt() - 1234) < 100, 6000);
        }
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, folderPoint);
        QTRY_VERIFY(root->property("masterViewVisible").toBool());
        QVERIFY(QMetaObject::invokeMethod(cards, "itemAt", Q_RETURN_ARG(QQuickItem *, card), Q_ARG(int, 0)));
        QVERIFY(card);
        actions = card->findChild<QObject *>(QStringLiteral("masterCardActions"));
        QVERIFY(actions);
        QQuickItem *deleteButton = nullptr;
        QVERIFY(QMetaObject::invokeMethod(actions, "itemAt", Q_RETURN_ARG(QQuickItem *, deleteButton), Q_ARG(int, 3)));
        QVERIFY(deleteButton);
        QVERIFY(QMetaObject::invokeMethod(deleteButton, "clicked"));
        QObject *deleteDialog = view->findChild<QObject *>(QStringLiteral("deleteMasterDialog"));
        QObject *deleteFooter = view->findChild<QObject *>(QStringLiteral("deleteMasterFooter"));
        QVERIFY(deleteDialog && deleteFooter);
        QVERIFY(deleteDialog->property("visible").toBool());
        QTRY_VERIFY(popupIsCentered(deleteDialog, window));
        QVERIFY(QMetaObject::invokeMethod(deleteFooter, "accepted"));
        QTRY_COMPARE(view->property("items").toList().size(), 0);
        QVERIFY(!QFileInfo::exists(QDir(album).filePath(QStringLiteral("示例镜头.png"))));
        helper.setImportedVideoPaths({});
    }

    void hevcFirstSelection_data()
    {
        QTest::addColumn<QString>("extension");
        QTest::addColumn<bool>("cached");
        QTest::addColumn<bool>("fromHistory");
        QTest::newRow("cached-raw") << QStringLiteral("265") << true << false;
        QTest::newRow("cached-mp4") << QStringLiteral("mp4") << true << false;
        QTest::newRow("cached-from-history") << QStringLiteral("265") << true << true;
        QTest::newRow("uncached-raw") << QStringLiteral("265") << false << false;
    }

    void hevcFirstSelection()
    {
        const QString ffmpeg = qEnvironmentVariable("VIDEOANNOTATION_TEST_FFMPEG",
                                                     QStandardPaths::findExecutable("ffmpeg"));
        const QString ffprobe = qEnvironmentVariable("VIDEOANNOTATION_TEST_FFPROBE",
                                                      QStandardPaths::findExecutable("ffprobe"));
        if (ffmpeg.isEmpty() || ffprobe.isEmpty())
            QSKIP("Set VIDEOANNOTATION_TEST_FFMPEG and VIDEOANNOTATION_TEST_FFPROBE for HEVC playback");
        QFETCH(QString, extension);
        QFETCH(bool, cached);
        QFETCH(bool, fromHistory);
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        const QString video = directory.filePath(QStringLiteral("首次播放.%1").arg(extension));
        QCOMPARE(QProcess::execute(ffmpeg, {"-loglevel", "error", "-f", "lavfi", "-i",
            "testsrc2=s=320x180:r=25:d=4", "-c:v", "libx265", "-preset", "ultrafast",
            "-x265-params", "log-level=error", "-f", extension == "265" ? "hevc" : "mp4", video}), 0);

        QUrl cachedUrl;
        if (cached) {
            FileHelper previousSession;
            previousSession.setMediaExecutables(ffmpeg, ffprobe);
            QSignalSpy ready(&previousSession, &FileHelper::videoPlaybackReady);
            previousSession.prepareVideoForPlayback(video, false);
            QTRY_COMPARE_WITH_TIMEOUT(ready.count(), 1, 10000);
            cachedUrl = ready.first().at(1).toUrl();
            QVERIFY(QFileInfo(cachedUrl.toLocalFile()).size() > 0);
        }

        MasterShotTestFileHelper helper;
        helper.snapshotDirectory = directory.path();
        helper.setMediaExecutables(ffmpeg, ffprobe);
        helper.setImportedVideoPaths({video});
        InferenceController controller;
        QQmlEngine engine;
        engine.rootContext()->setContextProperty("fileHelper", &helper);
        engine.rootContext()->setContextProperty("inferenceController", &controller);
        engine.rootContext()->setContextProperty("appFontFamily", QStringLiteral("Microsoft YaHei"));
        QQmlComponent component(&engine, QUrl("qrc:/qml/main.qml"));
        QScopedPointer<QObject> root(component.create());
        QVERIFY2(root, qPrintable(component.errorString()));
        auto *window = qobject_cast<QQuickWindow *>(root.data());
        auto *library = root->findChild<QObject *>("videoLibrary");
        auto *cards = root->findChild<QObject *>("videoItemsRepeater");
        auto *player = root->findChild<QObject *>("videoMediaPlayer");
        auto *output = root->findChild<QQuickItem *>("mainVideoOutput");
        QVERIFY(window && library && cards && player && output);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_TEST_NATIVE_PLATFORM"))
            window->setOpacity(0);
        window->resize(1280, 800);
        QQuickItem *card = nullptr;
        QVERIFY(QMetaObject::invokeMethod(cards, "itemAt", Q_RETURN_ARG(QQuickItem *, card), Q_ARG(int, 0)));
        QVERIFY(card);
        QSignalSpy rendered(window, &QQuickWindow::frameSwapped);
        window->update();
        QTRY_VERIFY(!rendered.isEmpty());
        QCOMPARE(library->property("currentIndex").toInt(), -1);
        if (fromHistory) {
            const QString other = directory.filePath(QStringLiteral("other.mp4"));
            QVERIFY(QFile::copy(cachedUrl.toLocalFile(), other));
            library->setProperty("activeHistoryVideoPath", other);
            QTRY_VERIFY(player->property("duration").toInt() > 0);
            QCOMPARE(player->property("source").toUrl(), QUrl::fromLocalFile(other));
        }
        QSignalSpy sources(player, SIGNAL(sourceChanged()));
        QVERIFY(sources.isValid());
        QSignalSpy preparing(&helper, &FileHelper::videoPlaybackPreparing);
        QSignalSpy failed(&helper, &FileHelper::videoPlaybackFailed);
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          card->mapToScene(card->boundingRect().center()).toPoint());
        QCOMPARE(library->property("currentViewPath").toString(), video);
        if (cached) {
            QTRY_VERIFY(!player->property("source").toUrl().isEmpty());
            QCOMPARE(player->property("source").toUrl(), cachedUrl);
        }
        QTRY_VERIFY_WITH_TIMEOUT(player->property("playbackState").toInt() == 1 &&
                                 player->property("position").toInt() > 200, 10000);
        QVERIFY2(failed.isEmpty(), qPrintable(failed.value(0).value(1).toString()));
        QCOMPARE(preparing.count(), cached ? 0 : 1);
        if (cached && !fromHistory) QCOMPARE(sources.count(), 1);
        QVERIFY(player->property("source").toUrl() != QUrl::fromLocalFile(video));
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_TEST_NATIVE_PLATFORM")) {
            QTRY_VERIFY(!output->property("sourceRect").toRectF().isEmpty());
            const auto first = output->grabToImage(QSize(160, 90));
            QVERIFY(first);
            QTRY_VERIFY(!first->image().isNull());
            QTest::qWait(300);
            const auto second = output->grabToImage(QSize(160, 90));
            QVERIFY(second);
            QTRY_VERIFY(!second->image().isNull());
            QVERIFY(first->image() != second->image());
        }
        QVERIFY(QMetaObject::invokeMethod(library, "removeAll"));
        QTRY_COMPARE(player->property("status").toInt(), 1); // NoMedia
    }

    void masterClipPreviewAndPlayback()
    {
        const QString ffmpeg = qEnvironmentVariable("VIDEOANNOTATION_TEST_FFMPEG",
                                                     QStandardPaths::findExecutable("ffmpeg"));
        if (ffmpeg.isEmpty())
            QSKIP("Set VIDEOANNOTATION_TEST_FFMPEG to run the clip playback test");
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        MasterShotTestFileHelper helper;
        helper.snapshotDirectory = directory.path();
        helper.setMediaExecutables(ffmpeg, qEnvironmentVariable("VIDEOANNOTATION_TEST_FFPROBE"));
        const QString source = directory.filePath(QStringLiteral("原视频.mp4"));
        // Red before the saved interval, green throughout it, blue afterwards.
        QCOMPARE(QProcess::execute(ffmpeg, {"-loglevel", "error", "-f", "lavfi", "-i",
            "color=red:s=320x180:r=25:d=6,drawbox=color=green:t=fill:enable='between(t,1,2.99)',"
            "drawbox=color=blue:t=fill:enable='gte(t,3)'", "-c:v", "libx264", source}), 0);
        QSignalSpy saved(&helper, &FileHelper::masterClipSaved);
        QSignalSpy failed(&helper, &FileHelper::masterClipFailed);
        helper.saveMasterClip(source, QUrl::fromLocalFile(source), 1000, 3000);
        QTRY_VERIFY_WITH_TIMEOUT(!saved.isEmpty() || !failed.isEmpty(), 10000);
        QVERIFY2(!saved.isEmpty(), qPrintable(failed.value(0).value(0).toString()));
        const QString clip = QDir::fromNativeSeparators(saved.first().first().toString());
        const QDir album = QFileInfo(clip).dir();
        for (int i = 1; i <= 3; ++i)
            QVERIFY(QFile::copy(source, album.filePath(QStringLiteral("对照%1.mp4").arg(i))));
        const QVariantMap folder = helper.masterShotFolders({source}).first().toMap();

        InferenceController controller;
        QQmlEngine engine;
        engine.rootContext()->setContextProperty(QStringLiteral("fileHelper"), &helper);
        engine.rootContext()->setContextProperty(QStringLiteral("inferenceController"), &controller);
        engine.rootContext()->setContextProperty(QStringLiteral("appFontFamily"), QStringLiteral("Microsoft YaHei"));
        QQmlComponent component(&engine, QUrl(QStringLiteral("qrc:/qml/main.qml")));
        QScopedPointer<QObject> root(component.create());
        QVERIFY2(root, qPrintable(component.errorString()));
        auto *window = qobject_cast<QQuickWindow *>(root.data());
        QVERIFY(window);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_TEST_NATIVE_PLATFORM"))
            window->setOpacity(0);
        window->resize(1280, 800);
        QTRY_COMPARE(root->property("masterFolders").toList().size(), 1);
        auto *library = root->findChild<QObject *>("videoLibrary");
        QVERIFY(library);
        QSignalSpy sourceChanges(library, SIGNAL(currentSourceChanged()));
        QVERIFY(sourceChanges.isValid());
        QVERIFY(QMetaObject::invokeMethod(root.data(), "openMasterFolder", Q_ARG(QVariant, folder)));
        QCOMPARE(sourceChanges.count(), 0);
        auto *view = root->findChild<QQuickItem *>("masterShotView");
        QVERIFY(view && view->isVisible());
        QObject *cards = view->findChild<QObject *>("masterCardsRepeater");
        QVERIFY(cards);
        QTRY_COMPARE(cards->property("count").toInt(), 4);
        QQuickItem *preview = nullptr;
        for (int i = 0; i < 4; ++i) {
            QQuickItem *card = nullptr;
            QVERIFY(QMetaObject::invokeMethod(cards, "itemAt", Q_RETURN_ARG(QQuickItem *, card), Q_ARG(int, i)));
            QVERIFY(card);
            auto *image = card->findChild<QQuickItem *>("masterShotPreview");
            QVERIFY(image);
            QTRY_COMPARE_WITH_TIMEOUT(image->property("status").toInt(), 1, 6000); // Image.Ready
            const QImage frame(image->property("source").toUrl().toLocalFile());
            QVERIFY(!frame.isNull());
            const QColor color = frame.pixelColor(frame.rect().center());
            if (card->property("entry").toMap().value("path").toString() == clip) {
                QVERIFY(color.green() > 100 && color.red() < 30 && color.blue() < 30);
                preview = image;
            } else {
                QVERIFY(color.red() > 200 && color.green() < 30);
            }
        }
        QVERIFY(preview);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_CLIP_SCREENSHOT")) {
            const auto grab = view->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_CLIP_SCREENSHOT")));
        }
        const QPoint center = preview->mapToScene(preview->boundingRect().center()).toPoint();
        QTest::mouseDClick(window, Qt::LeftButton, Qt::NoModifier, center);
        QTRY_VERIFY(view->findChild<QObject *>("masterClipPlayer"));
        QObject *player = view->findChild<QObject *>("masterClipPlayer");
        QCOMPARE(player->property("source").toUrl(), QUrl::fromLocalFile(clip));
        QVERIFY(view->isVisible());
        QTRY_VERIFY_WITH_TIMEOUT(player->property("position").toInt() > 0, 6000);
        QVERIFY(qAbs(player->property("duration").toInt() - 2000) <= 50);
        QVERIFY(QMetaObject::invokeMethod(player, "togglePlayback"));
        QTRY_COMPARE(player->property("playbackState").toInt(), 2); // PausedState
        auto *slider = view->findChild<QQuickItem *>("masterClipProgress");
        QVERIFY(slider && slider->isEnabled());
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          slider->mapToScene(slider->boundingRect().center()).toPoint());
        QTRY_VERIFY(qAbs(player->property("position").toInt() - 1000) < 100);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_CLIP_PLAYER_SCREENSHOT")) {
            const auto grab = view->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_CLIP_PLAYER_SCREENSHOT")));
        }
        QVERIFY(QMetaObject::invokeMethod(player, "togglePlayback"));
        QTRY_COMPARE_WITH_TIMEOUT(player->property("status").toInt(), 7, 4000); // EndOfMedia
        QCOMPARE(sourceChanges.count(), 0);
        QVERIFY(QMetaObject::invokeMethod(player, "togglePlayback"));
        QTRY_COMPARE(player->property("playbackState").toInt(), 1); // PlayingState
        QObject *back = view->findChild<QObject *>("masterBackButton");
        QVERIFY(back && QMetaObject::invokeMethod(back, "clicked"));
        QTRY_VERIFY(!view->findChild<QObject *>("masterClipPlayer"));
        QVERIFY(preview->isVisible());
        // A single click also plays the exported file. Only the explicit locate action loads the source.
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, center);
        QTRY_VERIFY(view->findChild<QObject *>("masterClipPlayer"));
        player = view->findChild<QObject *>("masterClipPlayer");
        QCOMPARE(player->property("source").toUrl(), QUrl::fromLocalFile(clip));
        QCOMPARE(sourceChanges.count(), 0);
        auto *locate = view->findChild<QQuickItem *>("masterLocateSourceButton");
        QVERIFY(locate && locate->isVisible());
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          locate->mapToScene(locate->boundingRect().center()).toPoint());
        QTRY_VERIFY(!view->isVisible() && !view->findChild<QObject *>("masterClipPlayer"));
        QTRY_COMPARE(library->property("currentViewPath").toString(), source);
        QTRY_VERIFY_WITH_TIMEOUT(qAbs(library->property("activePositionMs").toInt() - 1000) < 100, 6000);
        QVERIFY(helper.renameMasterShot(clip, QStringLiteral("片段")).isEmpty());
        // Reopen without a link to the original video, as after removing it from the library.
        const QVariantMap savedFolder = helper.masterShotFolders({}).first().toMap();
        QVERIFY(savedFolder.value("videoPath").toString().isEmpty());
        QVERIFY(QMetaObject::invokeMethod(root.data(), "openMasterFolder", Q_ARG(QVariant, savedFolder)));
        QQuickItem *playButton = nullptr;
        for (int i = 0; i < 4; ++i) {
            QQuickItem *card = nullptr;
            QVERIFY(QMetaObject::invokeMethod(cards, "itemAt", Q_RETURN_ARG(QQuickItem *, card), Q_ARG(int, i)));
            QVERIFY(card);
            auto *image = card->findChild<QQuickItem *>("masterShotPreview");
            QVERIFY(image);
            QTRY_COMPARE_WITH_TIMEOUT(image->property("status").toInt(), 1, 6000);
            if (card->property("entry").toMap().value("name").toString() == QStringLiteral("片段")) {
                QObject *actions = card->findChild<QObject *>("masterCardActions");
                QVERIFY(actions);
                QVERIFY(QMetaObject::invokeMethod(actions, "itemAt", Q_RETURN_ARG(QQuickItem *, playButton), Q_ARG(int, 0)));
            }
        }
        QVERIFY(playButton && playButton->isVisible());
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          playButton->mapToScene(playButton->boundingRect().center()).toPoint());
        QTRY_VERIFY(view->findChild<QObject *>("masterClipPlayer"));
        player = view->findChild<QObject *>("masterClipPlayer");
        QVERIFY(!locate->isVisible());
        QCOMPARE(player->property("source").toUrl().toLocalFile(), album.filePath(QStringLiteral("片段.mp4")));
        QTRY_VERIFY_WITH_TIMEOUT(player->property("position").toInt() > 0, 6000);
        QVERIFY(root->setProperty("masterViewVisible", false));
        QTRY_VERIFY(!view->findChild<QObject *>("masterClipPlayer"));
    }

    void initTestCase()
    {
        appData = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
        const QString testRoot = QDir::fromNativeSeparators(qEnvironmentVariable("USERPROFILE"));
        QVERIFY2(QDir::cleanPath(appData).startsWith(QDir::cleanPath(testRoot) + QLatin1Char('/'),
                                                    Qt::CaseInsensitive),
                 "Refusing to write test data outside the temporary profile");
    }

    void removeLatestAndRestorePrevious()
    {
        QString video, hashDir, oldRun, newRun;
        createFixture(&video, &hashDir, &oldRun, &newRun);
        InferenceController controller;
        QCOMPARE(controller.analysisHistory().size(), 2);
        QSignalSpy changes(&controller, &InferenceController::analysisHistoryChanged);
        QSignalSpy cleanupWarnings(&controller, &InferenceController::historyCleanupFailed);
        QVERIFY(controller.deleteAnalysisHistory(newRun).isEmpty());
        QCOMPARE(changes.count(), 1);
        QCOMPARE(controller.analysisHistory().size(), 1);
        QCOMPARE(controller.analysisHistory().first().toMap().value(QStringLiteral("resultDirectory")).toString(), oldRun);
        QFile latest(QDir(hashDir).filePath(QStringLiteral("latest.json")));
        QVERIFY(latest.open(QIODevice::ReadOnly));
        QCOMPARE(QJsonDocument::fromJson(latest.readAll()).object().value(
                     QStringLiteral("resultDirectory")).toString(), QStringLiteral("run_old"));
        latest.close();
        QVERIFY(controller.loadExistingAnalysis(video));
        QVERIFY(QFileInfo::exists(video));
        QTRY_VERIFY_WITH_TIMEOUT(!QFileInfo::exists(newRun), 5000);
        QVERIFY(controller.deleteAnalysisHistory(oldRun).isEmpty());
        QVERIFY(controller.analysisHistory().isEmpty());
        QVERIFY(!QFileInfo::exists(QDir(hashDir).filePath(QStringLiteral("latest.json"))));
        QVERIFY(QFileInfo::exists(video));
        QTRY_VERIFY_WITH_TIMEOUT(QDir(hashDir).entryList(
            QStringList() << QStringLiteral("deleted_*"), QDir::Dirs | QDir::NoDotAndDotDot).isEmpty(), 5000);
        QCOMPARE(cleanupWarnings.count(), 0);
    }

    void removeOlderAndRejectOtherPaths()
    {
        QString video, hashDir, oldRun, newRun;
        createFixture(&video, &hashDir, &oldRun, &newRun);
        InferenceController controller;
        QVERIFY(!controller.deleteAnalysisHistory(hashDir).isEmpty());
        QVERIFY(!controller.deleteAnalysisHistory(video).isEmpty());
        QVERIFY(controller.deleteAnalysisHistory(oldRun).isEmpty());
        QCOMPARE(controller.analysisHistory().size(), 1);
        QCOMPARE(controller.analysisHistory().first().toMap().value(QStringLiteral("resultDirectory")).toString(), newRun);
        QVERIFY(QFileInfo::exists(video));
        QVERIFY(QFileInfo::exists(newRun));
        QVERIFY(!controller.deleteAnalysisHistory(oldRun).isEmpty());
        QVERIFY(controller.deleteAnalysisHistory(newRun).isEmpty());
    }

    void editCurrentResultFrame()
    {
        const QString ffmpeg = qEnvironmentVariable("VIDEOANNOTATION_TEST_FFMPEG",
                                                     QStandardPaths::findExecutable("ffmpeg"));
        if (ffmpeg.isEmpty()) QSKIP("Set VIDEOANNOTATION_TEST_FFMPEG to run the frame editor test");
        QTemporaryDir directory;
        QVERIFY(directory.isValid());
        const QString source = directory.filePath("frames.mp4");
        QCOMPARE(QProcess::execute(ffmpeg, {"-loglevel", "error", "-f", "lavfi", "-i",
            "color=black:s=320x180:r=25:d=4", "-c:v", "libx264", source}), 0);

        MasterShotTestFileHelper helper;
        helper.snapshotDirectory = directory.path();
        helper.setMediaExecutables(ffmpeg, qEnvironmentVariable("VIDEOANNOTATION_TEST_FFPROBE"));
        InferenceController controller;
        QQmlEngine engine;
        engine.rootContext()->setContextProperty("fileHelper", &helper);
        engine.rootContext()->setContextProperty("inferenceController", &controller);
        engine.rootContext()->setContextProperty("appFontFamily", QStringLiteral("Microsoft YaHei"));
        QQmlComponent component(&engine, QUrl("qrc:/qml/main.qml"));
        QScopedPointer<QObject> root(component.create());
        QVERIFY2(root, qPrintable(component.errorString()));
        auto *window = qobject_cast<QQuickWindow *>(root.data());
        auto *library = root->findChild<QObject *>("videoLibrary");
        auto *timeline = root->findChild<QQuickItem *>("timelineAnnotations");
        auto *popup = root->findChild<QObject *>("timelineSegmentPopup");
        QVERIFY(window && library && timeline && popup);
        window->resize(1600, 720);
        // Three identical predictions form one visible segment, with uneven sampling.
        const QString mask = "qrc:/images/video.png";
        const QString action = "1 0 0 0 0 0 0 0 0";
        const auto openAnalysis = [&] {
            library->setProperty("pendingHistoryPath", source);
            library->setProperty("activeHistoryVideoPath", source);
            controller.existingAnalysisLoaded(source, {mask, mask, mask}, {"0", "700", "2300"},
                {"1", "1", "1"}, {action, action, action}, {"2", "2", "2"}, directory.path(),
                {"grasp", "retract", "dissect", "coagulate", "clip", "cut", "aspirate", "irrigate", "pack"});
        };
        openAnalysis();
        QTRY_VERIFY_WITH_TIMEOUT(timeline->property("seekable").toBool(), 6000);
        QCOMPARE(timeline->property("phaseSegments").value<QJSValue>().property("length").toInt(), 1);
        auto *ruler = timeline->findChild<QQuickItem *>("timelineRuler");
        QVERIFY(ruler);
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          ruler->mapToScene(QPointF(ruler->width() * 0.275, 12)).toPoint());
        QTRY_COMPARE(library->property("activeFrameIndex").toInt(), 1);

        // Repeater delegates and popup contents belong to the visual item tree.
        const auto find = [window](const QString &key) -> QQuickItem * {
            QList<QQuickItem *> items{window->contentItem()};
            while (!items.isEmpty()) {
                auto *item = items.takeLast();
                if (!item->isVisible()) continue;
                if (item->objectName() == key || (item->metaObject()->indexOfSignal("clicked()") >= 0 &&
                                                 item->property("text").toString() == key)) return item;
                items.append(item->childItems());
            }
            return nullptr;
        };
        const auto click = [&](const QString &key) {
            // Allow Row/Column and popup layouts to position any newly visible delegates.
            QSignalSpy rendered(window, &QQuickWindow::frameSwapped);
            window->update();
            QTRY_VERIFY_WITH_TIMEOUT(!rendered.isEmpty(), 1000);
            QTRY_VERIFY2(find(key) && find(key)->isEnabled() && find(key)->width() > 0, qPrintable(key));
            auto *item = find(key);
            const QPoint center = item->mapToScene(item->boundingRect().center()).toPoint();
            QVERIFY2(window->contentItem()->boundingRect().contains(center), qPrintable(key));
            QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier, center);
        };
        click("editFrame_phase");
        QTRY_VERIFY(popup->property("visible").toBool());
        QCOMPARE(popup->property("start").toInt(), 700);
        QCOMPARE(popup->property("end").toInt(), 2300);
        click("P4");
        QTRY_VERIFY(!popup->property("visible").toBool());
        QVERIFY(find("frameLabel_phase"));
        QCOMPARE(find("frameLabel_phase")->property("text").toString(), QStringLiteral("P4"));
        click(QStringLiteral("编辑"));
        click("frameTool_action");
        QTRY_VERIFY(popup->property("visible").toBool());
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_FRAME_SCREENSHOT")) {
            const auto grab = window->contentItem()->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_FRAME_SCREENSHOT")));
        }
        click(QStringLiteral("回缩"));
        click(QStringLiteral("应用所选动作"));
        QTRY_VERIFY(!popup->property("visible").toBool());
        QVERIFY(find("frameLabel_action") && find("frameTool_phase"));
        QCOMPARE(find("frameTool_phase")->property("value").toString(), QStringLiteral("P4"));
        QCOMPARE(find("frameLabel_action")->property("text").toString(), QStringLiteral("抓取 / 回缩"));

        const auto readResultEdits = [&] {
            const auto json = helper.loadTimelineEditsForResult(source, directory.path());
            return QJsonDocument::fromJson(json.toUtf8()).object();
        };
        const QJsonObject saved = readResultEdits();
        QVERIFY(helper.loadTimelineEdits(source).isEmpty());
        for (const auto &kind : {QStringLiteral("phase"), QStringLiteral("action")}) {
            const auto changes = saved.value(kind).toArray();
            QCOMPARE(changes.size(), 1);
            QCOMPARE(changes.first().toObject().value("start").toInt(), 700);
            QCOMPARE(changes.first().toObject().value("end").toInt(), 2300);
            const auto segments = timeline->property((kind + "Segments").toUtf8()).value<QJSValue>();
            QCOMPARE(segments.property("length").toInt(), 3);
            QCOMPARE(segments.property(0).property("value").toString(), kind == "phase" ? QString("2") : action);
            QCOMPARE(segments.property(1).property("value").toString(), kind == "phase" ? QString("4") : QString("1 1 0 0 0 0 0 0 0"));
            QCOMPARE(segments.property(2).property("value").toString(), kind == "phase" ? QString("2") : action);
        }
        click("editFrame_action");
        QTRY_VERIFY(popup->property("visible").toBool());
        library->setProperty("activeHistoryVideoPath", QString());
        QTRY_VERIFY(!popup->property("visible").toBool());
        openAnalysis();
        QTRY_VERIFY_WITH_TIMEOUT(timeline->property("seekable").toBool(), 6000);
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          ruler->mapToScene(QPointF(ruler->width() * 0.275, 12)).toPoint());
        QTRY_COMPARE(library->property("activeFrameIndex").toInt(), 1);
        QCOMPARE(find("frameLabel_phase")->property("text").toString(), QStringLiteral("P4"));
        QCOMPARE(find("frameLabel_action")->property("text").toString(), QStringLiteral("抓取 / 回缩"));

        // The custom label stays with this analysis result after replacement.
        const auto showLastPopupItem = [&](const QString &key) {
            auto *scroll = qvariant_cast<QQuickItem *>(popup->property("contentItem"));
            auto *item = find(key);
            if (!scroll || !item) return false;
            const auto maxY = qMax(0.0, scroll->property("contentHeight").toReal() - scroll->height());
            scroll->setProperty("contentY", maxY);
            const auto top = item->mapToScene(QPointF(0, 0)).y();
            const auto viewTop = scroll->mapToScene(QPointF(0, 0)).y();
            return top >= viewTop && top + item->height() <= viewTop + scroll->height();
        };
        click("editFrame_phase");
        QTRY_VERIFY(showLastPopupItem("addCustomTimelineLabel_phase"));
        click("addCustomTimelineLabel_phase");
        QTRY_VERIFY(find("customTimelineName_phase"));
        find("customTimelineName_phase")->setProperty("text", QStringLiteral("自定义阶段"));
        QTRY_VERIFY(showLastPopupItem("applyCustomTimelineLabel_phase"));
        click("applyCustomTimelineLabel_phase");
        QTRY_VERIFY(!popup->property("visible").toBool());
        QCOMPARE(find("frameLabel_phase")->property("text").toString(), QStringLiteral("自定义阶段"));
        const auto customLabels = readResultEdits().value("customLabels").toObject().value("phase").toArray();
        QCOMPARE(customLabels.size(), 1);
        QCOMPARE(customLabels.first().toString(), QStringLiteral("自定义阶段"));
        click("editFrame_phase");
        click("P4");
        click("editFrame_phase");
        QTRY_VERIFY(showLastPopupItem("customTimelineChoice_phase_0"));
        click("customTimelineChoice_phase_0");
        QTRY_VERIFY(!popup->property("visible").toBool());
        QCOMPARE(find("frameLabel_phase")->property("text").toString(), QStringLiteral("自定义阶段"));
    }

    void qmlTimelineLayout()
    {
        TestFileHelper helper;
        QQmlEngine engine;
        engine.rootContext()->setContextProperty(QStringLiteral("fileHelper"), &helper);
        QQmlComponent component(&engine);
        component.setData(R"QML(
            import QtQuick 2.15
            import QtQuick.Controls 2.15
            import "qrc:/qml" as App
            ApplicationWindow {
                width: 800; height: 300; visible: true; font.pixelSize: 16
                App.VideoLibrary { id: library }
                App.TimelineAnnotations {
                    x: 10; y: 10; width: parent.width - 20; library: library
                    duration: 3600000; videoName: "test-video.mp4"
                }
            }
        )QML", QUrl(QStringLiteral("qrc:/timeline-layout-test.qml")));
        QScopedPointer<QObject> root(component.create());
        QVERIFY2(root, qPrintable(component.errorString()));
        auto *window = qobject_cast<QQuickWindow *>(root.data());
        QVERIFY(window);
        QTest::qWait(300);
        auto *ruler = root->findChild<QQuickItem *>(QStringLiteral("timelineRuler"));
        QVERIFY(ruler);
        QVERIFY(ruler->height() >= 24);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_TIMELINE_SCREENSHOT")) {
            const auto grab = window->contentItem()->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_TIMELINE_SCREENSHOT")));
        }
        window->setWidth(400);
        QTest::qWait(300);
        QVERIFY(ruler->width() <= 380);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_TIMELINE_NARROW_SCREENSHOT")) {
            const auto grab = window->contentItem()->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_TIMELINE_NARROW_SCREENSHOT")));
        }
    }

    void qmlApplicationLayout()
    {
        FileHelper helper;
        InferenceController controller;
        QQmlEngine engine;
        engine.rootContext()->setContextProperty(QStringLiteral("fileHelper"), &helper);
        engine.rootContext()->setContextProperty(QStringLiteral("inferenceController"), &controller);
        engine.rootContext()->setContextProperty(QStringLiteral("appFontFamily"), QStringLiteral("Alibaba PuHuiTi 3.0"));
        QQmlComponent component(&engine, QUrl(QStringLiteral("qrc:/qml/main.qml")));
        QScopedPointer<QObject> root(component.create());
        QVERIFY2(root, qPrintable(component.errorString()));
        auto *window = qobject_cast<QQuickWindow *>(root.data());
        QVERIFY(window);
        QTest::qWait(300);
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_APP_SCREENSHOT")) {
            const auto grab = window->contentItem()->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_APP_SCREENSHOT")));
        }

        const QString video = QDir(appData).filePath(QStringLiteral("analysis-popup.mp4"));
        QVERIFY(QDir().mkpath(appData));
        const QString sampleVideo = qEnvironmentVariable("VIDEOANNOTATION_TEST_VIDEO");
        QVERIFY(sampleVideo.isEmpty() ? writeFile(video, "source video") : QFile::copy(sampleVideo, video));
        QObject *library = root->findChild<QObject *>(QStringLiteral("videoLibrary"));
        auto *analyzeButton = root->findChild<QQuickItem *>(QStringLiteral("analyzeVideoButton"));
        QObject *frameRateDialog = root->findChild<QObject *>(QStringLiteral("frameRateDialog"));
        QVERIFY(library && analyzeButton && frameRateDialog);
        QVariant added;
        QVERIFY(QMetaObject::invokeMethod(library, "addVideoUrl", Q_RETURN_ARG(QVariant, added),
                                          Q_ARG(QVariant, QUrl::fromLocalFile(video))));
        QVERIFY(added.toBool());
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          analyzeButton->mapToScene(analyzeButton->boundingRect().center()).toPoint());
        QTRY_VERIFY(popupIsCentered(frameRateDialog, window));
        window->resize(1281, 801);
        QTRY_VERIFY(popupIsCentered(frameRateDialog, window));
        QVERIFY(QMetaObject::invokeMethod(frameRateDialog, "reject"));
        QTRY_VERIFY(!frameRateDialog->property("visible").toBool());
        helper.setImportedVideoPaths({});
    }

    void qmlSelectionAndHistoryState()
    {
        QString video, hashDir, oldRun, newRun;
        createFixture(&video, &hashDir, &oldRun, &newRun);
        TestFileHelper helper;
        InferenceController controller;
        QQmlEngine engine;
        engine.rootContext()->setContextProperty(QStringLiteral("fileHelper"), &helper);
        engine.rootContext()->setContextProperty(QStringLiteral("inferenceController"), &controller);
        QQmlComponent component(&engine);
        component.setData(R"QML(
            import QtQuick 2.15
            import QtQuick.Controls 2.15
            import "qrc:/qml" as App
            ApplicationWindow {
                width: 320; height: 700; font.pixelSize: 16
                App.VideoLibrary { id: library; objectName: "library" }
                App.VideoMaterialList { library: library; height: 450 }
                App.HistoryList { library: library; y: 450; height: 250 }
            }
        )QML", QUrl(QStringLiteral("qrc:/deletion-test.qml")));
        QScopedPointer<QObject> root(component.create());
        QVERIFY2(root, qPrintable(component.errorString()));
        QObject *library = root->findChild<QObject *>(QStringLiteral("library"));
        QVERIFY(library);
        QVariant result;
        const auto call = [library, &result](const char *method, const QVariant &argument) {
            return QMetaObject::invokeMethod(library, method, Q_RETURN_ARG(QVariant, result),
                                             Q_ARG(QVariant, argument));
        };
        const QString a = QDir(appData).filePath(QStringLiteral("a.mp4"));
        const QString b = QDir(appData).filePath(QStringLiteral("b.mp4"));
        QVERIFY(call("addVideoUrl", QUrl::fromLocalFile(a)));
        QVERIFY(call("addVideoUrl", QUrl::fromLocalFile(b)));
        QCoreApplication::processEvents();
        QObject *videoRepeater = root->findChild<QObject *>(QStringLiteral("videoItemsRepeater"));
        QVERIFY(videoRepeater);
        QQuickItem *firstVideoCard = nullptr;
        QVERIFY(QMetaObject::invokeMethod(videoRepeater, "itemAt",
                    Q_RETURN_ARG(QQuickItem *, firstVideoCard), Q_ARG(int, 0)));
        QVERIFY(firstVideoCard);
        auto *videoName = firstVideoCard->findChild<QQuickItem *>(QStringLiteral("videoNameText"));
        auto *videoStatus = firstVideoCard->findChild<QQuickItem *>(QStringLiteral("videoStatus"));
        auto *videoStatusText = firstVideoCard->findChild<QQuickItem *>(QStringLiteral("videoStatusText"));
        auto *videoCheckBox = firstVideoCard->findChild<QQuickItem *>(QStringLiteral("videoDeleteCheckBox"));
        QVERIFY(videoName && videoStatus && videoStatusText && videoCheckBox);
        QVERIFY(videoName->property("font").value<QFont>().pixelSize() >= 14);
        QVERIFY(videoStatusText->property("font").value<QFont>().pixelSize() >= 14);
        QVERIFY(QMetaObject::invokeMethod(library, "setVideoAnalysisState",
            Q_ARG(QVariant, a), Q_ARG(QVariant, true), Q_ARG(QVariant, QVariant())));
        QCoreApplication::processEvents();
        QVERIFY(videoStatus->property("visible").toBool());
        QVERIFY(videoStatusText->height() <= videoStatus->height());
        QVERIFY(videoName->mapToItem(firstVideoCard, QPointF()).y() + videoName->height() <= firstVideoCard->height());
        QVERIFY(QMetaObject::invokeMethod(library, "setVideoAnalysisState",
            Q_ARG(QVariant, a), Q_ARG(QVariant, false), Q_ARG(QVariant, true)));
        QObject *enterDelete = root->findChild<QObject *>(QStringLiteral("enterVideoDeletion"));
        QObject *selectAll = root->findChild<QObject *>(QStringLiteral("selectAllVideosForDeletion"));
        auto *deleteSelected = root->findChild<QQuickItem *>(QStringLiteral("deleteSelectedVideos"));
        QObject *videoDialog = root->findChild<QObject *>(QStringLiteral("deleteVideosDialog"));
        QObject *videoFooter = root->findChild<QObject *>(QStringLiteral("deleteVideosFooter"));
        QVERIFY(enterDelete && selectAll && deleteSelected && videoDialog && videoFooter);
        QCOMPARE(enterDelete->property("iconSize").toInt(), 28);
        QVERIFY(QMetaObject::invokeMethod(enterDelete, "clicked"));
        QVERIFY(library->property("selectionMode").toBool());
        auto *window = qobject_cast<QQuickWindow *>(root.data());
        QVERIFY(window);
        window->show();
        QTest::qWait(300);
        auto *videoCount = root->findChild<QQuickItem *>(QStringLiteral("videoCountText"));
        auto *selectionButtons = root->findChild<QQuickItem *>(QStringLiteral("videoSelectionButtons"));
        QVERIFY(videoCount && selectionButtons);
        QVERIFY(videoCheckBox->property("visible").toBool());
        QVERIFY(videoCheckBox->width() >= 20);
        QVERIFY(videoCount->x() + videoCount->width() <= selectionButtons->x());
        QVERIFY(videoName->mapToItem(firstVideoCard, QPointF()).x() + videoName->width() <=
                videoStatus->mapToItem(firstVideoCard, QPointF()).x());
        if (qEnvironmentVariableIsSet("VIDEOANNOTATION_TEST_SCREENSHOT")) {
            const auto grab = window->contentItem()->grabToImage();
            QVERIFY(grab);
            QTRY_VERIFY_WITH_TIMEOUT(!grab->image().isNull(), 3000);
            QVERIFY(grab->saveToFile(qEnvironmentVariable("VIDEOANNOTATION_TEST_SCREENSHOT")));
        }
        QVERIFY(QMetaObject::invokeMethod(selectAll, "clicked"));
        QCOMPARE(helper.savedPaths.size(), 2);
        QVERIFY(QMetaObject::invokeMethod(library, "setVideoAnalysisState",
            Q_ARG(QVariant, a), Q_ARG(QVariant, true), Q_ARG(QVariant, QVariant())));
        QTest::mouseClick(window, Qt::LeftButton, Qt::NoModifier,
                          deleteSelected->mapToScene(deleteSelected->boundingRect().center()).toPoint());
        QTRY_VERIFY(popupIsCentered(videoDialog, window));
        window->resize(1280, 800);
        QTRY_VERIFY(popupIsCentered(videoDialog, window));
        QCOMPARE(helper.savedPaths.size(), 2);
        QVERIFY(QMetaObject::invokeMethod(videoFooter, "accepted"));
        QCOMPARE(helper.savedPaths.size(), 1);
        QCOMPARE(helper.savedPaths.first().toString(), a);
        library->setProperty("activeHistoryVideoPath", a);
        library->setProperty("activeHistoryResultDirectory", QStringLiteral("history-run"));
        library->setProperty("pendingHistoryPath", a);
        QVERIFY(QMetaObject::invokeMethod(library, "setVideoAnalysisState",
            Q_ARG(QVariant, a), Q_ARG(QVariant, false), Q_ARG(QVariant, QVariant())));
        QVERIFY(call("toggleVideoSelection", a));
        QVERIFY(QMetaObject::invokeMethod(library, "deleteSelectedVideos"));
        QCOMPARE(helper.savedPaths.size(), 0);
        QCOMPARE(library->property("activeHistoryVideoPath").toString(), a);
        QVERIFY(QMetaObject::invokeMethod(library, "forgetHistoryResult",
            Q_ARG(QVariant, a), Q_ARG(QVariant, QStringLiteral("history-run"))));
        QVERIFY(library->property("activeHistoryVideoPath").toString().isEmpty());
        QVERIFY(library->property("pendingHistoryPath").toString().isEmpty());

        QObject *historyRepeater = root->findChild<QObject *>(QStringLiteral("historyRepeater"));
        QVERIFY(historyRepeater);
        QCOMPARE(historyRepeater->property("count").toInt(), 2);
        QQuickItem *firstHistoryItem = nullptr;
        QVERIFY(QMetaObject::invokeMethod(historyRepeater, "itemAt",
                    Q_RETURN_ARG(QQuickItem *, firstHistoryItem), Q_ARG(int, 0)));
        QVERIFY(firstHistoryItem);
        auto *historyContent = firstHistoryItem->findChild<QQuickItem *>(QStringLiteral("historyContent"));
        auto *historyName = firstHistoryItem->findChild<QQuickItem *>(QStringLiteral("historyNameText"));
        auto *historyDetails = firstHistoryItem->findChild<QQuickItem *>(QStringLiteral("historyDetailsText"));
        QVERIFY(historyContent && historyName && historyDetails);
        QVERIFY(historyName->property("font").value<QFont>().pixelSize() >= 14);
        QVERIFY(historyDetails->property("font").value<QFont>().pixelSize() >= 14);
        QVERIFY(historyDetails->property("text").toString().contains(QLatin1Char('\n')));
        QVERIFY(historyContent->property("implicitHeight").toReal() <= historyContent->height());
        QVERIFY(historyDetails->y() + historyDetails->height() <= historyContent->height());
        QObject *historyDelete = firstHistoryItem->findChild<QObject *>(QStringLiteral("deleteHistoryButton"));
        QObject *historyDialog = root->findChild<QObject *>(QStringLiteral("deleteHistoryDialog"));
        QObject *historyFooter = root->findChild<QObject *>(QStringLiteral("deleteHistoryFooter"));
        QVERIFY(historyDelete);
        QCOMPARE(historyDelete->property("iconSize").toInt(), 28);
        QVERIFY(historyDialog);
        QVERIFY(historyFooter);
        QVERIFY(QMetaObject::invokeMethod(historyDelete, "clicked"));
        QVERIFY(historyDialog->property("visible").toBool());
        QTRY_VERIFY(popupIsCentered(historyDialog, window));
        QCOMPARE(controller.analysisHistory().size(), 2);
        QVERIFY(QMetaObject::invokeMethod(historyFooter, "accepted"));
        QCOMPARE(controller.analysisHistory().size(), 1);
        QVERIFY(QFileInfo::exists(video));

        QVERIFY(call("addVideoUrl", QUrl::fromLocalFile(a)));
        QVERIFY(call("addVideoUrl", QUrl::fromLocalFile(b)));
        const QString selectedSource = library->property("currentSource").toString();
        QSignalSpy sourceChanges(library, SIGNAL(currentSourceChanged()));
        QVERIFY(call("toggleVideoSelection", a));
        QVERIFY(QMetaObject::invokeMethod(library, "deleteSelectedVideos"));
        QCOMPARE(library->property("currentSource").toString(), selectedSource);
        QCOMPARE(sourceChanges.count(), 0);
    }
};

int main(int argc, char **argv)
{
    QTemporaryDir profile(QDir::tempPath() + QStringLiteral("/video-annotation-delete-XXXXXX"));
    if (!profile.isValid()) return 1;
    qputenv("USERPROFILE", profile.path().toUtf8());
    qputenv("APPDATA", profile.path().toUtf8());
    qputenv("LOCALAPPDATA", profile.path().toUtf8());
    if (!qEnvironmentVariableIsSet("VIDEOANNOTATION_TEST_NATIVE_PLATFORM")) {
        qputenv("QT_QPA_PLATFORM", "offscreen");
        qputenv("QT_QUICK_BACKEND", "software");
    }
    qputenv("QT_MULTIMEDIA_PREFERRED_PLUGINS", "windowsmediafoundation");
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("DeletionTests"));
    QCoreApplication::setApplicationName(QStringLiteral("DeletionTests"));
    QStandardPaths::setTestModeEnabled(true);
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, profile.path());
    DeletionTests tests;
    return QTest::qExec(&tests, argc, argv);
}

#include "deletion-tests.moc"

