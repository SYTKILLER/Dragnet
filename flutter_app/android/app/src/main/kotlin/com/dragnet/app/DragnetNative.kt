package com.dragnet.app

/**
 * 罗网 Android 内核入口。符号由 cmd/dragnetvpn（Go, cgo //export）提供，
 * 库名 libdragnet.so；ABI 契约见 cmd/dragnetvpn/main.go 头注释。
 *
 * ⚠️ 类名与包名固定 com.dragnet.app.DragnetNative——JNI 符号
 * Java_com_dragnet_app_DragnetNative_* 按此约定生成，不可改。
 *
 * nativeStartVpn 返回 0 成功，负数为错误码（-10 已运行 -11 参数错 -12 fd 无效
 * -13 规则加载失败 -14~17 内核初始化失败 -99 内部 panic）。
 */
object DragnetNative {
    init {
        System.loadLibrary("dragnet")
    }

    /** 注册 VpnService 实例（出站 protect 防回环依赖），在 startVpn 之前调用。 */
    external fun nativeSetService(service: Any): Int

    /** fd 来自 VpnService.Builder.establish().detachFd()。 */
    external fun nativeStartVpn(fd: Int, dnsUp: String, mtu: Int): Int

    external fun nativeStopVpn(): Int

    /**
     * 从目录加载外部订阅规则（filesDir/rules 目录下的 txt 文件），0 成功；
     * 失败保留原引擎。须在 nativeStartVpn 之前调用；不调用则空载 fail-open。
     */
    external fun nativeLoadRules(dir: String): Int

    /** 运行统计 JSON；未运行返回 null。 */
    external fun nativeStats(): String?

    /** 已加载规则规模 JSON {lists,rule_lines,rule_bytes}；引擎空载返回 null。 */
    external fun nativeRuleInfo(): String?

    /** 域名匹配自检 JSON {action,rule,list}；引擎空载/域名为空返回 null。 */
    external fun nativeMatch(domain: String): String?

    /**
     * 内核事件环形日志（方向1）增量拉取：返回 id>cursor 的最旧 500 条（升序）
     * 与当前最大 id，JSON {"cursor":N,"events":[{"id","ts","kind","action",
     * "domain","rule","list","dest","process"}]}；空输出 events 为 []。
     */
    external fun nativeLogs(cursor: Long): String?

    /** 最近一次 startVpn 失败原因（"rc=-17 <底层错误文本>"）；从未失败返回 null。 */
    external fun nativeLastError(): String?

    /**
     * 设置临时暂停时长（秒）：<=0 立即恢复拦截并返回 0；>0 返回暂停截止的
     * Unix 秒时间戳；内核未运行返回 -1（不断 TUN，不中断现有连接）。
     */
    external fun nativeSetPause(durationSec: Long): Long

    /**
     * 出站 DNS 上游延迟探测（支持 UDP ip:port / https:// DoH / tls:// DoT）：
     * 返回耗时毫秒（>=1）；配置非法返回 -1；超时/不可达返回 -2。
     */
    external fun nativeProbeDns(dnsUp: String): Long
}
