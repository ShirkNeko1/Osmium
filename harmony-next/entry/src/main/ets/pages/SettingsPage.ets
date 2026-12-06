import { common } from '@kit.AbilityKit';
import { promptAction, router } from '@kit.ArkUI';
import { C, TextStyles } from '../common/Theme';
import { AppIcon } from '../common/Icons';
import { IconButton, SectionHeader, SliderRow, ToggleRow, ValueRow } from '../components/Basics';
import { Store } from '../services/Store';
import { ThemeManager } from '../services/ThemeManager';

@Entry
@Component
struct SettingsPage {
  @StorageLink('isDark') isDark: boolean = false;
  @StorageLink('themeMode') themeMode: string = 'system';
  @StorageLink('fps') fps: number = 60;
  @StorageLink('resolution') resolution: string = '1080p';
  @StorageLink('codec') codec: string = '自动';
  @StorageLink('bitrate') bitrate: string = '自动';
  @StorageLink('bitrateMbps') bitrateMbps: number = 0;
  @StorageLink('controlMode') controlMode: string = '屏幕点控';
  @StorageLink('hdr') hdr: boolean = false;
  @StorageLink('yuv444') yuv444: boolean = false;
  @StorageLink('relayOnly') relayOnly: boolean = false;
  @StorageLink('conservativeNat') conservativeNat: boolean = false;
  @StorageLink('autoKeyboard') autoKeyboard: boolean = true;
  @StorageLink('pinchZoom') pinchZoom: boolean = true;
  @StorageLink('magnifier') magnifier: boolean = true;
  @StorageLink('clipboard') clipboard: boolean = true;
  @StorageLink('haptics') haptics: boolean = true;
  @StorageLink('audio') audio: boolean = true;

  private choose(options: string[], selected: number, apply: (value: string) => void): void {
    TextPickerDialog.show({
      range: options,
      selected: selected,
      onAccept: (result: TextPickerResult) => {
        if (typeof result.value === 'string') {
          apply(result.value);
        }
      }
    });
  }

  private indexOf(options: string[], value: string): number {
    for (let i = 0; i < options.length; i++) {
      if (options[i] === value) {
        return i;
      }
    }
    return 0;
  }

  private bitrateLabel(): string {
    if (this.bitrateMbps > 0.5) {
      return Math.round(this.bitrateMbps).toString() + ' Mbps';
    }
    return '自动';
  }

  private setTheme(mode: string): void {
    const context = getContext(this) as common.UIAbilityContext;
    ThemeManager.apply(mode, context);
  }

  private themeLabel(mode: string): string {
    if (mode === 'light') {
      return '浅色';
    }
    if (mode === 'dark') {
      return '深色';
    }
    return '跟随系统';
  }

  @Builder
  themeSegment() {
    Row({ space: 6 }) {
      ForEach(['system', 'light', 'dark'], (mode: string) => {
        Column({ space: 5 }) {
          AppIcon({
            name: mode === 'system' ? 'phone' : (mode === 'light' ? 'sun' : 'moon'),
            iconSize: 17,
            color: this.themeMode === mode ? Color.White : C.text2(this.isDark),
            strokeWidth: 1.9
          })
          Text(this.themeLabel(mode))
            .fontSize(11)
            .fontWeight(this.themeMode === mode ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.themeMode === mode ? Color.White : C.text2(this.isDark))
        }
        .layoutWeight(1)
        .height(64)
        .justifyContent(FlexAlign.Center)
        .borderRadius(15)
        .backgroundColor(this.themeMode === mode ? C.brand : (this.isDark ? '#1B2130' : '#F4F7FC'))
        .onClick(() => this.setTheme(mode))
      }, (mode: string) => mode)
    }
    .width('100%')
    .padding(5)
    .borderRadius(19)
    .backgroundColor(this.isDark ? '#141A26' : '#EEF2F9')
  }

