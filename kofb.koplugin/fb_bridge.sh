#!/bin/sh
# fb_bridge.sh — KOReader 快捷方式插件与「网页文件管理器 2」KUAL 包之间的桥接
# 用法: sh fb_bridge.sh start | stop | status | ip | dir | bytes | probe | quiet
#   bytes/probe：传输判定源 = iptables 80 端口双向累计字节（INPUT dpt:80 + OUTPUT spt:80）
#
# 【为什么不直接调用 KUAL 包的 start.sh / stop.sh】
# KOReader 在前台时，那两个脚本有三个天然冲突：
#   1. 结尾都发 com.lab126.hal powerButtonPressed「返回桌面」，会把 KOReader 切走 / 锁屏；
#   2. 全程用 eips 直接写 framebuffer 显示 IP 和提示，而 KOReader 正占着 framebuffer，
#      直写会花屏或被重绘覆盖；idle.sh 守护更会持续写屏；
#   3. start.sh 会开无线、stop.sh 会按 WIFI_STATE 还原飞行模式，KOReader 前台时
#      网络归 KOReader 的 NetworkMgr 管，两边会互相打架，甚至关掉正在用的 WiFi。
# 此外 stop.sh 里有 sleep 5，同步调用会阻塞 UI 五秒。
#
# 【本脚本的取舍】
#   三不：不回桌面、不写 eips、不碰无线开关；也不拉起 idle.sh（自动退出守护会写屏）。
#   IP 改由 KOReader 自己的 InfoMessage 弹出，天然避开帧缓冲冲突。
#   只依赖 KUAL 包目录里的 filebrowser 二进制与 filebrowser.db，
#   不 source / 不调用它的任何 .sh —— 因此 KUAL 包后续升级不会破坏本插件（双向解耦）。
#   自动退出、无网 2 分钟退出、飞行模式还原等完整功能仍由 KUAL 入口负责；
#   KOReader 入口定位为「快捷方式」：手动启动、手动关闭、随时查看 IP。

EXT_ID='<id>filebrowser</id>'
PIDFILE=/tmp/fb_koreader.pid
LOGFILE=/tmp/fb_koreader.log

# 定位 KUAL 扩展目录：显式指定 → 缓存复用 → 按 config.xml 的 id 精确识别（兼容目录改名）→ 默认路径
# 注意：定位只判断「目录」，不要求核心二进制已存在 —— 首次使用时核心尚未下载，
# 目录是合法的，应由 start 分支单独报 "no core"，而不是误报 "extension not found"。
#
# v1.1.9 健壮性修复（根治「偶尔找不到扩展目录」）：
#   旧版每次调用 fb_bridge.sh 都在顶层 `DIR=$(find_ext)` 重新遍历扩展目录，并对每个
#   config.xml fork 一个 grep。PW4 低内存 + Storefront 后台联网 + 每 3~10s 的后台探针
#   并发时，grep 子进程 / glob 会偶发瞬时失败，find_ext 偶发返回空 → 误报「未找到」。
#   目录本身稳定存在，「偶尔」正是瞬时 fork/IO 失败的特征。修复四点：
#     ① 用 shell 内置 read+case 匹配 id，零 grep fork；
#     ② 找到后原子写缓存，后续命中且目录仍有效即复用，规避瞬时扫描失败；
#     ③ 直接置全局 DIR，不再用命令替换（省一个子 shell）；
#     ④ 失败时写诊断日志 /tmp/fb_ext_diag.log，记录现场便于提取定位真因。
EXT_CACHE=/tmp/fb_ext_dir
EXT_DIAG=/tmp/fb_ext_diag.log

# ── v1.2.2 固定目录锁定 ─────────────────────────────────────────────
# 根因（见 crash.log）：长时间 suspend 后 /tmp 被清、fb_ext_dir 缓存丢失，
# 叠加 resume 瞬间 /mnt/us 挂载/IO 抖动，顶层 find_ext 全量扫描偶发失败 →
# status/dir 返回空 → 误报「找不到 KUAL 扩展目录」，而目录与文件其实都在。
# 既然按指引安装的目录固定不变，改为「一次定位、持久锁定、稳态零扫描」：
#   EXT_LOCK 写在 /mnt/us（持久存储，不受 suspend / 清 /tmp 影响），一旦找到
#   某个有效目录就锁定；之后每次直接读锁定值，不再遍历、不再依赖 /tmp 缓存。
#   仅当锁定目录失效（用户卸载/挪走）才回退扫描并重新锁定。
EXT_LOCK="${FB_EXT_LOCK:-/mnt/us/.kofb_ext_lock}"
# FB_HOME：手动覆盖（测试/特殊安装）。留空即可，正常无需设置。
# 若你的扩展装在非标准目录，可在此写死绝对路径，例如：
#   FB_HOME=/mnt/us/extensions/网页文件管理器2
# 一旦锁定成功即无需再设。

