import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { LocalBundles } from '../jobs/LocalBundles';
import { PackageArchive } from '../jobs/PackageArchive';

/** Share encoded thumbnails only. Each visible row owns its decoded PixelMap. */
export class HistoryIcons {
  private static flights: Map<string, Promise<ArrayBuffer | undefined>> = new Map();

  private static path(context: common.UIAbilityContext, bundle: string, version: number): string {
    if (!/^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$/.test(bundle) || !Number.isSafeInteger(version) || version <= 0) return '';
    return context.filesDir + '/history-icons/' + bundle + '-' + version + '.png';
  }

  static remove(context: common.UIAbilityContext, bundle: string, version: number): void {
    const path = HistoryIcons.path(context, bundle, version);
    if (!path) return;
    HistoryIcons.flights.delete(path);
    try { if (fileIo.accessSync(path)) fileIo.unlinkSync(path); } catch (_) {}
  }

  private static async decode(bytes: ArrayBuffer): Promise<image.PixelMap> {
    const source = image.createImageSource(bytes);
    try { return await source.createPixelMap({ desiredSize: { width: 144, height: 144 } }); }
    finally { source.release(); }
  }

  private static async encode(pixels: image.PixelMap): Promise<ArrayBuffer> {
    try {
      const packer = image.createImagePacker();
      try { return await packer.packing(pixels, { format: 'image/png', quality: 100 }); }
      finally { packer.release(); }
    } finally { pixels.release(); }
  }

  private static async extract(path: string): Promise<ArrayBuffer | undefined> {
    const bytes = await PackageArchive.icon(path);
    return bytes ? HistoryIcons.encode(await HistoryIcons.decode(bytes)) : undefined;
  }

  private static write(context: common.UIAbilityContext, path: string, bytes: ArrayBuffer): void {
    if (!path || !bytes.byteLength || bytes.byteLength > 512 * 1024) return;
    const dir = context.filesDir + '/history-icons';
    if (!fileIo.accessSync(dir)) fileIo.mkdirSync(dir, true);
    const tmp = path + '.part';
    try {
      const file = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
      try { if (fileIo.writeSync(file.fd, bytes) !== bytes.byteLength) return; }
      finally { fileIo.closeSync(file); }
      fileIo.renameSync(tmp, path);
    } finally { if (fileIo.accessSync(tmp)) fileIo.unlinkSync(tmp); }
  }

  static async capture(context: common.UIAbilityContext, bundle: string, version: number,
    archive: string, renewal: boolean): Promise<void> {
    const path = HistoryIcons.path(context, bundle, version);
    if (!path || (renewal && fileIo.accessSync(path))) return;
    const bytes = await HistoryIcons.extract(archive);
    if (bytes) {
      HistoryIcons.flights.delete(path);
      HistoryIcons.write(context, path, bytes);
    }
  }

  private static async resolve(context: common.UIAbilityContext, bundle: string, ability: string,
    version: number, original: () => Promise<string>): Promise<ArrayBuffer | undefined> {
    const state = await LocalBundles.liveInstalledState(bundle).catch(() => undefined);
    if (!state || state.versionCode <= 0 || !version || state.versionCode === version) {
      const pixels = await LocalBundles.installedIcon(context, bundle, ability || 'EntryAbility').catch(() => undefined);
      if (pixels) {
        try { return await HistoryIcons.encode(pixels); } catch (_) {}
      }
    }
    const archive = await original();
    if (!archive) return undefined;
    try { return await HistoryIcons.extract(archive); }
    finally { PackageArchive.release(archive); }
  }

  static async load(context: common.UIAbilityContext, bundle: string, ability: string, version: number,
    original: () => Promise<string>): Promise<image.PixelMap | undefined> {
    const path = HistoryIcons.path(context, bundle, version);
    if (path && fileIo.accessSync(path)) {
      try {
        const size = fileIo.statSync(path).size;
        if (size > 0 && size <= 512 * 1024) {
          const bytes = new ArrayBuffer(size);
          const file = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
          try { if (fileIo.readSync(file.fd, bytes) !== size) throw new Error('图标不完整'); }
          finally { fileIo.closeSync(file); }
          return await HistoryIcons.decode(bytes);
        }
      } catch (_) { /* Regenerate a corrupt thumbnail from a trusted source. */ }
    }
    const key = path || 'system:' + bundle;
    let flight = HistoryIcons.flights.get(key);
    if (!flight) {
      flight = HistoryIcons.resolve(context, bundle, ability, version, original);
      HistoryIcons.flights.set(key, flight);
    }
    try {
      const bytes = await flight;
      if (!bytes) return undefined;
      if (path && HistoryIcons.flights.get(key) === flight) {
        try { HistoryIcons.write(context, path, bytes); } catch (_) {}
      }
      return HistoryIcons.decode(bytes);
    } finally {
      if (HistoryIcons.flights.get(key) === flight) HistoryIcons.flights.delete(key);
    }
  }
}
