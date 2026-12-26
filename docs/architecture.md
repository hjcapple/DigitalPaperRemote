# Paper Remote (`DigitalPaperRemote`) 实现原理与时序图

本文档记录 `DigitalPaperRemote`（显示名 **Paper Remote**）的内部架构、通信协议细节、加密握手流程与关键时序图，便于后续维护与排查。

---

## 1. 整体架构概览

索尼 DPT-RP1 / DPT-CP1 本质上是一台运行定制 Android 系统的电子纸设备，机内常驻本地 Web 服务（HTTP `:8080` 负责发现与配对，HTTPS `:8443` 负责鉴权后的全部业务控制）。

```mermaid
flowchart TB
    subgraph UI["SwiftUI 视图层 (macOS & iOS)"]
        MacUI["MainWindowView / InteractiveScreenView<br/>MiniRemoteView / AppSettingsView"]
        iOSUI["iOSLibraryView / iOSReaderView<br/>iOSSettingsView"]
        WifiUI["WifiSetupSheetView / PairingSheetView"]
    end

    VM["ControllerViewModel<br/>状态编排 · 自动重连 · 翻页合并 · 打印队列"]

    subgraph Proto["Protocol 协议与底层基础设施"]
        Disc["DPTUsbDiscovery · DPTBonjourDiscovery<br/>DPTHotspotDiscovery"]
        Pair["DPTPairingService<br/>DH-2048 + PIN 注册协议"]
        Vault["DPTAuthStore<br/>RSA-2048 密钥库 & .dptkey 备份"]
        Client["DPTClient<br/>HTTPS REST 客户端 & Cookie 会话"]
        Fwd["LocalPortForwarder<br/>127.0.0.1 端口转发 + 网卡绑定"]
        TOC["DPTPDFTocExtractor<br/>PDF 书签与标题目录提取"]
        PrintSvc["DPTMacPDFPrintService<br/>macOS PDF Services 打印直传"]
    end

    DPT["Sony DPT-RP1 / DPT-CP1<br/>HTTP :8080 · HTTPS :8443"]

    MacUI --> VM
    iOSUI --> VM
    WifiUI --> VM
    VM --> Disc
    VM --> Pair
    VM --> Vault
    VM --> Client
    VM --> TOC
    VM --> PrintSvc
    Pair --> Fwd
    Client --> Fwd
    Fwd ==>|"USB (fe80::%enX) / Wi-Fi / Hotspot"| DPT
```

### 源码模块速查

| 文件 | 核心职责 |
| --- | --- |
| `Protocol/DPTUsbDiscovery.swift` | USB 串口转网卡切换、IPv6 邻居发现、Bonjour 局域网发现、iPhone 个人热点子网快扫 |
| `Protocol/LocalPortForwarder.swift` | 进程内 `127.0.0.1:<随机端口>` 到电子纸的 TCP 转发，处理 `%enX` 作用域与 `IP_BOUND_IF` 网卡绑定 |
| `Protocol/DPTPairingService.swift` | 免触控 Diffie-Hellman (2048-bit) + 屏幕 PIN 码双向认证及 RSA 公钥注册（M1–M6） |
| `Protocol/DPTAuthStore.swift` | 本地密钥库读写、RSA-2048 生成与 `RSA-SHA256` 签名、`.dptkey` 跨端备份导入导出 |
| `Protocol/DPTClient.swift` | `:8080` 探活、`:8443` Nonce 登录、书库/文件夹、远程开书翻页、截图、Wi‑Fi、电源与时钟 API |
| `Protocol/DPTPDFTocExtractor.swift` | PDF 内嵌 `PDFOutline` 解析；无书签时按页面字号与排版特征智能提取章节目录 |
| `Protocol/DPTMacPDFPrintService.swift` | 注册 `~/Library/PDF Services/Print PDF to Paper Remote` 符号链接，暂存并恢复打印文档标题 |
| `ViewModel/ControllerViewModel.swift` | 连接状态机、低功耗健康检查、快速连按翻页合并、墨水屏刷新帧同步、冷启动打印排队续传 |

