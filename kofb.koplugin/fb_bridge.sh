#!/bin/sh
# fb_bridge.sh — KOReader 插件与 KUAL 核心程序之间的桥接
# 用法: sh fb_bridge.sh start | stop | status | ip | dir | bytes | probe | probe_file <cache> | quiet
#   bytes/probe：iptables 80 端口双向累计字节（INPUT dpt:80 + OUTPUT spt:80）
# 可修改参数（环境变量）：
#   FB_HOME         手动覆盖扩展目录（正常留空）
#   FB_EXT_DIAG     诊断日志（默认脚本所在目录/kofb_diag.log，仅失败时写）
EXT_ID='<id>filebrowser</id>'
PIDFILE=/tmp/fb_koreader.pid
LOGFILE=/tmp/fb_koreader.log

case "$0" in
    */*) SELF_DIR="${0%/*}" ;;
    *)   SELF_DIR="." ;;
esac
EXT_DIAG="${FB_EXT_DIAG:-$SELF_DIR/kofb_diag.log}"

# 定位扩展目录：显式指定 → config.xml 的 id 扫描 → 固定路径兜底（只判目录存在）。
find_ext() {
    if [ -n "$FB_HOME" ] && [ -d "$FB_HOME" ]; then
        echo "$FB_HOME"; return 0
    fi
    for d in /mnt/us/extensions/* /mnt/base-us/extensions/*; do
        [ -f "$d/config.xml" ] || continue
        grep -q "$EXT_ID" "$d/config.xml" 2>/dev/null && { echo "$d"; return 0; }
    done
    for d in /mnt/us/extensions/filebrowser /mnt/base-us/extensions/filebrowser; do
        [ -d "$d" ] && { echo "$d"; return 0; }
    done
    return 1
}
DIR=$(find_ext)

if [ -z "$DIR" ]; then
    # 失败时追加诊断日志，只保留最近 200 条；写失败不影响主逻辑。
    {   # 外层统一丢弃 stdout/stderr：目录不可写时内部重定向错误也不外泄
        {
            echo "$(date '+%m-%d %H:%M:%S') find_ext FAILED"
            echo "  FB_HOME=${FB_HOME:-<empty>}"
            echo "  /mnt/us/extensions: $(ls /mnt/us/extensions 2>&1 | tr '\n' ' ')"
            echo "  /mnt/base-us/extensions: $(ls /mnt/base-us/extensions 2>&1 | tr '\n' ' ')"
        } >> "$EXT_DIAG"
        tail -n 200 "$EXT_DIAG" > "$EXT_DIAG.tmp" && \
            mv -f "$EXT_DIAG.tmp" "$EXT_DIAG"
    } >/dev/null 2>&1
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
    for ifc in wlan0 eth0 mlan0 tiwlan0 usb0 usbnet0 p2p0 wlan1; do
        addr=$(ifconfig "$ifc" 2>/dev/null | sed -n -e 's/.*inet addr:\([0-9.]*\).*/\1/p' -e 's/.*[^6]inet \([0-9][0-9.]*\).*/\1/p' | head -1)
        case "$addr" in
            ''|127.*) addr="" ;;
            *) break ;;
        esac
    done
    # 兜底：扫描 ifconfig 全表
    if [ -z "$addr" ]; then
        addr=$(ifconfig 2>/dev/null | sed -n -e 's/.*inet addr:\([0-9.]*\).*/\1/p' -e 's/.*[^6]inet \([0-9][0-9.]*\).*/\1/p' \
               | grep -v '^127\.' | head -1)
    fi
    if [ -z "$addr" ]; then echo "FB_ERR"; else echo "$addr"; fi
}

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
    # 兜底：iptables 不可用时退回进程 IO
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

# 只杀本服务进程（pid 文件优先，命令行兜底）。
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

# 停掉 KUAL 入口遗留的写屏守护。
quiet_guard() {
    for p in $(ps aux 2>/dev/null | grep -E '[i]dle.sh|[a]utoclose.sh' | awk '{print $2}'); do
        kill "$p" 2>/dev/null
    done
}

case "$1" in

start)
    # 已监听则不重复拉起。
    if listening; then
        quiet_guard
        echo on
        exit 0
    fi
    # 核心由 KUAL 扩展包提供，缺失时报错由 Lua 侧引导安装。
    if [ ! -x ./filebrowser ]; then
        {   # 静默写入
            {
                echo "$(date '+%m-%d %H:%M:%S') start FAILED: no core"
                echo "  DIR=$DIR"
                echo "  ls: $(ls -la ./filebrowser 2>&1 | head -1)"
            } >> "$EXT_DIAG"
        } >/dev/null 2>&1
        echo "FB_ERR: no core (download KUAL patch from repo)"; exit 1
    fi


    # 放行并建立双向计数规则：INPUT dpt:80（请求/上传）、OUTPUT spt:80（下载响应）。
    if ! iptables -L INPUT -n 2>/dev/null | grep -q 'dpt:80'; then
        iptables -I INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null || \
            /sbin/iptables -I INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null
    fi
    if ! iptables -L OUTPUT -n 2>/dev/null | grep -q 'spt:80'; then
        iptables -I OUTPUT -p tcp --sport 80 -j ACCEPT 2>/dev/null || \
            /sbin/iptables -I OUTPUT -p tcp --sport 80 -j ACCEPT 2>/dev/null
    fi

    : > "$LOGFILE"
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
        {   # 静默写入
            {
                echo "$(date '+%m-%d %H:%M:%S') start FAILED: not listening"
                echo "  DIR=$DIR pid=$(cat "$PIDFILE" 2>/dev/null) err=$err"
                echo "  corelog: $(tail -n 3 "$LOGFILE" 2>/dev/null | tr '\n' ' ' | cut -c1-160)"
            } >> "$EXT_DIAG"
        } >/dev/null 2>&1
        echo "FB_ERR: not listening ($err)"
        exit 1
    fi
    ;;

stop)
    kill_service
    quiet_guard
    # 兜底清常亮标记（best-effort）。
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
    # 取回三态「status ip bytes」。
    st="off"
    listening && st="on"
    printf '%s %s %s\n' "$st" "$(get_ip)" "$(get_bytes)"
    ;;

probe_file)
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

*)
    echo "usage: fb_bridge.sh start|stop|status|ip|dir|bytes|probe|probe_file|quiet"
    exit 1
    ;;
esac
