#!/usr/bin/env node
/**
 * Unit tests for release tooling (`generate-updater-manifest.mjs` and `render-homebrew-cask.mjs`).
 */
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { buildUpdaterManifest } from './generate-updater-manifest.mjs'
import { renderHomebrewCask } from './render-homebrew-cask.mjs'
import { renderIosExportOptions } from './render-ios-export-options.mjs'

const ROOT_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')

// 1. Updater manifest builder
{
  const manifest = buildUpdaterManifest({
    version: 'v0.19.0',
    tag: 'v0.19.0',
    repo: 'shettyh/rem',
    pubDate: '2026-11-22T06:00:00Z',
    notes: 'Added in-app updates and single-install CLI.',
    files: {
      'rem_0.19.0_aarch64.app.tar.gz': 'sig-arm64',
      'rem_0.19.0_x64.app.tar.gz': 'sig-x64',
      'rem_0.19.0_amd64.AppImage': 'sig-linux',
      'rem_0.19.0_x64-setup.exe': 'sig-win-nsis',
      'rem_0.19.0_x64_en-US.msi': 'sig-win-msi',
    },
  })

  assert.equal(manifest.version, '0.19.0')
  assert.equal(manifest.pub_date, '2026-11-22T06:00:00Z')
  assert.equal(manifest.notes, 'Added in-app updates and single-install CLI.')
  assert.deepEqual(Object.keys(manifest.platforms).sort(), [
    'darwin-aarch64',
    'darwin-x86_64',
    'linux-x86_64',
    'windows-x86_64',
  ])
  assert.equal(
    manifest.platforms['darwin-aarch64'].url,
    'https://github.com/shettyh/rem/releases/download/v0.19.0/rem_0.19.0_aarch64.app.tar.gz',
  )
  assert.equal(manifest.platforms['darwin-aarch64'].signature, 'sig-arm64')
  assert.equal(
    manifest.platforms['darwin-x86_64'].url,
    'https://github.com/shettyh/rem/releases/download/v0.19.0/rem_0.19.0_x64.app.tar.gz',
  )
  assert.equal(
    manifest.platforms['windows-x86_64'].url,
    'https://github.com/shettyh/rem/releases/download/v0.19.0/rem_0.19.0_x64-setup.exe',
  )
  console.log('ok   - buildUpdaterManifest maps all four desktop targets')
}

// 2. Homebrew Cask renderer
{
  const armSha = 'a'.repeat(64)
  const intelSha = 'b'.repeat(64)
  const cask = renderHomebrewCask({
    version: 'v0.19.0',
    armSha256: armSha,
    intelSha256: intelSha,
  })

  assert.match(cask, /cask "rem" do/)
  assert.match(cask, /version "0\.19\.0"/)
  assert.match(cask, new RegExp(`arm:\\s+"${armSha}"`))
  assert.match(cask, new RegExp(`intel:\\s+"${intelSha}"`))
  assert.match(cask, /auto_updates true/)
  assert.match(cask, /app "rem\.app"/)
  assert.match(cask, /binary "#\{appdir\}\/rem\.app\/Contents\/MacOS\/rem"/)
  assert.match(cask, /rem skill install/)
  console.log('ok   - renderHomebrewCask renders dual-arch notarized cask with bundled CLI binary')
}

// 3. Invalid SHA-256 rejection
{
  assert.throws(
    () =>
      renderHomebrewCask({
        version: '0.19.0',
        armSha256: 'not-a-sha',
        intelSha256: 'b'.repeat(64),
      }),
    /Invalid arm64 SHA-256/,
  )
  console.log('ok   - renderHomebrewCask rejects malformed checksums')
}

// 4. iOS ExportOptions.plist renderer
{
  const plist = renderIosExportOptions({
    teamId: 'VB28U48NHS',
    destination: 'upload',
    internalOnly: false,
  })
  assert.match(plist, /<key>destination<\/key>\s*<string>upload<\/string>/)
  assert.match(plist, /<key>method<\/key>\s*<string>app-store-connect<\/string>/)
  assert.match(plist, /<key>signingStyle<\/key>\s*<string>automatic<\/string>/)
  assert.match(plist, /<key>teamID<\/key>\s*<string>VB28U48NHS<\/string>/)
  assert.match(plist, /<key>manageAppVersionAndBuildNumber<\/key>\s*<true\/>/)
  assert.match(plist, /<key>uploadSymbols<\/key>\s*<true\/>/)
  assert.doesNotMatch(plist, /testFlightInternalTestingOnly/)

  const internalPlist = renderIosExportOptions({
    teamId: 'vb28u48nhs',
    destination: 'upload',
    internalOnly: true,
  })
  assert.match(internalPlist, /<key>teamID<\/key>\s*<string>VB28U48NHS<\/string>/)
  assert.match(internalPlist, /<key>testFlightInternalTestingOnly<\/key>\s*<true\/>/)

  assert.throws(
    () => renderIosExportOptions({ teamId: 'bad-id' }),
    /Invalid Apple Team ID/,
  )
  assert.throws(
    () => renderIosExportOptions({ teamId: 'VB28U48NHS', destination: 'ftp' }),
    /Invalid export destination/,
  )
  console.log('ok   - renderIosExportOptions generates valid TestFlight cloud-signing plists')
}

