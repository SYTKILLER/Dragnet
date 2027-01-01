// 罗网 P0-H 最小链路：三方 VPN 扩展（HarmonyOS VpnExtensionAbility）。
// 职责与 Android 薄壳（DragnetVpnService）完全对齐：
//   create 拿 tun fd → 注册 protect 回调 → 起停内核；拦截逻辑全部在
//   libdragnet.so（Go 内核，与 Windows/Android 共用 internal/tunstack）。
//
// 出站防回环：内核拨号前回调 (id, fd) → 本类调 VpnConnection.protect(fd)
// → 完成后 setProtected(id) 回握内核（超时 5s，见 cmd/dragnetohos/main.go）。
//
// 跨进程统计桥：内核上线后每 2s 调 stats() 把 {state, ts, stats} 写入
// filesDir/state/stats.json；UI 进程轮询读该文件（UI 进程 stats() 恒空）。
// 进程被系统杀死未走 onDestroy 时，UI 侧按 ts 过期判"未运行"。

import { VpnExtensionAbility, vpnExtension } from '@kit.NetworkKit';
import { Want, wantAgent, WantAgent } from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { connection } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { startVpn, stopVpn, setProtected, loadRules, stats, lastError } from 'libdragnet.so';
import { readDnsUp, RunStats, VpnStateFile } from '../common/DragnetService';

const DOMAIN = 0xD22E0;
const TAG = 'Dragnet';

// 与内核 cmd/dragnetohos/main.go 保持一致。
const TUN_ADDR = '10.111.222.1';
const TUN_DNS = '10.111.222.3';
const DNS_UP_DEFAULT = '223.5.5.5:53'; // 出站上游 DNS 缺省（protect 绕过 TUN；可在设置页改）
const MTU = 1500;
const STATS_DUMP_INTERVAL_MS = 2000;
const NOTIFY_ID = 20261;
const NOTIFY_MIN_INTERVAL_MS = 4000;

export default class VpnExtAbility extends VpnExtensionAbility {
  private conn: vpnExtension.VpnConnection | null = null;
  private setupStarted = false;
  private statsTimer: number = -1;
  private notifWantAgent: WantAgent | null = null;
  private lastNotifKey: string = '';
  private lastNotifPushMs: number = 0;

  onCreate(want: Want): void {
    this.setup();
  }

  // PoC 直启路径：模拟器镜像缺 com.huawei.hmos.vpndialog（首次信任授权对话框
  // 系统应用），startVpnExtensionAbility 的授权流程走不通；调试/验证可经
  //   hdc shell aa start -a VpnExtAbility -b com.march.dragnet
  // 直启（框架按 ServiceExtension 生命周期派发 onRequest）。setup 幂等。
  onRequest(want: Want, startId: number): void {
    this.setup();
  }

