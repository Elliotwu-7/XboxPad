import { http } from '@kit.NetworkKit';
import { CloudGame } from '../model/XboxModels';
import { JsonHelper, JsonObject } from '../common/JsonHelper';

interface V2TitleEntry {
  titleId: string;
  productId: string;
}

interface V2TitleFetchResult {
  entries: Array<V2TitleEntry>;
  errorMessage: string;
}

interface CatalogProductsBody {
  Products: Array<string>;
}

export class XboxCloudApi {
  static async fetchCloudGames(
    baseUri: string,
    gsToken: string,
    preferredLanguage: string,
    market: string = 'US',
    forwardedIP: string = ''
  ): Promise<Array<CloudGame>> {
    const trimmed = baseUri.endsWith('/') ? baseUri.substring(0, baseUri.length - 1) : baseUri;
    const allRes = await XboxCloudApi.fetchV2Titles(`${trimmed}/v2/titles`, gsToken, forwardedIP);
    const recentRes = await XboxCloudApi.fetchV2Titles(`${trimmed}/v2/titles/mru?mr=25`, gsToken, forwardedIP);

    const recentSet: Set<string> = new Set<string>();
    for (let i = 0; i < recentRes.entries.length; i++) {
      recentSet.add(recentRes.entries[i].productId);
    }

    const titleIdByProduct: Map<string, string> = new Map<string, string>();
    const orderedProductIds: Array<string> = [];

    const combined: Array<V2TitleEntry> = recentRes.entries.concat(allRes.entries);
    for (let i = 0; i < combined.length; i++) {
      const entry = combined[i];
      if (!titleIdByProduct.has(entry.productId)) {
        titleIdByProduct.set(entry.productId, entry.titleId);
        orderedProductIds.push(entry.productId);
      }
    }

    const normalizedMarket = market.length > 0 ? market.toUpperCase() : 'US';
    if (orderedProductIds.length === 0) {
      const publicIds = await XboxCloudApi.fetchPublicCloudProductIds(normalizedMarket);
      if (publicIds.length > 0) {
        for (let i = 0; i < publicIds.length; i++) {
          orderedProductIds.push(publicIds[i]);
        }
      } else if (allRes.errorMessage.length > 0) {
        throw new Error(allRes.errorMessage);
      } else {
        throw new Error('未获取到云游戏列表，请尝试切换「日本 / 韩国 / 美国」跨区加速节点后刷新。');
      }
    }

    const catalogLang = preferredLanguage.toLowerCase().includes('zh') ? 'zh-TW' : 'en-US';
    const allGames: Array<CloudGame> = [];
    const seen: Set<string> = new Set<string>();

    const chunkSize = 100;
    const chunks: Array<Array<string>> = [];
    for (let start = 0; start < orderedProductIds.length; start += chunkSize) {
      const end = Math.min(start + chunkSize, orderedProductIds.length);
      chunks.push(orderedProductIds.slice(start, end));
    }
    const batchConcurrency = 4;
    for (let b = 0; b < chunks.length; b += batchConcurrency) {
      const slice = chunks.slice(b, Math.min(b + batchConcurrency, chunks.length));
      const tasks: Array<Promise<Array<CloudGame>>> = [];
      for (let k = 0; k < slice.length; k++) {
        tasks.push(XboxCloudApi.fetchCatalogChunk(
          slice[k],
          titleIdByProduct,
          recentSet,
          catalogLang,
          normalizedMarket
        ));
      }
      const batches = await Promise.all(tasks);
      for (let r = 0; r < batches.length; r++) {
        const batch = batches[r];
        for (let j = 0; j < batch.length; j++) {
          const g = batch[j];
          if (!seen.has(g.productId)) {
            seen.add(g.productId);
            allGames.push(g);
          }
        }
      }
    }

    if (allGames.length === 0) {
      throw new Error('未获取到云游戏列表，请尝试切换「日本 / 韩国 / 美国」跨区加速节点后刷新。');
    }

    allGames.sort((a: CloudGame, b: CloudGame): number => {
      if (a.isRecent !== b.isRecent) {
        return a.isRecent ? -1 : 1;
      }
      return a.title.localeCompare(b.title);
    });
    return allGames;
  }