---

## 2. 三种连接与设备发现原理

电子纸本身没有固定公网地址，不同场景下「找到设备 IP 并把包送过去」的方式不同，但**一旦连通，上层跑的是完全同一套 `:8080` / `:8443` HTTP(S) 接口**。

### 2.1 USB 有线连接（macOS，`DPTUsbDiscovery`）
1. **USB 模式切换（CDC-ACM → CDC-ECM）**：
   - 电子纸刚插上 Mac 时，默认枚举为 USB 串口设备（Vendor `0x054C`，Product `0x0BE5`，BSD 设备节点 `/dev/cu.usbmodem*`）。
   - App 检测到该节点后，打开串口写入固定的 10 字节切换指令：
     `[0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x01, 0x04]`
   - 电子纸收到后断开串口，重新枚举为标准 **CDC-ECM USB 以太网卡**（Product `0x0BDD`，对应 macOS 网卡如 `en8`）。
2. **IPv6 Link-Local 地址定位**：
   - USB 网卡不跑 DHCPv4，只使用 IPv6 链路本地地址（`fe80::/10`）。
   - **确定性推导**：根据 IOKit 读出的 15 位 USB 硬件序列号，按索尼固件采用的 Linux `hash_64` + EUI-64 算法可直接算出对端 `fe80::...` 地址。
   - **NDP 邻居表兜底**：向该网卡发送一次组播 `ping6 -c 1 -I <enX> ff02::1` 唤醒邻居发现，再读取 `ndp -an` 获取同一 `enX` 上的对端 `fe80::` 地址。

### 2.2 局域网 Wi‑Fi（macOS & iOS，`DPTBonjourDiscovery`）
- 电子纸连上路由器 Wi‑Fi 后，会通过 mDNS 广播 `_digitalpaper._tcp.local.` 服务。
- App 使用 `NetServiceBrowser` 搜索（限时约 1.8 秒），解析出具体 IPv4 地址（优先直接连 IPv4，避免系统反复解析 `.local` 带来的卡顿），最后兜底用户设置的备用地址（默认 `digitalpaper.local`）。
- 若 USB 或个人热点已命中设备，直接跳过 Bonjour 等待以加快连接速度。

### 2.3 iPhone 个人热点直连（户外无网，`DPTHotspotDiscovery`）
- **零空转开销**：先通过 `getifaddrs()`（耗时 `< 0.1ms`）检查本机是否存在激活的热点网桥（如 iOS 常见的 `bridge100` / `172.20.10.1/28`）。未开热点时发包数为 **0**。
- **网卡硬绑定防跑流量**：热点激活时，针对子网内可用主机位（如 `172.20.10.2` ～ `.14`）发起并发非阻塞 TCP `:8080` 探测（超时 350ms），探测 Socket 通过 `setsockopt(..., IP_BOUND_IF, ifindex)` 严格钉死在热点接口上，**绝不经过蜂窝移动网络（`pdp_ip*`）或 VPN 隧道**。
- **只读身份核验**：连上 `:8080` 后只读请求 `/api_version` 与 `/register/information` 校验序列号，未确认是已配对的索尼电子纸前绝不发送任何鉴权信息。

---

## 3. 为什么需要 `LocalPortForwarder`？

`URLSession` 直接访问电子纸存在三个底层限制：
1. Apple 的 `URLSession` 对带网卡作用域的 IPv6 URL（如 `https://[fe80::xxxx%en8]:8443`）支持不稳定；
2. 电子纸内置 Web 服务要求请求头 `Host: digitalpaper.local`，且 `:8443` 使用设备自签名 TLS 证书；
3. 在多网卡并存（同时开着蜂窝数据、Wi‑Fi、USB 或热点）时，高层 `URLSession` 难以精确指定底层物理网卡。

