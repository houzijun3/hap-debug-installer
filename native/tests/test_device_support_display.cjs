const { test } = require('node:test');
const assert = require('node:assert/strict');
const { loadEts } = require('./load_ets.cjs');
const release = loadEts('data/ReleaseInfo');
const { DeviceSupportDisplay } = loadEts('data/DeviceSupportDisplay', { './ReleaseInfo': release });
test('API device declarations filter malformed values, deduplicate and preserve unknown valid tokens without defaulting to phone', () => {
  const asset = release.HapAsset.fromJson({ device_types: [' PHONE ', 'phone', 'tablet', 7, null,
    '2in1', 'FutureDevice', 'futuredevice', '', 'phone,tablet', 'x<script>', 'a'.repeat(65)] });
  assert.deepEqual(Array.from(asset.deviceTypes), ['phone', 'tablet', '2in1', 'FutureDevice']);
  for (const value of [undefined, null, 'phone', {}, [], [null, '', 'bad value']]) {
    assert.deepEqual(Array.from(DeviceSupportDisplay.normalize(value)), []);
  }
  assert.deepEqual(Array.from(release.HapAsset.fromJson({}).deviceTypes), []);
});
test('official SDK device labels include PC while default and valid future declarations are never inferred as a phone', () => {
  assert.deepEqual(Array.from(DeviceSupportDisplay.labels(['phone', 'tablet', '2in1', 'wearable', 'tv', 'car', 'default', 'FutureDevice'])),
    ['手机', '平板', '电脑', '穿戴', '电视', '车机', '默认', 'FutureDevice']);
  assert.deepEqual(Array.from(DeviceSupportDisplay.labels(['pc'])), ['pc'], 'SDK does not define pc as an alias of 2in1');
});
test('device matching is conservative for missing declarations or an unspecified system type and preserves exact future matches', () => {
  assert.equal(DeviceSupportDisplay.matches(['phone', 'tablet'], 'tablet'), true);
  assert.equal(DeviceSupportDisplay.matches(['PHONE'], 'phone'), true);
  assert.equal(DeviceSupportDisplay.matches(['2in1'], 'phone'), false);
  assert.equal(DeviceSupportDisplay.matches(['pc'], '2in1'), false);
  assert.equal(DeviceSupportDisplay.matches(['default'], 'phone'), false);
  assert.equal(DeviceSupportDisplay.matches([], 'phone'), undefined);
  assert.equal(DeviceSupportDisplay.matches(['phone'], ''), undefined);
  assert.equal(DeviceSupportDisplay.matches(['phone'], 'default'), undefined);
  assert.equal(DeviceSupportDisplay.matches(['phone'], 'futureDevice'), undefined);
  assert.equal(DeviceSupportDisplay.matches(['FutureDevice'], 'futureDevice'), true);
});

test('release labels belong to the selected HAP or APP, not the first attachment or the previous release', () => {
  const assets = [
    { name: 'phone.hap', device_types: ['phone'] },
    { name: 'desktop.app', device_types: ['tablet', '2in1'] },
    { name: 'unknown.hap' },
    { name: 'SHA256SUMS', device_types: ['tv'] }
  ];
  const stable = release.ReleaseInfo.fromJson({ tag: 'v1', assets });
  const preview = release.ReleaseInfo.fromJson({ tag: 'v2-pre', prerelease: true,
    assets: [{ name: 'phone.hap', device_types: ['tablet'] }] });
  const labels = asset => Array.from(DeviceSupportDisplay.labels(asset.deviceTypes));
  assert.deepEqual(Array.from(stable.assets, labels), [['手机'], ['平板', '电脑'], []]);
  assert.deepEqual(labels(preview.assets[0]), ['平板']);
  assert.equal(preview.assets[0].releaseTag, 'v2-pre');
  assert.deepEqual(labels(stable.assets[0]), ['手机']);
});

test('supplementing a package declaration preserves its identity and leaves both inputs intact', () => {
  const original = release.HapAsset.fromJson({
    name: 'main.hap', url: 'https://example.invalid/releases/download/v1/main.hap',
    sha256: 'a'.repeat(64), bundle_name: 'org.demo.app', version_code: 12, version_name: '1.2',
    release_name: 'Stable', device_types: ['phone']
  });
  const types = [' Tablet ', 'tablet', '2in1'];
  const copy = release.HapAsset.copyWithDeviceTypes(original, types);
  assert.deepEqual({ ...copy, deviceTypes: [] }, { ...original, deviceTypes: [] });
  assert.deepEqual(Array.from(copy.deviceTypes), ['tablet', '2in1']);
  copy.deviceTypes.push('tv');
  assert.deepEqual(Array.from(original.deviceTypes), ['phone']);
  assert.deepEqual(types, [' Tablet ', 'tablet', '2in1']);
});

function compatibility() {
  const environment = loadEts('jobs/DeviceEnvironment', {
    '@kit.BasicServicesKit': { deviceInfo: { deviceType: 'phone' } }
  });
  environment.DeviceEnvironment.initialize();
  return loadEts('jobs/InstallDeviceCompatibility', {
    '../jobs/DeviceEnvironment': environment,
    '../data/DeviceSupportDisplay': { DeviceSupportDisplay },
    './PackageArchive': loadEts('jobs/PackageArchive')
  }).InstallDeviceCompatibility;
}

test('device warnings cannot cross a package digest, download URL or declared device change', () => {
  const api = compatibility();
  const job = { sourceUrl: 'https://example.invalid/a.hap', expectedSha256: 'a'.repeat(64),
    packageSourceSha256: 'a'.repeat(64) };
  const pending = (entry, types) => api.pendingPackageConsent(entry, types, 'Example');
  const warning = JSON.parse(pending(job, ['tablet', '2in1']));
  assert.equal(warning.current, '手机');
  assert.equal(warning.supported, '电脑、平板');
  job.deviceCompatibilityFingerprint = warning.fingerprint;
  assert.equal(pending(job, ['2in1', 'TABLET']), '');
  for (const change of [{ sourceUrl: 'https://example.invalid/b.hap' },
    { expectedSha256: 'b'.repeat(64) }, { packageSourceSha256: 'b'.repeat(64) }]) {
    const next = JSON.parse(pending({ ...job, ...change }, ['tablet', '2in1']));
    assert.notEqual(next.fingerprint, warning.fingerprint);
  }
  assert.notEqual(JSON.parse(pending(job, ['tablet'])).fingerprint, warning.fingerprint);
  assert.equal(pending(job, ['phone']), '');
});
