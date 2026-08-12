import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/release/release.dart';
import 'package:shorebird_cli/src/commands/release/releaser.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_android_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// {@template android_releaser}
/// Functions to create an Android release.
/// {@endtemplate}
class AndroidReleaser extends Releaser {
  /// {@macro android_releaser}
  AndroidReleaser({
    required super.argResults,
    required super.flavor,
    required super.target,
  });

  @override
  ReleaseType get releaseType => ReleaseType.android;

  @override
  String get supplementPlatformSubdir => 'android';

  @override
  String get supplementArtifactArch => 'android_supplement';

  @override
  String get artifactDisplayName => 'Android app bundle';

  /// The architectures to build for.
  Set<Arch> get architectures => argResults.androidArchitectures;

  /// Whether to generate an APK in addition to the AAB.
  late bool generateApk = argResults['artifact'] as String == 'apk';

  /// Whether to split the APK per ABI. This is not something we support, but
  /// we check for this to provide a more helpful error message.
  late bool splitApk = argResults['split-per-abi'] == true;

  @override
  Future<void> assertPreconditions() async {
    try {
      await shorebirdValidator.validatePreconditions(
        checkUserIsAuthenticated: true,
        checkShorebirdInitialized: true,
        validators: doctor.androidCommandValidators,
      );
    } on PreconditionFailedException catch (e) {
      throw ProcessExit(e.exitCode.code);
    }
  }

  @override
  Future<void> assertArgsAreValid() async {
    if (argResults.wasParsed('release-version')) {
      logger.err(
        '''
The "--release-version" flag is only supported for aar and ios-framework releases.
        
To change the version of this release, change your app's version in your pubspec.yaml.''',
      );
      throw ProcessExit(ExitCode.usage.code);
    }

    if (generateApk && splitApk) {
      logger
        ..err(
          'Shorebird does not support the split-per-abi option at this time',
        )
        ..info(
          '''
Split APKs are each given a different release version than what is specified in the pubspec.yaml.

See ${link(uri: Uri.parse('https://github.com/flutter/flutter/issues/39817'))} for more information about this issue.
Please comment and upvote ${link(uri: Uri.parse('https://github.com/shorebirdtech/shorebird/issues/1141'))} if you would like shorebird to support this.''',
        );
      throw ProcessExit(ExitCode.unavailable.code);
    }

    await assertObfuscationIsSupported();
  }

  /// Set when the bundle did not come from this project's build directory —
  /// i.e. when `--from-artifact` supplied one built elsewhere.
  File? _prebuiltAab;

  /// The app bundle backing this release, whether Shorebird built it or it was
  /// supplied via `--from-artifact`.
  File get _aab =>
      _prebuiltAab ??
      shorebirdAndroidArtifacts.findAab(project: projectRoot, flavor: flavor);

  @override
  Future<FileSystemEntity> resolvePrebuiltArtifact() async {
    final path = fromArtifactPath!;
    final file = File(path);
    if (!file.existsSync()) {
      logger.err('No .aab found at $path');
      throw ProcessExit(ExitCode.usage.code);
    }
    if (p.extension(path) != '.aab') {
      logger.err('Expected an .aab file but got $path');
      throw ProcessExit(ExitCode.usage.code);
    }
    return file;
  }

  @override
  Future<FileSystemEntity> buildReleaseArtifacts() async {
    if (isFromPrebuiltArtifact) {
      final aab = await resolvePrebuiltArtifact() as File;
      _prebuiltAab = aab;
      logger.info('Releasing existing app bundle at ${aab.path}');
      return aab;
    }

    final base64PublicKey = await getEncodedPublicKey();
    final buildArgs = [...argResults.forwardedArgs];
    addSplitDebugInfoDefault(buildArgs);
    await addObfuscationMapArgs(buildArgs);
    final aab = await artifactBuilder.buildAppBundle(
      flavor: flavor,
      target: target,
      targetPlatforms: architectures,
      args: buildArgs,
      base64PublicKey: base64PublicKey,
    );

    verifyObfuscationMap();

    if (generateApk) {
      logger.info('Building APK');
      await artifactBuilder.buildApk(
        flavor: flavor,
        target: target,
        targetPlatforms: architectures,
        args: buildArgs,
        base64PublicKey: base64PublicKey,
      );
    }

    return aab;
  }

  @override
  Future<String> getReleaseVersion({
    required FileSystemEntity releaseArtifactRoot,
  }) async {
    final releaseVersionProgress = logger.progress(
      'Determining release version',
    );
    final String releaseVersion;

    try {
      releaseVersion = await shorebirdAndroidArtifacts
          .extractReleaseVersionFromAppBundle(releaseArtifactRoot.path);
      releaseVersionProgress.complete('Release version: $releaseVersion');
    } on Exception catch (error) {
      releaseVersionProgress.fail('$error');
      throw ProcessExit(ExitCode.software.code);
    }

    return releaseVersion;
  }

  @override
  Future<void> uploadReleaseArtifacts({
    required String appId,
    required Release release,
  }) async {
    final aabFile = _aab;
    await codePushClientWrapper.createAndroidReleaseArtifacts(
      appId: appId,
      releaseId: release.id,
      projectRoot: projectRoot.path,
      aabPath: aabFile.path,
      platform: releaseType.releasePlatform,
      architectures: architectures,
      flavor: flavor,
    );

    await uploadSupplementArtifact(appId: appId, releaseId: release.id);
  }

  @override
  Future<UpdateReleaseMetadata> updatedReleaseMetadata(
    UpdateReleaseMetadata metadata,
  ) async => metadata.copyWith(generatedApks: generateApk);

  @override
  String get postReleaseInstructions {
    final aabFile = _aab;

    final String? apkText;
    if (generateApk) {
      final apkFile = shorebirdAndroidArtifacts.findApk(
        project: projectRoot,
        flavor: flavor,
      );
      apkText = generateApk
          ? '''

Or distribute the apk:
${lightCyan.wrap(apkFile.path)}
'''
          : '';
    } else {
      apkText = '';
    }

    return '''
Your next step is to upload the app bundle to the Play Store:
${lightCyan.wrap(aabFile.path)}
$apkText
For information on uploading to the Play Store, see:
${link(uri: Uri.parse('https://support.google.com/googleplay/android-developer/answer/9859152?hl=en'))}
''';
  }
}
