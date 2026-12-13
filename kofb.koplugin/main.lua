--[[--
kofb.koplugin — 「网页文件管理器 2」的 KOReader 快捷方式（v1.2.12）

功能：KUAL 核心程序的 KOReader 快捷入口。核心由 KUAL 扩展包提供：
  https://github.com/Gh9518/kindle-filebrowser-optimized
入口：菜单「状态 / IP / 关于」；文案随系统语言切换（见 T 函数）。

可修改参数：
  · 触发方式：Dispatcher 注册 3 个动作（启动 / 关闭 / 状态·IP·关于），在 KOReader 设置 → 手势 / 物理按键 / 快捷面板绑定。
  · 自动关闭阈值：WD_INTERVAL / WD_OFFLINE_LIMIT / WD_IDLE_LIMIT 三个常量。
  · 扩展目录：FB_HOME 覆盖；否则按 config.xml 的 id 扫描，固定路径 /mnt/us/extensions/filebrowser 兜底。
--]]--

local Dispatcher = require("dispatcher")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local GetText = require("gettext")
local logger = require("logger")

-- KOReader 首页（Home Screen）对 InfoMessage 的 alignment 处理与阅读页不一致，
-- 这里直接用 TextBoxWidget 写死左对齐，保证两个界面排版相同。
local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")

local LeftInfoMessage = InputContainer:extend{
    text = "",
    timeout = nil,
    face = nil,
    modal = true,
    dismissable = true,
    _timeout_func = nil,
}

function LeftInfoMessage:init()
    if not self.face then
        self.face = Font:getFace("infofont")
    end
    local Screen = Device.screen
    if self.dismissable then
        self.ges_events.TapClose = {
            GestureRange:new{
                ges = "tap",
                range = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() },
            }
        }
        if Device:hasKeys() then
            self.key_events.AnyKeyPressed = { { Device.input.group.Any } }
        end
    end
    local text_widget = TextBoxWidget:new{
        text = self.text,
        face = self.face,
        width = math.floor(Screen:getWidth() * 2 / 3),
        alignment = "left",
    }
    local frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        radius = Size.radius.window,
        text_widget,
    }
    self[1] = CenterContainer:new{
        dimen = Screen:getSize(),
        frame,
    }
end

function LeftInfoMessage:onShow()
    UIManager:setDirty(self, function() return "ui", self[1].dimen end)
    if self.timeout then
        self._timeout_func = function()
            self._timeout_func = nil
            UIManager:close(self)
        end
        UIManager:scheduleIn(self.timeout, self._timeout_func)
    end
    return true
end

function LeftInfoMessage:onCloseWidget()
    if self._timeout_func then
        UIManager:unschedule(self._timeout_func)
        self._timeout_func = nil
    end
    UIManager:setDirty(nil, "ui")
end

function LeftInfoMessage:onTapClose()
    UIManager:close(self)
    return true
end
LeftInfoMessage.onAnyKeyPressed = LeftInfoMessage.onTapClose
LeftInfoMessage.onClose = LeftInfoMessage.onTapClose

local function klog(...)
    logger.info("kofb:", ...)
end

-- 按系统语言返回中文或英文（current_lang 含 "zh" 为中文）。
local function T(en, cn)
    local l = GetText.current_lang
        or os.getenv("LANG") or os.getenv("LC_ALL") or os.getenv("LANGUAGE") or ""
    return l:match("zh") and cn or en
end

local PLUGIN_VERSION = "1.2.12"

-- 依赖项目开源地址：KUAL 扩展包「网页文件管理器 2」（提供核心程序）
local URL_KUAL_EXT = "https://github.com/Gh9518/kindle-filebrowser-optimized"

-- 自动关闭阈值（真实秒数，与息屏/唤醒无关；WD_INTERVAL 仅为轮询间隔）：
--   WD_OFFLINE_LIMIT × WD_INTERVAL = 120s ≈ 2 分钟无网络；
--   WD_IDLE_LIMIT × WD_INTERVAL = 300s ≈ 5 分钟无传输。
local WD_INTERVAL = 10
local WD_OFFLINE_LIMIT = 12
local WD_IDLE_LIMIT = 30

local KOFileBrowser = WidgetContainer:extend{
    name = "kofb",
    is_doc_only = false,   -- 文件管理器与阅读器界面都可用
}

