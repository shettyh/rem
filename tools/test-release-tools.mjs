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
