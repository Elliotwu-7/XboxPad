import { http } from '@kit.NetworkKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN: number = 0x3216;
const LOG_TAG: string = 'CoverImageLoader';

interface PendingTask {
  url: string;
  resolve: (pm: image.PixelMap | null) => void;
}

/**
 * Concurrency-limited HTTP/1.1 cover image loader with in-memory PixelMap LRU cache.
 * Avoids ArkUI Image()'s multiplexed HTTP/2 burst hitting Akamai/CDN EPIPE (CURLcode 55)
 * when loading dozens of Xbox store-images.s-microsoft.com thumbnails in a Grid.
 */
export class CoverImageLoader {
  private static instance: CoverImageLoader | null = null;

  private readonly maxCacheEntries: number = 140;
  private readonly maxConcurrent: number = 6;
  // 0 = AliDNS DoH (fast Asia Akamai edge 23.x.x.x), 1 = DNSPod DoH, 2 = system DNS
  private preferredDnsMode: number = 0;
  private successLogCount: number = 0;

  private cache: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  private inFlight: Map<string, Array<(pm: image.PixelMap | null) => void>> = new Map();
  private queue: Array<PendingTask> = [];
  private activeCount: number = 0;

  static getInstance(): CoverImageLoader {
    if (CoverImageLoader.instance === null) {
      CoverImageLoader.instance = new CoverImageLoader();
    }
    return CoverImageLoader.instance;
  }

  getCached(url: string): image.PixelMap | null {
    if (url.length === 0) {
      return null;
    }
    const hit = this.cache.get(url);
    if (hit) {
      // Refresh LRU position
      this.cache.delete(url);
      this.cache.set(url, hit);
      return hit;
    }
    return null;
  }

  load(url: string): Promise<image.PixelMap | null> {
    if (url.length === 0) {
      return Promise.resolve(null);
    }
    const cached = this.getCached(url);
    if (cached) {
      return Promise.resolve(cached);
    }

    const existing = this.inFlight.get(url);
    if (existing) {
      return new Promise<image.PixelMap | null>((resolve) => {
        existing.push(resolve);
      });
    }

    return new Promise<image.PixelMap | null>((resolve) => {
      this.inFlight.set(url, [resolve]);
      this.queue.push({
        url: url,
        resolve: (pm: image.PixelMap | null) => {
          const waiters = this.inFlight.get(url);
          this.inFlight.delete(url);
          if (waiters) {
            for (let i = 0; i < waiters.length; i++) {
              waiters[i](pm);
            }
          }
        }
      });
      this.pumpQueue();
    });
  }

  private pumpQueue(): void {
    while (this.activeCount < this.maxConcurrent && this.queue.length > 0) {
      const task = this.queue.shift();
      if (!task) {
        break;
      }
      this.activeCount += 1;
      this.fetchAndDecode(task.url).then((pm: image.PixelMap | null) => {
        if (pm) {
          this.putCache(task.url, pm);
        }
        task.resolve(pm);
      }).catch(() => {
        task.resolve(null);
      }).finally(() => {
        this.activeCount -= 1;
        this.pumpQueue();
      });
    }
  }

  private putCache(url: string, pm: image.PixelMap): void {
    if (this.cache.has(url)) {
      this.cache.delete(url);
    }
    this.cache.set(url, pm);
    if (this.cache.size > this.maxCacheEntries) {
      const firstKey = this.cache.keys().next().value as string | undefined;
      if (firstKey !== undefined) {
        this.cache.delete(firstKey);
      }
    }
  }

  private async fetchAndDecode(url: string): Promise<image.PixelMap | null> {
    const isMsStoreImage = url.includes('store-images.s-microsoft.com');
    const modes: Array<number> = isMsStoreImage
      ? this.buildDnsModeOrder()
      : [2, 0];

    for (let attempt = 0; attempt < modes.length; attempt++) {
      const mode = modes[attempt];
      const req = http.createHttp();
      try {
        const headers: Record<string, string> = {
          'Accept': 'image/jpeg,image/png,image/*;q=0.8',
          'User-Agent': 'XboxPad-HarmonyOS/1.0'
        };
        const options: http.HttpRequestOptions = {
          method: http.RequestMethod.GET,
          header: headers,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          usingProtocol: http.HttpProtocol.HTTP1_1,
          connectTimeout: 8000,
          readTimeout: 10000
        };
        if (mode === 0) {
          options.dnsOverHttps = 'https://223.5.5.5/dns-query';
        } else if (mode === 1) {
          options.dnsOverHttps = 'https://1.12.12.12/dns-query';
        }
        const resp = await req.request(url, options);
        if (resp.responseCode >= 200 && resp.responseCode < 300 && resp.result instanceof ArrayBuffer) {
          const buf = resp.result as ArrayBuffer;
          if (buf.byteLength > 64) {
            if (isMsStoreImage) {
              this.preferredDnsMode = mode;
            }
            const src = image.createImageSource(buf);
            const opts: image.DecodingOptions = {
              desiredSize: { width: 240, height: 334 },
              desiredPixelFormat: image.PixelMapFormat.RGBA_8888
            };
            const pm = await src.createPixelMap(opts);
            src.release().catch(() => {});
            if (this.successLogCount < 6) {
              this.successLogCount += 1;
              hilog.info(
                LOG_DOMAIN,
                LOG_TAG,
                'cover loaded mode=%{public}d bytes=%{public}d url=%{public}s',
                mode,
                buf.byteLength,
                url.substring(0, 72)
              );
            }
            return pm;
          }
        }
      } catch (_) {
        if (attempt === modes.length - 1) {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'cover load failed url=%{public}s', url.substring(0, 80));
        }
      } finally {
        req.destroy();
      }
    }
    return null;
  }

  private buildDnsModeOrder(): Array<number> {
    if (this.preferredDnsMode === 2) {
      return [2, 0, 1];
    }
    if (this.preferredDnsMode === 1) {
      return [1, 0, 2];
    }
    return [0, 1, 2];
  }
}