# 零 fork：内置逐行读 config.xml 并匹配扩展 id（不调用 grep，避免低内存 fork 失败漏判）
config_has_id() {
    while IFS= read -r _fbline; do
        case "$_fbline" in
            *"$EXT_ID"*) return 0 ;;
        esac
    done < "$1"
    return 1
}

# 目录仍有效？目录在，且有 config.xml 或 可执行核心 即可
ext_dir_valid() {
    case "$1" in
        /*) [ -d "$1" ] && { [ -f "$1/config.xml" ] || [ -x "$1/filebrowser" ]; } ;;
        *)  return 1 ;;
    esac
}

# 原子写锁定/缓存（.tmp + mv），读侧绝不读到半行。
# 整体静默：目录不可写时也不向 stdout/stderr 输出一个字节，绝不污染子命令返回值。
ext_save() {
    { printf '%s\n' "$1" > "$2.tmp" 2>/dev/null && \
      mv -f "$2.tmp" "$2" 2>/dev/null; } >/dev/null 2>&1
}
ext_lock_save() { ext_save "$1" "$EXT_LOCK"; }
ext_cache_save() { ext_save "$1" "$EXT_CACHE"; }

DIR=""
find_ext() {
    # 1) 显式指定优先（手动覆盖 / 测试）
    if [ -n "$FB_HOME" ] && ext_dir_valid "$FB_HOME"; then
        DIR="$FB_HOME"; ext_lock_save "$DIR"; return 0
    fi
    # 2) 持久锁定目录（v1.2.2）：一次定位后长期命中，稳态零扫描、零 fork、零 /tmp 依赖
    if [ -f "$EXT_LOCK" ]; then
        locked=""
        IFS= read -r locked < "$EXT_LOCK" 2>/dev/null || locked=""
        if ext_dir_valid "$locked"; then
            DIR="$locked"; return 0
        fi
    fi
    # 3) 旧 /tmp 缓存（兼容从旧版升级上来的现场）：有效则沿用并升级为持久锁定
    if [ -f "$EXT_CACHE" ]; then
        cached=""
        IFS= read -r cached < "$EXT_CACHE" 2>/dev/null || cached=""
        if ext_dir_valid "$cached"; then
            DIR="$cached"; ext_lock_save "$DIR"; return 0
        fi
    fi
    # 4) 全量扫描：内置 case 匹配 config.xml（零 grep fork），兼容目录改名
    for d in /mnt/us/extensions/* /mnt/base-us/extensions/*; do
        [ -f "$d/config.xml" ] || continue
        if config_has_id "$d/config.xml"; then
            DIR="$d"; ext_lock_save "$d"; ext_cache_save "$d"; return 0
        fi
    done
    # 5) 固定路径兜底
    for d in /mnt/us/extensions/filebrowser /mnt/base-us/extensions/filebrowser; do
        [ -d "$d" ] && { DIR="$d"; ext_lock_save "$d"; ext_cache_save "$d"; return 0; }
    done
    return 1
}
find_ext

# 目录缺失时给可判定的输出，避免 Lua 侧拿到空串误判
if [ -z "$DIR" ]; then
    # 诊断日志（仅失败时 append）：记录失败现场，便于提取定位「偶尔找不到」的真因。
    # 只保留最近若干条，避免长期累积；写失败也不影响主逻辑。
    {
        echo "$(date '+%m-%d %H:%M:%S') find_ext FAILED"
        echo "  FB_HOME=${FB_HOME:-<empty>} lock=$(cat "$EXT_LOCK" 2>/dev/null) cache=$(cat "$EXT_CACHE" 2>/dev/null)"
        echo "  /mnt/us/extensions: $(ls /mnt/us/extensions 2>&1 | tr '\n' ' ')"
        echo "  /mnt/base-us/extensions: $(ls /mnt/base-us/extensions 2>&1 | tr '\n' ' ')"
    } >> "$EXT_DIAG" 2>/dev/null
    tail -n 200 "$EXT_DIAG" > "$EXT_DIAG.tmp" 2>/dev/null && \
        mv -f "$EXT_DIAG.tmp" "$EXT_DIAG" 2>/dev/null
    case "$1" in
        ip)     echo "FB_ERR"; exit 1 ;;
        status) echo "off";    exit 1 ;;
        dir)    echo "";       exit 1 ;;
        probe)  echo "off FB_ERR 0"; exit 1 ;;
        *)      echo "FB_ERR: extension not found"; exit 1 ;;
    esac
fi

cd "$DIR" || { echo "FB_ERR: cannot cd $DIR"; exit 1; }

# 端口 80 = 0x0050，状态 0A = LISTEN；-a 0.0.0.0 时 Go 可能落在 tcp6 表
listening() {
    for tbl in /proc/net/tcp /proc/net/tcp6; do
        awk 'NR>1 && $2 ~ /:0050$/ && $4=="0A"{f=1} END{exit !f}' "$tbl" 2>/dev/null && return 0
    done
    return 1
}

get_ip() {
    addr=""
    # v1.1.7 加固：兼容 ifconfig 新旧两种输出格式（老 "inet addr:X" / 新 "inet X"），
    # 并扫描所有网卡（不再写死 4 个接口名，兼容 wlan0 之外的 USB/热点/其它固件命名）。
    # 取第一个非 127.* 的 IPv4；全都没有才 FB_ERR。
    for ifc in wlan0 eth0 mlan0 tiwlan0 usb0 usbnet0 p2p0 wlan1; do
        addr=$(ifconfig "$ifc" 2>/dev/null | sed -n -e 's/.*inet addr:\([0-9.]*\).*/\1/p' -e 's/.*[^6]inet \([0-9][0-9.]*\).*/\1/p' | head -1)
        case "$addr" in
            ''|127.*) addr="" ;;
            *) break ;;
        esac
    done
    # 兜底：上述常见接口都没有时，扫描 ifconfig 全表（覆盖任意命名）
    if [ -z "$addr" ]; then
        addr=$(ifconfig 2>/dev/null | sed -n -e 's/.*inet addr:\([0-9.]*\).*/\1/p' -e 's/.*[^6]inet \([0-9][0-9.]*\).*/\1/p' \
               | grep -v '^127\.' | head -1)
    fi
    if [ -z "$addr" ]; then echo "FB_ERR"; else echo "$addr"; fi
}

