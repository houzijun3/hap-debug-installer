import { Deadline } from '../jobs/Deadline';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { connection, http } from '@kit.NetworkKit';
import { PrivacyConsent } from './PrivacyConsent';
import { I18n } from './I18n';
import { HuaweiSite } from './HuaweiSite';
import { ServiceFailure } from './ServiceFailure';
import { FailureKind } from '../jobs/InstallJob';

const LOOKUP = 'https://api.country.is/';
const BUDGET_MS = 2000;
const REGION_HINT = '与华为服务器通信需要使用中国内地网络，请检查网络或代理设置。';
const CONNECTION_ERRORS: number[] = [2300005, 2300006, 2300007, 2300028, 2300052, 2300055, 2300056];

type Region = 'mainland' | 'outside' | 'unknown';

class RouteScope {
  key: string = '';
  proxy: boolean = false;
  comparable: boolean = true;
}

class RouteChoice {
  primary: boolean | undefined = undefined;
  fallback: boolean | undefined = undefined;
  outside: boolean = false;
  expires: number = 0;
}

class RouteCache {
  scope: RouteScope;
  value: RouteChoice | undefined;
  pending: Promise<RouteChoice> | undefined;
  constructor(scope: RouteScope) { this.scope = scope; }
}

// Only pass an origin to PAC: full URLs may contain one-time receipts or signed paths.
function originOf(url: string): string {
  return url.split('/').slice(0, 3).join('/') + '/';
}

function excluded(origin: string, rules: string[]): boolean {
  const host = origin.split('/')[2].split(':')[0].toLowerCase();
  return rules.some((item: string) => {
    const rule = item.toLowerCase().trim().replace(/^\*?\./, '');
    return rule === '*' || host === rule || host.endsWith('.' + rule);
  });
}

async function readScope(url: string): Promise<RouteScope | undefined> {
  try {
    const network = connection.getDefaultNetSync().netId;
    if (network <= 0) return undefined;
    const config = await connection.getDefaultHttpProxy();
    const origin = originOf(url);
    const rules = config.exclusionList ?? [];
    const scope = new RouteScope();
    const pac = connection.getPacFileUrl();
    const target = pac ? connection.findProxyForUrl(origin) : '';
    const probe = pac ? connection.findProxyForUrl(LOOKUP) : '';
    scope.proxy = pac ? target.length > 0 && target !== 'DIRECT' :
      !!config.host && config.port > 0 && !excluded(origin, rules);
    scope.comparable = !scope.proxy || (pac ? probe === target : !excluded(LOOKUP, rules));
    if (pac && !target) return undefined;
    scope.key = JSON.stringify([String(network), config.host, String(config.port), rules.join(','),
      pac, target, probe, String(scope.proxy)]);
    return scope;
  } catch (_) { return undefined; }
}

async function scopeFor(url: string): Promise<RouteScope | undefined> {
  let timer = -1;
  try {
    const timeout = new Promise<RouteScope | undefined>((resolve) => {
      timer = setTimeout(() => resolve(undefined), 300);
    });
    return await Promise.race([readScope(url), timeout]);
  } finally { clearTimeout(timer); }
}

function regionOf(response: http.HttpResponse): Region {
  if (response.responseCode !== 200 || typeof response.result !== 'string') return 'unknown';
  const country = (JSON.parse(response.result) as Record<string, string>)['country'];
  if (typeof country !== 'string' || !/^[A-Z]{2}$/.test(country) ||
    ['XX', 'ZZ', 'EU', 'AP', 'UN'].includes(country)) return 'unknown';
  return country === 'CN' ? 'mainland' : 'outside';
}

async function probe(proxy: boolean, deadline: number): Promise<Region> {
  const remaining = deadline - Date.now();
  if (remaining <= 0 || !PrivacyConsent.isBusinessAllowed()) return 'unknown';
  const client = http.createHttp();
  let timer = -1;
  try {
    const timeout = new Promise<Region>((resolve) => {
      timer = setTimeout(() => resolve('unknown'), remaining);
    });
    const request = client.request(LOOKUP, {
      method: http.RequestMethod.GET, usingProxy: proxy, usingCache: false, maxRedirects: 0,
      connectTimeout: remaining, readTimeout: remaining, maxLimit: 4096
    }).then(regionOf);
    return await Promise.race([request, timeout]);
  } catch (_) { return 'unknown'; }
  finally { clearTimeout(timer); client.destroy(); }
}

async function inspect(scope: RouteScope, deadline: number): Promise<RouteChoice> {
  const results = await Promise.all([probe(false, deadline),
    scope.proxy && scope.comparable ? probe(true, deadline) : Promise.resolve<Region>('unknown')]);
  const direct = results[0];
  const proxy = results[1];
  const choice = new RouteChoice();
  if (!scope.proxy) choice.primary = false;
  else {
    // Keep the system default unless only the direct route is known to be mainland.
    choice.primary = proxy === 'mainland' || direct !== 'mainland';
    choice.fallback = !choice.primary;
  }
  choice.outside = direct === 'outside' && (!scope.proxy || proxy === 'outside');
  const unknown = direct === 'unknown' || (scope.proxy && proxy === 'unknown');
  choice.expires = Date.now() + (unknown ? 30000 : 600000);
  return choice;
}

