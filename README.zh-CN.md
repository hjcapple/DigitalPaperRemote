# Paper Remote

[English](README.md) | **简体中文**

适用于索尼电子纸（**Sony DPT-RP1 / DPT-CP1**）的原生 **macOS** 与 **iOS** 遥控阅读及书库管理客户端。

> **非官方开源项目。** 与索尼公司（Sony Corporation）无隶属、授权或背书关系。“Sony”与“Digital Paper”均为其各自权利人的商标，使用风险自担。

---

## 为什么做这个工具

老款 Sony DPT-RP1 / DPT-CP1 常见的硬件通病是**电容触控层失灵 / 断触**，而 13.3 寸 / 10.3 寸墨水屏本身显示依然完好清晰。即便以前有索尼官方 *Digital Paper App*（现已停止服务），也只能传文件、不支持远程打开书和翻页，一旦触控坏掉，机器就无法正常看书。

**Paper Remote 让触控失灵的索尼电子纸恢复日常阅读**（触控正常的设备同样可用作轻量、原生的客户端）：

- **远程打开书、远程翻页**：从书库选择 PDF 在电子纸上打开、按章节跳转、用 Mac 或 iPhone 翻页，全程无需触碰墨水屏。
- **无需刷机或破解固件**：直接在原厂固件上使用，不改动电子纸系统，无变砖风险。
- **首次插线配置，之后全程无线**：电子纸尚未配置 Wi‑Fi 时，只需首次用 **USB 数据线连接一次 Mac** 完成配对并写入 Wi‑Fi；保存后即可拔掉数据线，Mac 和 iPhone 均可直接走 Wi‑Fi 连接。
- **居家、书桌与外出全覆盖**：平时在家有 Wi‑Fi 时，无需开电脑，直接拿 **iPhone** 在沙发或床头选书翻页；书桌前可用 **Mac**；外出无 Wi‑Fi 时可连 **iPhone 个人热点** 遥控（纯本地连接，零蜂窝流量）。

> **适用前提：** 针对故障设备，仅适用于**屏幕触控失灵，但机器内部系统完好、能正常开机显示，且用带数据传输功能的 USB 线可被电脑正常识别**的情况（触控正常的机器也可直接使用）。若存在不开机、卡开机画面或 USB 口损坏等故障则无法连接。

---

## 界面截图

<p align="center">
  <img src="docs/screenshots/macos.jpg" width="900" alt="Paper Remote macOS 界面 — 左侧书库、中间墨水屏阅读视图与悬浮翻页器">
</p>
<p align="center"><i>macOS — 书库、墨水屏阅读视图与悬浮翻页器</i></p>

<p align="center">
  <img src="docs/screenshots/ios-library.jpg" width="260" alt="Paper Remote iPhone 界面 — 电子纸书库">&nbsp;&nbsp;&nbsp;&nbsp;<img src="docs/screenshots/ios-reader.jpg" width="260" alt="Paper Remote iPhone 界面 — 触控翻页遥控">
</p>
<p align="center"><i>iPhone — 书库（左）与触控翻页遥控（右）</i></p>

---

## 功能特性

### 阅读、翻页与书库
- **远程开书与翻页**：从书库选书并在电子纸上打开，远程翻页；支持从左到右、从右到左（漫画）翻页方向，以及 `1` / `2` / `5` 页步长。
- **macOS**：支持墨水屏实时镜像、鼠标点击/滚轮/键盘（空格、方向键、`J`/`K`、`Home`/`End`）翻页，以及不抢焦点的悬浮 **Page Turner** 迷你翻页器。
- **iOS**：点按或滑动即可翻页，家里 Wi‑Fi 或外出个人热点下都可使用。
- **PDF 目录跳转**：支持按 PDF 章节目录快速跳页。
- **书库管理与 Mac 打印直传**：浏览多级文件夹，上传/下载、重命名、移动、新建文件夹与删除；macOS 下在 Safari、预览等任意应用中按 `⌘P` → **PDF** → **Print PDF to Paper Remote**，即可把网页或文档直接发到电子纸打开。

