import { image } from '@kit.ImageKit';
import { XboxTheme } from '../common/Theme';
import {
  CLOUD_REGION_PRESETS,
  CloudGame,
  CloudRegionPreset,
  StreamTarget
} from '../model/XboxModels';
import { CoverImageLoader } from '../services/CoverImageLoader';
import { AppStore } from '../store/AppStore';

class CloudGameDataSource implements IDataSource {
  private items: Array<CloudGame> = [];
  private listeners: Array<DataChangeListener> = [];

  setItems(next: Array<CloudGame>): void {
    this.items = next;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): CloudGame {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const idx = this.listeners.indexOf(listener);
    if (idx >= 0) {
      this.listeners.splice(idx, 1);
    }
  }
}

@Component
struct CloudGameCoverImage {
  @Prop @Watch('loadCover') primaryUrl: string = '';
  @Prop @Watch('loadCover') fallbackUrl: string = '';
  @Prop title: string = '';

  @State coverPixelMap: image.PixelMap | null = null;
  private alive: boolean = true;
  private loadSeq: number = 0;

  aboutToAppear(): void {
    this.alive = true;
    this.loadCover();
  }

  aboutToDisappear(): void {
    this.alive = false;
  }

  private loadCover(): void {
    const loader = CoverImageLoader.getInstance();
    const cachedPrimary = loader.getCached(this.primaryUrl);
    if (cachedPrimary) {
      this.coverPixelMap = cachedPrimary;
      return;
    }
    const cachedFallback = loader.getCached(this.fallbackUrl);
    if (cachedFallback) {
      this.coverPixelMap = cachedFallback;
      return;
    }

    this.coverPixelMap = null;
    const seq = ++this.loadSeq;
    const targetPrimary = this.primaryUrl;
    const targetFallback = this.fallbackUrl;

    if (targetPrimary.length > 0) {
      loader.load(targetPrimary).then((pm: image.PixelMap | null) => {
        if (!this.alive || seq !== this.loadSeq) {
          return;
        }
        if (pm) {
          this.coverPixelMap = pm;
        } else if (targetFallback.length > 0 && targetFallback !== targetPrimary) {
          loader.load(targetFallback).then((pm2: image.PixelMap | null) => {
            if (this.alive && seq === this.loadSeq && pm2) {
              this.coverPixelMap = pm2;
            }
          });
        }
      });
    } else if (targetFallback.length > 0) {
      loader.load(targetFallback).then((pm: image.PixelMap | null) => {
        if (this.alive && seq === this.loadSeq && pm) {
          this.coverPixelMap = pm;
        }
      });
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.gamecontroller_fill'))
          .fontSize(26)
          .fontColor([XboxTheme.TEXT_MUTED])
        Text(this.title)
          .fontSize(12)
          .fontColor(XboxTheme.TEXT_SECONDARY)
          .textAlign(TextAlign.Center)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 8, right: 8 })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(XboxTheme.SURFACE_MUTED)
      .borderRadius(12)

      if (this.coverPixelMap !== null) {
        Image(this.coverPixelMap)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .borderRadius(12)
      }
    }
    .width('100%')
    .aspectRatio(0.72)
    .borderRadius(12)
    .clip(true)
  }
}

@Component
export struct CloudGamesView {
  @StorageProp('isLandscape') isLandscape: boolean = false;

  @Prop breakpoint: string = 'sm';
  @Prop @Watch('rebuildDataSource') games: Array<CloudGame> = [];
  @Prop isLoading: boolean = false;
  @Prop warningMessage: string = '';
  @Prop forceRegionIP: string = '';
  @Prop @Watch('rebuildDataSource') favoriteIds: Array<string> = [];
  @Prop topSafePadding: number = 0;
  @Prop bottomSafePadding: number = 0;
  onStartStream: (target: StreamTarget) => void = () => {};

  @State @Watch('rebuildDataSource') searchKeyword: string = '';
  @State @Watch('rebuildDataSource') filterMode: string = 'all'; // 'all' | 'fav' | 'recent'
  @State visibleCount: number = 0;

  private store: AppStore = AppStore.getInstance();
  private dataSource: CloudGameDataSource = new CloudGameDataSource();

  aboutToAppear(): void {
    this.rebuildDataSource();
  }

