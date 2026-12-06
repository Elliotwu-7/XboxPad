export type JsonObject = Record<string, Object>;

export class JsonHelper {
  static parseObject(text: string): JsonObject | null {
    try {
      const parsed: Object = JSON.parse(text) as Object;
      if (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed)) {
        return parsed as JsonObject;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static parseArray(text: string): Array<Object> | null {
    try {
      const parsed: Object = JSON.parse(text) as Object;
      if (Array.isArray(parsed)) {
        return parsed as Array<Object>;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static getString(obj: JsonObject | null | undefined, key: string, fallback: string = ''): string {
    if (!obj) {
      return fallback;
    }
    const val: Object | undefined = obj[key];
    if (typeof val === 'string') {
      return val;
    }
    return fallback;
  }

  static getNumber(obj: JsonObject | null | undefined, key: string, fallback: number = 0): number {
    if (!obj) {
      return fallback;
    }
    const val: Object | undefined = obj[key];
    if (typeof val === 'number' && !Number.isNaN(val)) {
      return val;
    }
    return fallback;
  }

  static getBoolean(obj: JsonObject | null | undefined, key: string, fallback: boolean = false): boolean {
    if (!obj) {
      return fallback;
    }
    const val: Object | undefined = obj[key];
    if (typeof val === 'boolean') {
      return val;
    }
    return fallback;
  }

  static getObject(obj: JsonObject | null | undefined, key: string): JsonObject | null {
    if (!obj) {
      return null;
    }
    const val: Object | undefined = obj[key];
    if (val !== undefined && val !== null && typeof val === 'object' && !Array.isArray(val)) {
      return val as JsonObject;
    }
    return null;
  }

  static getArray(obj: JsonObject | null | undefined, key: string): Array<Object> {
    if (!obj) {
      return [];
    }
    const val: Object | undefined = obj[key];
    if (Array.isArray(val)) {
      return val as Array<Object>;
    }
    return [];
  }

  static getObjectArray(obj: JsonObject | null | undefined, key: string): Array<JsonObject> {
    const raw = JsonHelper.getArray(obj, key);
    const out: Array<JsonObject> = [];
    for (let i = 0; i < raw.length; i++) {
      const item = raw[i];
      if (item !== null && typeof item === 'object' && !Array.isArray(item)) {
        out.push(item as JsonObject);
      }
    }
    return out;
  }
}