// A bare 403 is normally an account/ACL error. Require an explicit geography restriction.
function restricted(response: http.HttpResponse): boolean {
  const status = response.responseCode;
  if (![200, 400, 403, 451].includes(status)) return false;
  let message = '';
  if (typeof response.result === 'string') {
    if (status === 200 && response.result.length > 8192) return false;
    message = response.result.slice(0, 8192);
  } else if (status !== 200 && response.result instanceof ArrayBuffer) {
    try {
      message = new util.TextDecoder('utf-8').decodeToString(new Uint8Array(response.result.slice(0, 8192)));
    } catch (_) { return false; }
  } else return false;
  try {
    const data = JSON.parse(message) as Record<string, Object>;
    const ret = data['ret'] as Record<string, Object> | undefined;
    if (status === 200 && (ret?.['code'] ?? data['code'] ?? 0).toString() === '0') return false;
    if ([401, 429].includes(Number(ret?.['code'] ?? data['code']))) return false;
    message = String(ret?.['msg'] ?? data['message'] ?? data['error_description'] ?? data['msg'] ?? '');
  } catch (_) {
    if (status === 200 && /^[\s]*[\[{]/.test(message)) return false;
  }
  return /(?:仅限|仅支持|请使用|只允许|需要使用)(?:来自)?中国(?:内地|大陆|境内)(?:的)?(?:网络|IP|访问|用户)|(?:当前|所在)(?:国家或)?地区(?:暂)?不支持(?:访问|此服务|该服务)|(?:only available (?:in|from)|only accessible from) (?:mainland china|the chinese mainland)|(?:not available|not supported) in (?:your|this) (?:country|region)/i.test(message);
}

async function send(url: string, options: http.HttpRequestOptions, proxy?: boolean): Promise<http.HttpResponse> {
  PrivacyConsent.assertBusinessAllowed();
  if (proxy !== undefined) {
    options.usingProxy = proxy;
    options.usingCache = false;
  }
  const request = http.createHttp();
  try {
    let response: http.HttpResponse;
    try { response = await Deadline.wait(() => request.request(url, options), 25000, '华为服务请求超时，请重试'); }
    catch (error) {
      PrivacyConsent.assertBusinessAllowed();
      throw error as Error;
    }
    PrivacyConsent.assertBusinessAllowed();
    return response;
  } finally { request.destroy(); }
}

export class HuaweiNetworkRoute {
  private static cache: RouteCache | undefined;

  private static async choose(url: string, deadline: number): Promise<RouteChoice> {
    const scope = await scopeFor(url);
    if (!scope || Date.now() >= deadline) {
      HuaweiNetworkRoute.cache = undefined;
      return new RouteChoice();
    }
    let cache = HuaweiNetworkRoute.cache;
    if (!cache || cache.scope.key !== scope.key) {
      cache = new RouteCache(scope);
      HuaweiNetworkRoute.cache = cache;
    }
    if (cache.value && Date.now() < cache.value.expires) return cache.value;
    if (cache.pending) return cache.pending;
    cache.pending = HuaweiNetworkRoute.measure(cache, url, deadline);
    try { return await cache.pending; }
    finally { cache.pending = undefined; }
  }

  private static async measure(cache: RouteCache, url: string, deadline: number): Promise<RouteChoice> {
    const choice = await inspect(cache.scope, deadline);
    const current = await scopeFor(url);
    if (HuaweiNetworkRoute.cache !== cache || current?.key !== cache.scope.key ||
      !PrivacyConsent.isBusinessAllowed()) return new RouteChoice();
    cache.value = choice;
    return choice;
  }

  private static async select(url: string): Promise<RouteChoice> {
    let timer = -1;
    try {
      const timeout = new Promise<RouteChoice>((resolve) => {
        timer = setTimeout(() => resolve(new RouteChoice()), BUDGET_MS);
      });
      return await Promise.race([HuaweiNetworkRoute.choose(url, Date.now() + BUDGET_MS - 100), timeout]);
    } catch (_) { return new RouteChoice(); }
    finally { clearTimeout(timer); }
  }

  // Retry is opt-in: even a GET can consume a single-use login receipt.
  static async request(site: HuaweiSite, url: string, options: http.HttpRequestOptions,
    repeatable: boolean = false): Promise<http.HttpResponse> {
    PrivacyConsent.assertBusinessAllowed();
    if (site !== 'CN') return send(url, options);
    const route = await HuaweiNetworkRoute.select(url);
    const mayRetry = repeatable && route.fallback !== undefined;
    for (let attempt = 0; ; attempt++) {
      const retry = attempt === 0 && mayRetry;
      try {
        const response = await send(url, options, attempt === 0 ? route.primary : route.fallback);
        if (!restricted(response)) return response;
        if (!retry) throw new ServiceFailure(FailureKind.NETWORK, I18n.t(REGION_HINT), response.responseCode);
      } catch (error) {
        const code = (error as BusinessError)?.code;
        if (!CONNECTION_ERRORS.includes(code)) throw error as Error;
        if (retry) continue;
        const cache = HuaweiNetworkRoute.cache;
        if (route.outside && cache?.value === route && (await scopeFor(url))?.key === cache.scope.key) {
          throw new ServiceFailure(FailureKind.NETWORK, I18n.t(REGION_HINT));
        }
        throw error as Error;
      }
    }
  }
}