# 「有无数据传输」判定源：iptables 中本服务 80 端口规则的累计字节（内核网络层）。
# 演进与根因（务必保留此注释，避免再次走弯路）：
#   v1.1.0 及以前：读 /proc/net/dev 整机网卡字节 —— 被 Storefront 后台抓目录等无关流量污染，
#     即使没人访问 filebrowser 也误判「有传输」→ 无传输 5 分钟自动关闭永不触发、活动常亮顶住挂起。
#   v1.1.1：改读进程 /proc/<pid>/io 的 rchar+wchar —— 避开了无关流量，但 filebrowser 是 Go HTTP
#     服务，下载/上传走 sendfile(2) 零拷贝，数据不经用户态 read/write，不计入 rchar/wchar，
#     于是「正在传输大文件」反而被误判「无传输」→ 5 分钟后误关（本次修复的现象）。
#   v1.1.3（本次）：改读 iptables 80 端口规则的累计字节 —— 内核层统计，sendfile 的零拷贝数据
#     同样经过 netfilter，会如实计数；且只统计匹配 dpt:80 / spt:80 的包（即访问本服务的流量），
#     Storefront 等访问外网的流量不会计入。彻底兼顾「剔除误判」与「不漏判真实传输」。
# 双向统计（关键）：入站 INPUT 的 dpt:80（浏览器请求 + 上传），出站 OUTPUT 的 spt:80（下载响应）。
#   只看入站会漏掉「从 Kindle 下载文件」场景（纯出站）→ 必须两头都算。
# 规则由 start 分支幂等插入；一条 iptables -L 同时取两张链，仅 1 次 fork。
# 规则缺失（如老固件无 iptables）时退回进程 IO，再退回 0（Lua 侧据「字节是否变化」判定传输）。
get_bytes() {
    b=$(iptables -L -n -v -x 2>/dev/null | awk '
        /^Chain INPUT/  { cin=1; cout=0; next }
        /^Chain OUTPUT/ { cin=0; cout=1; next }
        /^Chain/        { cin=0; cout=0; next }
        cin  && /dpt:80/ { ib+=$2 }
        cout && /spt:80/ { ob+=$2 }
        END { t=ib+ob; if (t>0) print t }
    ')
    case "$b" in
        ''|*[!0-9]*) : ;;
        *) echo "$b"; return ;;
    esac
    # 兜底：iptables 不可用/无规则时退回进程 IO（仍能覆盖上传，sendfile 下载可能漏判）
    p=""
    [ -f "$PIDFILE" ] && p=$(cat "$PIDFILE" 2>/dev/null)
    case "$p" in ''|*[!0-9]*) p="" ;; esac
    if [ -z "$p" ] || [ ! -r "/proc/$p/io" ]; then
        p=$(ps aux 2>/dev/null | grep '[f]ilebrowser --noauth' | awk '{print $2}' | head -1)
    fi
    tot=0
    case "$p" in
        ''|*[!0-9]*) : ;;
        *)
            r=$(awk '/^rchar:/{print $2}' "/proc/$p/io" 2>/dev/null)
            w=$(awk '/^wchar:/{print $2}' "/proc/$p/io" 2>/dev/null)
            [ -n "$r" ] && tot=$(( tot + r ))
            [ -n "$w" ] && tot=$(( tot + w ))
            ;;
    esac
    echo "$tot"
}