  build() {
    Column() {
      Row() {
        IconButton({
          icon: 'arrowLeft',
          buttonSize: 40,
          fg: C.text(this.isDark),
          bg: C.fill(this.isDark),
          onTap: () => router.back()
        })
        Blank()
        Text('设置')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(C.text(this.isDark))
        Blank()
        Column()
          .width(40)
          .height(40)
      }
      .width('100%')
      .padding({ left: C.pagePadding, right: C.pagePadding, top: 34, bottom: 8 })

      Scroll() {
        Column() {
          Row() {
            SectionHeader({ title: '外观', isDark: this.isDark })
          }
          .width('100%')
          .margin({ top: 8 })

          this.themeSegment()

          Row() {
            SectionHeader({ title: '串流质量', isDark: this.isDark })
          }
          .width('100%')
          .margin({ top: 24 })

          Column() {
            ValueRow({
              icon: 'video',
              title: '分辨率',
              value: this.resolution,
              isDark: this.isDark,
              onTap: () => this.choose(['720p', '1080p', '2K', '4K'], this.indexOf(['720p', '1080p', '2K', '4K'], this.resolution), (value: string) => {
                this.resolution = value;
                Store.setString('resolution', value);
              })
            })
            ValueRow({
              icon: 'timer',
              title: '帧率',
              value: Math.round(this.fps).toString() + ' FPS',
              isDark: this.isDark,
              onTap: () => {
                const options = ['30', '60', '90', '120', '144'];
                this.choose(options, this.indexOf(options, Math.round(this.fps).toString()), (value: string) => {
                  const parsed = Number(value);
                  this.fps = Number.isNaN(parsed) ? 60 : parsed;
                  Store.setNumber('fps', this.fps);
                });
              }
            })
            ValueRow({
              icon: 'cpu',
              title: '编解码器',
              value: this.codec,
              isDark: this.isDark,
              onTap: () => this.choose(['自动', 'H.264', 'H.265', 'AV1'], this.indexOf(['自动', 'H.264', 'H.265', 'AV1'], this.codec), (value: string) => {
                this.codec = value;
                Store.setString('codec', value);
              })
            })
            ValueRow({
              icon: 'signal',
              title: '码率上限',
              value: this.bitrateLabel(),
              isDark: this.isDark,
              onTap: () => {
                const options = ['自动', '10 Mbps', '20 Mbps', '50 Mbps', '80 Mbps'];
                this.choose(options, this.indexOf(options, this.bitrate), (value: string) => {
                  this.bitrate = value;
                  this.bitrateMbps = value === '自动' ? 0 : Number(value.replace(' Mbps', ''));
                  Store.setString('bitrate', value);
                  Store.setNumber('bitrateMbps', this.bitrateMbps);
                });
              }
            })
            ToggleRow({
              icon: 'sun',
              title: 'HDR 输出',
              subtitle: '需要主机与显示器支持 HDR',
              accent: C.orange,
              isOn: this.hdr,
              isDark: this.isDark,
              onToggle: (value: boolean) => {
                this.hdr = value;
                Store.setBool('hdr', value);
              }
            })
            ToggleRow({
              icon: 'palette',
              title: 'YUV 4:4:4',
              subtitle: '更清晰的文字，占用更高带宽',
              accent: C.purple,
              isOn: this.yuv444,
              isDark: this.isDark,
              showDivider: false,
              onToggle: (value: boolean) => {
                this.yuv444 = value;
                Store.setBool('yuv444', value);
              }
            })
          }
          .width('100%')
          .borderRadius(20)
          .backgroundColor(C.card(this.isDark))
          .border({ width: 0.7, color: C.line(this.isDark) })
          .clip(true)

          Row() {
            SectionHeader({ title: '自定义帧率与画质', isDark: this.isDark })
          }
          .width('100%')
          .margin({ top: 24 })

          Column() {
            SliderRow({
              icon: 'timer',
              title: '帧率上限',
              valueText: Math.round(this.fps).toString() + ' FPS',
              value: this.fps,
              minValue: 24,
              maxValue: 165,
              step: 1,
              accent: C.brand,
              isDark: this.isDark,
              onValue: (next: number) => {
                const value = Math.round(next);
                this.fps = value;
                Store.setNumber('fps', value);
              }
            })
            SliderRow({
              icon: 'signal',
              title: '码率上限',
              valueText: this.bitrateMbps < 0.5 ? '自动' : Math.round(this.bitrateMbps).toString() + ' Mbps',
              value: this.bitrateMbps,
              minValue: 0,
              maxValue: 100,
              step: 1,
              accent: C.green,
              isDark: this.isDark,
              onValue: (next: number) => {
                const value = Math.round(next);
                this.bitrateMbps = value;
                Store.setNumber('bitrateMbps', value);
                Store.setString('bitrate', value === 0 ? '自动' : value.toString() + ' Mbps');
              }
            })
            Row({ space: 6 }) {
              AppIcon({ name: 'info', iconSize: 12, color: C.text3(this.isDark), strokeWidth: 1.9 })
              Text('码率设为 0 时由主机按分辨率与帧率自动协商；数值越高画面越清晰，也越占带宽。')
                .fontSize(TextStyles.tiny)
                .fontColor(C.text3(this.isDark))
                .layoutWeight(1)
                .lineHeight(17)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 2, bottom: 14 })
          }
          .width('100%')
          .borderRadius(20)
          .backgroundColor(C.card(this.isDark))
          .border({ width: 0.7, color: C.line(this.isDark) })
          .clip(true)

          Row() {
            SectionHeader({ title: '网络', isDark: this.isDark })
          }
          .width('100%')
          .margin({ top: 24 })

          Column() {
            ToggleRow({
              icon: 'route',
              title: '仅使用中继',
              subtitle: '强制通过服务器转发，适合受限网络',
              accent: C.brand,
              isOn: this.relayOnly,
              isDark: this.isDark,
              onToggle: (value: boolean) => {
                this.relayOnly = value;
                Store.setBool('relayOnly', value);
              }
            })
            ToggleRow({
              icon: 'shield',
              title: '保守 NAT 模式',
              subtitle: '提高复杂网络下的连接成功率',
              accent: C.green,
              isOn: this.conservativeNat,
              isDark: this.isDark,
              onToggle: (value: boolean) => {
                this.conservativeNat = value;
                Store.setBool('conservativeNat', value);
              }
            })
            ValueRow({
              icon: 'cloud',
              title: '信令服务器',
              value: 'api.osmiumremote.org',
              isDark: this.isDark,
              showDivider: false,
              onTap: () => promptAction.showToast({ message: '服务器地址由 Osmium 官方提供' })
            })
          }
          .width('100%')
          .borderRadius(20)
          .backgroundColor(C.card(this.isDark))
          .border({ width: 0.7, color: C.line(this.isDark) })
          .clip(true)

          Row() {
            SectionHeader({ title: '控制与输入', isDark: this.isDark })
          }
          .width('100%')
          .margin({ top: 24 })

          Column() {
            ValueRow({
              icon: 'mouse',
              title: '控制模式',
              value: this.controlMode,
              isDark: this.isDark,
              onTap: () => this.choose(['屏幕点控', '触控板', '虚拟手柄'], this.indexOf(['屏幕点控', '触控板', '虚拟手柄'], this.controlMode), (value: string) => {
                this.controlMode = value;
                Store.setString('controlMode', value);
              })
            })
            ToggleRow({
              icon: 'keyboard',
              title: '自动弹出键盘',
              subtitle: '聚焦输入框时自动显示虚拟键盘',
              accent: C.brand,
              isOn: this.autoKeyboard,
              isDark: this.isDark,
              onToggle: (value: boolean) => {
                this.autoKeyboard = value;
                Store.setBool('autoKeyboard', value);
              }
            })
            ToggleRow({
              icon: 'expand',
              title: '双指缩放',
              subtitle: '在串流画面中捏合缩放',
              accent: C.cyan,
              isOn: this.pinchZoom,
              isDark: this.isDark,
              onToggle: (value: boolean) => {
                this.pinchZoom = value;
                Store.setBool('pinchZoom', value);
              }
            })
            ToggleRow({
              icon: 'search',
              title: '放大镜',
              subtitle: '长按画面局部放大查看',
              accent: C.purple,
              isOn: this.magnifier,
              isDark: this.isDark,
              onToggle: (value: boolean) => {
                this.magnifier = value;
                Store.setBool('magnifier', value);
              }
            })
            ToggleRow({
              icon: 'copy',
              title: '剪贴板同步',
              subtitle: '设备之间双向同步文本',
              accent: C.orange,
              isOn: this.clipboard,
              isDark: this.isDark,
              onToggle: (value: boolean) => {
                this.clipboard = value;
                Store.setBool('clipboard', value);
              }
            })
            ToggleRow({
              icon: 'hand',
              title: '触觉反馈',
              subtitle: '操作时提供轻微振动',
              accent: C.green,
              isOn: this.haptics,
              isDark: this.isDark,
              showDivider: false,
              onToggle: (value: boolean) => {
                this.haptics = value;
                Store.setBool('haptics', value);
              }
            })
          }
          .width('100%')
          .borderRadius(20)
          .backgroundColor(C.card(this.isDark))
          .border({ width: 0.7, color: C.line(this.isDark) })
          .clip(true)

          Row() {
            SectionHeader({ title: '音频', isDark: this.isDark })
          }
          .width('100%')
          .margin({ top: 24 })

          Column() {
            ToggleRow({
              icon: 'volume',
              title: '音频转发',
              subtitle: '将远端系统声音播放到本机',
              accent: C.green,
              isOn: this.audio,
              isDark: this.isDark,
              showDivider: false,
              onToggle: (value: boolean) => {
                this.audio = value;
                Store.setBool('audio', value);
              }
            })
          }
          .width('100%')
          .borderRadius(20)
          .backgroundColor(C.card(this.isDark))
          .border({ width: 0.7, color: C.line(this.isDark) })
          .clip(true)

          Row() {
            SectionHeader({ title: '数据', isDark: this.isDark })
          }
          .width('100%')
          .margin({ top: 24 })

          Column() {
            ValueRow({
              icon: 'trash',
              title: '清除连接历史',
              isDark: this.isDark,
              danger: true,
              onTap: () => {
                Store.clearHistory();
                promptAction.showToast({ message: '连接历史已清除' });
              }
            })
            ValueRow({
              icon: 'refresh',
              title: '恢复默认设置',
              isDark: this.isDark,
              danger: true,
              showDivider: false,
              onTap: () => {
                AlertDialog.show({
                  title: '恢复默认设置',
                  message: '将重置所有串流、控制与外观偏好，账号与设备不会受影响。',
                  autoCancel: true,
                  primaryButton: {
                    value: '取消',
                    action: () => {
                    }
                  },
                  secondaryButton: {
                    value: '恢复',
                    fontColor: C.red,
                    action: () => {
                      Store.resetSettings();
                      const context = getContext(this) as common.UIAbilityContext;
                      ThemeManager.apply('system', context);
                      promptAction.showToast({ message: '已恢复默认设置' });
                    }
                  }
                });
              }
            })
          }
          .width('100%')
          .borderRadius(20)
          .backgroundColor(C.card(this.isDark))
          .border({ width: 0.7, color: C.line(this.isDark) })
          .clip(true)

          Column({ space: 4 }) {
            Text('Osmium HarmonyOS Client · v1.3.0')
              .fontSize(10.5)
              .fontColor(C.text3(this.isDark))
            Text('设置会即时保存到本机')
              .fontSize(10)
              .fontColor(C.text3(this.isDark))
          }
          .width('100%')
          .margin({ top: 24, bottom: 40 })
        }
        .width('100%')
        .padding({ left: C.pagePadding, right: C.pagePadding, top: 8 })
      }
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .align(Alignment.Top)
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(C.bg(this.isDark))
  }
}
