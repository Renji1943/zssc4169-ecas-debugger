# ZSSC4169 ECAS 3.5M 信号链模型与实板调试程序 v3.0

Renesas ZSSC4169D-14 (ECAS 3.5M) 的 MATLAB 信号链建模 + 真板调试 GUI。
只读访问 SSC-CB (COM3, 19200 8N1)，读取 NVM / Shadow / Output Memory，
并与 ECAS XML 配置文件默认值逐项对照。

## 功能

- **离线仿真**：输入桥路 ΔV / 温度，计算完整中间变量链 → FB OP / SENT FC1 LSB
- **实板读取**：RAM 输出内存 (0x00–0x7F)、NVM 配置页 (0x000–0x3FF)、Shadow RAM
- **配置文件对照**：导入 ECAS 产品 XML，RAM / NVM 表新增「配置文件默认」列，差异标 `≠`
- **实板对比调试**：用芯片 Data0 解码出的实板标定系数回代，与 XML 系数对照
- **校准项页**：外部温度 / 片内温度 / 全桥 / 半桥 / 桥路共模 5 个通道，各占一个子页签；
  每项显示 PGA 增益、量程平移、原始 mV / 电压 / °C、配置文件值 | 产品内部值双列对照
- **GUI 设置持久化**：窗口位置 / 大小 / 字号 / 当前页签 / 配置文件路径保存到 `gui_settings.json`
- **版本日志**：`VERSION_LOG.md`，GUI 顶部可查看

## 目录

```
src/     MATLAB 源码 (29 个 .m)
exe/     Windows 独立程序 ZSSC4169_ECAS_v3.exe + 说明
docs/    VERSION_LOG.md、真板校准核验.txt、gui_settings.json
```

## 运行 EXE

1. 安装 **MATLAB Runtime R2025b**（否则 exe 无法启动）
   - 下载：https://www.mathworks.com/products/compiler/mcr/index.html
2. 直接运行 `exe/ZSSC4169_ECAS_v3.exe`
3. 顶部「连接芯片」默认 COM3；连上后显示产品码 / NVM ID

配置文件路径写死为本机 D 盘 ECAS 目录（`zssc4169_ecas_gui.m` 中的 `cfgRoot`），
在其他机器上需改成自己的路径，或用「浏览其他文件...」导入。

## 运行源码

需要 MATLAB R2025b + MATLAB Compiler（仅打包 exe 时需要，运行源码不需要）：

```matlab
cd src
zssc4169_ecas_gui
```

## 重新打包 EXE

```matlab
mcc -e -N zssc4169_ecas_gui -d exe -o ZSSC4169_ECAS_v3
```

## 版本

- **v3.0 (2026-12-23)**：校准页 + GUI 设置持久化 + 版本日志 + 配置/产品分列
  - 后续迭代修正：连接按钮遮挡、量程码移位、输入面板改页签、校准页改子页签切换
- 变更明细见 `docs/VERSION_LOG.md`

## 硬件地址依据

Configuration Description `ZSSC4169 - 0500 -14-Config-Descript_配置描述_MAN_20180119.pdf`。
未使用 2025 Functional Description。