  private setup(): void {
    if (this.setupStarted) {
      return;
    }
    this.setupStarted = true;
    const filesDir = this.context.filesDir;
    // M4-R1 规则可见性：规则仅从 filesDir/rules 外部加载，无内嵌种子；
    // 未加载时空载 fail-open（内核侧 WARN）。
    const rulesRc: number = loadRules(filesDir + '/rules');
    console.info(`[VPN] loadRules(${filesDir}/rules) = ${rulesRc}`);

    // 出站 DNS 上游：设置页可改（filesDir/config/dns-up.txt），缺省回退。
    const dnsUp: string = readDnsUp(filesDir);

    this.conn = vpnExtension.createVpnConnection(this.context);
    const addr: connection.LinkAddress = {
      address: { address: TUN_ADDR, family: 1 },
      prefixLength: 24
    };
    const defaultRoute: connection.RouteInfo = {
      interface: '',
      destination: {
        address: { address: '0.0.0.0', family: 1 },
        prefixLength: 0
      },
      gateway: { address: '0.0.0.0', family: 1 },
      hasGateway: false,
      isDefaultRoute: true
    };
    const config: vpnExtension.VpnConfig = {
      addresses: [addr],
      routes: [defaultRoute],
      dnsAddresses: [TUN_DNS],
      mtu: MTU
    };

    this.conn.create(config).then((tunFd: number) => {
      console.info(`[VPN] VpnConnection.create -> tunFd=${tunFd}`);
      startVpn(tunFd, dnsUp, MTU, (id: number, fd: number): void => {
        this.conn?.protect(fd).then((): void => {
          console.info(`[VPN] protect fd=${fd} ok`);
          setProtected(id);
        }).catch((err: BusinessError): void => {
          // 失败也回握：让内核放弃该次拨号（防回环），而非干等 5s 超时。
          console.info(`[VPN] protect fd=${fd} failed: ${err.message}`);
          setProtected(id);
        });
      }).then((rc: number) => {
        console.info(`[VPN] startVpn = ${rc}`);
        if (rc === 0) {
          this.startStatsWriter();
          this.initAndPublishNotification();
        } else {
          // 内核启动失败：取底层错误文本（lastError，见 main.go）写 console
          // 与 error 终态（UI 显示明确原因而非笼统"未运行"）
          const why: string = lastError();
          console.info(`[VPN] startVpn failed why: ${why}`);
          this.writeStateFile('error', null, rc, why);
        }
      }).catch((err: BusinessError) => {
        console.info(`[VPN] startVpn rejected: ${err.message}`);
        this.writeStateFile('error', null, -98, err.message);
      });
    }).catch((err: BusinessError) => {
      console.info(`[VPN] VpnConnection.create failed: ${err.message}`);
    });
  }

  // startStatsWriter 周期把运行统计落盘到 filesDir/state/stats.json，
  // 供 UI 进程轮询（跨进程统计桥，见 common/DragnetService.ets）。
  private startStatsWriter(): void {
    const stateDir = this.context.filesDir + '/state';
    try {
      if (!fs.accessSync(stateDir)) {
        fs.mkdirSync(stateDir, true);
      }
    } catch (e) {
      console.info('[VPN] state dir create failed');
      return;
    }
    this.statsTimer = setInterval((): void => {
      try {
        const raw: string = stats();
        const st: RunStats | null = raw === '' ? null : JSON.parse(raw) as RunStats;
        this.writeStateFile('running', st, 0);
        this.refreshStatusNotification(st, false);
      } catch (e) {
        console.info('[VPN] stats dump failed');
      }
    }, STATS_DUMP_INTERVAL_MS);
    // 立即写一次，UI 无需等第一个周期
    this.writeStateFile('running', null, 0);
  }

