# SSH App (terminal + SFTP)

## APK build (GitHub diye)
1. GitHub e notun repo banan.
2. Ei folder er sob file upload korun (.github folder shoho).
3. Actions tab > Build APK > run shesh hole "ssh-app-apk" download korun.

## Nijer computer e
    flutter create --platforms=android,ios .
    flutter run
Release build er jonno android/app/src/main/AndroidManifest.xml e INTERNET permission add korun.
iPhone build er jonno Mac + Xcode lagbe.

## Use
Files tab: file tap = download, long press = delete, upore arrow icon = upload.