// 5. iOS App Store / TestFlight readiness invariants
{
  const versionXcconfig = fs.readFileSync(
    path.join(ROOT_DIR, 'ios/Config/Version.xcconfig'),
    'utf8',
  )
  assert.match(versionXcconfig, /MARKETING_VERSION\s*=\s*\d+\.\d+\.\d+/)
  assert.match(versionXcconfig, /CURRENT_PROJECT_VERSION\s*=\s*\d+/)

  const infoPlist = fs.readFileSync(
    path.join(ROOT_DIR, 'ios/RemApp/Resources/Info.plist'),
    'utf8',
  )
  assert.match(infoPlist, /<key>CFBundleShortVersionString<\/key>\s*<string>\$\(MARKETING_VERSION\)<\/string>/)
  assert.match(infoPlist, /<key>CFBundleVersion<\/key>\s*<string>\$\(CURRENT_PROJECT_VERSION\)<\/string>/)
  assert.match(infoPlist, /<key>ITSAppUsesNonExemptEncryption<\/key>\s*<false\/>/)
  // Universal iPhone + iPad apps without UIRequiresFullScreen must declare all four
  // iPad interface orientations to satisfy App Store Connect ITMS-90474.
  assert.match(
    infoPlist,
    /<key>UISupportedInterfaceOrientations~ipad<\/key>\s*<array>[\s\S]*UIInterfaceOrientationPortrait[\s\S]*UIInterfaceOrientationPortraitUpsideDown[\s\S]*UIInterfaceOrientationLandscapeLeft[\s\S]*UIInterfaceOrientationLandscapeRight[\s\S]*<\/array>/,
    'RemApp must declare all four iPad orientations for universal multitasking (ITMS-90474)',
  )

  for (const extPlistRel of [
    'ios/RemWidgets/Resources/Info.plist',
    'ios/RemShareExtension/Resources/Info.plist',
  ]) {
    const extPlist = fs.readFileSync(path.join(ROOT_DIR, extPlistRel), 'utf8')
    assert.match(
      extPlist,
      /<key>CFBundleShortVersionString<\/key>\s*<string>\$\(MARKETING_VERSION\)<\/string>/,
      `${extPlistRel} must inherit MARKETING_VERSION`,
    )
    assert.match(
      extPlist,
      /<key>CFBundleVersion<\/key>\s*<string>\$\(CURRENT_PROJECT_VERSION\)<\/string>/,
      `${extPlistRel} must inherit CURRENT_PROJECT_VERSION`,
    )
  }

  const privacyManifest = fs.readFileSync(
    path.join(ROOT_DIR, 'ios/RemApp/Resources/PrivacyInfo.xcprivacy'),
    'utf8',
  )
  assert.match(privacyManifest, /NSPrivacyAccessedAPICategoryUserDefaults/)
  assert.match(privacyManifest, /<string>CA92\.1<\/string>/)
  assert.match(privacyManifest, /<string>1C8F\.1<\/string>/)

  // Both extensions must bundle PrivacyInfo.xcprivacy declaring 1C8F.1 (ITMS-91053).
  for (const extPrivacyRel of [
    'ios/RemWidgets/Resources/PrivacyInfo.xcprivacy',
    'ios/RemShareExtension/Resources/PrivacyInfo.xcprivacy',
  ]) {
    const extPrivacy = fs.readFileSync(path.join(ROOT_DIR, extPrivacyRel), 'utf8')
    assert.match(extPrivacy, /<key>NSPrivacyTracking<\/key>\s*<false\/>/, `${extPrivacyRel} must disable tracking`)
    assert.match(extPrivacy, /<key>NSPrivacyTrackingDomains<\/key>\s*<array\/>/, `${extPrivacyRel} must declare empty tracking domains`)
    assert.match(extPrivacy, /<key>NSPrivacyCollectedDataTypes<\/key>\s*<array\/>/, `${extPrivacyRel} must declare empty collected data types`)
    assert.match(extPrivacy, /NSPrivacyAccessedAPICategoryUserDefaults/, `${extPrivacyRel} must declare UserDefaults API usage`)
    assert.match(extPrivacy, /<string>1C8F\.1<\/string>/, `${extPrivacyRel} must declare reason 1C8F.1`)
  }

  // Share Extension must use a scoped SUBQUERY activation predicate instead of accepting arbitrary files.
  const shareExtPlist = fs.readFileSync(
    path.join(ROOT_DIR, 'ios/RemShareExtension/Resources/Info.plist'),
    'utf8',
  )
  assert.match(
    shareExtPlist,
    /<key>NSExtensionActivationRule<\/key>\s*<string>[\s\S]*SUBQUERY\(/,
    'RemShareExtension must use a SUBQUERY activation rule predicate',
  )
  assert.doesNotMatch(
    shareExtPlist,
    /NSExtensionActivationSupportsFileWithMaxCount/,
    'RemShareExtension must not accept arbitrary files via NSExtensionActivationSupportsFileWithMaxCount',
  )

  // App Store Connect (ITMS-90717) rejects 1024x1024 AppIcon PNGs containing an alpha channel.
  // PNG IHDR sits at bytes 8..32; byte 25 is the PNG color type (2 = Truecolour RGB, no alpha).
  const iconPng = fs.readFileSync(
    path.join(ROOT_DIR, 'ios/RemApp/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png'),
  )
  assert.equal(iconPng.subarray(0, 8).toString('hex'), '89504e470d0a1a0a')
  assert.equal(iconPng.subarray(12, 16).toString('ascii'), 'IHDR')
  assert.equal(iconPng.readUInt32BE(16), 1024)
  assert.equal(iconPng.readUInt32BE(20), 1024)
  assert.equal(iconPng[25], 2, 'AppIcon-1024.png must be opaque RGB (PNG color type 2) without alpha')

  // RemApp, RemWidgets, and RemShareExtension are universal iPhone + iPad targets ("1,2"),
  // each bundles PrivacyInfo.xcprivacy in Resources, and RemWidgets omits RemShareCaptureQueue.swift.
  const projectYml = fs.readFileSync(path.join(ROOT_DIR, 'ios/project.yml'), 'utf8')
  assert.match(
    projectYml,
    /RemWidgets:[\s\S]*?RemShareCaptureQueue\.swift/,
    'ios/project.yml must exclude RemShareCaptureQueue.swift from RemWidgets',
  )

  const pbxproj = fs.readFileSync(
    path.join(ROOT_DIR, 'ios/Rem.xcodeproj/project.pbxproj'),
    'utf8',
  )
  assert.match(
    pbxproj,
    /TARGETED_DEVICE_FAMILY\s*=\s*"1,2"/,
    'RemApp targets must use universal TARGETED_DEVICE_FAMILY = "1,2"',
  )
  assert.doesNotMatch(
    pbxproj,
    /TARGETED_DEVICE_FAMILY\s*=\s*"?1"?;/,
    'RemApp targets must not regress to iPhone-only TARGETED_DEVICE_FAMILY = 1',
  )
  const privacyBuildFileMatches = pbxproj.match(/\/\* PrivacyInfo\.xcprivacy in Resources \*\/ = \{isa = PBXBuildFile/g) ?? []
  assert.equal(
    privacyBuildFileMatches.length,
    3,
    'project.pbxproj must bundle PrivacyInfo.xcprivacy into RemApp, RemWidgets, and RemShareExtension',
  )
  const queueBuildFileMatches = pbxproj.match(/\/\* RemShareCaptureQueue\.swift in Sources \*\/ = \{isa = PBXBuildFile/g) ?? []
  assert.equal(
    queueBuildFileMatches.length,
    2,
    'project.pbxproj must compile RemShareCaptureQueue.swift only in RemApp and RemShareExtension (not RemWidgets)',
  )
  assert.match(
    pbxproj,
    /\/\* rem_ffi\.swift in Sources \*\/ = \{isa = PBXBuildFile/,
    'project.pbxproj must keep generated rem_ffi.swift in RemApp Sources',
  )

  const testflightYml = fs.readFileSync(
    path.join(ROOT_DIR, '.github/workflows/ios-testflight.yml'),
    'utf8',
  )
  assert.match(
    testflightYml,
    /ext_privacy="\$ext_path\/PrivacyInfo\.xcprivacy"[\s\S]*test -f "\$ext_privacy"[\s\S]*1C8F\.1/,
    'ios-testflight.yml must assert PrivacyInfo.xcprivacy with 1C8F.1 inside each archived extension',
  )
  assert.match(
    testflightYml,
    /ext_device_families=[\s\S]*Print :UIDeviceFamily[\s\S]*test "\$ext_device_families" = "Array\{12\}"/,
    'ios-testflight.yml must assert universal UIDeviceFamily [1, 2] on each archived extension',
  )
  console.log('ok   - iOS Info.plist, extensions, PrivacyInfo.xcprivacy, Version.xcconfig, universal device family, and opaque AppIcon are TestFlight-ready')
}

// 6. Latest stable Xcode selector (`tools/select-latest-xcode.sh`)
{
  const scriptPath = path.join(ROOT_DIR, 'tools/select-latest-xcode.sh')
  const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'rem-xcode-select-'))
  try {
    // Case A: picks highest stable version, ignoring symlinks and beta/RC bundles.
    const appsA = path.join(tmpRoot, 'apps-a')
    fs.mkdirSync(path.join(appsA, 'Xcode_27.app'), { recursive: true })
    fs.mkdirSync(path.join(appsA, 'Xcode_27.1.app'), { recursive: true })
    fs.mkdirSync(path.join(appsA, 'Xcode_27.2.app'), { recursive: true })
    fs.mkdirSync(path.join(appsA, 'Xcode_27.10.app'), { recursive: true })
    fs.mkdirSync(path.join(appsA, 'Xcode_27.11_beta.app'), { recursive: true })
    fs.mkdirSync(path.join(appsA, 'Xcode_27.11_Release_Candidate.app'), { recursive: true })
    fs.symlinkSync(path.join(appsA, 'Xcode_27.1.app'), path.join(appsA, 'Xcode.app'))
    fs.symlinkSync(path.join(appsA, 'Xcode_27.10.app'), path.join(appsA, 'Xcode_27.10.0.app'))

    const chosenA = execFileSync(
      'bash',
      [scriptPath, '--print-only', '--applications-dir', appsA],
      { encoding: 'utf8' },
    ).trim()
    assert.equal(chosenA, path.join(appsA, 'Xcode_27.10.app'))

    // Case B: falls back to Xcode.app when no versioned bundle exists.
    const appsB = path.join(tmpRoot, 'apps-b')
    fs.mkdirSync(path.join(appsB, 'Xcode.app'), { recursive: true })
    const chosenB = execFileSync(
      'bash',
      [scriptPath, '--print-only', '--applications-dir', appsB],
      { encoding: 'utf8' },
    ).trim()
    assert.equal(chosenB, path.join(appsB, 'Xcode.app'))

    // Case C: exits non-zero when no stable Xcode bundle exists.
    const appsC = path.join(tmpRoot, 'apps-c')
    fs.mkdirSync(path.join(appsC, 'Xcode_27.3_beta.app'), { recursive: true })
    assert.throws(
      () =>
        execFileSync('bash', [scriptPath, '--print-only', '--applications-dir', appsC], {
          encoding: 'utf8',
          stdio: 'pipe',
        }),
    )
  } finally {
    fs.rmSync(tmpRoot, { recursive: true, force: true })
  }

  // `xcrun` has no `--show-sdk-name` flag; ensure neither the Xcode selector
  // nor the TestFlight workflow regresses to calling it.
  const selectXcodeSrc = fs.readFileSync(scriptPath, 'utf8')
  const testflightWorkflowSrc = fs.readFileSync(
    path.join(ROOT_DIR, '.github/workflows/ios-testflight.yml'),
    'utf8',
  )
  assert.doesNotMatch(selectXcodeSrc, /--show-sdk-name/)
  assert.doesNotMatch(testflightWorkflowSrc, /--show-sdk-name/)
  assert.match(selectXcodeSrc, /Print :CanonicalName/)
  assert.match(testflightWorkflowSrc, /Print :CanonicalName/)

  console.log('ok   - select-latest-xcode.sh picks the highest stable Xcode and skips betas/symlinks')
}

// 7. Tauri JS <-> Rust minor version parity (`tauri build` fails on mismatch)
{
  const packageLock = JSON.parse(
    fs.readFileSync(path.join(ROOT_DIR, 'package-lock.json'), 'utf8'),
  )
  const cargoLock = fs.readFileSync(path.join(ROOT_DIR, 'src-tauri/Cargo.lock'), 'utf8')

  const cargoVersionOf = (crateName) => {
    const escaped = crateName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
    const matches = [
      ...cargoLock.matchAll(
        new RegExp(`\\[\\[package\\]\\]\\r?\\nname = "${escaped}"\\r?\\nversion = "([^"]+)"`, 'g'),
      ),
    ]
    assert.equal(
      matches.length,
      1,
      `Expected exactly one "${crateName}" entry in src-tauri/Cargo.lock, found ${matches.length}`,
    )
    return matches[0][1]
  }

  const majorMinor = (ver) => {
    const m = /^(\d+\.\d+)\./.exec(ver)
    assert.ok(m, `Unexpected semver string: ${ver}`)
    return m[1]
  }

  const pairs = [
    ['@tauri-apps/api', 'tauri'],
    ['@tauri-apps/plugin-process', 'tauri-plugin-process'],
    ['@tauri-apps/plugin-updater', 'tauri-plugin-updater'],
  ]

  for (const [npmPkg, cargoCrate] of pairs) {
    const npmVer = packageLock.packages?.[`node_modules/${npmPkg}`]?.version
    assert.ok(npmVer, `Missing ${npmPkg} in package-lock.json`)
    const cargoVer = cargoVersionOf(cargoCrate)
    assert.equal(
      majorMinor(npmVer),
      majorMinor(cargoVer),
      `Tauri version mismatch: ${npmPkg} (${npmVer}) vs ${cargoCrate} (${cargoVer}) must share major.minor`,
    )
  }

  console.log('ok   - Tauri NPM and Rust crate major.minor versions match')
}

// 8. Android Release Please version sync, deterministic 32-bit VERSION_CODE & Play Store invariants
{
  const packageJson = JSON.parse(
    fs.readFileSync(path.join(ROOT_DIR, 'package.json'), 'utf8'),
  )
  const releasePleaseConfig = JSON.parse(
    fs.readFileSync(path.join(ROOT_DIR, 'release-please-config.json'), 'utf8'),
  )
  const extraFiles = releasePleaseConfig.packages?.['.']?.['extra-files'] ?? []
  const androidExtraFile = extraFiles.find(
    (entry) => entry && entry.path === 'android/version.properties',
  )
  assert.ok(
    androidExtraFile,
    'release-please-config.json must register android/version.properties under extra-files',
  )
  assert.equal(
    androidExtraFile.type,
    'generic',
    'android/version.properties must use Release Please "generic" updater',
  )

  const versionProps = fs.readFileSync(
    path.join(ROOT_DIR, 'android/version.properties'),
    'utf8',
  )
  const markedVersionMatch =
    /#\s*x-release-please-start-version\r?\nVERSION_NAME=(\d+\.\d+\.\d+)\r?\n#\s*x-release-please-end/.exec(
      versionProps,
    )
  assert.ok(
    markedVersionMatch,
    'android/version.properties must wrap VERSION_NAME=<major>.<minor>.<patch> in Release Please generic markers',
  )
  const androidVersionName = markedVersionMatch[1]
  assert.equal(
    androidVersionName,
    packageJson.version,
    `android/version.properties (${androidVersionName}) must match package.json (${packageJson.version})`,
  )

  const MAX_PLAY_VERSION_CODE = 2_100_000_000
  const computeAndroidVersionCode = (versionName, buildOffset = 0) => {
    const match = /^(\d+)\.(\d+)\.(\d+)(?:-.+)?$/.exec(versionName)
    assert.ok(match, `Invalid Android VERSION_NAME semver: ${versionName}`)
    const major = Number(match[1])
    const minor = Number(match[2])
    const patch = Number(match[3])
    assert.ok(
      Number.isInteger(major) && major >= 0 && major <= 209,
      `major version out of Play bounds (0..209): ${major}`,
    )
    assert.ok(
      Number.isInteger(minor) && minor >= 0 && minor <= 99,
      `minor version out of bounds (0..99): ${minor}`,
    )
    assert.ok(
      Number.isInteger(patch) && patch >= 0 && patch <= 99,
      `patch version out of bounds (0..99): ${patch}`,
    )
    assert.ok(
      Number.isInteger(buildOffset) && buildOffset >= 0 && buildOffset <= 999,
      `buildOffset out of bounds (0..999): ${buildOffset}`,
    )
    const code = major * 10_000_000 + minor * 100_000 + patch * 1_000 + buildOffset
    assert.ok(
      code >= 1 && code <= MAX_PLAY_VERSION_CODE,
      `Computed VERSION_CODE ${code} must be in 1..${MAX_PLAY_VERSION_CODE}`,
    )
    return code
  }

  const currentCode = computeAndroidVersionCode(androidVersionName, 0)
  const currentMaxOffsetCode = computeAndroidVersionCode(androidVersionName, 999)
  assert.ok(currentCode >= 1 && currentCode <= MAX_PLAY_VERSION_CODE)
  assert.ok(currentMaxOffsetCode > currentCode && currentMaxOffsetCode <= MAX_PLAY_VERSION_CODE)

  // Strict monotonicity across semver and buildOffset progressions
  const sequence = [
    computeAndroidVersionCode('0.0.1', 0),
    computeAndroidVersionCode('0.1.0', 0),
    computeAndroidVersionCode('1.5.5', 0),
    computeAndroidVersionCode('1.5.5', 1),
    computeAndroidVersionCode('1.5.5', 999),
    computeAndroidVersionCode('1.5.6', 0),
    computeAndroidVersionCode('1.6.0', 0),
    computeAndroidVersionCode('2.0.0', 0),
    computeAndroidVersionCode('209.99.99', 0),
    computeAndroidVersionCode('209.99.99', 999),
  ]
  for (let i = 1; i < sequence.length; i += 1) {
    assert.ok(
      sequence[i] > sequence[i - 1],
      `Expected strictly monotonic VERSION_CODE: ${sequence[i - 1]} < ${sequence[i]}`,
    )
  }
  assert.equal(sequence[sequence.length - 1], 2_099_999_999)
  assert.ok(sequence[sequence.length - 1] <= MAX_PLAY_VERSION_CODE)

  // Bounds enforcement
  assert.throws(() => computeAndroidVersionCode('210.0.0', 0), /major version out of Play bounds/)
  assert.throws(() => computeAndroidVersionCode('1.100.0', 0), /minor version out of bounds/)
  assert.throws(() => computeAndroidVersionCode('1.0.100', 0), /patch version out of bounds/)
  assert.throws(() => computeAndroidVersionCode('1.5.5', -1), /buildOffset out of bounds/)
  assert.throws(() => computeAndroidVersionCode('1.5.5', 1000), /buildOffset out of bounds/)
  assert.throws(() => computeAndroidVersionCode('0.0.0', 0), /must be in 1\.\./)

  // Verify Gradle build script implements the same formula, SDK levels, 64-bit ABIs & 16 KB packaging
  const appBuildGradle = fs.readFileSync(
    path.join(ROOT_DIR, 'android/app/build.gradle.kts'),
    'utf8',
  )
  assert.match(appBuildGradle, /applicationId\s*=\s*"com\.shettyh\.rem"/)
  assert.match(appBuildGradle, /minSdk\s*=\s*34/)
  assert.match(appBuildGradle, /targetSdk\s*=\s*35/)
  assert.match(appBuildGradle, /compileSdk\s*=\s*35/)
  assert.match(appBuildGradle, /semverMajor \* 10_000_000/)
  assert.match(appBuildGradle, /semverMinor \* 100_000/)
  assert.match(appBuildGradle, /semverPatch \* 1_000/)
  assert.match(appBuildGradle, /2_100_000_000/)
  assert.match(appBuildGradle, /abiFilters \+= listOf\("arm64-v8a", "x86_64"\)/)
  assert.match(appBuildGradle, /useLegacyPackaging\s*=\s*false/)

  // Verify JNA >= 5.17.0 (16 KB ELF page-aligned libjnidispatch.so)
  const libsVersionsToml = fs.readFileSync(
    path.join(ROOT_DIR, 'android/gradle/libs.versions.toml'),
    'utf8',
  )
  const jnaMatch = /^jna\s*=\s*"(\d+)\.(\d+)\.(\d+)"/m.exec(libsVersionsToml)
  assert.ok(jnaMatch, 'android/gradle/libs.versions.toml must pin jna version')
  const jnaMajor = Number(jnaMatch[1])
  const jnaMinor = Number(jnaMatch[2])
  assert.ok(
    jnaMajor > 5 || (jnaMajor === 5 && jnaMinor >= 17),
    `JNA must be >= 5.17.0 for 16 KB ELF page alignment (found ${jnaMatch[1]}.${jnaMatch[2]}.${jnaMatch[3]})`,
  )

  // Verify Auto Backup / Device Transfer exclusions and Network Security Config
  const dataExtractionRules = fs.readFileSync(
    path.join(ROOT_DIR, 'android/app/src/main/res/xml/data_extraction_rules.xml'),
    'utf8',
  )
  for (const section of ['cloud-backup', 'device-transfer']) {
    const sectionMatch = new RegExp(`<${section}>([\\s\\S]*?)</${section}>`).exec(
      dataExtractionRules,
    )
    assert.ok(sectionMatch, `data_extraction_rules.xml must define <${section}>`)
    assert.match(sectionMatch[1], /<exclude\s+domain="file"\s+path="rem"\s*\/>/)
    assert.match(sectionMatch[1], /<exclude\s+domain="file"\s+path="datastore"\s*\/>/)
  }

  const backupRules = fs.readFileSync(
    path.join(ROOT_DIR, 'android/app/src/main/res/xml/backup_rules.xml'),
    'utf8',
  )
  assert.match(backupRules, /<exclude\s+domain="file"\s+path="rem"\s*\/>/)
  assert.match(backupRules, /<exclude\s+domain="file"\s+path="datastore"\s*\/>/)

  const networkSecurityConfig = fs.readFileSync(
    path.join(ROOT_DIR, 'android/app/src/main/res/xml/network_security_config.xml'),
    'utf8',
  )
  assert.match(
    networkSecurityConfig,
    /<domain-config\s+cleartextTrafficPermitted="false">[\s\S]*rem-sync\.shettyh\.fyi[\s\S]*<certificates\s+src="system"\s*\/>[\s\S]*<\/domain-config>/,
    'Release network_security_config.xml must pin rem-sync.shettyh.fyi to system CAs without cleartext',
  )

  // Verify R8 keep rules for JNA, UniFFI & rustls-platform-verifier
  for (const rulesRel of [
    'android/core-ffi/consumer-rules.pro',
    'android/app/proguard-rules.pro',
  ]) {
    const rules = fs.readFileSync(path.join(ROOT_DIR, rulesRel), 'utf8')
    assert.match(rules, /-keep class com\.sun\.jna\.\*\*/, `${rulesRel} must keep com.sun.jna.**`)
    assert.match(rules, /-keep class uniffi\.rem_ffi\.\*\*/, `${rulesRel} must keep uniffi.rem_ffi.**`)
    assert.match(
      rules,
      /-keep class org\.rustls\.platformverifier\.\*\*/,
      `${rulesRel} must keep org.rustls.platformverifier.**`,
    )
  }

  console.log(
    `ok   - Android version.properties (${androidVersionName} -> VERSION_CODE ${currentCode}), Release Please sync, 16 KB packaging & Play Store invariants`,
  )
}

// 9. Android CI runner (`tools/ci-android.sh`) & iOS-parity UX sweep suite invariants
{
  const ciAndroidPath = path.join(ROOT_DIR, 'tools/ci-android.sh')
  assert.ok(fs.existsSync(ciAndroidPath), 'tools/ci-android.sh must exist')
  const ciAndroidSrc = fs.readFileSync(ciAndroidPath, 'utf8')
  assert.match(ciAndroidSrc, /^#!\/usr\/bin\/env bash/, 'tools/ci-android.sh must have a bash shebang')
  assert.match(ciAndroidSrc, /--fast/, 'tools/ci-android.sh must support --fast mode')
  assert.match(ciAndroidSrc, /--full/, 'tools/ci-android.sh must support --full mode')
  assert.match(
    ciAndroidSrc,
    /:core-ffi:testDebugUnitTest\s+:app:testDebugUnitTest/,
    'tools/ci-android.sh must execute :core-ffi and :app debug unit tests',
  )
  assert.match(ciAndroidSrc, /:app:lintDebug/, 'tools/ci-android.sh must execute :app:lintDebug')
  assert.match(
    ciAndroidSrc,
    /test-release-tools\.mjs/,
    'tools/ci-android.sh must execute tools/test-release-tools.mjs',
  )
  assert.match(
    ciAndroidSrc,
    /build-android-jni\.sh/,
    'tools/ci-android.sh --full must invoke tools/build-android-jni.sh',
  )
  assert.match(
    ciAndroidSrc,
    /:app:assembleRelease/,
    'tools/ci-android.sh --full must assemble R8 release APK',
  )
  assert.match(
    ciAndroidSrc,
    /16384/,
    'tools/ci-android.sh --full must enforce 16 KB ELF LOAD alignment',
  )

  // Verify bash syntax and --help exit cleanly
  execFileSync('bash', ['-n', ciAndroidPath], { stdio: 'pipe' })
  const helpOut = execFileSync('bash', [ciAndroidPath, '--help'], { encoding: 'utf8' })
  assert.match(helpOut, /--fast/)
  assert.match(helpOut, /--full/)

  // Verify iOS-parity Android UX sweep test suites exist and cover required invariants
  const nativeSweepPath = path.join(
    ROOT_DIR,
    'android/app/src/test/kotlin/com/shettyh/rem/ux/AndroidNativeUXSweepTest.kt',
  )
  assert.ok(fs.existsSync(nativeSweepPath), 'AndroidNativeUXSweepTest.kt must exist')
  const nativeSweepSrc = fs.readFileSync(nativeSweepPath, 'utf8')
  assert.match(nativeSweepSrc, /4\.5/, 'AndroidNativeUXSweepTest must enforce WCAG AA >= 4.5 contrast')
  assert.match(nativeSweepSrc, /CardTextSize/, 'AndroidNativeUXSweepTest must verify CardTextSize contracts')
  assert.match(nativeSweepSrc, /AppAppearance/, 'AndroidNativeUXSweepTest must verify AppAppearance contracts')
  assert.match(nativeSweepSrc, /w393dp-h852dp/, 'AndroidNativeUXSweepTest must cover Phone 393x852 viewport')
  assert.match(nativeSweepSrc, /w507dp-h852dp/, 'AndroidNativeUXSweepTest must cover Foldable/Split 507x852 viewport')
  assert.match(nativeSweepSrc, /w834dp-h1194dp/, 'AndroidNativeUXSweepTest must cover Tablet Portrait 834x1194 viewport')
  assert.match(nativeSweepSrc, /w1280dp-h800dp/, 'AndroidNativeUXSweepTest must cover Tablet Landscape 1280x800 viewport')
  assert.match(nativeSweepSrc, /1\.5f/, 'AndroidNativeUXSweepTest must test 1.5f fontScale')
  assert.match(nativeSweepSrc, /1\.8f/, 'AndroidNativeUXSweepTest must test 1.8f fontScale')
  assert.match(nativeSweepSrc, /DeckTreeBuilder\.displayPath/, 'AndroidNativeUXSweepTest must verify DeckTreeBuilder.displayPath')

  const flowSweepPath = path.join(
    ROOT_DIR,
    'android/app/src/test/kotlin/com/shettyh/rem/ux/AndroidUXFlowSweepTest.kt',
  )
  assert.ok(fs.existsSync(flowSweepPath), 'AndroidUXFlowSweepTest.kt must exist')
  const flowSweepSrc = fs.readFileSync(flowSweepPath, 'utf8')
  assert.match(flowSweepSrc, /99\+/, 'AndroidUXFlowSweepTest must verify 99+ due badge cap on large collections')
  assert.match(flowSweepSrc, /deckEditor\.emoji/, 'AndroidUXFlowSweepTest must cover deck creation + emoji')
  assert.match(flowSweepSrc, /capture\.saveAndAddAnotherButton/, 'AndroidUXFlowSweepTest must cover Save & Add Another')
  assert.match(flowSweepSrc, /Discard unsaved changes\?/, 'AndroidUXFlowSweepTest must cover Discard guard')
  assert.match(flowSweepSrc, /review\.cardSurface/, 'AndroidUXFlowSweepTest must cover Review tap-to-reveal')
  assert.match(flowSweepSrc, /AppHardwareShortcut/, 'AndroidUXFlowSweepTest must cover tablet hardware keyboard shortcuts')

  // Verify RemNavHost provides LocalShowRailNavigation to prevent duplicate TopAppBar Settings icons
  const navHostSrc = fs.readFileSync(
    path.join(ROOT_DIR, 'android/app/src/main/kotlin/com/shettyh/rem/ui/navigation/RemNavHost.kt'),
    'utf8',
  )
  assert.match(
    navHostSrc,
    /LocalShowRailNavigation\s+provides\s+useNavigationRail/,
    'RemNavHost must provide LocalShowRailNavigation to suppress duplicate Settings icons in rail mode',
  )

  // Verify GitHub Actions CI, build, release, and Play upload workflows are stitched for Android
  const ciWorkflowSrc = fs.readFileSync(path.join(ROOT_DIR, '.github/workflows/ci.yml'), 'utf8')
  assert.match(ciWorkflowSrc, /android:\s*\$\{\{\s*steps\.filter\.outputs\.android\s*\}\}/)
  assert.match(ciWorkflowSrc, /android_matrix:\s*\$\{\{\s*steps\.filter\.outputs\.android_matrix\s*\}\}/)
  assert.match(ciWorkflowSrc, /docs\/fixtures\/markdown_parity\.json/)
  assert.match(ciWorkflowSrc, /bash tools\/ci-android\.sh --fast/)
  assert.match(ciWorkflowSrc, /bash tools\/ci-android\.sh --jni-release-only/)
  assert.match(ciWorkflowSrc, /bash tools\/ci-android\.sh --full/)
  const androidJobMatch = /\n  android:\n([\s\S]*)$/.exec(ciWorkflowSrc)
  assert.ok(androidJobMatch, '.github/workflows/ci.yml must define the android job')
  assert.doesNotMatch(
    androidJobMatch[1],
    /dtolnay\/rust-toolchain@stable\n\s+if:/,
    'ci.yml android job must install Rust on all shards (including unit-and-lint) for cargo metadata resolution',
  )
  assert.doesNotMatch(
    androidJobMatch[1],
    /swatinem\/rust-cache@v2\n\s+if:/,
    'ci.yml android job must cache Cargo on all shards (including unit-and-lint)',
  )

  const buildWorkflowSrc = fs.readFileSync(path.join(ROOT_DIR, '.github/workflows/build.yml'), 'utf8')
  assert.match(buildWorkflowSrc, /'android\/\*\*'/)
  assert.match(buildWorkflowSrc, /'tools\/\*android\*\.sh'/)

  const releaseWorkflowSrc = fs.readFileSync(path.join(ROOT_DIR, '.github/workflows/release.yml'), 'utf8')
  assert.match(releaseWorkflowSrc, /uses:\s*\.\/\.github\/workflows\/android-play\.yml/)

  const androidPlayWorkflowSrc = fs.readFileSync(
    path.join(ROOT_DIR, '.github/workflows/android-play.yml'),
    'utf8',
  )
  assert.match(androidPlayWorkflowSrc, /base\/lib\/arm64-v8a\/librem_ffi\.so/)
  assert.match(androidPlayWorkflowSrc, /base\/lib\/x86_64\/librem_ffi\.so/)
  assert.match(androidPlayWorkflowSrc, /base\/lib\/arm64-v8a\/libjnidispatch\.so/)
  assert.match(androidPlayWorkflowSrc, /base\/lib\/x86_64\/libjnidispatch\.so/)
  assert.match(androidPlayWorkflowSrc, /16384/)
  assert.doesNotMatch(
    ciWorkflowSrc,
    /android-actions\/setup-android@v3/,
    'ci.yml must not use android-actions/setup-android@v3 (invokes removed sdkmanager tools package)',
  )
  assert.doesNotMatch(
    androidPlayWorkflowSrc,
    /android-actions\/setup-android@v3/,
    'android-play.yml must not use android-actions/setup-android@v3 (invokes removed sdkmanager tools package)',
  )
  assert.doesNotMatch(
    androidPlayWorkflowSrc,
    /strtonum\(/,
    'android-play.yml must not use GNU-awk-only strtonum() (Ubuntu ships mawk)',
  )

  const androidReadmeSrc = fs.readFileSync(path.join(ROOT_DIR, 'android/README.md'), 'utf8')
  assert.doesNotMatch(
    androidReadmeSrc,
    /strtonum\(/,
    'android/README.md must not use GNU-awk-only strtonum()',
  )

  console.log(
    'ok   - Android CI runner (tools/ci-android.sh), UX sweep suites, NavigationRail chrome & stitched GitHub Actions workflows',
  )
}