**解决方案**：`LocalPortForwarder` 在进程内绑定 `127.0.0.1:0`（系统分配随机空闲端口），为 `:8080` 和 `:8443` 各起一条轻量转发通道：
- 上层 `URLSession` 只访问 `http(s)://127.0.0.1:<localPort>`，手动带上 `Host: digitalpaper.local`；
- 下层 `LocalPortForwarder` 用原生 BSD Socket (`connect`) 连接真实设备地址，并在连接前设置 `IP_BOUND_IF`（IPv4）或 `IPV6_BOUND_IF`（IPv6）以及 `sin6_scope_id`，彻底隔离路由干扰。

---

## 4. 免触控首次 PIN 配对原理（`DPTPairingService`）

索尼的配对协议运行在 HTTP `:8080` 上，本质是 **2048-bit Diffie-Hellman 密钥交换（RFC 3526 Group 14）+ 屏幕 4 位 PIN 码口令认证（SPAKE/WPS 风格承诺校验）**，全程不需要点击电子纸屏幕：

1. **清理旧状态**：`PUT /register/cleanup`，确保电子纸退出残留弹窗。
2. **M1（`POST /register/pin`）**：
   - 设备返回随机数 `N1`、设备 MAC 以及设备 DH 公钥 `Yb`。
   - 客户端生成随机私钥 `xa` 与公钥 `Ya = 2^xa mod p`，算出共享秘密 `ZZ = Yb^xa mod p`。
   - 用 `SHA-256(ZZ)` 作为盐和输入材料，经 **PBKDF2-HMAC-SHA256**（10000 轮）派生出 32 字节 `authKey`（用于 HMAC）与 16 字节 `keyWrapKey`（用于 AES-CBC 加密）。
3. **M2 → M3（`POST /register/hash`）**：
   - 客户端生成随机数 `N2`，发送 `(N1, N2, MAC, Ya, HMAC)`。
   - **此时电子纸墨水屏自动弹出 4 位数字 PIN 码**，并在 M3 中返回对 PIN 和随机秘密 `Es` 的承诺值 `eHash`。
4. **M4 → M5（`POST /register/ca`）**：
   - 用户看一眼墨水屏并在 App 输入 PIN，客户端计算 `PSK = HMAC-SHA256(PIN, authKey)`，构造客户端承诺 `rHash` 与加密随机数 `Rs` 发给设备。
   - 若 PIN 错误，设备直接返回 `HTTP 403`（App 自动重新触发一轮新 PIN 供重试）；若正确，M5 返回加密的 `Es + 设备 TLS 证书 (ca.pem)`，客户端解密后反向验算 `eHash` 完成双向认证。
5. **M6（`POST /register`）**：
   - 客户端在本地生成全新 **RSA-2048 密钥对**与随机小写 UUID 作为 `clientId`。
   - 用 `keyWrapKey`（AES-128-CBC + HMAC）加密 `clientId + PublicKeyPEM` 提交给 `/register`，设备将其加入授信列表。
   - 调用 `PUT /register/cleanup` 自动关闭墨水屏上的 PIN 弹窗。
6. **落盘与首次激活收尾**：
   - 私钥 `privatekey.dat`（权限 `0600`）与 `deviceid.dat` 存入 `~/Library/Application Support/DigitalPaperRemote/devices/<序列号>/`。
   - 紧接着用新密钥登录 `:8443`，调用 `PUT /system/configs/datetime` 同步系统时间，并将 `/system/configs/initialized_flag` 设为 `"initialized"`，使全新或恢复出厂设置的断触机器也能直接跳出「请连接官方软件」引导页。

---

## 5. 日常鉴权、远程翻页与低功耗同步

### 5.1 日常 RSA 动态随机数鉴权（HTTPS `:8443`）
配对完成后不再需要 PIN：
1. `GET /auth/nonce/{clientId}` 获取一次性随机挑战串 `nonce`；
2. 用本地保存的 RSA-2048 私钥对 `nonce` 计算 `RSA-SHA256` 签名（Base64）；
3. `PUT /auth` 提交 `{ client_id, nonce_signed }`，服务端验证公钥签名通过后在 `Set-Cookie` 返回会话凭证，后续所有请求自动携带该 `Cookie`（若中途返回 `401` 会自动重签续期）。