-- 取插件自身目录（校验 fb_bridge.sh 是否存在）
local function plugin_dir()
    local candidates = {}
    local ok, src = pcall(function() return debug.getinfo(1, "S").source end)
    if ok and src and src:sub(1, 1) == "@" then
        local d = src:match("^@(.*/)")
        if d then candidates[#candidates + 1] = d end
    end
    candidates[#candidates + 1] = "/mnt/us/koreader/plugins/kofb.koplugin/"
    candidates[#candidates + 1] = "/mnt/base-us/koreader/plugins/kofb.koplugin/"
    for _, d in ipairs(candidates) do
        local f = io.open(d .. "fb_bridge.sh", "r")
        if f then
            f:close()
            return d
        end
    end
    return candidates[1] or "/mnt/us/koreader/plugins/kofb.koplugin/"
end

local BRIDGE = plugin_dir() .. "fb_bridge.sh"

local PROBE_CACHE = "/tmp/kofb_probe.cache"

local function shquote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
end

-- 同步执行并取回 stdout（status / ip / dir / stop 这类快速命令）
local function capture(args)
    local cmd = "sh " .. shquote(BRIDGE) .. " " .. args .. " 2>/dev/null"
    local h = io.popen(cmd)
    if not h then return "" end
    local out = h:read("*a") or ""
    h:close()
    return (out:gsub("%s+$", ""))
end

-- 后台执行（不阻塞 UI 线程）
local function spawn(args)
    os.execute("sh " .. shquote(BRIDGE) .. " " .. args .. " >/dev/null 2>&1 &")
end

-- 同步取回「status ip bytes」三态；解析失败返回 nil。
local function probe()
    return capture("probe"):match("^(%S+) (%S+) (%S+)")
end

local function probe_async()
    os.execute("sh " .. shquote(BRIDGE) .. " probe_file " .. shquote(PROBE_CACHE)
               .. " >/dev/null 2>&1 &")
end

local function probe_cached()
    local f = io.open(PROBE_CACHE, "r")
    if not f then return probe() end
    local line = f:read("*l")
    f:close()
    if not line then return probe() end
    local st, ip, bytes = line:match("^(%S+) (%S+) (%S+)")
    if not st then return probe() end
    return st, ip, bytes
end

-- IP 形如 192.168.1.5 才算「已联网」；FB_ERR / 空 / 其它一律视为未联网
local function ip_valid(ip)
    return ip ~= nil and ip:match("^%d+%.%d+%.%d+%.%d+$") ~= nil
end

function KOFileBrowser:onDispatcherRegisterActions()
    Dispatcher:registerAction("kofb_start", {
        category = "none", event = "KOFBStart",
        title = T("Web File Browser: Start", "网页文件管理器：启动"), general = true,
    })
    Dispatcher:registerAction("kofb_stop", {
        category = "none", event = "KOFBStop",
        title = T("Web File Browser: Stop", "网页文件管理器：关闭"), general = true,
    })
    Dispatcher:registerAction("kofb_ip", {
        category = "none", event = "KOFBShowIP",
        title = T("Web File Browser: Status / IP", "网页文件管理器：状态 / IP"), general = true,
    })
end

function KOFileBrowser:init()
    klog("plugin loaded v" .. PLUGIN_VERSION .. ", bridge =", BRIDGE)
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function KOFileBrowser:addToMainMenu(menu_items)
    menu_items.kofb_filebrowser = {
        text = T("Web File Browser 2", "网页文件管理器 2"),
        sorting_hint = "tools",   -- 挂到「工具」一级标签页
        sub_item_table = {
            {
                text = T("Start", "启动"),
                -- 菜单右侧值显示当前状态与 IP（每次展开菜单刷新）。
                mandatory_func = function()
                    local st, ip = probe()
                    if st ~= "on" then return T("Not started", "未启动") end
                    if not ip_valid(ip) then return T("No network", "未联网") end
                    return ip
                end,
                callback = function() self:onFBStart() end,
            },
            {
                text = T("Stop", "关闭"),
                callback = function() self:onFBStop() end,
            },
            {
                -- 合并项：当前状态 + 依赖项目开源地址，一次点开看全。
                text = T("Status / IP / About", "状态 / IP / 关于"),
                -- 右侧显示版本号
                mandatory = "v" .. PLUGIN_VERSION,
                callback = function() self:showAbout() end,
            },
        },
    }
end

function KOFileBrowser:onFBStart()
    if capture("status") == "on" then
        -- 服务已在跑：接管并提示当前 IP。
        spawn("quiet")
        -- 同时启动自动关闭看护
        self:_startWatchdog()
        local ip = capture("ip")
        local text
        if ip == "" or ip == "Offline" or ip:find("FB_ERR") then
            text = T("Service is already running, but currently no network.\n"
                      .. "It will pop up the device IP automatically once Wi-Fi is connected.",
                     "服务已在运行，但当前未联网。\n连上 WiFi 后会自动弹出本机 IP 提示。")
            -- 离线时启动网络恢复监听
            self:_maybeWatchNetwork()
        else
            text = T("Current IP: http://", "当前 IP：http://") .. ip
        end
        self:showMessage(text, 5)
        return
    end
    self._start_retried = false   -- 每次启动重置 fork 失败重试标记
    spawn("start")
    local start_msg = LeftInfoMessage:new{
        text = T("Starting Web File Browser in the background…\nKOReader stays on the current page.",
                  "正在后台启动网页文件管理器…\nKOReader 保持在当前页面。"),
    }
    UIManager:show(start_msg)
    -- 轮询等待就绪（2 秒 × 5 次）。
    self:_pollStart(start_msg, 0, self._resume_gen or 0)
end

-- 轮询启动结果；带 gen 代际，挂起后残留回调作废。
function KOFileBrowser:_pollStart(start_msg, n, gen)
    if gen ~= (self._resume_gen or 0) then
        UIManager:close(start_msg)
        return
    end
    if capture("status") == "on" then
        UIManager:close(start_msg)
        self:showStartResult()
        return
    end
    if n == 2 and not self._start_retried then
        self._start_retried = true
        klog("start retry: status still off, re-spawning start (suspected fork failure)")
        spawn("start")
    end
    -- 超时弹结果
    if n >= 5 then
        UIManager:close(start_msg)
        self:showStartResult()
        return
    end
    UIManager:scheduleIn(2, function()
        self:_pollStart(start_msg, n + 1, gen)
    end)
end

function KOFileBrowser:showStartResult()
    local st = capture("status")
    local text
    if st ~= "on" then
        klog("start FAILED (core not running)")
        -- 核心缺失，引导到仓库下载 KUAL 补丁。
        text = T("Failed to start: the \"Web File Browser 2\" core program is not in place.\n\n",
                 "启动失败：「网页文件管理器 2」核心程序尚未就位。\n\n")
            .. T("Download the KUAL patch from the repository below, put the core program in place, "
                  .. "then come back and tap Start:\n",
                 "请到下方仓库下载 KUAL 补丁，让核心程序就位后回来点「启动」：\n")
            .. URL_KUAL_EXT
    else
        -- 启动自动关闭看护
        self:_startWatchdog()
        local ip = capture("ip")
        if ip == "" or ip == "Offline" or ip:find("FB_ERR") then
            klog("start OK, no network yet (watcher armed)")
            text = T("Web File Browser has started, but there is no network connection now.\n"
                      .. "It will pop up the device IP automatically once Wi-Fi is connected.",
                     "网页文件管理器已启动，但当前未联网。\n连上 WiFi 后会自动弹出本机 IP 提示。")
            -- 离线时启动网络恢复监听
            self:_maybeWatchNetwork()
        else
            klog("start OK, IP =", ip)
            text = T("Started. Current IP: http://", "启动成功，当前IP：http://") .. ip
        end
    end
    self:showMessage(text, 5)
end

-- 网络恢复监听：拿到 IP 后弹窗提示；带 gen 代际，超时自动放弃。
function KOFileBrowser:_watchNetwork(n, gen)
    n = n or 0
    if not self._net_watch or gen ~= self._net_gen then return end
    local st, ip = probe_cached()
    probe_async()
    if st ~= "on" then
        -- 服务已被关闭：停止监听
        self._net_watch = false
        return
    end
    if ip_valid(ip) then
        -- 网络已恢复：提示当前 IP
        klog("network recovered, IP =", ip)
        self._net_watch = false
        self:showMessage(
            T("Network is back. Current IP: http://", "网络已恢复，当前IP：http://") .. ip, 5)
        return
    end
    -- 最多 40 次（约 2 分钟）后放弃
    if n >= 40 then
        self._net_watch = false
        return
    end
    UIManager:scheduleIn(3, function() self:_watchNetwork(n + 1, gen) end)
end

-- 启动网络恢复监听（去重）
function KOFileBrowser:_maybeWatchNetwork()
    if self._net_watch then return end
    self._net_watch = true
    self._net_gen = (self._net_gen or 0) + 1
    self:_watchNetwork(0, self._net_gen)
end

-- 自动关闭看护：用 os.time() 真实时间戳累计，息屏/唤醒不清零；带 gen 代际，挂起后旧回调作废。
function KOFileBrowser:_startWatchdog()
    if self._wd then return end
    self._wd = true
    self._wd_paused = false
    self._wd_gen = (self._wd_gen or 0) + 1
    local now = os.time()
    self._wd_online_since = now   -- 最近一次「有网络」的时刻
    self._wd_traffic_since = now  -- 最近一次「有传输」的时刻
    local _, _, bytes = probe()
    self._wd_last_bytes = bytes
    self._wd_diag_n = 0
    klog("watchdog armed, gen =", self._wd_gen, ", baseline bytes =", tostring(bytes))
    self:_watchdogTick(self._wd_gen)
end

function KOFileBrowser:_watchdogTick(gen)
    if not self._wd or self._wd_paused or gen ~= self._wd_gen then return end
    local st, ip, bytes = probe_cached()
    probe_async()
    if st ~= "on" then
        -- 服务已停：看护结束
        self._wd = false
        return
    end
    if ip == nil and bytes == nil then
        -- 探针故障：不累计，下一轮再判
        UIManager:scheduleIn(WD_INTERVAL, function() self:_watchdogTick(gen) end)
        return
    end
    local now = os.time()
    -- 传输判定：iptables 80 端口双向累计字节（INPUT dpt:80 + OUTPUT spt:80）是否变化。
    local traffic = bytes and bytes ~= "" and bytes ~= self._wd_last_bytes
    if traffic then
        self._wd_last_bytes = bytes
        self._wd_traffic_since = now
    end
    local online = ip_valid(ip) or traffic
    if online then
        self._wd_online_since = now
    end

    -- 用真实时间差判定；息屏期间 UIManager 停摆，唤醒后第一条 tick 直接把时长算进来。
    local offline_secs = now - (self._wd_online_since or now)
    local idle_secs = now - (self._wd_traffic_since or now)

    -- 低频诊断日志：每 6 轮（约 60s）记一行，便于排查「长时间无传输不关闭」。
    -- 只在看护运行时写、休眠期间不写（onSuspend 已 paused，tick 直接 return）。
    self._wd_diag_n = (self._wd_diag_n or 0) + 1
    if self._wd_diag_n >= 6 then
        self._wd_diag_n = 0
        klog("wd diag: idle", idle_secs, "offline", offline_secs,
             "ip", tostring(ip), "bytes", tostring(bytes),
             "last_bytes", tostring(self._wd_last_bytes), "traffic", tostring(traffic))
    end

    if offline_secs >= WD_OFFLINE_LIMIT * WD_INTERVAL then
        self._wd = false
        klog("auto-close: offline", offline_secs, "s, ip =", tostring(ip),
             ", bytes =", tostring(bytes))
        self:_autoStop(T("No network for 2 minutes — Web File Browser has been auto-closed.",
                         "已持续 2 分钟无网络，网页文件管理器已自动关闭。"))
        return
    end
    if idle_secs >= WD_IDLE_LIMIT * WD_INTERVAL then
        self._wd = false
        klog("auto-close: idle", idle_secs, "s, ip =", tostring(ip),
             ", bytes =", tostring(bytes))
        self:_autoStop(T("Web File Browser closed after a period of inactivity.",
                         "长时间无数据传输，已关闭网页文件管理器"))
        return
    end
    UIManager:scheduleIn(WD_INTERVAL, function() self:_watchdogTick(gen) end)
end

function KOFileBrowser:_autoStop(msg)
    klog("auto-close watchdog fired:", msg:gsub("\n", " "))
    capture("stop")
    self:showMessage(msg, 5)
end

function KOFileBrowser:onFBStop()
    local r = capture("stop")
    local ok = (r == "stopped")
    klog("stop requested, result =", ok and "stopped" or "failed")
    -- 仅提示关闭结果（成功 2 秒 / 失败 5 秒）。
    self:showMessage(ok and T("Web File Browser has been stopped.", "网页文件管理器已关闭。")
                          or T("Failed to stop. Please try again later.", "关闭失败，请稍后重试。"),
                     ok and 2 or 5)
end

-- 定时自动关闭的简短弹窗（左对齐）
function KOFileBrowser:showMessage(text, timeout)
    UIManager:show(LeftInfoMessage:new{ text = text, timeout = timeout })
end

-- 手动查看当前状态 / IP
function KOFileBrowser:showInfo(prefix)
    local st = capture("status")
    local ip = capture("ip")
    local text
    if st ~= "on" then
        text = T("The service is not ready or not started.\n\n"
                  .. "Download the KUAL patch from the repository below, put the core program in place, "
                  .. "then come back and tap Start:\n",
                 "服务尚未就绪或未启动。\n\n请到下方仓库下载 KUAL 补丁，让核心程序就位后回来点「启动」：\n")
            .. URL_KUAL_EXT
    elseif ip == "" or ip == "Offline" or ip:find("FB_ERR") then
        text = T("Web File Browser has started, but there is no network connection now.\n"
                  .. "It will pop up the device IP automatically once Wi-Fi is connected.",
                 "网页文件管理器已启动，但当前未联网。\n连上 WiFi 后会自动弹出本机 IP 提示。")
        -- 离线时启动网络恢复监听
        self:_maybeWatchNetwork()
    else
        text = T("Web File Browser has started\n\nCurrent IP: http://", "网页文件管理器已启动\n\n当前IP：http://") .. ip
    end
    if prefix then
        text = prefix .. "\n\n" .. text
    end
    UIManager:show(LeftInfoMessage:new{ text = text })
end

function KOFileBrowser:showAbout()
    local st = capture("status")
    local ip = capture("ip")
    local d = capture("dir")

    local service_line, ip_line
    if st ~= "on" then
        service_line = T("not started", "未启动")
        ip_line = T("—", "—")
    elseif ip == "" or ip == "Offline" or ip:find("FB_ERR") then
        service_line = T("running (no network)", "运行中（未联网）")
        ip_line = T("waiting for network", "等待联网")
    else
        service_line = T("running", "运行中")
        ip_line = "http://" .. ip
    end

    -- 扩展目录实时定位；未找到引导安装核心。
    local dir_line
    if d ~= "" then
        dir_line = d
    else
        dir_line = T("not found — install the KUAL core patch per the repository below, then start the service.",
                     "未找到——请按下方仓库指引安装 KUAL 核心补丁，然后启动服务。")
    end

    -- 排版：仅三个标题行（网页文件管理器 / 当前状态 / 依赖项目）顶格左对齐，
    -- 其余行统一缩进两个全角空格（后退2个字）形成段首缩进。
    local IND = "　　"
    local text = table.concat({
        T("Web File Browser 2", "网页文件管理器 2"),
        IND .. T("KOReader Shortcut v", "KOReader 快捷方式 v") .. PLUGIN_VERSION,
        "",
        T("Current Status", "当前状态"),
        IND .. T("Service: ", "服务：") .. service_line,
        IND .. T("Current IP: ", "当前IP：") .. ip_line,
        IND .. T("KUAL extension dir (default): ", "KUAL 扩展目录（默认）：") .. dir_line,
        "",
        T("Dependency", "依赖项目"),
        IND .. T("Install the KUAL core patch per the repository below, then start the service.",
                 "请按下方仓库指引安装 KUAL 核心补丁，然后启动服务。"),
        IND .. URL_KUAL_EXT,
    }, "\n")

    UIManager:show(LeftInfoMessage:new{ text = text })
end

-- Dispatcher 事件入口（可绑到手势 / 物理按键 / 快捷面板）
function KOFileBrowser:onKOFBStart()   self:onFBStart()   end
function KOFileBrowser:onKOFBStop()    self:onFBStop()    end
function KOFileBrowser:onKOFBShowIP()  self:showInfo(nil) end

function KOFileBrowser:onSuspend()
    -- 挂起：仅内存操作，不 fork / 不查电源状态。
    -- 关键：不把 _wd 置 false、不动三个时间戳，让息屏时长计入真实时间差。
    self._resume_gen = (self._resume_gen or 0) + 1
    self._resume_restart = true
    self._wd_paused = true          -- 暂停 tick，休眠期间旧回调作废、不再调度
    self._net_watch = false
    klog("onSuspend: memory-only, watchdog paused (timestamps kept), gen =", self._resume_gen)
end

function KOFileBrowser:onResume()
    if not self._resume_restart then
        klog("onResume: no pending restart, skip")
        return
    end
    self._resume_restart = false
    local gen = self._resume_gen or 0
    klog("onResume: watchdog resume queued, gen =", gen)
    UIManager:scheduleIn(WD_INTERVAL + 5, function()
        if gen ~= self._resume_gen then
            klog("onResume: deferred check cancelled (generation changed, oscillation)")
            return
        end
        local st = capture("status")
        if st ~= "on" then
            self._wd = false
            self._wd_paused = false
            klog("onResume: service off, watchdog stopped")
            return
        end
        -- 不重置任何时间戳：第一条 tick 用真实时长判定，息屏时间照样计入。
        self._wd_paused = false
        if self._wd then
            klog("onResume: service on, watchdog resumes with kept timestamps")
            self:_watchdogTick(self._wd_gen)
        else
            klog("onResume: service on, watchdog not armed, start it")
            self:_startWatchdog()
        end
    end)
end

return KOFileBrowser
