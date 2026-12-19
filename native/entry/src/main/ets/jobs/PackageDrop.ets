import { unifiedDataChannel, uniformDataStruct } from '@kit.ArkData';
import { LocalImport } from './LocalImport';

export class PackageDrop {
  static uri(records: unifiedDataChannel.UnifiedRecord[]): string {
    if (records.length !== 1) return '';
    const record = records[0];
    let uri = '';
    if (record.getTypes().includes('general.file-uri')) {
      const value = record.getEntry('general.file-uri');
      uri = typeof value === 'string' ? value : (value as uniformDataStruct.FileUri)?.oriUri;
    } else if (record instanceof unifiedDataChannel.File) {
      uri = record.uri;
    }
    if (!uri || !uri.startsWith('file://')) return '';
    const name = decodeURIComponent(uri.split('?')[0]);
    return LocalImport.supportsName(name) ? uri : '';
  }
}
