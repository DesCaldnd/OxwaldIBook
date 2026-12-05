const readerAppId = 'oxwald.ibook';
const readerAndroidPackage = 'ru.oxwald.oxwaldibook';
const readerUriScheme = 'oxwald-ibook';
const readerApkName = 'OxwaldIBook-android.apk';
const _releaseVersion = r'(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)';

bool validReaderReleaseVersion(String version) =>
    RegExp('^$_releaseVersion\$').hasMatch(version);

String readerReleaseUrl(String version) =>
    'https://github.com/DesCaldnd/OxwaldIBook/releases/download/v$version/$readerApkName';