# 只杀本服务进程：优先 pid 文件，再按命令行精确兜底。
# 不能用裸 grep filebrowser —— 会误伤路径里恰好含该字样的其它进程。
kill_service() {
    if [ -f "$PIDFILE" ]; then
        p=$(cat "$PIDFILE" 2>/dev/null)
        case "$p" in ''|*[!0-9]*) : ;; *) kill "$p" 2>/dev/null ;; esac
        rm -f "$PIDFILE"
    fi
    for p in $(ps aux 2>/dev/null | grep '[f]ilebrowser --noauth' | awk '{print $2}'); do
        kill "$p" 2>/dev/null
    done
}

# 停掉 KUAL 入口遗留的写屏守护（idle.sh 持续 eips 写屏，KOReader 前台会花屏）
quiet_guard() {
    for p in $(ps aux 2>/dev/null | grep -E '[i]dle.sh|[a]utoclose.sh' | awk '{print $2}'); do
        kill "$p" 2>/dev/null
    done
}

case "$1" in

start)
    # 幂等：80 端口已监听就不重复拉起，兼容「服务其实由 KUAL 入口启动」的情形
    if listening; then
        quiet_guard
        echo on
        exit 0
    fi
    # 核心程序由 KUAL 扩展包提供，本插件不含也不自动下载。核心缺失时明确报错，
    # 由 Lua 侧引导用户到仓库 https://github.com/Gh9518/kindle-filebrowser-optimized
    # 下载 KUAL 补丁并让核心就位（不再静默下载，避免低内存 fork 失败 + 依赖 GitHub 可达）。
    if [ ! -x ./filebrowser ]; then
        {
            echo "$(date '+%m-%d %H:%M:%S') start FAILED: no core"
            echo "  DIR=$DIR"
            echo "  ls: $(ls -la ./filebrowser 2>&1 | head -1)"
            echo "  lock=$(cat "$EXT_LOCK" 2>/dev/null) cache=$(cat "$EXT_CACHE" 2>/dev/null)"
        } >> "$EXT_DIAG" 2>/dev/null
        echo "FB_ERR: no core (download KUAL patch from repo)"; exit 1
    fi

    # 【v1.1.0 息屏/省电修复】不再设置 preventScreenSaver 屏幕常亮：
    # Kindle 上「息屏 = 挂起 = 关 WiFi」。旧版在这里置 1 是想防休眠断网，但它是全局标记，
    # 会在整个服务期间顶住 KOReader 的挂起流程——自动息屏/手动锁屏都失效、白耗电，
    # 严重时造成 suspend/resume 震荡卡死。KOReader 前台本就自行管理屏幕唤醒（阅读时保持、
    # 挂起时释放），插件无需也不应抢占。保传输改由上层 onSuspend「挂起前先停服务」保证。

    # 放行 80 端口（部分固件默认拦截入站）+ 建立传输计数规则：
    #   INPUT  dpt:80 —— 统计浏览器请求与上传，同时放行入站；
    #   OUTPUT spt:80 —— 统计下载响应（否则只看入站会漏判「从 Kindle 下载文件」）。
    # 两条都只在规则不存在时插入，避免重复堆积；OUTPUT 默认放行，插 ACCEPT 不改变行为。
    if ! iptables -L INPUT -n 2>/dev/null | grep -q 'dpt:80'; then
        iptables -I INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || \
            /sbin/iptables -I INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null
    fi
    if ! iptables -L OUTPUT -n 2>/dev/null | grep -q 'spt:80'; then
        iptables -I OUTPUT -p tcp --sport 80 -j ACCEPT 2>/dev/null || \
            /sbin/iptables -I OUTPUT -p tcp --sport 80 -j ACCEPT 2>/dev/null
    fi

    : > "$LOGFILE"
    # v2.63.23 无 serve 子命令；--noauth 免登录；-d 显式指定数据库
    if command -v setsid >/dev/null 2>&1; then
        setsid ./filebrowser --noauth -a 0.0.0.0 -p 80 -r /mnt/us \
            -d ./filebrowser.db >"$LOGFILE" 2>&1 </dev/null &
    else
        nohup ./filebrowser --noauth -a 0.0.0.0 -p 80 -r /mnt/us \
            -d ./filebrowser.db >"$LOGFILE" 2>&1 </dev/null &
    fi
    echo $! > "$PIDFILE"

    # 等端口就绪，0.2 秒粒度；不支持小数 sleep 的老固件自动退化为 1 秒
    i=0
    while [ "$i" -lt 40 ]; do
        listening && break
        sleep 0.2 2>/dev/null || sleep 1
        i=$(( i + 1 ))
    done
    if listening; then
        echo on
    else
        err=$(tail -n 1 "$LOGFILE" 2>/dev/null | cut -c1-60)
        {
            echo "$(date '+%m-%d %H:%M:%S') start FAILED: not listening"
            echo "  DIR=$DIR pid=$(cat "$PIDFILE" 2>/dev/null) err=$err"
            echo "  corelog: $(tail -n 3 "$LOGFILE" 2>/dev/null | tr '\n' ' ' | cut -c1-160)"
        } >> "$EXT_DIAG" 2>/dev/null
        echo "FB_ERR: not listening ($err)"
        exit 1
    fi
    ;;