  private static async fetchV2Titles(
    url: string,
    gsToken: string,
    forwardedIP: string
  ): Promise<V2TitleFetchResult> {
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${gsToken}`
      };
      if (forwardedIP.length > 0) {
        headers['X-Forwarded-For'] = forwardedIP;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 18000,
        readTimeout: 20000
      };
      const resp = await req.request(url, options);
      const bodyStr = typeof resp.result === 'string' ? resp.result : '';
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        const failRes: V2TitleFetchResult = {
          entries: [],
          errorMessage: `云游戏库请求失败 (HTTP ${resp.responseCode})：${bodyStr.substring(0, 140)}`
        };
        return failRes;
      }

      let rawList: Array<JsonObject> = [];
      const arrParsed = JsonHelper.parseArray(bodyStr);
      if (arrParsed) {
        for (let i = 0; i < arrParsed.length; i++) {
          const item = arrParsed[i];
          if (item !== null && typeof item === 'object' && !Array.isArray(item)) {
            rawList.push(item as JsonObject);
          }
        }
      } else {
        const dictParsed = JsonHelper.parseObject(bodyStr);
        rawList = JsonHelper.getObjectArray(dictParsed, 'results');
      }

      const entries: Array<V2TitleEntry> = [];
      for (let i = 0; i < rawList.length; i++) {
        const item = rawList[i];
        const titleId = JsonHelper.getString(item, 'titleId');
        const details = JsonHelper.getObject(item, 'details');
        const productId = JsonHelper.getString(details, 'productId') || JsonHelper.getString(item, 'productId');
        if (titleId.length > 0 && productId.length > 0) {
          const entry: V2TitleEntry = { titleId: titleId, productId: productId };
          entries.push(entry);
        }
      }
      const okRes: V2TitleFetchResult = { entries: entries, errorMessage: '' };
      return okRes;
    } catch (error) {
      const errRes: V2TitleFetchResult = {
        entries: [],
        errorMessage: error instanceof Error ? error.message : '网络请求异常'
      };
      return errRes;
    } finally {
      req.destroy();
    }
  }

  private static async fetchPublicCloudProductIds(market: string): Promise<Array<string>> {
    const url = `https://catalog.gamepass.com/sigls/v2?id=29a81209-df6f-41fd-a528-2ae6b91f719c&language=en-us&market=${market}`;
    const req = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 18000
      };
      const resp = await req.request(url, options);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        return [];
      }
      const bodyStr = typeof resp.result === 'string' ? resp.result : '';
      const arr = JsonHelper.parseArray(bodyStr);
      if (!arr) {
        return [];
      }
      const ids: Array<string> = [];
      for (let i = 0; i < arr.length; i++) {
        const obj = arr[i];
        if (obj !== null && typeof obj === 'object' && !Array.isArray(obj)) {
          const id = JsonHelper.getString(obj as JsonObject, 'id');
          if (id.length > 0) {
            ids.push(id);
          }
        }
      }
      return ids;
    } catch (_) {
      return [];
    } finally {
      req.destroy();
    }
  }

  private static async fetchCatalogChunk(
    productIds: Array<string>,
    titleIdByProduct: Map<string, string>,
    recentProductIds: Set<string>,
    language: string,
    market: string
  ): Promise<Array<CloudGame>> {
    if (productIds.length === 0) {
      return [];
    }
    const url = `https://catalog.gamepass.com/v3/products?market=${market}&language=${language}&hydration=RemoteLowJade0`;
    const req = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        'ms-cv': '0',
        'calling-app-name': 'Xbox Cloud Gaming Web',
        'calling-app-version': '24.17.63'
      };
      const bodyObj: CatalogProductsBody = { Products: productIds };
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(bodyObj),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 18000,
        readTimeout: 22000
      };
      const resp = await req.request(url, options);
      if (resp.responseCode < 200 || resp.responseCode >= 300) {
        return [];
      }
      const bodyStr = typeof resp.result === 'string' ? resp.result : '';
      const root = JsonHelper.parseObject(bodyStr);
      const products = JsonHelper.getObject(root, 'Products');
      if (!products) {
        return [];
      }

      const result: Array<CloudGame> = [];
      const keys = Object.keys(products);
      for (let i = 0; i < keys.length; i++) {
        const productId = keys[i];
        const info = JsonHelper.getObject(products, productId);
        if (!info) {
          continue;
        }
        const titleId = titleIdByProduct.get(productId) ||
          JsonHelper.getString(info, 'XCloudTitleId') ||
          JsonHelper.getString(info, 'XboxTitleId');
        if (titleId.length === 0) {
          continue;
        }
        const title = JsonHelper.getString(info, 'ProductTitle', titleId);
        const publisher = JsonHelper.getString(info, 'PublisherName');
        const tileObj = JsonHelper.getObject(info, 'Image_Tile');
        const posterObj = JsonHelper.getObject(info, 'Image_Poster');
        const heroObj = JsonHelper.getObject(info, 'Image_Hero');
        const tileUrl = XboxCloudApi.normalizeImageUrl(
          JsonHelper.getString(tileObj, 'URL') || JsonHelper.getString(heroObj, 'URL'),
          260,
          260
        );
        const posterUrl = XboxCloudApi.normalizeImageUrl(
          JsonHelper.getString(posterObj, 'URL') || JsonHelper.getString(tileObj, 'URL'),
          260,
          360
        );

        result.push(new CloudGame(
          productId,
          titleId,
          title,
          publisher,
          tileUrl,
          posterUrl,
          recentProductIds.has(productId)
        ));
      }
      return result;
    } catch (_) {
      return [];
    } finally {
      req.destroy();
    }
  }

  private static normalizeImageUrl(raw: string, width: number, height: number): string {
    if (raw.length === 0) {
      return '';
    }
    let normalized = raw;
    if (raw.startsWith('//')) {
      normalized = 'https:' + raw;
    } else if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      normalized = 'https://' + raw;
    }
    // Request resized JPEG thumbnails from Microsoft Store CDN (10-22KB instead of 1-4MB raw PNGs)
    if (normalized.includes('store-images.s-microsoft.com') && !normalized.includes('?')) {
      normalized = `${normalized}?w=${width}&h=${height}&q=75&format=jpg`;
    }
    return normalized;
  }
}