### 5.2 为什么触控坏了也能开书、翻页？
原厂固件没有开放「向屏幕 `(x, y)` 注入触摸点击」的接口，但开放了阅读器控制接口：
- **打开文档 / 翻页 / 目录跳章**：全部调用 `PUT /viewer/controls/open2`，请求体为 `{"document_id": "<id>", "page": "<页码>"}`。电子纸阅读器进程收到后直接渲染目标页，彻底绕开损坏的电容触摸层。
- **快速连按翻页合并（Coalescing）**：用户快速连点鼠标或狂滚滚轮时，`ControllerViewModel` 立即在本地乐观更新页码 UI，同时只保留最新目标页 `pendingPageTarget` 排队串行发送 `open2`，避免并发请求把电子纸堵死。
- **翻页后画面镜像防滞后**：电子纸墨水屏物理刷新需要时间，刚发完 `open2` 立刻截屏会拿到翻页前的旧画面。`schedulePostTurnSync` 会先轮询 `/viewer/status/current_viewing` 确认设备页码已到位，再拉取 `/system/controls/screen_shot2?query=jpeg` 并比对上一帧 JPEG 数据是否已发生变化，配合 `pageTurnGeneration` 世代号丢弃过期任务。

### 5.3 续航与省电设计
- **空闲保活**：连接状态下每 12 秒（USB）或 30 秒（Wi‑Fi / 热点，让无线网卡保持 802.11 PSM 省电休眠）仅发一条约 200 字节的 `GET /viewer/status/current_viewing`，既检查在线又同步当前页；电量状态降频到每 3 分钟才刷新一次。
- **iOS 默认纯触控板模式**：手机端默认关闭翻页后拉取整屏 JPEG 截图，只发轻量的 `open2` 指令；App 退到后台时立即取消监控协程并断开连接。

---

## 6. 核心流程时序图

### 6.1 首次免触控 PIN 配对（USB）

```mermaid
sequenceDiagram
    autonumber
    actor User as 用户
    participant App as Paper Remote
    participant FW as LocalPortForwarder
    participant DP as 电子纸 (DPT-RP1)

    User->>App: 插上 USB，点击「通过 PIN 码配对」
    App->>DP: 串口写入 10B 切换指令 (CDC-ACM → CDC-ECM)
    App->>DP: 推导 / NDP 发现 fe80::%enX 地址
    App->>FW: 建立 127.0.0.1 → [fe80::%enX]:8080 转发
    App->>DP: PUT /register/cleanup
    App->>DP: POST /register/pin (M1: 获取 N1, Yb)
    App->>App: DH-2048 交换 + PBKDF2 派生 authKey / keyWrapKey
    App->>DP: POST /register/hash (M2: 提交 Ya)
    DP-->>User: 墨水屏自动显示 4 位 PIN 码
    DP-->>App: M3: 返回 eHash 承诺
    User->>App: 输入墨水屏上的 PIN 码
    App->>DP: POST /register/ca (M4: 提交 PIN 证明 rHash)
    DP-->>App: M5: 返回加密的 Es + ca.pem
    App->>App: 生成本地 RSA-2048 密钥对 + clientId
    App->>DP: POST /register (M6: 加密注册公钥)
    App->>DP: PUT /register/cleanup (收起屏幕 PIN 框)
    App->>App: 保存私钥至 Application Support/DigitalPaperRemote
    App->>DP: HTTPS :8443 登录 + 同步时钟 + 置 initialized_flag
```

### 6.2 日常连接与遥控翻页（USB / 家里 Wi‑Fi）

