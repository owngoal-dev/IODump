# IODump

![IODump Banner](Documents/Site/banner.png)

**IODump** 用于从真实 iOS 设备（iOS 15.0 及以上）导出已脱敏的 Apple `IODeviceTree`（`.iotd`）归档，便于硬件与固件分析。

[English](README.md)

## 为什么使用 `.iotd`？

IPSW 中的静态 `DeviceTree` 只是一份模板，许多关键硬件属性由 iBoot 在真机启动时依据芯片熔丝与主板探测动态写入。**IODump** 从运行中的真机采集 `IODeviceTree`，自动清除所有单机隐私字段并生成完整的脱敏审计清单，最终导出标准 UTF-8 XML Property List 格式的 `.iotd` 文件，可直接兼容 `ioreg -a -l -p IODeviceTree` 相关工具链。

导出文件名默认包含机型、主板代号与精确的 iOS Build 号，例如：

```
iPhone15,2_D73AP_18.6.2_22G100.iotd
```

## 隐私脱敏

在任何数据离开设备之前，**IODump** 都会执行两阶段脱敏，并可在 **隐私脱敏清单** 页面逐条核查被移除的字段：

1. **规则脱敏**
   - 完整移除 `/options`（NVRAM）下的全部属性（含查找令牌、启动卷、用户偏好、Nonce 等）
   - 设备与硬件组件序列号（`serial-number`、`IOPlatformSerialNumber`、`mlb-serial-number` 及各模组序列号）
   - 唯一硬件标识（`unique-chip-id` / `ECID`、`die-id`、`IOPlatformUUID`、`unique-device-id-string`、`boot-uuid`、`apfs-preboot-uuid`、`boot-objects-path`）
   - 网络 MAC 地址（`mac-address-*`、`local-mac-address`、`bt-address`、`wifi-address`）
   - 蜂窝网络标识（`imei`、`meid`、`iccid`、`baseband-*`）
   - Nonce、随机种子、熵、票据与原始 SysCfg 数据块（`random-seed`、`cl4-entropy`、`boot-nonce`、`ap-nonce`、`sep-nonce`、`BNCH`、`snon`、`syscfg-v2-data`、`boot-args`）
2. **纵深指纹扫描**
   - 在规则移除前先在内存中提取本机序列号、UUID、ECID、MAC 地址的字节与文本指纹，随后扫描全部剩余属性值，清除隐藏在未知二进制块中的副本。

原始隐私数据绝不落盘。通过按需 root 后台服务（`iodumpd`）采集时，脱敏后的 `.iotd` 经由立即 `unlink` 的 `0600` 匿名文件描述符通过 XPC 传回 App。

## 安装方式

同一份二进制适配全部包装形态，运行时自动选择后端：

| 安装包 | 适用环境 | 说明 |
| --- | --- | --- |
| `wiki.qaq.iodump_<ver>_iphoneos-arm64e.deb` | RootHide | 通过你偏好的包管理器安装。含 `IODump.app`、按需 root `iodumpd` 与 `/usr/bin/iodump`。 |
| `wiki.qaq.iodump_<ver>_iphoneos-arm64.deb` | Rootless (`/var/jb`) | 通过你偏好的包管理器安装。含 `IODump.app`、按需 root `iodumpd` 与 `/var/jb/usr/bin/iodump`。 |
| `IODump_<ver>.tipa` | TrollStore | 免沙盒纯 App 包，无后台守护进程，进程内直接采集完整设备树。 |
| `IODump_<ver>.ipa` | 普通自签侧载 | 零私有权限，可使用个人证书直接签名安装；普通沙盒下部分受限属性可能被系统隐藏。 |

## 命令行用法

安装 `.deb` 后可直接在终端使用 `iodump`：

```sh
iodump dump                         # 在当前目录导出已脱敏的 .iotd 文件
iodump dump -o out.iotd --audit     # 导出并打印全部已移除的隐私字段
iodump inspect out.iotd             # 查看元信息与关键硬件节点覆盖度
iodump verify out.iotd              # 校验 XML 格式并确认无敏感键残留
```

## 本地构建

```sh
make harness     # 在 macOS 上运行 IODumpKit 单元测试
make check       # 运行 checklist、最低系统版本、无障碍、SF Symbols 与仓库不变量检查
make packages    # 编译并校验 roothide .deb、rootless .deb、.tipa 与 .ipa
```

## 许可证

MIT License — 详见 [LICENSE](LICENSE)。