  private rebuildDataSource(): void {
    const kw = this.searchKeyword.trim().toLowerCase();
    const out: Array<CloudGame> = [];
    for (let i = 0; i < this.games.length; i++) {
      const g = this.games[i];
      if (this.filterMode === 'fav' && this.favoriteIds.indexOf(g.productId) < 0) {
        continue;
      }
      if (this.filterMode === 'recent' && !g.isRecent) {
        continue;
      }
      if (kw.length > 0) {
        const matchTitle = g.title.toLowerCase().includes(kw);
        const matchPub = g.publisher.toLowerCase().includes(kw);
        if (!matchTitle && !matchPub) {
          continue;
        }
      }
      out.push(g);
    }
    this.visibleCount = out.length;
    this.dataSource.setItems(out);
  }

  private gridTemplate(): string {
    if (this.breakpoint === 'lg') {
      return '1fr 1fr 1fr 1fr 1fr';
    }
    if (this.isLandscape || this.breakpoint === 'md') {
      return '1fr 1fr 1fr 1fr';
    }
    return '1fr 1fr';
  }

  private selectRegion(ip: string): void {
    const next = this.store.settings.clone();
    next.forceRegionIP = ip;
    this.store.updateSettings(next);
    this.store.refreshAll(true);
  }

  @Builder
  GameCard(game: CloudGame) {
    Column({ space: 6 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        CloudGameCoverImage({
          primaryUrl: game.posterImageUrl,
          fallbackUrl: game.tileImageUrl,
          title: game.title
        })

        // Favorite star button
        Row() {
          SymbolGlyph(this.favoriteIds.indexOf(game.productId) >= 0
            ? $r('sys.symbol.star_fill')
            : $r('sys.symbol.star'))
            .fontSize(15)
            .fontColor([this.favoriteIds.indexOf(game.productId) >= 0 ? XboxTheme.WARNING : '#FFFFFF'])
        }
        .width(28)
        .height(28)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .backgroundColor('#990A0E12')
        .borderRadius(14)
        .margin(6)
        .onClick(() => {
          this.store.toggleFavoriteGame(game.productId);
        })
      }
      .width('100%')

      Column({ space: 2 }) {
        Text(game.title)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(XboxTheme.TEXT_PRIMARY)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Text(game.isRecent ? '最近游玩' : (game.publisher.length > 0 ? game.publisher : 'xCloud'))
          .fontSize(11)
          .fontColor(game.isRecent ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_MUTED)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .width('100%')
    }
    .width('100%')
    .padding(8)
    .backgroundColor(XboxTheme.SURFACE)
    .borderRadius(16)
    .border({ width: 1, color: XboxTheme.BORDER_SUBTLE })
    .onClick(() => {
      const target: StreamTarget = {
        streamType: 'cloud',
        sessionId: game.titleId,
        displayTitle: game.title,
        subtitle: game.publisher.length > 0 ? game.publisher : 'xCloud 云游戏'
      };
      this.onStartStream(target);
    })
  }

  build() {
    Column({ space: 10 }) {
      // Single clean HarmonyOS native header + search bar
      Row({ space: 10 }) {
        Text('云游戏')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(XboxTheme.TEXT_PRIMARY)

        Blank()

        Row() {
          if (this.isLoading) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(XboxTheme.EMERALD_BRIGHT)
          } else {
            SymbolGlyph($r('sys.symbol.arrow_clockwise'))
              .fontSize(18)
              .fontColor([XboxTheme.TEXT_PRIMARY])
          }
        }
        .width(36)
        .height(36)
        .borderRadius(18)
        .backgroundColor(XboxTheme.SURFACE_ELEVATED)
        .justifyContent(FlexAlign.Center)
        .alignItems(VerticalAlign.Center)
        .onClick(() => {
          if (!this.isLoading) {
            this.store.refreshAll(true);
          }
        })
      }
      .width('100%')

      // HarmonyOS Search Pill
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(16)
          .fontColor([XboxTheme.TEXT_MUTED])
        TextInput({ placeholder: '搜索云游戏或发行商...', text: this.searchKeyword })
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .fontColor(XboxTheme.TEXT_PRIMARY)
          .placeholderColor(XboxTheme.TEXT_MUTED)
          .backgroundColor(Color.Transparent)
          .padding({ left: 0, right: 0 })
          .onChange((val: string) => {
            this.searchKeyword = val;
          })
      }
      .width('100%')
      .height(40)
      .padding({ left: 14, right: 12 })
      .backgroundColor(XboxTheme.SURFACE)
      .borderRadius(20)

      // Region + Filter row
      Scroll() {
        Row({ space: 8 }) {
          Text(`全部 ${this.games.length}`)
            .fontSize(12)
            .fontColor(this.filterMode === 'all' ? XboxTheme.EMERALD_BRIGHT : XboxTheme.TEXT_SECONDARY)
            .padding({ left: 11, right: 11, top: 5, bottom: 5 })
            .backgroundColor(this.filterMode === 'all' ? XboxTheme.EMERALD_TINT : XboxTheme.SURFACE)
            .borderRadius(12)
            .onClick(() => {
              this.filterMode = 'all';
            })

          Text(`收藏 ${this.favoriteIds.length}`)
            .fontSize(12)
            .fontColor(this.filterMode === 'fav' ? XboxTheme.WARNING : XboxTheme.TEXT_SECONDARY)
            .padding({ left: 11, right: 11, top: 5, bottom: 5 })
            .backgroundColor(this.filterMode === 'fav' ? XboxTheme.WARNING_TINT : XboxTheme.SURFACE)
            .borderRadius(12)
            .onClick(() => {
              this.filterMode = 'fav';
            })

          Text('最近')
            .fontSize(12)
            .fontColor(this.filterMode === 'recent' ? XboxTheme.INFO : XboxTheme.TEXT_SECONDARY)
            .padding({ left: 11, right: 11, top: 5, bottom: 5 })
            .backgroundColor(this.filterMode === 'recent' ? XboxTheme.INFO_TINT : XboxTheme.SURFACE)
            .borderRadius(12)
            .onClick(() => {
              this.filterMode = 'recent';
            })

          ForEach(CLOUD_REGION_PRESETS, (preset: CloudRegionPreset) => {
            Text(preset.name)
              .fontSize(12)
              .fontWeight(this.forceRegionIP === preset.ip ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(this.forceRegionIP === preset.ip ? '#062413' : XboxTheme.TEXT_SECONDARY)
              .padding({ left: 11, right: 11, top: 5, bottom: 5 })
              .backgroundColor(this.forceRegionIP === preset.ip ? XboxTheme.EMERALD : XboxTheme.SURFACE)
              .borderRadius(12)
              .border({
                width: 1,
                color: this.forceRegionIP === preset.ip ? XboxTheme.EMERALD : XboxTheme.BORDER_SUBTLE
              })
              .onClick(() => {
                this.selectRegion(preset.ip);
              })
          }, (preset: CloudRegionPreset) => preset.id)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      if (this.warningMessage.length > 0 && this.games.length === 0) {
        Column({ space: 10 }) {
          Text(this.warningMessage)
            .fontSize(13)
            .lineHeight(20)
            .fontColor(XboxTheme.WARNING)
            .textAlign(TextAlign.Center)
          Button('切换日本节点重试')
            .fontSize(13)
            .fontColor('#FFFFFF')
            .backgroundColor(XboxTheme.EMERALD_DEEP)
            .borderRadius(12)
            .height(38)
            .onClick(() => {
              this.selectRegion('133.130.100.1');
            })
        }
        .width('100%')
        .padding(24)
        .backgroundColor(XboxTheme.SURFACE)
        .borderRadius(16)
        .border({ width: 1, color: XboxTheme.WARNING })
        .alignItems(HorizontalAlign.Center)
      } else if (this.isLoading && this.games.length === 0) {
        Column({ space: 12 }) {
          LoadingProgress()
            .width(36)
            .height(36)
            .color(XboxTheme.EMERALD)
          Text('正在加载云游戏...')
            .fontSize(13)
            .fontColor(XboxTheme.TEXT_SECONDARY)
        }
        .width('100%')
        .padding({ top: 48, bottom: 48 })
        .alignItems(HorizontalAlign.Center)
      } else {
        // Direct virtualized Grid + LazyForEach (scrolls seamlessly behind frosted bottom tab bar)
        Grid() {
          LazyForEach(this.dataSource, (game: CloudGame) => {
            GridItem() {
              this.GameCard(game)
            }
          }, (game: CloudGame, index: number) => `${game.productId}_${index}_${this.favoriteIds.indexOf(game.productId) >= 0 ? '1' : '0'}`)
        }
        .columnsTemplate(this.gridTemplate())
        .columnsGap(10)
        .rowsGap(10)
        .cachedCount(4)
        .padding({ bottom: this.bottomSafePadding + 12 })
        .scrollBar(BarState.Off)
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: this.topSafePadding + 8, bottom: 0 })
  }
}