```mermaid
sequenceDiagram
    autonumber
    actor User as 用户
    participant App as Paper Remote (Mac / iPhone)
    participant FW as LocalPortForwarder
    participant DP as 电子纸 (DPT-RP1)

    User->>App: 打开 App（USB 已插线，或同处家里 Wi-Fi）
    App->>DP: 发现端点（USB fe80::%enX 或 Bonjour IPv4）
    App->>FW: 建立 :8080 与 :8443 本地端口转发
    App->>DP: GET /api_version (:8080 探活)
    App->>DP: GET /auth/nonce/{clientId} (:8443)
    DP-->>App: 返回随机 nonce
    App->>App: 本地私钥计算 RSA-SHA256(nonce)
    App->>DP: PUT /auth 提交签名
    DP-->>App: 204 + Set-Cookie 会话凭证
    App->>DP: GET /documents2 & /viewer/status/current_viewing
    User->>App: 点击选书 / 按空格或滑动翻页
    App->>DP: PUT /viewer/controls/open2 (document_id, page)
    opt 开启了屏幕自动镜像
        App->>DP: 确认页码到位后 GET /system/controls/screen_shot2?query=jpeg
        DP-->>App: 返回更新后的墨水屏帧
    end
```

### 6.3 户外 iPhone 个人热点离线控制

```mermaid
sequenceDiagram
    autonumber
    actor User as 用户
    participant iOS as iPhone (热点 + Paper Remote)
    participant DP as 电子纸 (已预存热点 Wi-Fi)

    User->>iOS: 开启 iPhone 个人热点（最大兼容性）
    User->>DP: 按顶部电源键唤醒电子纸
    DP->>iOS: 自动连入热点，分得 172.20.10.x 地址
    User->>iOS: 打开 Paper Remote
    iOS->>iOS: getifaddrs() 识别热点网桥 (如 bridge100)
    iOS->>DP: IP_BOUND_IF 绑定热点网卡，并发探测 172.20.10.2..14:8080
    DP-->>iOS: 命中 /api_version 与设备序列号
    iOS->>DP: HTTPS :8443 RSA 签名登录（纯本地链路，0 蜂窝流量）
    User->>iOS: 选书 / 跳目录 / 点按滑动翻页
    iOS->>DP: PUT /viewer/controls/open2
```

### 6.4 macOS Safari「打印直传」与冷启动排队（`DPTMacPDFPrintService`）

```mermaid
sequenceDiagram
    autonumber
    actor User as 用户
    participant Safari as Safari / 任意 Mac 应用
    participant macOS as macOS PrintCore (~/Library/PDF Services)
    participant App as Paper Remote (macOS)
    participant DP as 电子纸 (DPT-RP1)

    User->>Safari: 按 ⌘P → 左下角 PDF → Print PDF to Paper Remote
    Safari->>macOS: 渲染当前页面为临时 PDF 文件
    macOS->>App: 通过符号链接唤起 App 并传入临时 PDF URL
    App->>App: DPTIncomingPDFStager 立即拷贝至私有暂存目录并恢复标题
    alt App 尚未连接电子纸（冷启动或电子纸待机）
        App->>App: 加入 pendingIncomingPDFURLs 队列，发起自动连接
        User->>DP: （若待机）按电源键唤醒电子纸
        App->>DP: 自动完成 :8443 鉴权连接
    end
    App->>DP: POST /documents2 + PUT /documents/{id}/file 上传至 Received 文件夹
    App->>DP: PUT /viewer/controls/open2 (page = 1) 自动打开
    App->>App: 清理私有暂存文件，刷新书库与屏幕预览
```

---

## 7. 已知边界备忘：为什么不能在电脑画面上模拟任意坐标点击？

- **协议边界**：索尼原厂固件在 `:8080` / `:8443` 上只暴露了业务级 REST 接口（文档管理、`open2` 指定页码打开、截屏、Wi‑Fi、休眠/重启/关机等），**不存在注入底层触摸坐标 `(x, y)` 的接口**。Mac 端看到的墨水屏画面是静态/按需拉取的 JPEG/PNG 截图，因此鼠标左/右半区点击本质上是映射为 `open2` 的上一页/下一页请求，而不是点按电子纸原生系统菜单。
- **为什么不走刷机 / ADB 方案**：虽然社区存在破解固件开启 ADB + root 后通过 `/dev/input/event*` 或 `scrcpy` 注入触摸的做法，但刷机过程本身存在风险，且一旦在屏幕断触的机器上遇到需要点按屏幕确认的恢复步骤就会彻底卡死。因此本工程坚持**零刷机、零固件修改**，完全在原厂官方本地协议内把日常阅读与设置闭环跑通。