stop)
    kill_service
    quiet_guard
    # 兜底清 0：兼容 KUAL 入口或旧版本遗留的常亮标记，确保关闭后设备能正常息屏省电。
    # 本插件 start 已不再置 1，故这里通常无标记可清；仅在「先在 KUAL 启动、再从本插件关闭」
    # 等混合场景下生效。恒为 best-effort，不改动无线开关。
    lipc-set-prop -i com.lab126.powerd preventScreenSaver 0 2>/dev/null
    echo stopped
    ;;

status)
    listening && echo on || echo off
    ;;

ip)
    get_ip
    ;;

bytes)
    get_bytes
    ;;

probe)
    # 单次调用取回三态「<status> <ip> <bytes>」，供 Lua 侧一次 fork 拿全，
    # 显著减少轮询时的进程创建（低内存设备上频繁 fork sh 是不小的开销）
    st="off"
    listening && st="on"
    printf '%s %s %s\n' "$st" "$(get_ip)" "$(get_bytes)"
    ;;

probe_file)
    # v1.1.5 异步探针：与 probe 输出完全相同的三态，但把结果原子写入缓存文件。
    # 供 KOReader 主线程「后台 spawn、只读缓存」使用——把 iptables 全表 + ifconfig×4
    # 这类重型操作挪到独立后台进程，主线程每轮只读一个文本文件（零 fork、零阻塞），
    # 根治低内存设备上同步 io.popen 等待探针而卡住 UI 的问题。
    # 参数：$2 = 缓存文件路径；先写 .tmp 再 mv 原子替换，读侧绝不读到半行。
    CACHE="${2:-/tmp/kofb_probe.cache}"
    st="off"
    listening && st="on"
    line=$(printf '%s %s %s' "$st" "$(get_ip)" "$(get_bytes)")
    printf '%s\n' "$line" > "$CACHE.tmp" 2>/dev/null && mv -f "$CACHE.tmp" "$CACHE" 2>/dev/null
    printf '%s\n' "$line"
    ;;

dir)
    echo "$DIR"
    ;;

quiet)
    quiet_guard
    echo quieted
    ;;

# v1.1.6：移除 wake/sleep 活动常亮子命令。写 preventScreenSaver 1 顶住挂起会引发
# suspend/resume 震荡与「锁屏后解锁不了」。屏幕唤醒/息屏完全交给 KOReader 与系统；
# 仅在 stop 分支保留一次 preventScreenSaver 0 兜底（见上，兼容 KUAL 混合启动），
# 那是「释放」而非「置位」，不会顶住挂起。
*)
    echo "usage: fb_bridge.sh start|stop|status|ip|dir|bytes|probe|probe_file|quiet"
    exit 1
    ;;
esac