### 配对、连接与设备设置
- **免触控 PIN 码配对**：输入墨水屏上显示的 PIN 码即可完成配对；导出 `.dptkey` 备份文件即可在 Mac 与 iPhone 间同步密钥，免重复配对。
- **USB / Wi‑Fi / 个人热点**：支持通过 USB、家里/办公室 Wi‑Fi 或 iPhone 个人热点连接（热点仅走本地连接，不消耗蜂窝流量）。
- **设备与 Wi‑Fi 管理**：查看电量、存储与固件状态，添加、编辑、重连或删除已保存的 Wi‑Fi，设置自动休眠时长、同步时间、修改机主名称，以及远程休眠 / 重启 / 关机。
- **多语言**：简体中文、繁體中文、English。

---

## 快速上手

> **首次连接说明：** 电子纸尚未配置 Wi‑Fi 时，需要先用 **USB 数据线连接一次 Mac** 完成配对并写入 Wi‑Fi；保存后即可拔掉数据线，后续全部走无线连接。

1. **USB 首次配对（Mac）**：按电源键唤醒电子纸并连上 Mac，打开 **设置（`⌘,`）→ 配对与备份 → 通过 PIN 码配对…**，输入墨水屏上显示的 PIN 码。
2. **写入 Wi‑Fi 并同步密钥**：在 **设置 → Wi‑Fi** 开启 Wi‑Fi 并添加家里 Wi‑Fi（如需外出使用，可在 iPhone **设置 → 个人热点** 中开启 **最大兼容性** 后一并预存）。导出 `.dptkey` 并通过 AirDrop 发到 iPhone 导入，随后即可拔掉数据线。
3. **日常阅读**：
   - **平时在家 / 办公室（iPhone 连 Wi‑Fi）**：不必开电脑，唤醒电子纸后直接打开手机端 Paper Remote 选书、跳目录、滑动翻页或传 PDF。
   - **在书桌前（Mac 连 Wi‑Fi 或 USB）**：管理书库、用鼠标/键盘/迷你翻页器阅读，或在 Safari 按 `⌘P` → **PDF** → **Print PDF to Paper Remote** 直接把网页印到电子纸上。
   - **外出无 Wi‑Fi（iPhone 个人热点）**：打开手机个人热点并唤醒电子纸，设备自动连上后即可离线遥控。

---

## 环境要求与编译

| 平台 | 最低要求 |
| --- | --- |
| macOS | 12.0+（Monterey，支持 Intel 和 Apple 芯片） |
| iOS / iPadOS | 17.0+ |
| Xcode | 26+（仅从源码编译时需要） |
| 适用设备 | Sony DPT-RP1 / DPT-CP1 |

如果使用 macOS Monterey，请在能运行 Xcode 26 或更高版本的 Mac 上编译，再将 `DigitalPaperRemote.app` 复制到 Monterey 的 Mac 上。运行 App 不需要安装 Xcode。

1. 用 Xcode 打开 `DigitalPaperRemote.xcodeproj`。
2. 选择 **DigitalPaperRemote** Scheme，目标选择 **My Mac** 或 **iPhone / iPad**。
   *（安装到 iPhone / iPad 真机时，请在 Xcode 的 **Signing & Capabilities → Team** 中切换为你自己的 Apple ID。）*
3. 按 `⌘R` 编译运行。

---

## 安全与致谢

- 配对备份文件（`.dptkey`）可让同一局域网内的人控制已配对的电子纸，请当密码保管，切勿提交到仓库或公开分享。
- 感谢开源社区对这类设备使用方法的长期记录与分享，特别是 [janten/dpt-rp1-py](https://github.com/janten/dpt-rp1-py)。

## 开源许可

[MIT](LICENSE) © 2026 hjcapple