  /** 构建点击回到主界面的 WantAgent，并立即发出首条常驻状态通知。 */
  private initAndPublishNotification(): void {
    const info: wantAgent.WantAgentInfo = {
      wants: [
        {
          bundleName: 'com.march.dragnet',
          abilityName: 'EntryAbility'
        }
      ],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: NOTIFY_ID,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    wantAgent.getWantAgent(info).then((agent: WantAgent): void => {
      this.notifWantAgent = agent;
      this.refreshStatusNotification(null, true);
    }).catch((err: BusinessError): void => {
      hilog.warn(DOMAIN, TAG, '[VPN] getWantAgent failed: %{public}s', err.message ?? '');
      this.refreshStatusNotification(null, true);
    });
  }

  /**
   * 刷新通知栏常驻防护卡片：展示累计拦截广告流量次数与明细；
   * 通过内容去重 + 4s 最小刷新间隔规避系统 1600009 频控，并置 isAlertOnce/tapDismissed=false。
   */
  private refreshStatusNotification(st: RunStats | null, force: boolean): void {
    const dnsBlocked: number = st !== null ? st.dns_blocked : 0;
    const dnsForwarded: number = st !== null ? st.dns_forwarded : 0;
    const tcpBlocked: number = st !== null ? st.tcp_blocked : 0;
    const udpBlocked: number = st !== null ? st.udp_blocked : 0;
    const connBlocked: number = tcpBlocked + udpBlocked;
    const totalBlocked: number = dnsBlocked + connBlocked;

    const key = `${dnsBlocked}|${dnsForwarded}|${connBlocked}`;
    const nowMs = Date.now();
    if (!force) {
      if (key === this.lastNotifKey) {
        return;
      }
      if (nowMs - this.lastNotifPushMs < NOTIFY_MIN_INTERVAL_MS) {
        return;
      }
    }
    this.lastNotifKey = key;
    this.lastNotifPushMs = nowMs;

    const dnsTotal = dnsBlocked + dnsForwarded;
    const rate = dnsTotal > 0 ? ((dnsBlocked * 100) / dnsTotal).toFixed(1) : '0.0';
    const title = totalBlocked > 0
      ? `罗网 · 已拦截 ${totalBlocked} 次广告流量`
      : '罗网 · 防护运行中';
    const text = totalBlocked > 0
      ? `DNS 拦截 ${dnsBlocked} · 连接拦截 ${connBlocked}（阻断率 ${rate}%）`
      : '已拦截 0 次 · 域名与连接级广告过滤已就绪';

    const req: notificationManager.NotificationRequest = {
      id: NOTIFY_ID,
      notificationSlotType: notificationManager.SlotType.CONTENT_INFORMATION,
      isOngoing: true,
      isUnremovable: true,
      tapDismissed: false,
      isAlertOnce: true,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: title,
          text: text,
          additionalText: '点击管理防护'
        }
      }
    };
    if (this.notifWantAgent !== null) {
      req.wantAgent = this.notifWantAgent;
    }
    notificationManager.publish(req).catch((err: BusinessError): void => {
      hilog.warn(DOMAIN, TAG, '[VPN] publish notification failed: code=%{public}d %{public}s',
        err.code ?? 0, err.message ?? '');
    });
  }

  private cancelStatusNotification(): void {
    this.lastNotifKey = '';
    this.lastNotifPushMs = 0;
    notificationManager.cancel(NOTIFY_ID).catch((err: BusinessError): void => {
      hilog.warn(DOMAIN, TAG, '[VPN] cancel notification failed: %{public}s', err.message ?? '');
    });
  }

  // writeStateFile 统一状态落盘（running 周期/立即写、stopped/error 终态）。
  private writeStateFile(state: string, st: RunStats | null, errRc: number,
    errMsg: string = '', stateDir: string = this.context.filesDir + '/state'): void {
    try {
      if (!fs.accessSync(stateDir)) {
        fs.mkdirSync(stateDir, true);
      }
      const sf: VpnStateFile = { state: state, ts: Math.floor(Date.now() / 1000), stats: st };
      if (state === 'error') {
        sf.errRc = errRc;
        sf.errMsg = errMsg;
      }
      const file = fs.openSync(stateDir + '/stats.json',
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, JSON.stringify(sf));
      fs.closeSync(file);
    } catch (e) {
      console.info(`[VPN] state dump (${state}) failed`);
    }
  }

  // stopStatsWriter 停表并落"已停止"终态（UI 立即显示未运行）。
  private stopStatsWriter(): void {
    if (this.statsTimer >= 0) {
      clearInterval(this.statsTimer);
      this.statsTimer = -1;
    }
    this.writeStateFile('stopped', null, 0);
  }

  onDestroy(): void {
    console.info('[VPN] VpnExtAbility onDestroy');
    this.stopStatsWriter();
    this.cancelStatusNotification();
    const rc: number = stopVpn();
    console.info(`[VPN] stopVpn = ${rc}`);
    this.conn?.destroy().then((): void => {
      console.info('[VPN] VpnConnection.destroy ok');
    }).catch((err: BusinessError): void => {
      console.info(`[VPN] VpnConnection.destroy failed: ${err.message}`);
    });
    this.conn = null;
  }
}
