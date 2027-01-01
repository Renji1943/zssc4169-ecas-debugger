function fig = zssc4169_ecas_gui()
%ZSSC4169_ECAS_GUI  ZSSC4169D-14 (ECAS 3.5M) 模型与实板调试 GUI  v3.2
%
%   功能:
%     ① 离线仿真: 输入桥路 mV / 温度, 计算完整中间变量链 -> FB OP / SENT FC1 LSB
%     ② 实板读取 (SSC-CB COM3, 19200 8N1, 只读):
%          - RAM 输出内存 Output Memory 0x00~0x7F   (OWI 52 2A, 128 字, 触发测量后读取)
%          - NVM 配置页 0x000~0x3FF (16 页 x64 字)  (OWI 52 26, 大端; 0x280 仅前16字; 0x400 保留页 NACK)
%          - Shadow RAM 配置页 0x000~0x28F         (OWI 52 22; 0x000 为 RAM 专用 Out0)
%        NVM / Shadow 页签支持 "读取当前页" 与 "读取全部页", 并可导出瑞萨 memDump 格式 .ini
%     ③ 实板对比: 读实时链路并用芯片 Data0 解码出的实板标定系数回代, 与 XML 系数对照
%     ④ 运行日志: 全流程写入 <程序目录>/logs/zssc4169_ecas_*.log, 并在 "运行日志" 页显示
%     ⑤ 不连芯片时, 各读取按钮使用产品 XML 与模型结果生成 "离线仿真" 数据
%     ⑥ 配置文件导入 (v2.0): 顶部工具栏可选择/导入 ECAS 产品 XML, RAM 表与 NVM 表新增
%        "配置文件默认" 列, 与芯片实测值逐字对比 (≠ 标记), NVM 页信息栏给出差异字数
%     ⑦ 校准页 (v3.0): 外部温度 / 片内温度 / 全桥 / 半桥 / 桥路共模 五个大框, 每框单列
%        PGA 增益、量程平移 (含中间值与中间寄存器码)、原始 mV / 电压 / °C, 以及逐配置项的
%        "配置文件值 | 产品内部值" 双列对照 (含寄存器地址); 本页可单独清零
%     ⑧ GUI 设置 (v3.0): 顶部"保存 GUI 设置"把窗口位置/大小、界面字号、当前页签写入本地
%        gui_settings.json, 启动自动恢复; "版本日志"按钮查看 VERSION_LOG.md
%     ⑨ 配置文件显式读取 (v3.0): 切换下拉框或清零后清除已载入配置, 需点"读取配置文件"才解析
%
%   启动:  fig = zssc4169_ecas_gui();

% ---------------- 初始化 ----------------
V    = zssc4169_ecas_version();
try
    zssc4169_ecas_log('init');
catch ME
    fprintf('日志初始化失败: %s\n', ME.message);
end
zssc4169_ecas_log('info', 'SYS', '%s 启动', V.full);

cfg  = zssc4169_ecas_config();
defs = zssc4169_ecas_addrdefs();
hw   = [];                       % zssc4169_ecas_hw 句柄
hwCfg = [];                      % 实板 Data0 解码后的 Config (连接期间缓存)
hwCfgInfo = [];
hwDesc = '';                     % 连接时读到的 产品码/NVM ID/IC 状态
srcTag = '离线仿真';

% ---------------- v2.0: 可导入的 ECAS 产品配置文件 ----------------
%   配置文件路径与显示名 (可浏览其它 XML); 解析结果见 zssc4169_ecas_xmlcfg
cfgRoot = 'D:\001_ASIC\004_Renesas\100_41 Series_IC Configuration\002_4169\';
cfgLabels = { 'ECAS3.5M_20241024 (生产 ELTEK)', ...
              'ECAS3.5M_20260205 250bar (BSC 样品)', ...
              'PS200_20261106 (PS200)' };
cfgPaths  = { [cfgRoot '001_ECAS_Production_ELTEK\ZSSC4169_0500_14_v1.3_ECAS3.5M_20241024.xml'], ...
              [cfgRoot '003_ELTEK BSC_Samples\ZSSC4169_0500_14_v1.3_ECAS3.5M_20260205(250bar-Zhou)_202600306.xml'], ...
              [cfgRoot '004_PS200\ZSSC4169_0500_14_v1.3_PS200_20261106.xml'] };
defCfgPath = cfgPaths{2};        % 默认配置文件: 250bar XML
xmlCfg    = [];                  % 当前导入的配置文件 (zssc4169_ecas_xmlcfg 结果)
iniCfg    = [];                  % v3.1: 导入 INI 的配置文件视图 (.nvm/.ram/.label), 只填配置文件列
curCfgKey = '';                  % 当前载入的配置文件路径
cfgPending = false;              % v3.0: 配置文件"待读取"标记 (切换下拉框 / 清零后置 true,
                                  %       必须点顶部"读取配置文件"才真正解析)
calibXml  = [];                  % v3.0: 校准页数据源 —— 配置文件 (XML)
calibChip = [];                  % v3.0: 校准页数据源 —— 产品内部 (实板)
fontBase  = {};                  % v3.0: 各组件基准字号 {handle, size} (供字号缩放按比例还原)
lastFigW  = 0;                   % v3.0: 上一次记录的窗口宽 (定时器比对用)
lastFigH  = 0;
resizeTimer = [];                % v3.0: 窗口尺寸侦测定时器

% 默认输入: 25°C 下 ΔV=32.818mV -> out≈2.36 bar, FB OP≈774, FC1≈193 (与 CSV 实测 774/193 一致)
%   aPGA=25.0 (= Meas 0x207 = 0x8640: 增益码 9HEX), rsADC=0.0625 (码 0HEX)
defVin  = 32.818;
defTemp = 25.0;
% 温度补偿源: 'ext'=外部二极管 (0x03 T_ext raw -> ExtT -> 0x25 T_ext, 本板 NVM 0x16F CondTempSource=0x30)
%             'int'=芯片内部 PTAT (0x02 T_int raw -> IcT -> 0x23 T_int)
tempSrc = 'ext';
% v3.2: 输入/计算链页 计算对象: 'fb' = 全桥 BR1 压力 (原链); 'hb' = 半桥 FS_BRSCM 正/负电压 (相对底部 BOT)
calcMode = 'fb';
simFB_AZ = 0;   % 从芯片读入时记录的 FB 自动归零 (0x04), 离线模型 p=(FB_raw-FB_AZ)/2^15
simFB_raw = []; % 从芯片读入的 FB 原始值 (0x01), 精确回代用; 手动编辑 ΔV 时清空
[defTraw, okDefTraw] = zssc4169_ecas_temp_inv(defTemp, cfg.channels.ExtT);
if ~okDefTraw, defTraw = 17341; end

% 页表 / 区域定义
nPages        = size(defs.pages, 1);
nvmBases      = (0:15) * 64;                          % 0x000..0x3C0 共 16 个可读 NVM 页
shadowIdx     = find(cell2mat(defs.pages(:,1)) <= 0x280)';   % 1..11 (0x000..0x280)
shadowBases   = cell2mat(defs.pages(shadowIdx, 1))';
pageItemsAll  = cell(1, nPages);
for k = 1:nPages
    pageItemsAll{k} = sprintf('0x%03X  %s — %s', defs.pages{k,1}, defs.pages{k,2}, defs.pages{k,3});
end
shadowItems   = pageItemsAll(shadowIdx);
curBase       = 512;                            % 默认 Meas 页 (0x200; 用十进制避免 MATLAB 把 0x200 解析成 uint16)

% 读取缓存 (嵌套函数共享)
nvmStore    = struct('pages', {cell(1, nPages)},    'ok', false(1, nPages),    'allRead', false, 'time', '', 'mode', '');
shadowStore = struct('pages', {cell(1, numel(shadowIdx))}, 'ok', false(1, numel(shadowIdx)), 'allRead', false, 'time', '', 'mode', '');
cache       = struct('ram', [], 'ramMode', '');
selRamRow   = 1;                        % v3.1: 当前选中的 RAM 表行 (跳转按钮用)
selNvmRow   = 1;                        % v3.1: 当前选中的 NVM/Shadow 表行
selCalibCh  = 1;                        % v3.1: 当前选中的校准通道号
selCalibRow = 1;                        % v3.1: 当前选中的校准配置项行

ss   = get(0,'ScreenSize');
figW = max(1360, min(1800, ss(3)-60));        % 随屏幕自适应, 保证列宽算得下
figH = max(780, min(940,  ss(4)-80));

% ---------------- v3.0: GUI 设置 (窗口位置/大小 + 界面字号) ----------------
guiSet   = zssc4169_ecas_guiset('load');
fontScale = guiSet.fontScale;
if ~isfinite(fontScale) || fontScale < 0.7 || fontScale > 2.0, fontScale = 1.0; end
figPos = [30 max(20, ss(4)-figH-30) figW figH];
if numel(guiSet.pos) == 4 && all(isfinite(guiSet.pos)) ...
        && guiSet.pos(3) >= 1000 && guiSet.pos(4) >= 600
    % 还原上次"保存 GUI 设置"写入的窗口大小与位置 (不超出当前屏幕)
    p0 = guiSet.pos;
    p0(3) = min(p0(3), ss(3));      % 宽度不超过屏幕
    p0(4) = min(p0(4), ss(4));      % 高度不超过屏幕
    if p0(1) + p0(3) > ss(3), p0(1) = max(0, ss(3) - p0(3)); end
    if p0(2) + p0(4) > ss(4), p0(2) = max(0, ss(4) - p0(4)); end
    figPos = p0;  figW = p0(3);  figH = p0(4);
end

fig = uifigure('Name', sprintf('ZSSC4169D-14  ECAS 3.5M 信号链模型 & 实板调试台  %s', V.versionTag), ...
    'Position', figPos, 'Color', [1 1 1], 'Theme', 'light');   % v3.1/v3.2: 固定浅色主题
%   注: 编译后的独立 EXE 默认跟随系统主题 (Windows 深色 -> 深色标题栏/页签/按钮),
%   而 MATLAB 桌面默认浅色; 必须显式 Theme='light' 才能让 EXE 与源码运行外观一致。
fig.CloseRequestFcn = @onClose;
% 注: uifigure 的 SizeChangedFcn 在 AutoResizeChildren='on' (默认) 时不触发,
%     故改用定时器侦测窗口尺寸变化, 重新折行与重算列宽 (见 onPollResize)。

% ---------- 布局宽度预算 (供各表列宽/折行共用) ----------
LEFT_W  = max(460, min(560, figW-880));   % 左侧输入+中间变量面板宽
RIGHT_W = figW - 20 - LEFT_W - 8;         % 主区右栏 (选项卡) 宽
TBL_W   = RIGHT_W - 18;                   % 表格实际可用宽 (扣掉 tabgroup/grid 内边距)
RAM_FIX = [48 132 66 66 92];              % RAM 表前 5 列固定宽
NVM_FIX = [48 330 62 62 92];              % NVM 表前 5 列固定宽
CMP_FIX = [176 150 150];                  % 实板对比表前 3 列固定宽
RES_FIX = [366 116 104];                  % 中间变量表前 3 列固定宽 (变量列加宽, 保证单行完整显示)
CALIB_FIX = [62 74 95 95 104];            % 校准页表 5 列基准宽 (项目/地址/配置值/产品值/中间值)
calibCols = CALIB_FIX;                   % 校准页表实际列宽 (随窗口宽度更新)
% v3.2: 数值来源配色 —— 固定校准/配置参数=偏黄, 实时变动/ADC 原始值=绿, 计算结果=偏灰
COL_CFG  = [1.00 0.96 0.80];
COL_RAW  = [0.86 0.98 0.89];
COL_CALC = [0.90 0.90 0.90];
RAM_DESC_W = max(240, TBL_W - sum(RAM_FIX) - 24);
NVM_DESC_W = max(200, TBL_W - sum(NVM_FIX) - 24);
CMP_DESC_W = max(260, TBL_W - sum(CMP_FIX) - 24);
RES_W      = max(900, figW - 60);         % 输入/计算链页已占满主区全宽
RES_DESC_W = RES_W - sum(RES_FIX) - 24;

root = uigridlayout(fig,[2 1]);
root.RowHeight   = {104,'1x'};
root.Padding     = [10 8 10 8];
root.RowSpacing  = 8;

% ====================== 顶部工具栏 (v3.0: 拆成两行) ======================
% 注意: 必须用 2 行 uigridlayout 作容器。若用 uipanel 直接挂两个 uigridlayout,
%       uipanel 不会自动分行, 两个 grid 都撑满 panel 且互相重叠, 后建的 tgTop2
%       会把第一行(连接芯片/断开/清零)完全盖住 —— 按钮明明存在却点不到。
top = uigridlayout(root,[2 1]);
top.RowHeight = {52,52};
top.Padding = [0 0 0 0];
top.RowSpacing = 0;
top.BackgroundColor = [1 1 1];
tgTop1 = uigridlayout(top,[1 8]);
tgTop2 = uigridlayout(top,[1 12]);
tgTop1.ColumnWidth = {104,76,88,64,104,66,'1x',150};
tgTop2.ColumnWidth = {66,270,104,120,40,72,110,92,68,'1x',100,110};
tgTop1.Padding = [12 4 12 4];
tgTop2.Padding = [12 4 12 4];
tgTop1.ColumnSpacing = 6;
tgTop2.ColumnSpacing = 6;

lampLabel = uilabel(tgTop1,'Text','● 未连接','FontName','Microsoft YaHei', ...
    'FontSize',13,'FontWeight','bold','FontColor',[0.55 0.55 0.55]);
% v3.2: COM 口由输入框改为下拉框: 启动自动扫描本机可用串口, 默认 COM3, 可随"保存 GUI 设置"本地保存
portDef0 = 'COM3';
try
    if isfield(guiSet,'port') && ischar(guiSet.port) && ~isempty(guiSet.port) && all(guiSet.port >= 32)
        portDef0 = strtrim(guiSet.port);
    end
catch
end
portItems0 = sortComPorts(unique([scanComPorts(), {'COM3', portDef0}], 'stable'));
portEdit = uidropdown(tgTop1,'Items',portItems0,'Value',portDef0,'FontName','Consolas', ...
    'FontSize',12,'Tooltip','本机可用串口 (启动自动扫描; 连接失败/断开时重新扫描); 默认 COM3, 可随"保存 GUI 设置"保存');
btnConnect = uibutton(tgTop1,'push','Text','连接芯片','FontName','Microsoft YaHei', ...
    'FontSize',12,'BackgroundColor',[0.12 0.37 0.68],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onConnect);
btnDisconnect = uibutton(tgTop1,'push','Text','断开','FontName','Microsoft YaHei', ...
    'FontSize',12,'Enable','off','ButtonPushedFcn',@onDisconnect);
btnClearAll = uibutton(tgTop1,'push','Text','清零 (清空读数)','FontName','Microsoft YaHei', ...
    'FontSize',12,'BackgroundColor',[0.62 0.30 0.16],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onClearAll);
verLabel = uilabel(tgTop1,'Text',V.versionTag,'FontName','Consolas','FontSize',12, ...
    'FontWeight','bold','FontColor',[0.12 0.37 0.68],'HorizontalAlignment','center');
infoLabel = uilabel(tgTop1,'Text','就绪','FontName','Microsoft YaHei', ...
    'FontSize',12,'FontColor',[0.25 0.3 0.36]);
srcLabel = uilabel(tgTop1,'Text','来源: 离线仿真','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontColor',[0.2 0.45 0.3],'HorizontalAlignment','right');

uilabel(tgTop2,'Text','配置文件:','FontName','Microsoft YaHei','FontSize',12, ...
    'FontColor',[0.25 0.3 0.36],'HorizontalAlignment','right');
ddCfgFile = uidropdown(tgTop2,'Items',[cfgLabels, {'浏览其他文件...'}], ...
    'ItemsData',[cfgPaths, {''}],'Value',defCfgPath, ...
    'FontName','Microsoft YaHei','FontSize',11,'ValueChangedFcn',@onCfgFileChanged);
btnReadCfg = uibutton(tgTop2,'push','Text','读取配置文件','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontWeight','bold','BackgroundColor',[0.08 0.5 0.36],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onReadCfgFile);
cfgStatLbl = uilabel(tgTop2,'Text','未载入','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.45 0.5 0.55],'HorizontalAlignment','left');
uilabel(tgTop2,'Text','字号:','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.25 0.3 0.36],'HorizontalAlignment','right');
edFontScale = uieditfield(tgTop2,'numeric','Value',fontScale,'FontName','Consolas', ...
    'FontSize',11,'Limits',[0.7 2.0],'RoundFractionalValues','off','ValueDisplayFormat','%.2f', ...
    'ValueChangedFcn',@onFontScaleChanged);
btnSaveGui = uibutton(tgTop2,'push','Text','保存 GUI 设置','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onSaveGuiSettings);
btnVerLog = uibutton(tgTop2,'push','Text','版本日志','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onShowVersionLog);
uilabel(tgTop2,'Text','INI 文件:','FontName','Microsoft YaHei','FontSize',12, ...
    'FontColor',[0.25 0.3 0.36],'HorizontalAlignment','right');
iniPath0 = '';
try
    if isfield(guiSet,'iniFile') && ischar(guiSet.iniFile) ...
            && ~isempty(guiSet.iniFile) && all(guiSet.iniFile >= 32) ...
            && exist(guiSet.iniFile,'file') == 2
        iniPath0 = guiSet.iniFile;
    end
catch
end
edIniFile = uieditfield(tgTop2,'text','Value',iniPath0,'FontName','Consolas', ...
    'FontSize',11,'Tooltip','输入 .ini 路径；为空时点按钮浏览选择', ...
    'ValueChangedFcn',@(~,~) onIniPathEdited());
btnImportIni = uibutton(tgTop2,'push','Text','导入INI文件','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontWeight','bold','BackgroundColor',[0.08 0.5 0.36],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onImportIni);
iniStatLbl = uilabel(tgTop2,'Text','未导入','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.45 0.5 0.55],'HorizontalAlignment','left');

% ====================== 主体 (v3.1: 输入面板改为页签, 主区全宽) ======================
%   原布局为 [左: 输入面板 | 右: tabgroup]。现把输入面板移入 tabgroup 的最后一个页签,
%   主区只留 tabgroup 一列, 其它页签(尤其校准页 5 个大框)得以用满全宽。
main = uigridlayout(root,[1 1]);
main.ColumnWidth = {'1x'};
main.ColumnSpacing = 8;
main.Padding = [0 0 0 0];

% ---------------------- 选项卡容器 (须先于输入面板创建) ----------------------
tabs = uitabgroup(main);

% ---------------------- 输入 / 计算链 页签 (v3.1: 从常驻左栏移入) ----------------------
%   放在最后一位, 保持原有 6 个页签的索引不变 (lastTab 兼容)。
tabInput = uitab(tabs,'Title','  输入 / 计算链  ');
ilg = uigridlayout(tabInput,[1 1]);
ilg.Padding = [8 8 8 8];

% ---------------------- 输入面板: 输入 + 计算链 ----------------------
left = uipanel(ilg,'Title','① 输入  →  ② 中间变量  →  ③ 输出 LSB', ...
    'FontName','Microsoft YaHei','FontSize',12,'FontWeight','bold', ...
    'BackgroundColor',[1 1 1],'ForegroundColor',[0.12 0.33 0.62]);
left.Layout.Row = 1; left.Layout.Column = 1;
lg = uigridlayout(left,[8 1]);   % v3.2: +参数来源栏 +半桥输入区 (按计算对象切换显隐)
lg.RowHeight = {34,22,156,0,36,40,'1x',86};   % 中间变量表随窗口伸缩, 底部提示固定
lg.Padding = [10 6 10 8];
lg.RowSpacing = 6;

% v3.2: 参数来源栏: 计算对象 (全桥/半桥) + 从配置文件/INI/实物导入 + 自行输入 + 清零本页
srcbar = uigridlayout(lg,[1 7]);
srcbar.ColumnWidth = {170,118,104,104,84,88,'1x'};
srcbar.Padding = [0 0 0 0];
srcbar.ColumnSpacing = 6;
ddCalcMode = uidropdown(srcbar,'Items',{'全桥 BR1 压力','半桥 FS_BRSCM 正/负电压'}, ...
    'ItemsData',{'fb','hb'},'Value',calcMode,'FontName','Microsoft YaHei','FontSize',11, ...
    'ValueChangedFcn',@onCalcModeChanged);
btnSrcXml = uibutton(srcbar,'push','Text','从配置文件导入','FontName','Microsoft YaHei', ...
    'FontSize',11,'Tooltip','按当前计算对象读取 XML 配置文件参数 (全桥 0x207/0x16F; 半桥 0x205/0x249)', ...
    'ButtonPushedFcn',@onImportFromXml);
btnSrcIni = uibutton(srcbar,'push','Text','从 INI 导入','FontName','Microsoft YaHei', ...
    'FontSize',11,'Tooltip','从已导入的 INI (或顶部 INI 路径框) 读取配置参数', ...
    'ButtonPushedFcn',@onImportFromIni);
btnSrcHw = uibutton(srcbar,'push','Text','从实物导入','FontName','Microsoft YaHei', ...
    'FontSize',11,'Tooltip','从已连接芯片读取配置参数与测量 raw (全桥 0x207/0x16F + 0x01/0x04/温度; 半桥 0x205/0x249 + 0x00/0x0F/0x0E)', ...
    'ButtonPushedFcn',@onImportFromHw);
btnSrcManual = uibutton(srcbar,'push','Text','自行输入','FontName','Microsoft YaHei', ...
    'FontSize',11,'Tooltip','切换为手动输入: 直接编辑各数值框', ...
    'ButtonPushedFcn',@onManualInput);
btnClearPage = uibutton(srcbar,'push','Text','清零本页','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontWeight','bold','BackgroundColor',[0.78 0.24 0.14],'FontColor',[1 1 1], ...
    'Tooltip','只清零本页的输入与计算结果, 不影响 RAM/NVM/校准页与其它页签', ...
    'ButtonPushedFcn',@onClearPage);
lblSrc = uilabel(srcbar,'Text','参数来源: —','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.12 0.33 0.62],'HorizontalAlignment','left');

lbl1 = uilabel(lg,'Text','输入(离线仿真): 桥路 ΔV 与温度 (温度补偿源可选 外部 0x03 二极管 / 片内 0x02)', ...
    'FontName','Microsoft YaHei','FontSize',11,'FontColor',[0.3 0.35 0.4],'WordWrap','on');

ig = uigridlayout(lg,[5 4]);
ig.RowHeight = {28,28,28,28,26};
ig.ColumnWidth = {165,100,150,100};
ig.Padding = [0 0 0 0];
ig.ColumnSpacing = 6;
ig.RowSpacing = 4;

lblVin = uilabel(ig,'Text','桥路 ΔV (mV)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblVin.Layout.Row = 1; lblVin.Layout.Column = 1;
edVin = uieditfield(ig,'numeric','Value',defVin,'FontName','Consolas','FontSize',12, ...
    'Limits',[-2000 2000],'ValueDisplayFormat','%.4f','AllowEmpty','on','ValueChangedFcn',@onVinChanged);
edVin.Layout.Row = 1; edVin.Layout.Column = 2;
lblGain = uilabel(ig,'Text','aPGA (增益)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblGain.Layout.Row = 1; lblGain.Layout.Column = 3;
edGain = uieditfield(ig,'numeric','Value',cfg.adc.aPGA,'FontName','Consolas','FontSize',12, ...
    'Limits',[0.1 500],'ValueDisplayFormat','%.2f','AllowEmpty','on','ValueChangedFcn',@onAdcChanged);
edGain.Layout.Row = 1; edGain.Layout.Column = 4;

lblTempSrc = uilabel(ig,'Text','温度补偿源','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblTempSrc.Layout.Row = 2; lblTempSrc.Layout.Column = 1;
ddTempSrc = uidropdown(ig,'Items',{'外部温度 0x03 (外部二极管)','芯片内部 0x02 (PTAT)'}, ...
    'ItemsData',{'ext','int'},'Value',tempSrc,'FontName','Microsoft YaHei','FontSize',11, ...
    'ValueChangedFcn',@onTempSrcChanged);
ddTempSrc.Layout.Row = 2; ddTempSrc.Layout.Column = [2 3];

lblTraw = uilabel(ig,'Text','外部温度 0x03 (ADC)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblTraw.Layout.Row = 3; lblTraw.Layout.Column = 1;
edTraw = uieditfield(ig,'numeric','Value',defTraw,'FontName','Consolas','FontSize',12, ...
    'Limits',[0 32767],'RoundFractionalValues','on','ValueDisplayFormat','%.0f','AllowEmpty','on','ValueChangedFcn',@onTrawChanged);   % %.0f: 20143 不再显示成 2.014e+04
edTraw.Layout.Row = 3; edTraw.Layout.Column = 2;
lblRs = uilabel(ig,'Text','rsADC (量程平移)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblRs.Layout.Row = 3; lblRs.Layout.Column = 3;
edRs = uieditfield(ig,'numeric','Value',cfg.adc.rsADC,'FontName','Consolas','FontSize',12, ...
    'Limits',[0 0.5],'ValueDisplayFormat','%.4f','AllowEmpty','on','ValueChangedFcn',@onAdcChanged);
edRs.Layout.Row = 3; edRs.Layout.Column = 4;

lblTemp = uilabel(ig,'Text','温度 T (°C)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblTemp.Layout.Row = 4; lblTemp.Layout.Column = 1;
edTemp = uieditfield(ig,'numeric','Value',defTemp,'FontName','Consolas','FontSize',12, ...
    'Limits',[-80 250],'ValueDisplayFormat','%.2f','AllowEmpty','on','ValueChangedFcn',@onTempChanged);
edTemp.Layout.Row = 4; edTemp.Layout.Column = 2;

% 显式显示 FB_raw − FB_AZ 净计数 (从芯片读入后为实读 0x01/0x04; 手动 ΔV 模式 FB_AZ=0)
lblNet = uilabel(ig,'Text','FB_raw − FB_AZ = 净计数（从芯片读入后显示；手动 ΔV 模式 FB_AZ=0）', ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontWeight','bold','FontColor',[0.12 0.33 0.62], ...
    'HorizontalAlignment','left');
lblNet.Layout.Row = 5; lblNet.Layout.Column = [1 4];

% v3.2: 半桥输入区 (默认隐藏; 计算对象切到"半桥"时显示, 行高在 lg.RowHeight 中切换)
hbg = uigridlayout(lg,[4 4]);
hbg.RowHeight = {28,28,28,28};
hbg.ColumnWidth = {165,100,150,100};
hbg.Padding = [0 0 0 0];
hbg.ColumnSpacing = 6;
hbg.RowSpacing = 4;
hbg.Visible = 'off';

lblHbP = uilabel(hbg,'Text','半桥正 raw 0x00','FontName','Microsoft YaHei','FontSize',11,'HorizontalAlignment','right', ...
    'Tooltip','FS_BRSCM_p (RAM 0x00), sint16 有符号');
lblHbP.Layout.Row = 1; lblHbP.Layout.Column = 1;
edHbP = uieditfield(hbg,'numeric','Value',0,'FontName','Consolas','FontSize',12, ...
    'Limits',[-32768 32767],'RoundFractionalValues','on','ValueDisplayFormat','%.0f', ...
    'AllowEmpty','on','ValueChangedFcn',@onHbChanged);
edHbP.Layout.Row = 1; edHbP.Layout.Column = 2;
lblHbN = uilabel(hbg,'Text','半桥负 raw 0x0F','FontName','Microsoft YaHei','FontSize',11,'HorizontalAlignment','right', ...
    'Tooltip','FS_BRSCM_n (RAM 0x0F), sint16 有符号');
lblHbN.Layout.Row = 1; lblHbN.Layout.Column = 3;
edHbN = uieditfield(hbg,'numeric','Value',0,'FontName','Consolas','FontSize',12, ...
    'Limits',[-32768 32767],'RoundFractionalValues','on','ValueDisplayFormat','%.0f', ...
    'AllowEmpty','on','ValueChangedFcn',@onHbChanged);
edHbN.Layout.Row = 1; edHbN.Layout.Column = 4;

lblHbAz = uilabel(hbg,'Text','半桥归零 0x0E','FontName','Microsoft YaHei','FontSize',11,'HorizontalAlignment','right', ...
    'Tooltip','FS_BRSCM_AZ (RAM 0x0E), sint16 有符号');
lblHbAz.Layout.Row = 2; lblHbAz.Layout.Column = 1;
edHbAz = uieditfield(hbg,'numeric','Value',0,'FontName','Consolas','FontSize',12, ...
    'Limits',[-32768 32767],'RoundFractionalValues','on','ValueDisplayFormat','%.0f', ...
    'AllowEmpty','on','ValueChangedFcn',@onHbChanged);
edHbAz.Layout.Row = 2; edHbAz.Layout.Column = 2;
lblHbGain = uilabel(hbg,'Text','aPGA (0x205)','FontName','Microsoft YaHei','FontSize',11,'HorizontalAlignment','right', ...
    'Tooltip','MeasFsBrscmPGain [9:6] 半桥 PGA 增益');
lblHbGain.Layout.Row = 2; lblHbGain.Layout.Column = 3;
edHbGain = uieditfield(hbg,'numeric','Value',cfg.adc.aPGA,'FontName','Consolas','FontSize',12, ...
    'Limits',[0.1 500],'ValueDisplayFormat','%.2f','AllowEmpty','on','ValueChangedFcn',@onHbChanged);
edHbGain.Layout.Row = 2; edHbGain.Layout.Column = 4;

lblHbRs = uilabel(hbg,'Text','rsADC (0x205)','FontName','Microsoft YaHei','FontSize',11,'HorizontalAlignment','right', ...
    'Tooltip','MeasFsBrscmPRngsh [5:4] 半桥量程平移');
lblHbRs.Layout.Row = 3; lblHbRs.Layout.Column = 1;
edHbRs = uieditfield(hbg,'numeric','Value',cfg.adc.rsADC,'FontName','Consolas','FontSize',12, ...
    'Limits',[0 0.5],'ValueDisplayFormat','%.4f','AllowEmpty','on','ValueChangedFcn',@onHbChanged);
edHbRs.Layout.Row = 3; edHbRs.Layout.Column = 2;
lblVsens = uilabel(hbg,'Text','桥路激励 VSENS (V)','FontName','Microsoft YaHei','FontSize',11,'HorizontalAlignment','right');
lblVsens.Layout.Row = 3; lblVsens.Layout.Column = 3;
edVsens = uieditfield(hbg,'numeric','Value',cfg.adc.vsens_V,'FontName','Consolas','FontSize',12, ...
    'Limits',[0.5 10],'ValueDisplayFormat','%.2f','AllowEmpty','on','ValueChangedFcn',@onVsensChanged);
edVsens.Layout.Row = 3; edVsens.Layout.Column = 4;

lblHbVref = uilabel(hbg,'Text','参考 VAFEDACP (V)','FontName','Microsoft YaHei','FontSize',11,'HorizontalAlignment','right', ...
    'Tooltip','0x249 AfedacSet3 半桥参考电压 (Table 3)');
lblHbVref.Layout.Row = 4; lblHbVref.Layout.Column = 1;
edHbVref = uieditfield(hbg,'numeric','Value',2.4950,'FontName','Consolas','FontSize',12, ...
    'Limits',[0 10],'ValueDisplayFormat','%.4f','AllowEmpty','on','ValueChangedFcn',@onHbVrefChanged);
edHbVref.Layout.Row = 4; edHbVref.Layout.Column = 2;
lblHbPct = uilabel(hbg,'Text','参考占比 %','FontName','Microsoft YaHei','FontSize',11,'HorizontalAlignment','right', ...
    'Tooltip','0x249 Table 3 半桥参考占桥路供电百分比');
lblHbPct.Layout.Row = 4; lblHbPct.Layout.Column = 3;
edHbPct = uieditfield(hbg,'numeric','Value',49.90,'FontName','Consolas','FontSize',12, ...
    'Limits',[0 100],'ValueDisplayFormat','%.2f','AllowEmpty','on','ValueChangedFcn',@onHbPctChanged);
edHbPct.Layout.Row = 4; edHbPct.Layout.Column = 4;

bg = uigridlayout(lg,[1 2]);
bg.ColumnWidth = {190,'1x'};   % v3.2: 按钮改紧凑宽度, 不再横跨整行
bg.Padding = [0 0 0 0];
bg.ColumnSpacing = 6;
btnReadIn  = uibutton(bg,'push','Text','从芯片读全桥 raw','FontName','Microsoft YaHei', ...
    'FontSize',12,'ButtonPushedFcn',@onReadInputs);

% 结果大标签: [差分电压 mV] [SENT FC1] [SENT FC2]
sumGrid = uigridlayout(lg,[1 3]);
sumGrid.ColumnWidth = {'1x','1x','1x'};
sumGrid.Padding = [0 0 0 0];
sumGrid.ColumnSpacing = 6;
lblOP  = uilabel(sumGrid,'Text','差分电压 ΔV = — mV','FontName','Consolas','FontSize',16, ...
    'FontWeight','bold','FontColor',[0.12 0.33 0.62],'HorizontalAlignment','center', ...
    'BackgroundColor',[0.92 0.95 1.0]);
lblFC1 = uilabel(sumGrid,'Text','SENT FC1 = — LSB','FontName','Consolas','FontSize',16, ...
    'FontWeight','bold','FontColor',[0.75 0.25 0.1],'HorizontalAlignment','center', ...
    'BackgroundColor',[1.0 0.95 0.90]);
lblFC2 = uilabel(sumGrid,'Text','SENT FC2 = — LSB','FontName','Consolas','FontSize',16, ...
    'FontWeight','bold','FontColor',[0.12 0.45 0.28],'HorizontalAlignment','center', ...
    'BackgroundColor',[0.92 0.98 0.93]);

% 中间变量表
resultTbl = uitable(lg,'Data',cell(18,4), ...
    'ColumnName',{'变量','数值','单位 / HEX','公式 / 说明'}, ...
    'ColumnWidth',{RES_FIX(1),RES_FIX(2),RES_FIX(3),RES_DESC_W}, ...
    'FontName','Microsoft YaHei','FontSize',11,'RowName',[]);

% 底部提示 (v3.2: 按计算对象切换全桥/半桥公式说明)
fbNoteTxt = ['提示: ΔV=桥路差分电压(VBRP-VBRN, 已扣 0x04 自动归零)。ADC: FB_raw=2^15[(ΔV/VSENS)·aPGA+rsADC]+FB_AZ；' ...
    '调理: p=(FB_raw-FB_AZ)/2^15, t=T_comp/2^15 (0x28 调理后温度计数, SENT 归一化百分比/100, 非 °C/100), Y=(p+O(t))/G(t), out=C0+C1Z+C2Z²+C3Z³, FB_OP=out·2^15, FC1=FB_OP>>2'];
hbNoteTxt = ['提示(半桥，电压均相对底部 VBOT=0): Z_hbrs_p=2^15[(VBRP−VAFEDACP)/VSENS·aPGA+rsADC] ⇒ VBRP=VAFEDACP+((p_hb−rsADC)/aPGA)·VSENS；' ...
    'Z_hbrs_n=2^15[(VAFEDACP−VBRN)/VSENS·aPGA+rsADC] ⇒ VBRN=VAFEDACP−((n_hb−rsADC)/aPGA)·VSENS；' ...
    'p_hb=(0x00−0x0E)/2^15, n_hb=(0x0F−0x0E)/2^15；VAFEDACP=0x249 AfedacSet3 Table 3 占比×VSENS；ΔV_hb=VBRP−VBRN，共模=(VBRP+VBRN)/2，Zbrscm=(0x00−0x0F)/2'];
noteLabel = uilabel(lg,'Text',fbNoteTxt, ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontColor',[0.35 0.4 0.45],'WordWrap','on');

% ===== Tab 1: RAM 输出内存 =====
tabRam = uitab(tabs,'Title','  RAM 输出内存 (0x00–0x7F)  ');
rg = uigridlayout(tabRam,[4 1]);
rg.RowHeight = {36,'1x',96,74};   % v3.1: 增加选中寄存器展开详情栏; 底部说明留足行高
rg.Padding = [8 8 8 8];
rg.RowSpacing = 6;
rbar = uigridlayout(rg,[1 5]);
rbar.ColumnWidth = {100,104,'1x',260,116};
rbar.Padding = [0 0 0 0];
rbar.ColumnSpacing = 8;
btnReadProduct = uibutton(rbar,'push','Text','读取产品','FontName','Microsoft YaHei', ...
    'FontSize',12,'FontWeight','bold','BackgroundColor',[0.12 0.37 0.68],'FontColor',[1 1 1], ...
    'Tooltip','读取产品(芯片) RAM 输出内存 (OWI 52 2A); 未连接时用离线仿真模型生成', ...
    'ButtonPushedFcn',@onReadRam);
btnReadCfgRam = uibutton(rbar,'push','Text','读取配置文件','FontName','Microsoft YaHei', ...
    'FontSize',12,'FontWeight','bold','BackgroundColor',[0.08 0.5 0.36],'FontColor',[1 1 1], ...
    'Tooltip','读取顶部所选配置文件的 RAM 出厂值 (Out0/Out1), 填入"配置文件默认"列', ...
    'ButtonPushedFcn',@onReadCfgFile);
ramInfoLbl = uilabel(rbar,'Text','尚未读取 (点击左侧按钮)','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontColor',[0.35 0.4 0.45]);
keyLbl = uilabel(rbar,'Text','关键: FB_raw / FB_AZ / FB_raw−FB_AZ / FB_OP / FC1','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontColor',[0.2 0.45 0.3],'HorizontalAlignment','right');
btnJumpRam = uibutton(rbar,'push','Text','跳转到对应地址页','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@(~,~) onJumpFromRam());
ramTbl = uitable(rg,'Data',cell(128,6), ...
    'ColumnName',{'地址','寄存器','值(dec)','值(hex)','配置文件默认','中文解释 / 实时解读'}, ...
    'ColumnWidth',{RAM_FIX(1),RAM_FIX(2),RAM_FIX(3),RAM_FIX(4),RAM_FIX(5),RAM_DESC_W}, ...
    'FontName','Microsoft YaHei','FontSize',11,'RowName',[], ...
    'CellSelectionCallback',@(src,ev) onRamCellPick(ev));
ramDetailTxt = uitextarea(rg,'Editable','off','FontName','Microsoft YaHei','FontSize',10, ...
    'Value',{'点击表中任意寄存器行，此处展开地址空间、有符号/无符号类型、位域与计算公式；点「跳转到对应地址页」可自动切到 NVM/Shadow 或 RAM 地址。'});
ramFoot = uilabel(rg,'Text','RAM 输出内存 = Output Memory (OWI 52 2A, 0x00–0x7F)：0x00–0x3F 是有符号 16-bit (sint16 补码) 实时测量/调理结果，Table 23 中无对应 NVM/Shadow 地址；0x45 对应 NVM/Shadow 0x005，0x48–0x76 对应 0x008–0x036 (SENT/SDM)。注意：瑞萨 GUI 的 "RAM" 页签是 Shadow 配置 RAM (0x000–0x28F, 52 22)，请到 "NVM / Shadow 配置页" 切换区域查看。【配置文件默认】列 = 所选 ECAS 产品 XML <MemoryMap><Pages> 的出厂值：0x00–0x3F 取 Out0 页，0x40–0x7F 取 Out1 页；"≠" 表示与芯片实测值不同。', ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontColor',[0.4 0.45 0.5],'WordWrap','on');

% ===== Tab 2: NVM / Shadow 配置页 =====
tabNvm = uitab(tabs,'Title','  NVM / Shadow 配置页  ');
ng = uigridlayout(tabNvm,[5 1]);
ng.RowHeight = {34,34,'1x',96,74};   % v3.1: 增加选中寄存器展开详情栏
ng.Padding = [8 8 8 8];
ng.RowSpacing = 6;

nbar = uigridlayout(ng,[1 8]);
nbar.ColumnWidth = {42,196,28,'1x',120,190,140,110};
nbar.Padding = [0 0 0 0];
nbar.ColumnSpacing = 6;
uilabel(nbar,'Text','区域:','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
ddRegion = uidropdown(nbar, ...
    'Items',{'NVM 配置区 0x000–0x3FF (52 26)','Shadow RAM 配置区 0x000–0x28F (52 22)'}, ...
    'ItemsData',{'nvm','shadow'},'Value','nvm', ...
    'FontName','Microsoft YaHei','FontSize',11,'ValueChangedFcn',@onRegionChanged);
uilabel(nbar,'Text','页:','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
pageDD = uidropdown(nbar,'Items',pageItemsAll,'ItemsData',(1:nPages)', ...
    'Value',9,'FontName','Microsoft YaHei','FontSize',11,'ValueChangedFcn',@onPageChanged);   % 默认 Meas 0x200
btnReadNvm2 = uibutton(nbar,'push','Text','读取当前页','FontName','Microsoft YaHei', ...
    'FontSize',12,'FontWeight','bold','BackgroundColor',[0.12 0.37 0.68],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onReadNvm);
btnReadNvmAll = uibutton(nbar,'push','Text','读取全部 NVM (16页)','FontName','Microsoft YaHei', ...
    'FontSize',12,'FontWeight','bold','BackgroundColor',[0.08 0.5 0.36],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onReadNvmAll);
btnJumpNvm = uibutton(nbar,'push','Text','跳转到对应地址页','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@(~,~) onJumpFromNvm());
btnExportNvm = uibutton(nbar,'push','Text','导出 INI','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onExportNvm);

nbar2 = uigridlayout(ng,[1 3]);
nbar2.ColumnWidth = {'1x',170,290};
nbar2.Padding = [0 0 0 0];
nbar2.ColumnSpacing = 6;
nvmInfoLbl = uilabel(nbar2,'Text','尚未读取','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.35 0.4 0.45]);
nvmProgLbl = uilabel(nbar2,'Text','','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.08 0.4 0.7],'FontWeight','bold');
nvmKeyLbl = uilabel(nbar2,'Text','关键页: Meas 0x207 增益/量程, Data0 0x040 标定系数','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontColor',[0.2 0.45 0.3],'HorizontalAlignment','right');

nvmTbl = uitable(ng,'Data',cell(64,6), ...
    'ColumnName',{'地址','字段 / 寄存器 (配置描述 Table 23-27)','值(dec)','值(hex)','配置文件默认','中文说明 / 解码'}, ...
    'ColumnWidth',{NVM_FIX(1),NVM_FIX(2),NVM_FIX(3),NVM_FIX(4),NVM_FIX(5),NVM_DESC_W}, ...
    'FontName','Microsoft YaHei','FontSize',11,'RowName',[], ...
    'CellSelectionCallback',@(src,ev) onNvmCellPick(ev));
nvmDetailTxt = uitextarea(ng,'Editable','off','FontName','Microsoft YaHei','FontSize',10, ...
    'Value',{'点击表中任意寄存器行，此处展开地址空间、位域与换算（含 0x249 半桥参考电压 → VAFEDACP）；点「跳转到对应地址页」可自动切到 RAM 或 Shadow/NVM 地址。'});
nvmFoot = uilabel(ng,'Text','【地址口径 v3.1】本页为 NVM 配置区 (OWI 52 26, 0x000–0x3FF) 或 Shadow RAM 配置区 (OWI 52 22, 0x000–0x28F)，与"RAM 输出内存"页 (OWI 52 2A, 0x00–0x7F) 地址空间不同，不可混用；Table 23 给出两者映射 (RAM 0x45↔0x005, 0x48–0x76↔0x008–0x036)。NVM/Shadow 大端字序(高字节在前)，与瑞萨 GUI 表一致。全部读取 = 16 页 0x000–0x3C0；0x280 ManufB 仅前 16 字可读 (0x290–0x2BF NACK 自动跳过)。"配置文件默认" 列 = 所选 ECAS 产品 XML <MemoryMap><Pages> 对应页出厂值，"≠" 表示与芯片实测值不同。', ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontColor',[0.4 0.45 0.5],'WordWrap','on');

% ===== Tab 3: 实板对比 =====
tabHw = uitab(tabs,'Title','  实板对比调试  ');
hg = uigridlayout(tabHw,[4 1]);
hg.RowHeight = {36,'1x',250,50};   % 对比表 + 底部说明
hg.Padding = [8 8 8 8];
hg.RowSpacing = 6;
hbar = uigridlayout(hg,[1 5]);
hbar.ColumnWidth = {235,225,175,'1x',120};
hbar.Padding = [0 0 0 0];
hbar.ColumnSpacing = 6;
btnLive = uibutton(hbar,'push','Text','读芯片实时链路 (触发测量)','FontName','Microsoft YaHei', ...
    'FontSize',12,'FontWeight','bold','BackgroundColor',[0.12 0.37 0.68],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onReadLive);
btnUseGain = uibutton(hbar,'push','Text','用 Meas 页更新 aPGA/rsADC','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onUseHwGain);
btnUseData0 = uibutton(hbar,'push','Text','重读 Data0 解码系数','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onUseData0);
liveInfoLbl = uilabel(hbar,'Text','未读取','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.35 0.4 0.45]);
cntLbl = uilabel(hbar,'Text','数据来自芯片','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.2 0.45 0.3],'HorizontalAlignment','right');
liveMemo = uitextarea(hg,'Value',{''},'FontName','Consolas','FontSize',11, ...
    'Editable','off');
cmpTbl = uitable(hg,'Data',cell(16,4), ...
    'ColumnName',{'项目','芯片实测值','模型/计算值','说明'}, ...
    'ColumnWidth',{CMP_FIX(1),CMP_FIX(2),CMP_FIX(3),CMP_DESC_W}, ...
    'FontName','Microsoft YaHei','FontSize',11,'RowName',[]);
liveFoot = uilabel(hg,'Text','说明: 实板对比会用芯片 Data0 页(0x040)解码出的实板标定系数重建模型(含 0x04/0x0E 自动归零扣除)，可复现芯片 0x11/0x15/0x23/0x25；XML 系数仅作对照(实板 Data0 与 XML 标定不同)。', ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontColor',[0.4 0.45 0.5],'WordWrap','on');

% ===== Tab 4: 校准项 (待校准通道) =====   % v3.0 新增
tabCalib = uitab(tabs,'Title','  校准项 (待校准通道)  ');
cg = uigridlayout(tabCalib,[3 1]);
cg.RowHeight = {34,'1x',88};   % v3.1: 增加选中配置项完整展开解读区
cg.Padding = [8 8 8 8];
cg.RowSpacing = 6;

cbar = uigridlayout(cg,[1 7]);
cbar.ColumnWidth = {112,112,100,'1x',250,116,210};
cbar.Padding = [0 0 0 0];
cbar.ColumnSpacing = 6;
btnCalibXml = uibutton(cbar,'push','Text','读取配置文件','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontWeight','bold','BackgroundColor',[0.08 0.5 0.36],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onCalibReadXml);
btnCalibChip = uibutton(cbar,'push','Text','读取产品','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontWeight','bold','BackgroundColor',[0.12 0.37 0.68],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onCalibReadChip);
btnCalibClear = uibutton(cbar,'push','Text','清零本页','FontName','Microsoft YaHei', ...
    'FontSize',11,'BackgroundColor',[0.62 0.30 0.16],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onCalibClear);
calibInfoLbl = uilabel(cbar,'Text','尚未读取 —— 分别点"读取配置文件"与"读取产品"填入两列', ...
    'FontName','Microsoft YaHei','FontSize',11,'FontColor',[0.35 0.4 0.45]);
btnJumpCalib = uibutton(cbar,'push','Text','跳到该寄存器页','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@(~,~) onJumpFromCalib());
calibSrcLbl = uilabel(cbar,'Text','中间值源: —','FontName','Microsoft YaHei','FontSize',11, ...
    'FontColor',[0.2 0.45 0.3],'HorizontalAlignment','right');

calibDefs = zssc4169_ecas_calibdefs();
nCh = numel(calibDefs.channels);
% v3.1: 5 个通道 + 说明改为子页签切换, 每个通道独占整块区域 (不再 3x2 挤在一屏)
cgrid = uigridlayout(cg,[1 1]);
cgrid.Padding = [0 0 0 0];
subTabs = uitabgroup(cgrid);
calibSubTabs = {};   % 子页签句柄 (顺序与 channels 一致, 末尾为说明)

calibGainLbl = cell(1,nCh);
calibRawLbl  = cell(1,nCh);
calibTbl     = cell(1,nCh);
for k = 1:nCh
    chk = calibDefs.channels(k);
    ct = uitab(subTabs,'Title',['  ' chk.title '  ']);
    calibSubTabs{end+1} = ct;
    inner = uigridlayout(ct,[3 1]);
    inner.RowHeight = {40,34,'1x'};
    inner.Padding = [6 4 6 4];
    inner.RowSpacing = 2;
    calibGainLbl{k} = uilabel(inner,'Text','增益 / 量程: —','FontName','Consolas','FontSize',10, ...
        'FontColor',[0.12 0.33 0.62],'WordWrap','on');
    calibRawLbl{k} = uilabel(inner,'Text','原始量: —','FontName','Consolas','FontSize',10, ...
        'FontColor',[0.25 0.3 0.36],'WordWrap','on');
    calibTbl{k} = uitable(inner,'Data',cell(numel(chk.items),5), ...
        'ColumnName',{'项目','地址(NVM)','配置文件值','产品值','中间值'}, ...
        'ColumnWidth',{116,56,78,78,84}, ...
        'FontName','Microsoft YaHei','FontSize',10,'RowName',[]);
    feval(@(kk) set(calibTbl{kk}, 'CellSelectionCallback', @(src,ev) onCalibCellPick(kk, ev)), k);
end

calibDetailTxt = uitextarea(cg,'Editable','off','FontName','Microsoft YaHei','FontSize',10, ...
    'Value',{'点击任意配置项行，此处展开寄存器地址空间、位域解码与中间值；"地址(NVM)"列为 NVM/Shadow 配置区地址，原始量/归零/调理输出为 RAM 输出内存地址 (见页头摘要)；点「跳到该寄存器页」自动切换。'});

% 最后一个子页签: 手册依据与使用说明
ctNote = uitab(subTabs,'Title','  说明 / 手册依据  ');
calibSubTabs{end+1} = ctNote;
innerN = uigridlayout(ctNote,[1 1]);
innerN.Padding = [6 4 6 4];
calibNoteTxt = uitextarea(innerN,'Editable','off','FontName','Microsoft YaHei','FontSize',10, ...
    'Value',{''});

% ===== Tab 5: 运行日志 =====
tabLog = uitab(tabs,'Title','  运行日志  ');
lgv = uigridlayout(tabLog,[3 1]);
lgv.RowHeight = {34,'1x',22};
lgv.Padding = [8 8 8 8];
lgv.RowSpacing = 6;
lbar = uigridlayout(lgv,[1 4]);
lbar.ColumnWidth = {110,150,110,'1x'};
lbar.Padding = [0 0 0 0];
lbar.ColumnSpacing = 8;
btnLogRefresh = uibutton(lbar,'push','Text','刷新日志','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontWeight','bold','ButtonPushedFcn',@(s,e)refreshLogView());
btnLogOpen = uibutton(lbar,'push','Text','打开日志文件夹','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@(s,e)zssc4169_ecas_log('open'));
btnLogCopy = uibutton(lbar,'push','Text','复制日志路径','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onCopyLogPath);
logPathLbl = uilabel(lbar,'Text','','FontName','Consolas','FontSize',10.5, ...
    'FontColor',[0.3 0.35 0.4],'Interpreter','none');
logArea = uitextarea(lgv,'Value',{''},'FontName','Consolas','FontSize',10.5,'Editable','off');
logFoot = uilabel(lgv,'Text',sprintf('日志文件按会话保存于 logs/ 目录，包含时间/级别/模块/内容；INFO/WARN/ERROR 同时打印到 MATLAB 命令窗口，DATA/DEBUG 只落盘并在此显示。 版本 %s', V.versionTag), ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontColor',[0.4 0.45 0.5]);

% ===== Tab 6: 说明 =====
tabHelp = uitab(tabs,'Title','  使用说明 / 公式  ');
hgl = uigridlayout(tabHelp,[1 1]);
hgl.Padding = [8 8 8 8];
helpTxt = uitextarea(hgl,'Editable','off','FontName','Microsoft YaHei','FontSize',12, ...
    'Value', help_lines());

% v3.1: tabInput 必须先建(供 left 面板挂载), 但显示顺序要在最后。
%   uitabgroup 的 Children 是"最后一个在最前", 重排为输入页在末位。
tabs.Children = [tabRam, tabNvm, tabHw, tabCalib, tabLog, tabHelp, tabInput];
tabList = {tabRam, tabNvm, tabHw, tabCalib, tabLog, tabHelp, tabInput};

% 刷新一次结果, 并用离线仿真数据预填 RAM 表
updateTempSrcUI();
refreshResult();
drawnow;
% v3.1: 启动默认不读取配置文件、不自动填读数 —— 所有数值列保持空 "—"
%   下拉框仅显示默认配置路径 (上次保存的 cfgFile 或 250bar XML),
%   需手动点 "读取配置文件" / "读取 RAM" / "导入INI文件" 才填值。
try
    cf = guiSet.cfgFile;
    if ~(ischar(cf) && ~isempty(cf) && all(cf >= 32) && exist(cf, 'file') == 2)
        cf = defCfgPath;
    end
catch
    cf = defCfgPath;
end
setCfgDropdown(cf, true);
curCfgKey = cf;
cfgPending = true;
cfgStatLbl.Text = '未载入'; cfgStatLbl.Tooltip = '点"读取配置文件"载入 XML';
cfgStatLbl.FontColor = [0.85 0.45 0.1];
ramTbl.Data = blankRamTable();
clearNvmTable(curBase, pageNameOf('nvm', pageDD.Value), 'nvm');
refreshLogView();
calibNoteTxt.Value = calib_note_lines();
blankCalibTables();
captureFontBase();             % v3.0: 记录基准字号
applyFontScale();              % v3.0: 应用界面字号 (含上次保存的设置)
applyLightTheme(fig);          % v3.1: 强制全界面浅色/白色主题 (不受 MATLAB 深色模式影响)
lightTitleBarAsync();          % v3.2: 独立 EXE 在系统深色模式下清除深色标题栏 (DWM)
applyInputColors();            % v3.2: 输入项按来源配色 (黄=固定校准/配置, 绿=实时ADC, 粉=计算值)

% v3.0: 恢复上次停留的页签 (与"保存 GUI 设置"写入的 lastTab 对应)
%   必须放在 onReadRam 之后 —— onReadRam 读完会自动切到 RAM 页, 会覆盖这里的设置
try
    lt = guiSet.lastTab;
    if isfinite(lt) && lt >= 1 && lt <= numel(tabList)
        tabs.SelectedTab = tabList{lt};
    end
catch
end

% v3.0: 窗口尺寸侦测定时器 (SizeChangedFcn 在 AutoResizeChildren='on' 时不触发)
lastFigW = fig.Position(3);
lastFigH = fig.Position(4);
resizeTimer = timer('ExecutionMode','fixedSpacing','Period',0.5,'BusyMode','drop', ...
    'TimerFcn', @(~,~) onPollResize());
start(resizeTimer);
try
    zssc4169_ecas_versionlog('append', sprintf('GUI 启动 (%s)', V.versionTag));
catch
end

% =====================================================================
%                          嵌套回调函数
% =====================================================================

    function c = baseCfg()
        % 当前模型配置: 界面编辑的 aPGA/rsADC + 系数 (已解码实板 Data0 时优先用实板系数, 否则 XML)
        c = cfgWithEdits();
        if ~isempty(hwCfg)
            c.channels = hwCfg.channels;
        end
    end

    function s = coeffTag()
        if ~isempty(hwCfg), s = '实板Data0'; else, s = 'XML'; end
    end

    function s = tempSrcLabel()
        if strcmp(tempSrc, 'ext')
            s = '外部温度 0x03 (外部二极管)';
        else
            s = '芯片内部 0x02 (PTAT)';
        end
    end

    function s = tempSrcShort()
        if strcmp(tempSrc, 'ext'), s = '外部 0x03'; else, s = '片内 0x02'; end
    end

    function [ch, addr, polyName, outAddr] = tempChan(c)
        % 按当前选择的温度补偿源取对应通道系数与输出地址
        %   ext: 0x03 T_ext raw -> ExtT 多项式 -> 0x25 T_ext (本板 NVM 0x16F CondTempSource=0x30 外部)
        %   int: 0x02 T_int raw -> IcT  多项式 -> 0x23 T_int (CondTempSource=0x2E 片内)
        if nargin < 1 || isempty(c), c = baseCfg(); end
        if strcmp(tempSrc, 'ext')
            ch = c.channels.ExtT; addr = '0x03'; polyName = 'ExtT'; outAddr = '0x25';
        else
            ch = c.channels.IcT;  addr = '0x02'; polyName = 'IcT';  outAddr = '0x23';
        end
    end

    function updateTempSrcUI()
        if strcmp(tempSrc, 'ext')
            lblTraw.Text = '外部温度 0x03 (ADC)';
        else
            lblTraw.Text = '片内温度 0x02 (ADC)';
        end
    end

    function onVinChanged(~,~)
        simFB_AZ = 0;      % 手动改 ΔV 时退出实板自动归零回代
        simFB_raw = [];
        refreshResult();
    end

    function onAdcChanged(~,~)
        refreshResult();
    end

    function onTempSrcChanged(~,~)
        tempSrc = ddTempSrc.Value;
        updateTempSrcUI();
        % 切换温度通道: 保持温度 °C 不变, 按新通道反算对应 ADC 原始值
        if ~isempty(edTemp.Value)
            ch = tempChan(baseCfg());
            [tr, ok] = zssc4169_ecas_temp_inv(edTemp.Value, ch);
            if ok, edTraw.Value = tr; end
        end
        tTxt = '—';  if ~isempty(edTemp.Value), tTxt = sprintf('%.2f', edTemp.Value); end
        trTxt = '—'; if ~isempty(edTraw.Value), trTxt = sprintf('%d', round(edTraw.Value)); end
        zssc4169_ecas_log('info', 'GUI', '温度补偿源切换为: %s (保持 T=%s °C → T_raw=%s, 系数:%s)', ...
            tempSrcLabel(), tTxt, trTxt, coeffTag());
        refreshResult();
        refreshLogView();
    end

    function onTrawChanged(~,~)
        if isempty(edTraw.Value), refreshResult(); return; end
        ch = tempChan(baseCfg());
        [~,degC] = zssc4169_ecas_temp(edTraw.Value, ch);
        edTemp.Value = round(degC*100)/100;
        refreshResult();
    end

    function onTempChanged(~,~)
        if isempty(edTemp.Value), refreshResult(); return; end
        ch = tempChan(baseCfg());
        [tr,ok] = zssc4169_ecas_temp_inv(edTemp.Value, ch);
        if ok
            edTraw.Value = tr;
        else
            uialert(fig,sprintf('温度 %.1f °C 超出 %s 可表示范围', edTemp.Value, tempSrcLabel()),'温度超限');
        end
        refreshResult();
    end

    % ================= v3.2: 输入/计算链页 多源导入 / 本页清零 / 半桥计算 =================

    function onCalcModeChanged(~,~)
    %ONCALCMODECHANGED 切换计算对象: 全桥 BR1 压力 <-> 半桥 FS_BRSCM (正/负电压, 相对 BOT)
        calcMode = ddCalcMode.Value;
        if strcmp(calcMode, 'hb')
            lbl1.Text = '半桥计算 (电压均相对底部 VBOT=0): 输入半桥正/负 raw (0x00/0x0F) 与归零 (0x0E)、aPGA/rsADC (0x205)、参考 VAFEDACP (0x249)';
            ig.Visible = 'off'; hbg.Visible = 'on';
            lg.RowHeight{3} = 0; lg.RowHeight{4} = 136;
            btnReadIn.Text = '从芯片读半桥 raw';
            noteLabel.Text = hbNoteTxt;
        else
            lbl1.Text = '输入(离线仿真): 桥路 ΔV 与温度 (温度补偿源可选 外部 0x03 二极管 / 片内 0x02)';
            ig.Visible = 'on'; hbg.Visible = 'off';
            lg.RowHeight{3} = 156; lg.RowHeight{4} = 0;
            btnReadIn.Text = '从芯片读全桥 raw';
            noteLabel.Text = fbNoteTxt;
        end
        refreshResult();
        zssc4169_ecas_log('info', 'GUI', '输入/计算链页: 计算对象切换为 %s', calcMode);
        refreshLogView();
        drawnow;
    end

    function onHbChanged(~,~)
        refreshResult();
    end

    function onVsensChanged(~,~)
        % VSENS 改变: 按参考占比重算 VAFEDACP = 占比% × VSENS
        if ~isempty(edVsens.Value) && ~isempty(edHbPct.Value)
            edHbVref.Value = round(edHbPct.Value/100*edVsens.Value*1e4)/1e4;
        end
        refreshResult();
    end

    function onHbPctChanged(~,~)
        if ~isempty(edVsens.Value) && ~isempty(edHbPct.Value)
            edHbVref.Value = round(edHbPct.Value/100*edVsens.Value*1e4)/1e4;
        end
        refreshResult();
    end

    function onHbVrefChanged(~,~)
        if ~isempty(edVsens.Value) && ~isempty(edHbVref.Value)
            edHbPct.Value = round(edHbVref.Value/edVsens.Value*100*100)/100;
        end
        refreshResult();
    end

    function w = flatWord(flat, a)
        w = NaN;
        if ~isempty(flat) && a >= 0 && a+1 <= numel(flat), w = flat(a+1); end
    end

    function [gVal, rsVal, ok] = decodeGainWord(w)
    %DECODEGAINWORD 0x207/0x205 字 -> aPGA/rsADC (bits[9:6]=增益码, bits[5:4]=量程码)
        gVal = NaN; rsVal = NaN; ok = false;
        if isempty(w) || isnan(w), return; end
        w = mod(round(w), 65536);
        gc = bitand(bitshift(w, -6), 15);
        rc = bitand(bitshift(w, -4), 3);
        gVal  = cfg.adc.gainTable(gc + 1);
        rsVal = cfg.adc.rngTable(rc + 1);
        ok = ~isnan(gVal) && ~isnan(rsVal);
    end

    function flat = readHwConfigFlat()
    %READHWCONFIGFLAT 从芯片读取本页所需配置页 (0x140 温度源 / 0x200 Meas / 0x240 AppCfg) 组成 flat
        flat = [];
        if isempty(hw), return; end
        flat = nan(1,1024);
        pages = [0x140 0x200 0x240];
        for kk = 1:numel(pages)
            try
                w0 = hw.readNvmPage(pages(kk));
                w0 = mod(round(w0(:)'), 65536);
                n0 = min(64, numel(w0));
                flat(pages(kk)+1 : pages(kk)+n0) = w0(1:n0);
            catch ME
                zssc4169_ecas_log('warn', 'GUI', '参数导入: 读取 NVM 页 0x%03X 失败: %s', pages(kk), ME.message);
            end
        end
        if ~any(~isnan(flat)), flat = []; end
    end

    function ok = applyPageParamsFromFlat(flat, srcDesc)
    %APPLYPAGEPARAMSFROMFLAT 用配置源 NVM flat 一次填好全桥与半桥两套参数 (切换计算对象无需再导入)
    %   全桥: 0x207 -> aPGA/rsADC; 0x16F bits[8:0] -> 温度补偿源 (0x2E 片内 / 0x30 外部)
    %   半桥: 0x205 -> aPGA/rsADC; 0x249 -> 半桥参考 VAFEDACP/占比 (Table 3)
        ok = false;
        if isempty(flat) || ~any(~isnan(flat)), return; end
        txt = {};
        % ---- 全桥 BR1 ----
        [gVal, rsVal, okG] = decodeGainWord(flatWord(flat, 0x207));
        if okG
            edGain.Value = gVal; edRs.Value = rsVal; ok = true;
            txt{end+1} = sprintf('0x207→aPGA=%.2f/rsADC=%.4f', gVal, rsVal); %#ok<AGROW>
        end
        w16f = flatWord(flat, 0x16F);
        if ~isnan(w16f)
            csCode = bitand(round(w16f), 511);   % Table 27 CondTempSource bits[8:0]
            newSrc = '';
            if csCode == hex2dec('2E')
                newSrc = 'int';
            elseif csCode == hex2dec('30')
                newSrc = 'ext';
            end
            if ~isempty(newSrc)
                tempSrc = newSrc;
                ddTempSrc.Value = newSrc;
                updateTempSrcUI();
                if ~isempty(edTemp.Value)
                    chT = tempChan(baseCfg());
                    [trT, okTr] = zssc4169_ecas_temp_inv(edTemp.Value, chT);
                    if okTr, edTraw.Value = trT; end
                end
                txt{end+1} = sprintf('0x16F→%s', tempSrcLabel()); %#ok<AGROW>
                ok = true;
            end
        end
        % ---- 半桥 FS_BRSCM ----
        [gValH, rsValH, okGH] = decodeGainWord(flatWord(flat, 0x205));
        if okGH
            edHbGain.Value = gValH; edHbRs.Value = rsValH; ok = true;
            txt{end+1} = sprintf('0x205→aPGA=%.2f/rsADC=%.4f', gValH, rsValH); %#ok<AGROW>
        end
        w249 = flatWord(flat, 0x249);
        if ~isnan(w249)
            Rb = zssc4169_ecas_hbref(w249, cfg.adc.vsens_V);
            edVsens.Value  = Rb.vBridge;
            edHbPct.Value  = Rb.pct;
            edHbVref.Value = Rb.vRef;
            txt{end+1} = sprintf('0x249→VAFEDACP=%.4f V (%.2f%%)', edHbVref.Value, edHbPct.Value); %#ok<AGROW>
            ok = true;
        end
        if ok
            lblSrc.Text = sprintf('参数来源: %s | 全桥+半桥参数已加载', srcDesc);
            lblSrc.Tooltip = sprintf('参数来源: %s | %s', srcDesc, strjoin(txt, '; '));
        end
    end

    function onImportFromXml(~,~)
    %ONIMPORTFROMXML 从配置文件 (XML) 导入本页参数 (全桥+半桥一次全部加载); 未载入时按顶部下拉框读取
        if isempty(xmlCfg) || ~xmlCfg.ok
            key = ddCfgFile.Value;
            if ~ischar(key) || isempty(key) || exist(key, 'file') ~= 2
                uialert(fig, '请先在顶部"配置文件"下拉框选择有效的 XML', '从配置文件导入');
                return;
            end
            loadCfgFile(key);
            if isempty(xmlCfg) || ~xmlCfg.ok, return; end
        end
        ok = applyPageParamsFromFlat(xmlCfg.nvm, ['配置文件 ' xmlCfg.name]);
        if ~ok
            uialert(fig, sprintf('配置文件 %s 中未找到所需参数 (全桥 0x207/0x16F; 半桥 0x205/0x249)', xmlCfg.name), '从配置文件导入');
            return;
        end
        zssc4169_ecas_log('info', 'GUI', '输入/计算链页: 从配置文件导入参数 (全桥+半桥, %s)', xmlCfg.name);
        refreshResult();
        refreshLogView();
    end

    function onImportFromIni(~,~)
    %ONIMPORTFROMINI 从 INI 文件导入本页参数 (全桥+半桥一次全部加载); 未导入时先走顶部"导入INI文件"
        if isempty(iniCfg)
            onImportIni();
            if isempty(iniCfg), return; end
        end
        ok = applyPageParamsFromFlat(iniCfg.nvm, ['INI ' iniCfg.label]);
        if ~ok
            uialert(fig, sprintf('INI 文件 %s 中未找到所需参数 (全桥 0x207/0x16F; 半桥 0x205/0x249)', iniCfg.label), '从 INI 导入');
            return;
        end
        zssc4169_ecas_log('info', 'GUI', '输入/计算链页: 从 INI 导入参数 (全桥+半桥, %s)', iniCfg.label);
        refreshResult();
        refreshLogView();
    end

    function onImportFromHw(~,~)
    %ONIMPORTFROMHW 从实物导入: 一次读芯片配置参数 (全桥 0x207/0x16F + 半桥 0x205/0x249) 与 RAM 测量值
    %   (全桥 0x01/0x04/温度 + 半桥 0x00/0x0F/0x0E), 两个计算对象同时加载, 切换后无需再导入
        if isempty(hw)
            uialert(fig, '请先点击顶部"连接芯片"', '从实物导入');
            return;
        end
        zssc4169_ecas_log('info', 'GUI', '用户操作: 输入/计算链页 从实物导入 (%s)', calcMode);
        try
            ok = applyPageParamsFromFlat(readHwConfigFlat(), sprintf('实物 %s', hw.portName));
            if ~ok
                uialert(fig, '读取芯片 NVM 0x207/0x16F/0x205/0x249 失败', '从实物导入');
                return;
            end
            if ~readHwInputsAll()
                refreshLogView();
                return;
            end
            lblSrc.Text = sprintf('参数来源: 实物 %s | 全桥+半桥: NVM 0x207/0x16F/0x205/0x249 + RAM 0x01/0x04/0x00/0x0F/0x0E/温度', hw.portName);
            lblSrc.Tooltip = lblSrc.Text;
            zssc4169_ecas_log('info', 'GUI', '实物导入: 全桥 (FB_raw=%d, FB_AZ=%d, ΔV=%.4f mV) + 半桥 (0x00=%d, 0x0F=%d, 0x0E=%d) 一并加载', ...
                simFB_raw, simFB_AZ, edVin.Value, edHbP.Value, edHbN.Value, edHbAz.Value);
            refreshResult();
        catch ME
            zssc4169_ecas_log('error', 'GUI', '从实物导入失败: %s', ME.message);
            uialert(fig, ME.message, '从实物导入失败');
        end
        refreshLogView();
    end

    function onManualInput(~,~)
    %ONMANUALINPUT 切换为自行输入配置参数 (直接编辑数值框)
        lblSrc.Text = '参数来源: 手动输入 (直接编辑各数值框)';
        lblSrc.Tooltip = lblSrc.Text;
        zssc4169_ecas_log('info', 'GUI', '输入/计算链页: 切换为自行输入配置参数');
        refreshLogView();
    end

    function clearInputsPage()
    %CLEARINPUTSPAGE 清空输入/计算链页本页全部输入框 (全桥+半桥) 并把参数来源标为已清零
        edVin.Value  = [];
        edGain.Value = [];
        edRs.Value   = [];
        edTraw.Value = [];
        edTemp.Value = [];
        edHbP.Value  = [];
        edHbN.Value  = [];
        edHbAz.Value = [];
        edHbGain.Value = [];
        edHbRs.Value   = [];
        edHbVref.Value = [];
        edHbPct.Value  = [];
        edVsens.Value  = [];
        simFB_AZ = 0;
        simFB_raw = [];
        lblSrc.Text = '参数来源: — (已清零)';
        lblSrc.Tooltip = '';
    end

    function onClearPage(~,~)
    %ONCLEARPAGE 清零本页: 只清本页输入框与计算结果, 不动 RAM/NVM/校准页与全局缓存
        clearInputsPage();
        refreshResult(true);   % 只把数值列置 0, 变量名/公式说明等描述保留
        zssc4169_ecas_log('info', 'GUI', '用户操作: 清零输入/计算链本页数值 (保留变量/说明描述, 不动其它页与缓存)');
        refreshLogView();
        drawnow;
    end

    function tf = fbInputsReady()
        % 计算只依赖 ΔV / aPGA / rsADC / T_raw; T(°C) 为派生显示, 留空不阻止计算
        tf = ~isempty(edVin.Value) && ~isempty(edGain.Value) && ~isempty(edRs.Value) && ...
             ~isempty(edTraw.Value);
    end

    function tf = hbInputsReady()
        tf = ~isempty(edHbP.Value) && ~isempty(edHbN.Value) && ~isempty(edHbAz.Value) && ...
             ~isempty(edHbGain.Value) && ~isempty(edHbRs.Value) && ~isempty(edHbVref.Value) && ...
             ~isempty(edVsens.Value);
    end

    function blankResult(zeroVals)
    %BLANKRESULT 本页结果占位: 变量名与公式说明等描述始终保留
    %   zeroVals=true (点"清零本页"): 数值列显示 0; 否则 (输入不完整) 显示 "—"
        if nargin < 1, zeroVals = false; end
        if zeroVals
            vTxt = '0';  hTxt = '0x0000';  sTxt = 'flagADC=0, overRange=0';
        else
            vTxt = '—';  hTxt = '—';       sTxt = '—';
        end
        if strcmp(calcMode, 'hb')
            names = { ...
                '① FS_BRSCM_p (0x00 半桥正 raw)', '② FS_BRSCM_n (0x0F 半桥负 raw)', ...
                '③ FS_BRSCM_AZ (0x0E 半桥归零)', '④ 净计数 p = 0x00 − 0x0E', ...
                '⑤ 净计数 n = 0x0F − 0x0E', '⑥ p_hb = (0x00−0x0E)/2^15', ...
                '⑦ n_hb = (0x0F−0x0E)/2^15', '⑧ aPGA / rsADC (0x205)', ...
                '⑨ VAFEDACP (0x249)', '⑩ 半桥正电压 VBRP − VBOT', ...
                '⑪ 半桥负电压 VBRN − VBOT', '⑫ 半桥差分 ΔV_hb = VBRP − VBRN', ...
                '⑬ 共模 (VBRP+VBRN)/2', '⑭ 相对参考摆幅 (VBRP−VAFEDACP / VAFEDACP−VBRN)'};
            units = {'0x0000','0x0000','0x0000','0x0000','0x0000','—','—','rs=0.0000','0.00%', ...
                     '0.0000 mV','0.0000 mV','0.000000 V','0.0000 mV','—'};
            notes = { ...
                'sint16 有符号；半桥正端差分原始值 (Z_hbrs_p)', ...
                'sint16 有符号；半桥负端(第2次测量)原始值 (Z_hbrs_n)', ...
                'sint16 有符号；测量前先扣自动归零，p/n 均减本值', ...
                'p_hb = ④/2^15', 'n_hb = ⑤/2^15', ...
                '半桥正端归一化输入', '半桥负端归一化输入', ...
                'MeasFsBrscmPGain[9:6] / PRngsh[5:4]，P/N/AZ 共用', ...
                '半桥参考 = 占比 × VSENS (Table 3)', ...
                'VBRP = VAFEDACP + ((p_hb−rsADC)/aPGA)·VSENS', ...
                'VBRN = VAFEDACP − ((n_hb−rsADC)/aPGA)·VSENS', ...
                '= VSENS·(p_hb−n_hb)/aPGA = VSENS·((0x00−0x0F)/2^15)/aPGA', ...
                '相对 BOT；Zbrscm=(0x00−0x0F)/2', ...
                '正端高于参考量 / 负端低于参考量 (按 0x205 增益量程反推)'};
            nRow = 14;
            hD = cell(nRow,4);
            for r = 1:nRow
                hD(r,:) = {names{r}, vTxt, units{r}, notes{r}};
                if ~zeroVals, hD{r,3} = '—'; end
            end
            resultTbl.Data = hD;
            applyResStyles([8 9], [1 2 3 4 5], [6 7 10 11 12 13 14]);
            % 汇总标签: "VBRP − VBOT = ..." 等描述文本保留, 仅数值位置置 0 / —
            if zeroVals
                lblOP.Text  = 'VBRP − VBOT = 0.0000 V';
                lblFC1.Text = 'VBRN − VBOT = 0.0000 V';
                lblFC2.Text = 'ΔV_hb = 0.0000 mV';
                lblNet.Text = '半桥(相对 BOT): VBRP=0.0000 V, VBRN=0.0000 V, ΔV_hb=0.0000 mV, 共模=0.0000 V';
            else
                lblOP.Text  = 'VBRP − VBOT = —';
                lblFC1.Text = 'VBRN − VBOT = —';
                lblFC2.Text = 'ΔV_hb = — mV';
                lblNet.Text = '半桥: VBRP − VBOT = —, VBRN − VBOT = —（输入不完整或已清零）';
            end
            return;
        end
        names = { ...
            '① ΔV 桥路差分电压', '② VADC_IN = VIN·aPGA + rs·VSENS', ...
            '③ FB_raw (FB 原始值, 0x01)', '④ FB_AZ (0x04 自动归零)', ...
            '⑤ FB_raw − FB_AZ (净计数)', '⑥ p = (FB_raw−FB_AZ)/2^15', ...
            '⑦ t = T_comp/2^15', '⑧ Offset(t)', '⑨ Gain(t)', ...
            '⑩ Y = (p + O)/G', '⑪ Z = Y/2', '⑫ out = C0+C1Z+C2Z²+C3Z³', ...
            '⑬ 物理压力 = out × 100', '⑭ FB OP (0x11)', '⑮ br1_norm (0x2A)', ...
            '⑯ SENT FC1 (0x7A)', '⑰ 温度输出', '⑱ 状态标志'};
        units = {'mV','V','0x0000','0x0000','0x0000','—','—','—','—','—','—','—', ...
                 'bar','0x0000','0x0000','0x0000','°C','—'};
        notes = { ...
            'VIN = VBRP − VBRN', ...
            'aPGA / rsADC 为输入参数, VSENS 为桥路供电', ...
            '2^15·[(ΔV/VSENS)·aPGA + rsADC]', ...
            '0x04 MeasRslt4 全桥自动归零偏置', ...
            '③ − ④；p = ⑤/2^15', ...
            '归一化桥路信号', ...
            'T_comp(0x28) 调理后温度计数 → 归一化比例 (非 °C)', ...
            'O0 + O1·t + O2·t²', 'G0 + G1·t + G2·t²', ...
            '(p + Offset)/Gain', '线性化多项式自变量', ...
            'C0 + C1·Z + C2·Z² + C3·Z³', ...
            '输出标度 0..100 ↔ 0..100% FS', ...
            'round(out·2^15)，14bit 有效 0..16352', ...
            'min(FB_OP, 16352) 削顶', ...
            'FC1 = floor(br1_norm/4) = FB_OP >> 2', ...
            '按温度补偿系数与温标换算得 °C', ...
            '1 表示 ADC 超 0..32767 / 输出超 100%FS(16352)'};
        hD = cell(18,4);
        for r = 1:18
            if zeroVals
                if r == 18
                    hD(r,:) = {names{r}, sTxt, units{r}, notes{r}};
                else
                    hD(r,:) = {names{r}, vTxt, units{r}, notes{r}};
                end
            else
                hD(r,:) = {names{r}, '—', '—', notes{r}};
            end
            if ~zeroVals, hD{r,3} = '—'; end
        end
        resultTbl.Data = hD;
        applyResStyles([8 9 12], [1 3 4 5], [2 6 7 10 11 13 14 15 16 17 18]);
        if zeroVals
            lblOP.Text  = '差分电压 ΔV = 0.0000 mV';
            lblFC1.Text = 'SENT FC1 = 0 LSB';
            lblFC2.Text = 'SENT FC2 = 0 LSB';
            lblNet.Text = 'FB_raw − FB_AZ = 净计数（0）';
        else
            lblOP.Text  = '差分电压 ΔV = — mV';
            lblFC1.Text = 'SENT FC1 = — LSB';
            lblFC2.Text = 'SENT FC2 = — LSB';
            lblNet.Text = 'FB_raw − FB_AZ = 净计数（—）';
        end
    end

    function applyInputColors()
    %APPLYINPUTCOLORS 输入/计算链页编辑框按数据来源着色
        cfgF = [edGain, edRs, edHbGain, edHbRs, edHbVref, edHbPct, edVsens];
        rawF = [edVin, edTraw, edHbP, edHbN, edHbAz];
        calcF = [edTemp];
        for k = 1:numel(cfgF), try, cfgF(k).BackgroundColor = COL_CFG; catch, end, end
        for k = 1:numel(rawF), try, rawF(k).BackgroundColor = COL_RAW; catch, end, end
        for k = 1:numel(calcF), try, calcF(k).BackgroundColor = COL_CALC; catch, end, end
        try, ddTempSrc.BackgroundColor = COL_CFG; catch, end
    end

    function applyResStyles(cfgRows, rawRows, calcRows)
    %APPLYRESSTYLES 数值列按来源配色: 固定校准参数=黄, 实时/ADC=绿, 计算值=粉
        try, removeStyle(resultTbl); catch, end
        groups = {cfgRows, COL_CFG; rawRows, COL_RAW; calcRows, COL_CALC};
        for g = 1:size(groups,1)
            rr = groups{g,1};
            if isempty(rr), continue; end
            idx = [rr(:), repmat(2, numel(rr), 1)];
            addStyle(resultTbl, uistyle('BackgroundColor', groups{g,2}), 'cell', idx);
        end
    end

    function refreshHbResult(zeroVals)
    %REFRESHHBRESULT 半桥计算: 半桥正/负单独电压 (相对底部 VBOT=0)
        if nargin < 1, zeroVals = false; end
        if ~hbInputsReady()
            blankResult(zeroVals);
            return;
        end
        pRaw  = round(edHbP.Value);
        nRaw  = round(edHbN.Value);
        azRaw = round(edHbAz.Value);
        vsHb  = edVsens.Value;
        gHb   = edHbGain.Value;
        rsHb  = edHbRs.Value;
        vRefHb = edHbVref.Value;
        if isempty(edHbPct.Value)
            pctHb = vRefHb / vsHb * 100;
        else
            pctHb = edHbPct.Value;
        end
        hDiffP = pRaw - azRaw;
        hDiffN = nRaw - azRaw;
        pHb = hDiffP / 32768;
        nHb = hDiffN / 32768;
        % 半桥电压 (相对底部 BOT, VBOT=0):
        %   正端: Z_hbrs_p = 2^15[(VBRP−VAFEDACP)/VSENS·aPGA+rsADC] => VBRP = VAFEDACP + ((p_hb−rsADC)/aPGA)·VSENS
        %   负端: Z_hbrs_n = 2^15[(VAFEDACP−VBRN)/VSENS·aPGA+rsADC] => VBRN = VAFEDACP − ((n_hb−rsADC)/aPGA)·VSENS
        vbrp = vRefHb + ((pHb - rsHb) / gHb) * vsHb;
        vbrn = vRefHb - ((nHb - rsHb) / gHb) * vsHb;
        dvHb = vbrp - vbrn;
        vcmHb = (vbrp + vbrn) / 2;
        dvp = vbrp - vRefHb;
        dvn = vRefHb - vbrn;
        zcm = (pRaw - nRaw) / 2;

        hD = cell(14,4);
        hD(1,:)  = {'① FS_BRSCM_p (0x00 半桥正 raw)', sprintf('%d', pRaw), sprintf('0x%04X', mod(pRaw,65536)), 'sint16 有符号；半桥正端差分原始值 (Z_hbrs_p)'};
        hD(2,:)  = {'② FS_BRSCM_n (0x0F 半桥负 raw)', sprintf('%d', nRaw), sprintf('0x%04X', mod(nRaw,65536)), 'sint16 有符号；半桥负端(第2次测量)原始值 (Z_hbrs_n)'};
        hD(3,:)  = {'③ FS_BRSCM_AZ (0x0E 半桥归零)', sprintf('%d', azRaw), sprintf('0x%04X', mod(azRaw,65536)), 'sint16 有符号；测量前先扣自动归零，p/n 均减本值'};
        hD(4,:)  = {'④ 净计数 p = 0x00 − 0x0E', sprintf('%d', hDiffP), sprintf('0x%04X', mod(hDiffP,65536)), 'p_hb = ④/2^15'};
        hD(5,:)  = {'⑤ 净计数 n = 0x0F − 0x0E', sprintf('%d', hDiffN), sprintf('0x%04X', mod(hDiffN,65536)), 'n_hb = ⑤/2^15'};
        hD(6,:)  = {'⑥ p_hb = (0x00−0x0E)/2^15', sprintf('%.6f', pHb), '—', '半桥正端归一化输入'};
        hD(7,:)  = {'⑦ n_hb = (0x0F−0x0E)/2^15', sprintf('%.6f', nHb), '—', '半桥负端归一化输入'};
        hD(8,:)  = {'⑧ aPGA / rsADC (0x205)', sprintf('%.2f', gHb), sprintf('rs=%.4f', rsHb), 'MeasFsBrscmPGain[9:6] / PRngsh[5:4]，P/N/AZ 共用'};
        hD(9,:)  = {'⑨ VAFEDACP (0x249)', sprintf('%.4f V', vRefHb), sprintf('%.2f%%', pctHb), sprintf('半桥参考 = 占比 × VSENS (VSENS=%.2f V, Table 3)', vsHb)};
        hD(10,:) = {'⑩ 半桥正电压 VBRP − VBOT', sprintf('%.4f V', vbrp), sprintf('%.4f mV', vbrp*1000), ...
            sprintf('VBRP = VAFEDACP + ((p_hb−rsADC)/aPGA)·VSENS = %.4f + (%.6f−%.4f)/%.2f×%.2f', vRefHb, pHb, rsHb, gHb, vsHb)};
        hD(11,:) = {'⑪ 半桥负电压 VBRN − VBOT', sprintf('%.4f V', vbrn), sprintf('%.4f mV', vbrn*1000), ...
            sprintf('VBRN = VAFEDACP − ((n_hb−rsADC)/aPGA)·VSENS = %.4f − (%.6f−%.4f)/%.2f×%.2f', vRefHb, nHb, rsHb, gHb, vsHb)};
        hD(12,:) = {'⑫ 半桥差分 ΔV_hb = VBRP − VBRN', sprintf('%.4f mV', dvHb*1000), sprintf('%.6f V', dvHb), ...
            '= VSENS·(p_hb−n_hb)/aPGA = VSENS·((0x00−0x0F)/2^15)/aPGA'};
        hD(13,:) = {'⑬ 共模 (VBRP+VBRN)/2', sprintf('%.4f V', vcmHb), sprintf('%.4f mV', vcmHb*1000), ...
            sprintf('相对 BOT；Zbrscm=(0x00−0x0F)/2=%.1f', zcm)};
        hD(14,:) = {'⑭ 相对参考摆幅 (VBRP−VAFEDACP / VAFEDACP−VBRN)', sprintf('%.4f / %.4f mV', dvp*1000, dvn*1000), '—', ...
            '正端高于参考量 / 负端低于参考量 (按 0x205 增益量程反推)'};
        resultTbl.Data = hD;
        applyResStyles([8 9], [1 2 3 4 5], [6 7 10 11 12 13 14]);

        lblOP.Text  = sprintf('VBRP − VBOT = %.4f V', vbrp);
        lblFC1.Text = sprintf('VBRN − VBOT = %.4f V', vbrn);
        lblFC2.Text = sprintf('ΔV_hb = %.4f mV', dvHb*1000);
        lblNet.Text = sprintf('半桥(相对 BOT): VBRP=%.4f V, VBRN=%.4f V, ΔV_hb=%.4f mV, 共模=%.4f V', ...
            vbrp, vbrn, dvHb*1000, vcmHb);
    end

    function D = blankRamTable()
    %BLANKRAMTABLE RAM 表清零后的占位内容 (地址/寄存器名保留, 数值列清空)
        D = cell(128,6);
        for a = 0:127
            D{a+1,1} = sprintf('0x%02X', a);
            D{a+1,2} = wrapCell(defs.ram{a+1,2}, RAM_FIX(2)-12);
            D{a+1,3} = '—';
            D{a+1,4} = '—';
            D{a+1,5} = cfgCellText(cfgDefaultRam(a), NaN);
            D{a+1,6} = wrapCell(defs.ram{a+1,3}, RAM_DESC_W-12);
        end
    end

    function clearCmpTable()
    %CLEARCMPTABLE 实板对比表清零后的占位内容
        D = cell(16,4);
        names = {'FB_raw (0x01)', 'FB 自动归零 (0x04)', '反推 ΔV (mV)', ...
                 '温度 raw 输入', 'T_int 温度 (°C, 0x02→0x23)', 'T_ext 温度 (°C, 0x03→0x25)', ...
                 'FB OP (0x11)', 'br1_norm (0x2A)', 'SENT FC1 (0x7A)', 'FC1 链路检查', ...
                 'br1_norm 检查', '补偿温度源 0x28', 'FB 物理压力 (bar)', 'HB OP (0x15)', ...
                 'SENT FC2 (0x79)', 'IC 状态 / 故障'};
        for k = 1:16
            D(k,:) = {names{k}, '—', '—', '已清零 — 请连接芯片后读取实时链路'};
        end
        for k = 1:16
            D{k,4} = wrapCell(D{k,4}, CMP_DESC_W-12);
        end
        cmpTbl.Data = D;
    end

    function onClearAll(~,~)
    %ONCLEARALL 清零: 清空所有读数缓存与表格数值 (不清连接, 同时清除已载入配置文件信息)
    %
    %   清除范围:
    %     * RAM 输出内存缓存 (cache.ram) -> RAM 表恢复为占位
    %     * NVM / Shadow 全部页缓存      -> NVM 表恢复为"尚未读取"
    %     * 实板对比表 18 行             -> 恢复为占位
    %     * 从芯片读入的 FB 归零值 (simFB_AZ / simFB_raw)
    %     * 已载入的配置文件信息 (xmlCfg / "配置文件默认"列 / 载入状态; 保留默认配置路径)
    %   不动: 串口连接状态、下拉框当前选择、左侧手动输入参数
        cache.ram = [];
        cache.ramMode = '';
        % 配置文件信息一并清除 (须在建占位表前清, 使"配置文件默认"列一并变 "—")
        % 注意: curCfgKey 保留为当前选中的配置文件路径, 供"保存 GUI 设置"记住默认配置
        xmlCfg = [];
        iniCfg = [];
        cfgPending = true;
        cfgStatLbl.Text = '未载入'; cfgStatLbl.Tooltip = '点"读取配置文件"载入 XML';
        cfgStatLbl.FontColor = [0.85 0.45 0.1];
        nvmStore    = struct('pages', {cell(1, nPages)},    'ok', false(1, nPages),    'allRead', false, 'time', '', 'mode', '');
        shadowStore = struct('pages', {cell(1, numel(shadowIdx))}, 'ok', false(1, numel(shadowIdx)), 'allRead', false, 'time', '', 'mode', '');
        simFB_AZ = 0;
        simFB_raw = [];
        ramInfoLbl.Text = '已清零 — 点击"读取产品"重新读取芯片输出内存';
        ramTbl.Data = blankRamTable();

        % NVM 表: 恢复为"尚未读取"占位
        region = ddRegion.Value;
        idx  = pageDD.Value;
        base = pageBaseOf(region, idx);
        pname = pageNameOf(region, idx);
        clearNvmTable(base, pname, region);
        nvmInfoLbl.Text = sprintf('已清零 — 页 0x%03X (%s) 尚未读取, 点击"读取当前页"或"读取全部"', base, pname);
        nvmProgLbl.Text = '';

        % 实板对比表: 恢复为占位
        clearCmpTable();

        % 输入 / 计算链 页: 与"清零本页"一致 —— 清空本页输入框, 结果表只把数值列置 0,
        %   变量名与公式/说明列保留 (不再整列清成 "—")
        clearInputsPage();
        refreshResult(true);

        % v3.0: 校准页一并清空
        calibXml = []; calibChip = [];
        blankCalibTables();
        calibInfoLbl.Text = '已清零 —— 点"读取配置文件"与"读取产品"分别填入两列';
        calibSrcLbl.Text = '中间值源: —';

        iniStatLbl.Text = '未导入';
        iniStatLbl.FontColor = [0.45 0.5 0.55];
        zssc4169_ecas_log('info', 'GUI', '用户操作: 清零 (清空 RAM/NVM/对比表/校准页/输入计算链读数与缓存, 并清除已载入配置文件信息)');
        refreshLogView();
        drawnow;
    end

    % ================= v3.0: 配置文件显式读取 =================
    function onReadCfgFile(~,~)
    %ONREADCFGFILE 顶部"读取配置文件"按钮: 真正解析当前选中的 ECAS XML 并刷新各表
        key = ddCfgFile.Value;
        if ~ischar(key) || isempty(key) || exist(key, 'file') ~= 2
            uialert(fig,'请先在顶部下拉框选择有效的配置文件','读取配置文件');
            return;
        end
        loadCfgFile(key);
    end

    function setCfgDropdown(key, setVal)
    %SETCFGDROPDOWN 下拉框只保留内置 3 项 + 最多 1 条自定义项 (最后一次读取的位置)
        cfgLabels = cfgLabels(1:3);
        cfgPaths  = cfgPaths(1:3);
        if ischar(key) && ~isempty(key) && all(key >= 32) && exist(key, 'file') == 2 ...
                && ~any(strcmp(cfgPaths, key))
            [~, fn] = fileparts(key);
            cfgLabels{end+1} = ['自定义: ' fn];
            cfgPaths{end+1}  = key;
        end
        oldFcn = ddCfgFile.ValueChangedFcn;
        ddCfgFile.ValueChangedFcn = [];
        ddCfgFile.Items     = [cfgLabels, {'浏览其他文件...'}];
        ddCfgFile.ItemsData = [cfgPaths, {''}];
        if setVal
            if isempty(key), ddCfgFile.Value = cfgPaths{1};
            else,            ddCfgFile.Value = key; end
        end
        ddCfgFile.ValueChangedFcn = oldFcn;
    end

    % ================= v3.0: 界面字号 / GUI 设置保存 =================
    function onFontScaleChanged(src,~)
        v = edFontScale.Value;
        if ~isfinite(v) || v < 0.7 || v > 2.0
            edFontScale.Value = fontScale;
            return;
        end
        fontScale = v;
        applyFontScale();
        infoLabel.Text = sprintf('界面字号 %.2f (点"保存 GUI 设置"写入本地)', fontScale);
        zssc4169_ecas_log('info','GUI','界面字号调整为 %.2f', fontScale);
    end

    function onSaveGuiSettings(~,~)
    %ONSAVEGUISETTINGS 把窗口位置/大小、界面字号、当前页签、配置文件写入本地 gui_settings.json
        S = zssc4169_ecas_guiset('load');
        S.pos       = fig.Position;
        % 钳制到当前屏幕内, 避免保存下超屏尺寸 (换机器/换分辨率后无法还原)
        ssNow = get(groot,'ScreenSize');
        S.pos(3) = min(S.pos(3), max(1000, ssNow(3)));
        S.pos(4) = min(S.pos(4), max(600,  ssNow(4)));
        S.pos(1) = min(max(0, S.pos(1)), max(0, ssNow(3) - S.pos(3)));
        S.pos(2) = min(max(0, S.pos(2)), max(0, ssNow(4) - S.pos(4)));
        S.fontScale = fontScale;
        S.cfgFile   = curCfgKey;
        S.port      = portEdit.Value;
        iniKey = strtrim(edIniFile.Value);
        if ischar(iniKey) && exist(iniKey, 'file') == 2
            S.iniFile = iniKey;
        else
            S.iniFile = '';
        end
        S.stamp     = datestr(now, 'yyyy-mm-dd HH:MM:SS');
        try
            idx = find(cellfun(@(t) isequal(t, tabs.SelectedTab), tabList), 1);
            if ~isempty(idx), S.lastTab = idx; end
        catch
        end
        try
            zssc4169_ecas_guiset('save', S);
            infoLabel.Text = sprintf('GUI 设置已保存 (%s)', zssc4169_ecas_guiset('file'));
            zssc4169_ecas_log('info','GUI','保存 GUI 设置: 位置 %s, 字号 %.2f, 页签 %d', ...
                mat2str(fig.Position), fontScale, S.lastTab);
        catch ME
            uialert(fig, ME.message, '保存 GUI 设置失败');
        end
    end

    function onShowVersionLog(~,~)
    %ONSHOWVERSIONLOG 显示版本日志 (VERSION_LOG.md)
        try
            zssc4169_ecas_versionlog('write');
        catch
        end
        txt = zssc4169_ecas_versionlog('read');
        [~, p] = zssc4169_ecas_versionlog('file');   % 注意: 该函数第一个输出是 txt, 路径要用第二个
        f2 = uifigure('Name', sprintf('版本日志  %s', V.versionTag), ...
            'Position',[max(20, ss(3)-900-40) max(20, ss(4)-640-40) 900 640],'Color',[1 1 1], ...
            'Theme','light');
        g2 = uigridlayout(f2,[3 1]);
        g2.RowHeight = {34,22,'1x'};
        g2.Padding = [10 8 10 8];
        b2 = uibutton(g2,'push','Text','打开 VERSION_LOG.md 所在文件夹','FontName','Microsoft YaHei', ...
            'FontSize',12,'ButtonPushedFcn',@(s,e) openFolderOf(p));
        uilabel(g2,'Text',p,'FontName','Consolas','FontSize',11,'FontColor',[0.35 0.4 0.45]);
        ta2 = uitextarea(g2,'Value',txt,'Editable','off','FontName','Consolas','FontSize',11);
        drawnow; lightTitleBarAsync();   % v3.2: 新窗口同样清除深色标题栏
    end

    function onFigResize(~,~)
        recalcTableWidths();
    end

    function onPollResize()
    %ONPOLLRESIZE  定时侦测窗口尺寸变化 -> 重算折行宽度与列宽
    %   (uifigure 的 SizeChangedFcn 在 AutoResizeChildren='on' 时不触发)
        try
            if ~isvalid(fig)
                stop(resizeTimer); delete(resizeTimer);
                return;
            end
            p = fig.Position;
            if numel(p) == 4 && (abs(p(3)-lastFigW) > 2 || abs(p(4)-lastFigH) > 2)
                lastFigW = p(3);  lastFigH = p(4);
                oldCols = calibCols;
                recalcTableWidths();
                if ~isempty(cache.ram), fillRamTable(cache.ram); end
                if ~isequal(oldCols, calibCols)
                    fillCalibTables();   % 列宽变了 -> 校准页单元格折行也要重排
                end
            end
        catch
        end
    end

    % ================= v3.0: 校准页 =================
    function onCalibReadXml(~,~)
    %ONCALIBREADXML 校准页: 读配置文件 (XML) 作为"配置文件值"列的数据源
        if cfgPending || isempty(xmlCfg)
            key = ddCfgFile.Value;
            if isempty(key)
                uialert(fig,'请先在顶部下拉框选择配置文件并点"读取配置文件"','校准页');
                return;
            end
            loadCfgFile(key);
            if isempty(xmlCfg), return; end
        end
        calibXml = zssc4169_ecas_calibsrc('xml', xmlCfg);
        if ~calibXml.ok
            uialert(fig, calibXml.err, '读取配置文件失败');
            return;
        end
        zssc4169_ecas_log('info','GUI','校准页: 读取配置文件 %s', calibXml.label);
        fillCalibTables();
    end

    function onCalibReadChip(~,~)
    %ONCALIBREADCHIP 校准页: 读产品内部 (NVM + 输出内存) 作为"产品值"列的数据源
        if isempty(hw)
            uialert(fig,'请先点击顶部"连接芯片"','未连接');
            return;
        end
        calibChip = zssc4169_ecas_calibsrc('chip', hw);
        if ~calibChip.ok
            uialert(fig, calibChip.err, '读取产品失败');
            return;
        end
        zssc4169_ecas_log('info','GUI','校准页: 读取产品 %s', calibChip.label);
        fillCalibTables();
    end

    function onCalibClear(~,~)
        calibXml = []; calibChip = [];
        blankCalibTables();
        calibInfoLbl.Text = '已清零 (本页) —— 点"读取配置文件"与"读取产品"分别填入两列';
        calibSrcLbl.Text = '中间值源: —';
        zssc4169_ecas_log('info','GUI','校准页: 清零本页');
    end

    function blankCalibTables()
    %BLANKCALIBTABLES 校准页清零: 五个大框的表格与两行摘要全部恢复为占位
        for k = 1:nCh
            chk = calibDefs.channels(k);
            items = chk.items;
            D = cell(numel(items),5);
            for i = 1:numel(items)
                D{i,1} = wrapCell(items{i}.name, (calibCols(1)-12)/fontScale);
                D{i,2} = addrText(items{i}.addr);
                D{i,3} = '—';
                D{i,4} = '—';
                D{i,5} = '—';
            end
            calibTbl{k}.Data = D;
            calibGainLbl{k}.Text = '增益 / 量程: —';
            calibRawLbl{k}.Text  = '原始量: —';
        end
    end

    function fillCalibTables()
    %FILLCALIBTABLES 用"配置文件"与"产品内部"两个数据源刷新五个校准大框
        hasXml  = ~isempty(calibXml)  && calibXml.ok;
        hasChip = ~isempty(calibChip) && calibChip.ok;
        if ~hasXml && ~hasChip
            blankCalibTables();
            return;
        end
        if hasChip
            src = calibChip;  srcName = '产品内部';
        else
            src = calibXml;   srcName = '配置文件';
        end
        calibSrcLbl.Text = ['中间值源: ' srcName];
        parts = {};
        if hasXml,  parts{end+1} = ['配置: ' calibXml.label];  end %#ok<AGROW>
        if hasChip, parts{end+1} = ['产品: ' calibChip.label]; end %#ok<AGROW>
        calibInfoLbl.Text = strjoin(parts, '   |   ');

        for k = 1:nCh
            chk = calibDefs.channels(k);
            giChip = gainInfoOf(chk, calibChip);
            giXml  = gainInfoOf(chk, calibXml);
            calibGainLbl{k}.Text = gainSummary(chk, giXml, giChip);

            gi = giChip;  if ~gi.ok, gi = giXml; end
            R = zssc4169_ecas_calibraw(chk, src.ram, cfg, ...
                struct('aPGA', gi.aPGA, 'rsADC', gi.rsADC, 'src', srcName));
            calibRawLbl{k}.Text = rawSummary(chk, R);

            items = chk.items;
            D = cell(numel(items),5);
            for i = 1:numel(items)
                itm = items{i};
                Dx = []; Dc = [];
                if hasXml,  Dx = zssc4169_ecas_calibeval(itm, calibXml.getWord,  cfg); end
                if hasChip, Dc = zssc4169_ecas_calibeval(itm, calibChip.getWord, cfg); end
                nm = itm.name;
                if ~isempty(Dx) && ~isempty(Dc) && ~strcmp(Dx.midShort, Dc.midShort)
                    nm = [itm.name '  ≠'];    % 产品内部值与配置文件默认值不一致
                end
                % 折行宽度按 1/字号 折算: 字号放大后同样的像素宽度只能放下更少的字
                D{i,1} = wrapCell2(nm, (calibCols(1)-12)/fontScale);
                D{i,2} = wrapCell2(addrRange(itm), (calibCols(2)-12)/fontScale);
                D{i,3} = valText(Dx, (calibCols(3)-12)/fontScale);
                D{i,4} = valText(Dc, (calibCols(4)-12)/fontScale);
                D{i,5} = wrapCell2(midText(Dx, Dc), (calibCols(5)-12)/fontScale);
            end
            calibTbl{k}.Data = D;
        end
    end

    function gi = gainInfoOf(ch, src)
    %GAININFOOF 取该通道的 PGA 增益 / 量程平移 (码值 + 中间值) 与中间寄存器整字
        gi = struct('ok', false, 'aPGA', NaN, 'rsADC', NaN, 'gCode', NaN, 'rCode', NaN, ...
            'gWord', NaN, 'rWord', NaN, 'gAddr', ch.gainAddr, 'rAddr', ch.rngAddr);
        if isempty(src) || ~src.ok || ch.gainAddr <= 0, return; end
        gw = src.getWord(ch.gainAddr);
        if isnan(gw), return; end
        gi.gWord = gw;
        gi.gCode = bitand(bitshift(gw, -ch.gainLo), 2^(ch.gainHi-ch.gainLo+1)-1);
        g = cfg.adc.gainTable(gi.gCode+1);
        if isnan(g), return; end
        gi.aPGA = g;  gi.ok = true;
        rw = src.getWord(ch.rngAddr);
        if ~isnan(rw)
            gi.rWord = rw;
            gi.rCode = bitand(bitshift(rw, -ch.rngLo), 2^(ch.rngHi-ch.rngLo+1)-1);
            gi.rsADC = cfg.adc.rngTable(gi.rCode+1);
        end
    end

    function s = gainSummary(ch, giXml, giChip)
    %GAINSUMMARY 增益/量程单独一行: 同时给出产品侧与配置侧的码值(中间寄存器)与中间值
        if ch.gainAddr <= 0
            s = '增益/量程: 无 (PTAT 按集成传感器元件默认设置配置, 手册 3.4)';
            return;
        end
        s = sprintf('增益/量程  产品: %s\n           配置: %s', gainOne(giChip), gainOne(giXml));
    end

    function s = gainOne(gi)
        if ~gi.ok
            s = '— (未读取)';
            return;
        end
        s = sprintf('PGA %dHEX→%.2f×, 量程 %dHEX→%.4f (0x%03X=0x%04X)', ...
            gi.gCode, gi.aPGA, gi.rCode, gi.rsADC, gi.gAddr, gi.gWord);
    end

    function s = rawSummary(ch, R)
    %RAWSUMMARY 原始量一行: 原始计数 + 反算的 mV / 电压 / °C
        if isempty(R) || isnan(R.raw)
            s = '原始量: — (需读产品才有 RAM 原始量)';
            return;
        end
        switch ch.key
            case 'FB'
                s = sprintf('FB_raw(0x01)=%d AZ(0x04)=%d 净=%d | ΔV=%.3f mV | VADC=%.5f V', ...
                    R.raw, R.az, R.net, R.mv, R.volt);
            case 'HB'
                s = sprintf('HB_p(0x00)=%d AZ(0x0E)=%d 净=%d | ΔV=%.3f mV | HB_n(0x0F)=%d', ...
                    R.raw, R.az, R.net, R.mv, R.raw2);
            case 'ExtT'
                s = sprintf('T_EXT1(0x03)=%d | 输入 %.5f V | 温度 %.3f °C (0x25=%d)', ...
                    R.raw, R.volt, R.temp, R.op);
            case 'IcT'
                s = sprintf('PTAT(0x02)=%d | 温度 %.3f °C (0x23=%d)', R.raw, R.temp, R.op);
            case 'CM'
                s = sprintf('p(0x00)=%d n(0x0F)=%d Zbrscm=%.1f | 输入 %.5f V', ...
                    R.raw, R.raw2, R.net, R.volt);
            otherwise
                s = '原始量: —';
        end
    end

    function s = addrText(a)
        if a > 0, s = sprintf('0x%03X', a); else, s = '—'; end
    end

    function s = addrRange(itm)
    %ADDRRANGE  多字系数块显示地址范围 (单字项沿用 addrText)
    %   权重类项 (polyW/polyW4/coefO/coefG) 的"值"列只显示权重字, 地址列也只标权重字地址,
    %   与值列保持一致; 系数类项才标整块区间。
        seq = [];
        isW = any(strcmp(itm.kind, {'polyW','polyW4','coefO','coefG'}));
        if isfield(itm,'wAddr')  && itm.wAddr  > 0, seq(end+1) = itm.wAddr;  end
        if ~isW && isfield(itm,'cAddrs') && ~isempty(itm.cAddrs)
            seq = [seq, itm.cAddrs(:)'];
        end
        if isfield(itm,'addr')   && itm.addr   > 0 && ~any(seq == itm.addr), seq(end+1) = itm.addr; end
        if isempty(seq), s = '—'; return; end
        if numel(seq) == 1, s = addrText(seq(1)); return; end
        s = sprintf('0x%03X-0x%03X', min(seq), max(seq));   % 两端都带 0x 前缀, 避免 "0x06D-70" 歧义
    end

    function s = valText(D, maxPx)
    %VALTEXT  数值列: 多字系数块显示全部寄存器的 16-bit 字, 单字项显示该字
        if isempty(D) || ~D.hasVal
            s = '—';
            return;
        end
        if isfield(D,'hexAll') && ~isempty(D.hexAll)
            s = wrapCell2(D.hexAll, maxPx);
        else
            s = D.hex;
        end
    end

    function s = midText(Dx, Dc)
    %MIDTEXT 中间值列: 优先取产品侧; 与配置文件侧不一致时由"项目"列加 ≠ 标记
        if ~isempty(Dc) && ~isempty(Dc.midShort)
            s = Dc.midShort;
        elseif ~isempty(Dx) && ~isempty(Dx.midShort)
            s = Dx.midShort;
        else
            s = '—';
        end
    end

    % ================= v3.0: 字号与表格列宽 =================
    function captureFontBase()
    %CAPTUREFONTBASE 记录所有组件的基准字号, 供字号缩放时按比例还原
        fontBase = {};
        h = findall(fig);
        for k = 1:numel(h)
            try
                fs = h(k).FontSize;
                if isnumeric(fs) && isscalar(fs) && isfinite(fs) && fs > 0
                    fontBase{end+1} = {h(k), fs}; %#ok<AGROW>
                end
            catch
            end
        end
    end

    function applyFontScale()
    %APPLYFONTSCALE 按 fontScale 放大全部文字, 并同步放大表格列宽 (避免放大后被裁切)
        for k = 1:numel(fontBase)
            try
                set(fontBase{k}{1}, 'FontSize', fontBase{k}{2} * fontScale);
            catch
            end
        end
        recalcTableWidths();
        fillCalibTables();      % 字号变了 -> 校准页折行宽度也要重算
        drawnow;
    end

    function recalcTableWidths()
    %RECALCTABLEWIDTHS 依当前窗口宽度与界面字号重算各表列宽
    %   末列 (说明列) 用 'auto': 随窗口自动填满剩余宽度, 不留白也不出横向滚动条
        try
            p = fig.Position;
            w = max(1100, p(3));
            % v3.1: 输入面板已移入页签, 主区只有 tabgroup 一列 -> 全宽
            rw = w - 20;
            tw = max(560, rw - 18);
            s  = fontScale;
            ramFix = max(40, round(RAM_FIX * s));
            nvmFix = max(40, round(NVM_FIX * s));
            cmpFix = max(60, round(CMP_FIX * s));
            resFix = max(60, round(RES_FIX * s));
            RAM_DESC_W = max(180, tw - sum(ramFix) - 24);
            NVM_DESC_W = max(180, tw - sum(nvmFix) - 24);
            CMP_DESC_W = max(180, tw - sum(cmpFix) - 24);
            RES_DESC_W = max(240, tw - sum(resFix) - 84);
            ramTbl.ColumnWidth    = [num2cell(ramFix(1:5)),  {'auto'}];
            nvmTbl.ColumnWidth    = [num2cell(nvmFix(1:5)),  {'auto'}];
            cmpTbl.ColumnWidth    = [num2cell(cmpFix(1:3)),  {'auto'}];
            resultTbl.ColumnWidth = [num2cell(resFix(1:3)),  {RES_DESC_W}];
            % 校准页: 2 列大框, 表格列宽随右侧区域宽度按比例放大
            %   (窗口拉宽 -> 表格变宽 -> 长数值不再折行, 这是"提高可读性"的直接手段)
            %   注意: 列宽总和必须等于表格可用宽, 不能再乘字号缩放, 否则超出容器把末列挤出可视区;
            %   字号变大时改为把折行宽度按 1/字号 折算 (见 fillCalibTables)
            % v3.1: 校准页已改为子页签切换 (单栏), 表格可用宽 = 整个主区宽
            cgridW = max(360, rw - 20);
            calibW = cgridW - 24;                  % 扣掉表格边框与滚动条
            cc = round(CALIB_FIX * (calibW / sum(CALIB_FIX)));
            cc(2) = max(58, cc(2));
            cc(5) = max(76, cc(5));
            calibCols = cc;
            for k = 1:nCh
                calibTbl{k}.ColumnWidth = num2cell(cc);
            end
        catch ME
            zssc4169_ecas_log('warn','GUI','重算列宽失败: %s', ME.message);
        end
    end

    function onClose(~,~)
        try
            if ~isempty(resizeTimer) && isvalid(resizeTimer)
                stop(resizeTimer); delete(resizeTimer);
            end
        catch
        end
        try
            if ~isempty(hw), hw.disconnect(); end
        catch
        end
        zssc4169_ecas_log('info', 'SYS', 'GUI 关闭');
        zssc4169_ecas_log('close');
        delete(fig);
    end

    function refreshLogView()
        if isempty(V), return; end
        try
            logArea.Value = zssc4169_ecas_log('tail', 500);
            logPathLbl.Text = ['v' V.version ' | 日志: ' zssc4169_ecas_log('file')];
        catch
        end
    end

    function onCopyLogPath(~,~)
        f = zssc4169_ecas_log('file');
        try
            clipboard('copy', f);
            infoLabel.Text = '日志路径已复制到剪贴板';
        catch
            zssc4169_ecas_log('warn', 'GUI', '复制日志路径失败');
        end
    end

    function ports = scanComPorts()
    %SCANCOMPORTS 扫描本机当前可用串口 (serialportlist), 失败返回空
        ports = {};
        try
            p = serialportlist("available");
            ports = cellstr(p(:));
        catch
            ports = {};
        end
        ports = ports(:)';
        ports = ports(~cellfun(@isempty, ports));
    end

    function c = sortComPorts(c)
    %SORTCOMPORTS 按 COM 编号升序排列端口名
        if isempty(c), c = {}; return; end
        num = nan(1, numel(c));
        for k = 1:numel(c)
            tk = regexp(c{k}, '(\d+)\s*$', 'tokens', 'once');
            if ~isempty(tk), num(k) = str2double(tk{1}); end
        end
        [~, ix] = sortrows([num(:), (1:numel(c))']);
        c = c(ix);
    end

    function refreshPortItems()
    %REFRESHPORTITEMS 重新扫描本机串口并刷新 COM 下拉框, 保持当前选择
        cur = portEdit.Value;
        items = sortComPorts(unique([scanComPorts(), {cur, 'COM3'}], 'stable'));
        if ~isequal(items, portEdit.Items)
            portEdit.Items = items;
        end
        if any(strcmp(items, cur))
            portEdit.Value = cur;
        end
    end

    function onConnect(~,~)
        refreshPortItems();   % 重新扫描可用串口, 后插上的设备也能在下拉框里选到
        lampLabel.Text = '● 连接中...';
        lampLabel.FontColor = [0.85 0.55 0.1];
        infoLabel.Text = sprintf('正在打开 %s 并进入命令模式...', portEdit.Value);
        drawnow;
        try
            hwNew = zssc4169_ecas_hw(strtrim(portEdit.Value));
            [ok,msg] = hwNew.connect();
        catch ME
            ok = false; msg = ME.message; hwNew = [];
        end
        if ok
            hw = hwNew;
            hwCfg = []; hwCfgInfo = [];
            srcTag = sprintf('芯片 %s', hw.portName);
            % v3.1: 连接芯片端口时不再自动清零 —— 保留当前 RAM/NVM/校准页读数,
            %   方便用户先看数据; 需要清空时请手动点顶部"清零 (清空读数)"。
            %   仅把已有读数的来源标注保留, 并在信息栏提示当前是否已刷新为芯片值。
            if ~isempty(cache.ram)
                ramInfoLbl.Text = [strtrim(ramInfoLbl.Text) ' ｜ 已连接(旧读数保留, 点"读取产品"刷新为芯片值)'];
            else
                ramInfoLbl.Text = '已连接 — 请点击"读取产品"读取芯片输出内存';
            end
            if ~isempty(calibChip)
                calibInfoLbl.Text = '已连接 — 产品值仍为原读数, 点"读取产品"刷新';
            else
                calibInfoLbl.Text = '已连接 — 点"读取产品"读取芯片内部值';
            end
            zssc4169_ecas_log('info', 'GUI', '已连接: 保留已有读数(不再自动清零), 需刷新请点"读取产品"/"读取全部"');
            % 读取 NVM ID 与 IC 状态 (同时写入日志)
            pid = hw.productCode();
            nid = hw.nvmId();
            ic  = hw.readIcStatus();
            hwDesc = sprintf('产品码 0x%04X | NVM ID %s | IC状态 0x%X', pid, nid, ic);
            zssc4169_ecas_log('info', 'GUI', '已连接 %s: %s', hw.portName, hwDesc);
            % v3.0: 连接后自动读 Data0 页(0x040)解码实板标定系数, 左侧模型立即改用实板系数
            try
                d0w = hw.readNvmPage(0x040);
                [hwCfgTmp, hwCfgInfoTmp] = zssc4169_ecas_decode_data0(d0w, cfg);
                hwCfg = hwCfgTmp; hwCfgInfo = hwCfgInfoTmp;
                zssc4169_ecas_log('info', 'GUI', '已自动解码实板 Data0 系数 (0x040), 模型改用实板系数');
            catch ME
                zssc4169_ecas_log('warn', 'GUI', '自动解码实板 Data0 失败: %s', ME.message);
            end
            lampLabel.Text = '● 已连接';
            lampLabel.FontColor = [0.1 0.6 0.25];
            btnDisconnect.Enable = 'on';
            btnConnect.Enable = 'off';
            portEdit.Enable = 'off';
            infoLabel.Text = hwDesc;
            srcLabel.Text = ['来源: ' srcTag];
        else
            hw = [];
            lampLabel.Text = '● 未连接';
            lampLabel.FontColor = [0.55 0.55 0.55];
            infoLabel.Text = ['连接失败: ' strrep(msg, char(10), ' ')];
        end
        refreshPortItems();   % 重新扫描本机可用串口
        drawnow;
        refreshLogView();
    end

    function onDisconnect(~,~)
        if ~isempty(hw)
            hw.disconnect();
        end
        hw = [];
        % v3.1: 断开按钮只关闭串口, 不清零任何读数 —— RAM/NVM/Shadow/实板对比/
        %   校准页的产品值与缓存原样保留, 来源标注也不变; 需要清空时由用户
        %   手动点顶部"清零 (清空读数)"或校准页"清零本页"。
        lampLabel.Text = '● 未连接';
        lampLabel.FontColor = [0.55 0.55 0.55];
        btnDisconnect.Enable = 'off';
        btnConnect.Enable = 'on';
        portEdit.Enable = 'on';
        infoLabel.Text = '已断开 — 仅关闭串口, 已有读数保留 (需清零请点"清零 (清空读数)")';
        refreshPortItems();   % 重新扫描本机可用串口
        zssc4169_ecas_log('info', 'GUI', '用户操作: 断开芯片连接 (仅关闭端口, 保留已有读数)');
        refreshLogView();
    end

    function fillHbFromRam(r)
    %FILLHBFROMRAM 从 RAM 快照 r (mod 65536) 取半桥 raw 0x00/0x0F/0x0E 填入半桥输入框
        edHbP.Value  = signed16(r(0x00+1));
        edHbN.Value  = signed16(r(0x0F+1));
        edHbAz.Value = signed16(r(0x0E+1));
    end

    function ok = readHwInputsAll()
    %READHWINPUTSALL 读一次芯片 RAM 快照, 同时填全桥 (0x01/0x04/ΔV/温度) 与半桥 (0x00/0x0F/0x0E) 两套输入
    %   供"从芯片读全桥 raw"与"从实物导入"共用; 失败已弹窗/记日志, 返回 false
        ok = false;
        % 尚未解码实板 Data0 系数时先读 0x040 解码, 使离线换算与实板对比口径一致 (含实板 IcT/ExtT 系数)
        if isempty(hwCfg)
            try
                d0w = hw.readNvmPage(0x040);
                [hwCfgTmp, hwCfgInfoTmp] = zssc4169_ecas_decode_data0(d0w, cfg);
                hwCfg = hwCfgTmp; hwCfgInfo = hwCfgInfoTmp;
                zssc4169_ecas_log('info', 'GUI', '离线输入: 已解码实板 Data0 系数 (0x040)');
            catch ME
                zssc4169_ecas_log('warn', 'GUI', '离线输入: 实板 Data0 读取/解码失败, 暂用 XML 系数: %s', ME.message);
            end
        end
        try
            ramv = round(hw.readSnapshot());
        catch ME
            zssc4169_ecas_log('error', 'GUI', '读芯片输入失败: %s', ME.message);
            uialert(fig,ME.message,'读取失败');
            return;
        end
        r = mod(ramv, 65536);
        fbraw = signed16(r(0x01+1));
        fbaz  = signed16(r(0x04+1));
        cNow  = baseCfg();
        chSel = tempChan(cNow);
        if strcmp(tempSrc, 'ext')
            traw = signed16(r(0x03+1));   % 外部二极管温度 ADC (sint16, 本板补偿源)
        else
            traw = signed16(r(0x02+1));   % 片内 PTAT 温度 ADC (sint16)
        end
        simFB_AZ = fbaz;             % 模型 p=(FB_raw-FB_AZ)/2^15, 与芯片调理口径一致
        simFB_raw = fbraw;           % 保留芯片原始 0x01, 避免 ΔV 舍入引入 LSB 误差
        % 同一次快照中的半桥 raw (0x00/0x0F/0x0E) 一并填入, 用于半桥计算与 SENT FC2
        fillHbFromRam(r);
        [vin_mV,~] = zssc4169_ecas_adc2mv(fbraw - fbaz, cNow.adc);   % 真实桥路 ΔV: 扣除 0x04 自动归零
        edVin.Value = round(vin_mV*10000)/10000;
        edTraw.Value = traw;
        [~,degC] = zssc4169_ecas_temp(traw, chSel);
        edTemp.Value = round(degC*100)/100;
        [~,degI] = zssc4169_ecas_temp(r(0x02+1), cNow.channels.IcT);
        [~,degE] = zssc4169_ecas_temp(r(0x03+1), cNow.channels.ExtT);
        infoLabel.Text = sprintf('已读入[%s]: FB_raw=%d, FB_AZ(0x04)=%d, FB_raw−FB_AZ=%d, ΔV=%.4fmV, T_raw=%d→%.2f°C (片内%.2f/外部%.2f, %s)', ...
            tempSrcShort(), fbraw, fbaz, fbraw-fbaz, vin_mV, traw, degC, degI, degE, coeffTag());
        zssc4169_ecas_log('info', 'GUI', '离线输入已更新[%s]: FB_raw=%d FB_AZ=%d FB_raw-FB_AZ=%d p=(FB-AZ)/2^15=%.6f ΔV=%.4f mV (已扣0x04), T_raw=%d→%.2f °C (片内=%.2f °C, 外部=%.2f °C; 系数:%s)', ...
            tempSrcShort(), fbraw, fbaz, fbraw-fbaz, (fbraw-fbaz)/32768, vin_mV, traw, degC, degI, degE, coeffTag());
        ok = true;
    end

    function onReadInputs(~,~)
        if isempty(hw)
            uialert(fig,'请先点击"连接芯片"','未连接');
            return;
        end
        if strcmp(calcMode, 'hb')
            % v3.2: 半桥模式: 只读 RAM 0x00/0x0F/0x0E 填入半桥 raw (不动全桥字段)
            try
                ramvH = mod(round(hw.readSnapshot()), 65536);
            catch ME
                zssc4169_ecas_log('error', 'GUI', '读芯片半桥 raw 失败: %s', ME.message);
                uialert(fig, ME.message, '读取失败');
                refreshLogView();
                return;
            end
            fillHbFromRam(mod(ramvH, 65536));
            lblSrc.Text = sprintf('参数来源: 实物 %s | RAM 0x00/0x0F/0x0E', hw.portName);
            lblSrc.Tooltip = lblSrc.Text;
            zssc4169_ecas_log('info', 'GUI', '读芯片半桥 raw: 0x00=%d, 0x0F=%d, 0x0E=%d', ...
                edHbP.Value, edHbN.Value, edHbAz.Value);
            refreshResult();
            refreshLogView();
            return;
        end
        zssc4169_ecas_log('info', 'GUI', '用户操作: 从芯片读全桥 raw / 温度 raw 填入离线仿真输入 (补偿源: %s)', tempSrcLabel());
        if ~readHwInputsAll()
            refreshLogView();
            return;
        end
        refreshResult();
        refreshLogView();
    end

    function onReadRam(~,~)
        ramInfoLbl.Text = '读取中...'; drawnow;
        try
            if ~isempty(hw)
                zssc4169_ecas_log('info', 'GUI', '用户操作: 读取 RAM 输出内存 (芯片 %s, 触发测量 + 52 2A)', hw.portName);
                ramv = round(hw.readSnapshot());
                ramv = mod(ramv, 65536);
                modeTxt = sprintf('芯片 %s (触发测量后读取)', hw.portName);
            else
                R0 = buildModel();
                ramv = double(zssc4169_ecas_simram(cfg, R0));
                modeTxt = '离线仿真 (由当前输入+模型生成)';
                zssc4169_ecas_log('debug', 'GUI', '读取 RAM 输出内存 (离线仿真)');
            end
        catch ME
            ramInfoLbl.Text = '读取失败';
            zssc4169_ecas_log('error', 'GUI', '读取 RAM 失败: %s', ME.message);
            uialert(fig,ME.message,'读取 RAM 失败');
            refreshLogView();
            return;
        end
        cache.ram = double(ramv);
        cache.ramMode = modeTxt;
        fillRamTable(double(ramv));
        if isempty(hw)
            % 离线模式: 第3列由模型算出, 不是芯片实读, 也不等于 XML 默认值
            ramInfoLbl.Text = sprintf('来源: 离线仿真 (模型计算, 全 128 字 0x00–0x7F) | %s', datestr(now,'HH:MM:SS'));
        else
            ramInfoLbl.Text = sprintf('来源: %s | 全部 128 字 (0x00–0x7F) | %s', modeTxt, datestr(now,'HH:MM:SS'));
        end
        % 校准页若已读产品, 同步更新其原始量数据源的 RAM 快照
        if ~isempty(calibChip) && calibChip.ok
            calibChip.ram = cache.ram;
            fillCalibTables();
        end
        refreshLogView();
        % 顶部按钮读完自动切到 RAM 页签, 否则停在别的页签上会看不到结果
        switchToTab(tabRam);
    end

    function onRamCellPick(ev)
        try
            ix = ev.Indices;
            if isempty(ix), return; end
            selRamRow = ix(1);
            a = selRamRow - 1;
            v = NaN;
            if ~isempty(cache.ram) && a+1 <= numel(cache.ram), v = cache.ram(a+1); end
            if isnan(v), v = hex2dec(strtrim(ramTbl.Data{selRamRow,4})); end
            ramDetailTxt.Value = strsplit(ramDecode(a, v, cache.ram, true), sprintf('\n'));
        catch
        end
    end

    function onNvmCellPick(ev)
        try
            ix = ev.Indices;
            if isempty(ix), return; end
            selNvmRow = ix(1);
            addr = hex2dec(strtrim(nvmTbl.Data{selNvmRow,1}));
            hs = strtrim(nvmTbl.Data{selNvmRow,4});
            v = NaN;
            if ~strcmp(hs, '----'), v = hex2dec(hs); end
            nvmDetailTxt.Value = strsplit(nvmDecode(addr, v, ddRegion.Value, true), sprintf('\n'));
        catch
        end
    end

    function onJumpFromRam()
        a = selRamRow - 1;
        if a < 0x40
            uialert(fig, sprintf('RAM 0x%02X 属实时测量/调理区，Table 23 中无对应 NVM/Shadow 地址。\n仅有 0x45 与 0x48–0x76 映射到 NVM/Shadow 0x005 / 0x008–0x036。', a), '地址空间说明');
            return;
        end
        switchToTab(tabNvm);
        ddRegion.Value = 'nvm';
        onRegionChanged();
        mapAddr = a - 0x40;
        if a == 0x45, mapAddr = 0x005; end
        pg = floor(mapAddr/64) + 1;
        pageDD.Value = pg;
        onPageChanged();
        nvmDetailTxt.Value = strsplit(nvmDecode(mapAddr, getNvmWordCached(mapAddr), 'nvm', true), sprintf('\n'));
        nvmInfoLbl.Text = [strtrim(nvmInfoLbl.Text) sprintf(' ｜ 已自动切换到 RAM 0x%02X 对应的 NVM 地址 0x%03X', a, mapAddr)];
    end

    function onJumpFromNvm()
        hs = strtrim(nvmTbl.Data{selNvmRow,1});
        if isempty(hs) || hs(1) ~= '0'
            uialert(fig, '请先在 NVM/Shadow 表中点击选中一个寄存器行', '未选中地址');
            return;
        end
        addr = hex2dec(hs);
        mapRam = -1;
        if addr == 0x005, mapRam = 0x45;
        elseif addr >= 0x008 && addr <= 0x036, mapRam = addr + 0x40;
        end
        if mapRam < 0
            uialert(fig, sprintf('NVM/Shadow 0x%03X 无对应 RAM 输出内存地址 (Table 23)。\n可切换上方"区域"在 NVM 与 Shadow RAM 之间查看同一地址。', addr), '地址空间说明');
            return;
        end
        switchToTab(tabRam);
        ramDetailTxt.Value = strsplit(ramDecode(mapRam, getNvmWordCached(mapRam), cache.ram, true), sprintf('\n'));
        ramInfoLbl.Text = [strtrim(ramInfoLbl.Text) sprintf(' ｜ 已自动切换到 NVM/Shadow 0x%03X 对应的 RAM 地址 0x%02X', addr, mapRam)];
    end

    function onCalibCellPick(k, ev)
        try
            ix = ev.Indices;
            if isempty(ix), return; end
            selCalibCh = k;  selCalibRow = ix(1);
            itm = calibDefs.channels(k).items{selCalibRow};
            Dx = []; Dc = [];
            if ~isempty(calibXml)  && calibXml.ok,  Dx = zssc4169_ecas_calibeval(itm, calibXml.getWord,  cfg); end
            if ~isempty(calibChip) && calibChip.ok, Dc = zssc4169_ecas_calibeval(itm, calibChip.getWord, cfg); end
            lines = {sprintf('通道: %s ｜ 项目: %s ｜ 地址(NVM/Shadow): %s', ...
                calibDefs.channels(k).title, itm.name, addrRange(itm)), ...
                sprintf('瑞萨 GUI 属性: %s ｜ %s', itm.gui, itm.desc)};
            if ~isempty(Dx), lines{end+1} = sprintf('配置文件值: %s → %s', valText(Dx, 200), Dx.mid); end
            if ~isempty(Dc), lines{end+1} = sprintf('产品内部值: %s → %s', valText(Dc, 200), Dc.mid); end
            calibDetailTxt.Value = lines;
        catch
        end
    end

    function onJumpFromCalib()
        itm = calibDefs.channels(selCalibCh).items{selCalibRow};
        a = itm.addr;
        if a <= 0
            uialert(fig, '该项为无地址的固定项', '地址说明');
            return;
        end
        switchToTab(tabNvm);
        ddRegion.Value = 'nvm';
        onRegionChanged();
        pageDD.Value = floor(a/64) + 1;
        onPageChanged();
        w = getNvmWordCached(a);
        nvmDetailTxt.Value = strsplit(nvmDecode(a, w, 'nvm', true), sprintf('\n'));
        nvmInfoLbl.Text = [strtrim(nvmInfoLbl.Text) sprintf(' ｜ 已自动切换到校准项 %s 所在 NVM 地址 0x%03X', itm.name, a)];
    end

    function fillRamTable(ramv)
        D = cell(128,6);
        for a = 0:127
            v = mod(round(ramv(a+1)), 65536);
            % v3.1: Table 23 / §3.1 明确 0x00~0x3F 为 signed 16-bit (sint16, 补码),
            %   0xFFFE 应显示 -2 而不是 65534；0x40~0x7F 为 SENT/SDM 无符号数据
            decV = signed16(v);
            if a >= 0x40
                decV = v;
            end
            D{a+1,1} = sprintf('0x%02X', a);
            D{a+1,2} = wrapCell(defs.ram{a+1,2}, RAM_FIX(2)-12);
            D{a+1,3} = sprintf('%d', decV);
            D{a+1,4} = sprintf('0x%04X', v);
            if a < 64 && ~cfgOutHasSample()
                % 配置文件未附实测样本 (Out0 全零): 0x00~0x3F 是实时测量量, 无出厂默认值可比
                D{a+1,5} = '— 测量量';
            else
                D{a+1,5} = cfgCellText(cfgDefaultRam(a), v);
            end
            cn = defs.ram{a+1,3};
            extra = ramNote(a, v, ramv);
            if ~isempty(extra)
                D{a+1,6} = wrapCell([cn ' ｜ ' extra], RAM_DESC_W-12);
            else
                D{a+1,6} = wrapCell(cn, RAM_DESC_W-12);
            end
        end
        ramTbl.Data = D;
        if selRamRow >= 1 && selRamRow <= 128
            a0 = selRamRow - 1;
            v0 = ramv(a0+1);
            ramDetailTxt.Value = strsplit(ramDecode(a0, v0, ramv, true), sprintf('\n'));
        end
        drawnow;
    end

    % ---------------- v2.0: 配置文件导入与默认值对比 ----------------
    function onCfgFileChanged(~,ev)
        key = ddCfgFile.Value;
        if isempty(key)
            % "浏览其他文件..." 项
            prevKey = ev.PreviousValue;
            if ~ischar(prevKey) || isempty(prevKey), prevKey = defCfgPath; end
            [fn, pth] = uigetfile('*.xml', '选择 ECAS 产品配置文件 (XML)');
            % 注意: uigetfile 取消时返回数值 0 (不是空), 不能只判 isempty
            if isempty(fn) || (isnumeric(fn) && isequal(fn, 0)) || ...
                    isempty(pth) || (isnumeric(pth) && isequal(pth, 0))
                oldFcn = ddCfgFile.ValueChangedFcn;
                ddCfgFile.ValueChangedFcn = [];
                ddCfgFile.Value = prevKey;        % 取消 -> 恢复原选择, 不污染默认配置路径
                ddCfgFile.ValueChangedFcn = oldFcn;
                return;
            end
            key = fullfile(char(pth), char(fn));
            setCfgDropdown(key, true);   % 只保留最后一次读取的自定义位置, 不累积历史
        end
        curCfgKey = key;
        % v3.0: 切换配置文件后不自动解析, 只置"待读取" —— 必须点顶部"读取配置文件"
        cfgPending = true;
        cfgStatLbl.Text = '待读取 (点"读取配置文件")';
        cfgStatLbl.FontColor = [0.85 0.45 0.1];
        zssc4169_ecas_log('info','GUI','已切换配置文件: %s (待读取, 需点"读取配置文件")', key);
        switchToTab(tabRam);
    end

    function loadCfgFile(key)
        t0 = tic;
        X = zssc4169_ecas_xmlcfg(key);
        if ~X.ok
            cfgStatLbl.Text = '载入失败';
            cfgStatLbl.FontColor = [0.75 0.2 0.2];
            zssc4169_ecas_log('error', 'GUI', '导入配置文件失败: %s (%s)', X.err, key);
            uialert(fig, X.err, '导入配置文件失败');
            return;
        end
        xmlCfg = X;
        iniCfg = [];                 % 读取 XML 后以 XML 为配置来源, 清掉先前 INI 覆盖
        iniStatLbl.Text = '未导入';
        iniStatLbl.FontColor = [0.45 0.5 0.55];
        curCfgKey = key;             % v3.0: 记录当前生效的配置文件, 供"保存 GUI 设置"写入
        cfgPending = false;
        cfgStatLbl.Text = sprintf('已载入 %d 页', numel(X.pageNames));
        cfgStatLbl.FontColor = [0.08 0.5 0.36];
        zssc4169_ecas_log('info', 'GUI', '导入配置文件: %s (%d 页, %.2f s)', ...
            X.name, numel(X.pageNames), toc(t0));
        refreshCfgTables();
        % 校准页"配置文件值"列同步 (清零后重新读取配置文件也一并恢复)
        calibXml = zssc4169_ecas_calibsrc('xml', xmlCfg);
        fillCalibTables();
    end

    function refreshCfgTables()
        if ~isempty(cache.ram)
            fillRamTable(cache.ram);
        else
            ramTbl.Data = blankRamTable();   % 无实测值时也立即刷新"配置文件默认"列
        end
        showCachedOrClear();
    end

    function xd = cfgDefaultRam(a)
        % RAM 输出内存默认值: INI 导入的 Table 23 配置镜像字优先, 否则取 XML Out0/Out1 页
        xd = NaN;
        if ~isempty(iniCfg) && a+1 <= numel(iniCfg.ram)
            xd = iniCfg.ram(a+1);
            if ~isnan(xd), return; end
        end
        if isempty(xmlCfg), return; end
        if a+1 <= numel(xmlCfg.out), xd = xmlCfg.out(a+1); end
    end

    function tf = cfgOutHasSample()
        % XML 的 Out0 页是否含实测样本 (量产出厂文件全零 -> 测量区无出厂默认值可比)
        tf = false;
        if ~isempty(xmlCfg) && isfield(xmlCfg, 'outHasSample'), tf = xmlCfg.outHasSample; end
    end

    function xd = cfgDefaultNvm(region, base, k)
        % NVM/Shadow 配置页默认值 (按芯片 flat 地址; Shadow 0x000 = Out0)
        % INI 导入值优先于 XML, 且只作用于 NVM/Shadow 配置地址
        xd = NaN;
        if strcmp(region, 'shadow') && base == 0
            if isempty(xmlCfg), return; end
            if k+1 <= numel(xmlCfg.out), xd = xmlCfg.out(k+1); end
            return;
        end
        a = base + k;
        if ~isempty(iniCfg) && a >= 0 && a < numel(iniCfg.nvm)
            xd = iniCfg.nvm(a+1);
            if ~isnan(xd), return; end
        end
        if isempty(xmlCfg), return; end
        if a >= 0 && a < numel(xmlCfg.nvm), xd = xmlCfg.nvm(a+1); end
    end

    function s = cfgCellText(xd, v)
        % 配置文件默认值单元格: "≠ 0x1234" = 与芯片实测值不同
        if isnan(xd)
            s = '—';
        elseif ~isnan(v) && v ~= xd
            s = sprintf('≠ 0x%04X', xd);
        else
            s = sprintf('0x%04X', xd);
        end
    end

    function n = countPageDiff(w, base, region)
        n = 0;
        if isempty(xmlCfg), return; end
        for k = 0:63
            if isnan(w(k+1)), continue; end
            xd = cfgDefaultNvm(region, base, k);
            if ~isnan(xd) && w(k+1) ~= xd, n = n + 1; end
        end
    end

    % ---------------- NVM / Shadow RAM 辅助 ----------------
    function bases = regionBases(region)
        if strcmp(region, 'nvm')
            bases = nvmBases;
        else
            bases = shadowBases;
        end
    end

    function items = regionItems(region)
        if strcmp(region, 'nvm')
            items = pageItemsAll;
        else
            items = shadowItems;
        end
    end

    function st = getStore(region)
        if strcmp(region, 'nvm')
            st = nvmStore;
        else
            st = shadowStore;
        end
    end

    function setStore(region, st)
        if strcmp(region, 'nvm')
            nvmStore = st;
        else
            shadowStore = st;
        end
    end

    function base = pageBaseOf(region, idx)
        if strcmp(region, 'nvm')
            base = defs.pages{idx,1};
        else
            base = defs.pages{shadowIdx(idx),1};
        end
    end

    function pname = pageNameOf(region, idx)
        if strcmp(region, 'nvm')
            pname = defs.pages{idx,2};
        else
            pname = defs.pages{shadowIdx(idx),2};
        end
    end

    function w = simPage(region, base)
        w = double(zssc4169_ecas_simnvm(cfg, base));
        w = w(:);
        if base == 0x280
            w(17:64) = NaN;   % 与实板一致: NVM/Shadow 的 0x280 均仅 0x280~0x28F 16 字可读
        end
    end

    function onRegionChanged(~,~)
        region = ddRegion.Value;
        items  = regionItems(region);
        pageDD.Items = items;
        pageDD.ItemsData = (1:numel(items))';
        bases = regionBases(region);
        k = find(bases == curBase, 1);
        if isempty(k), k = min(9, numel(bases)); end
        pageDD.Value = k;
        curBase = bases(k);
        if strcmp(region, 'shadow')
            btnReadNvmAll.Text = '读取全部 Shadow (11页)';
        else
            btnReadNvmAll.Text = '读取全部 NVM (16页)';
        end
        zssc4169_ecas_log('info', 'GUI', '用户操作: 切换内存区域到 %s', upper(region));
        showCachedOrClear();
    end

    function onPageChanged(~,~)
        region = ddRegion.Value;
        bases = regionBases(region);
        k = pageDD.Value;
        curBase = bases(k);
        zssc4169_ecas_log('debug', 'GUI', '切换页: %s 0x%03X', upper(region), curBase);
        showCachedOrClear();
    end

    function showCachedOrClear()
        region = ddRegion.Value;
        idx  = pageDD.Value;
        base = pageBaseOf(region, idx);
        pname = pageNameOf(region, idx);
        st = getStore(region);
        w = nan(64,1);
        if ~isempty(st.pages{idx}), w = st.pages{idx}; end
        if any(~isnan(w))
            fillNvmTable(w, base, pname, region);
            nDiff = countPageDiff(w, base, region);
            if st.allRead
                nTot = numel(regionBases(region));
                nvmInfoLbl.Text = sprintf('缓存: 全部读取 %d/%d 页 | %s | %s | 本页与配置文件差异 %d/64 字', ...
                    sum(st.ok), nTot, st.mode, st.time, nDiff);
            else
                nvmInfoLbl.Text = sprintf('缓存: 当前页 0x%03X (%s) | %s | %s | 本页与配置文件差异 %d/64 字', ...
                    base, pname, st.mode, st.time, nDiff);
            end
        else
            clearNvmTable(base, pname, region);
            nvmInfoLbl.Text = sprintf('页 0x%03X (%s) 尚未读取 — 点击"读取当前页"或"读取全部"', base, pname);
        end
        nvmProgLbl.Text = '';
    end

    function clearNvmTable(base, pname, region)
        D = cell(64,6);
        for k = 0:63
            a = base + k;
            nm = nvmLookup(a, pname);
            D{k+1,1} = sprintf('0x%03X', a);
            D{k+1,2} = wrapCell(nm, NVM_FIX(2)-12);
            D{k+1,3} = '—';
            D{k+1,4} = '—';
            D{k+1,5} = cfgCellText(cfgDefaultNvm(region, base, k), NaN);
            D{k+1,6} = wrapCell(sprintf('尚未读取 (页 0x%03X %s)', base, pname), NVM_DESC_W-12);
        end
        nvmTbl.Data = D;
        drawnow;
    end

    function onReadNvm(~,~)
        region = ddRegion.Value;
        idx  = pageDD.Value;
        base = pageBaseOf(region, idx);
        pname = pageNameOf(region, idx);
        nvmInfoLbl.Text = sprintf('读取 0x%03X (%s) ...', base, pname);
        nvmProgLbl.Text = '读取中...'; drawnow;
        zssc4169_ecas_log('info', 'GUI', '用户操作: 读取当前页 [%s] 0x%03X (%s)', upper(region), base, pname);
        try
            if ~isempty(hw)
                if strcmp(region, 'nvm')
                    w = hw.readNvmPage(base);
                else
                    w = hw.readRamPage(base);
                end
                modeTxt = sprintf('芯片 %s (%s)', hw.portName, upper(region));
            else
                w = simPage(region, base);
                modeTxt = '离线仿真 (XML页镜像, 与"配置文件默认"列同源, 未读芯片)';
            end
        catch ME
            nvmInfoLbl.Text = '读取失败';
            nvmProgLbl.Text = '';
            zssc4169_ecas_log('error', 'GUI', '读取当前页 0x%03X 失败: %s', base, ME.message);
            uialert(fig,ME.message,'读取失败');
            refreshLogView();
            return;
        end
        st = getStore(region);
        st.pages{idx} = w(:);
        st.ok(idx)    = any(~isnan(w));
        st.mode       = modeTxt;
        st.time       = datestr(now,'HH:MM:SS');
        if ~st.ok(idx), st.allRead = false; end
        setStore(region, st);
        fillNvmTable(w, base, pname, region);
        if ~st.ok(idx)
            nvmInfoLbl.Text = sprintf('0x%03X (%s): 无有效数据 (保留页/不存在, 芯片 NACK) | %s', base, pname, st.time);
        elseif isempty(hw)
            % 离线模式: 第3列就是 XML 配置文件的页镜像, 与第5列必然相同, 必须在界面上说清楚
            nvmInfoLbl.Text = sprintf('来源: 离线仿真 = PC 端 ECAS XML 页镜像 (与"配置文件默认"列同源, 未读芯片) | %s (0x%03X) | %s', ...
                pname, base, st.time);
        else
            nvmInfoLbl.Text = sprintf('来源: %s | 当前页 %s (0x%03X) | 有效 %d/64 字 | %s', ...
                modeTxt, pname, base, sum(~isnan(w)), st.time);
        end
        nvmProgLbl.Text = '';
        syncNvmToPages();
        refreshLogView();
        % 顶部按钮读完自动切到 NVM 页签, 否则停在别的页签上会看不到结果
        switchToTab(tabNvm);
    end

    function onReadNvmAll(~,~)
        region = ddRegion.Value;
        bases  = regionBases(region);
        n      = numel(bases);
        if strcmp(region, 'nvm')
            lbl = '读取全部 NVM (16 页, 0x000–0x3FF)';
        else
            lbl = '读取全部 Shadow RAM 页 (11 页, 0x000–0x28F)';
        end
        zssc4169_ecas_log('info', 'GUI', '用户操作: %s', lbl);
        btnReadNvm2.Enable = 'off'; btnReadNvmAll.Enable = 'off'; btnExportNvm.Enable = 'off';
        drawnow;
        st = getStore(region);
        if ~isempty(hw)
            if strcmp(region, 'nvm')
                modeTxt = sprintf('芯片 %s (NVM 52 26)', hw.portName);
            else
                modeTxt = sprintf('芯片 %s (Shadow 52 22)', hw.portName);
            end
        else
            modeTxt = '离线仿真';
        end
        t0 = tic; nOk = 0; aborted = false;
        hwWasConnected = ~isempty(hw);
        try
            for k = 1:n
                base = bases(k);
                if strcmp(region, 'nvm')
                    pname = defs.pages{k, 2};
                else
                    pname = defs.pages{shadowIdx(k), 2};
                end
                nvmProgLbl.Text = sprintf('正在读取 %d/%d : 0x%03X %s ...', k, n, base, pname);
                nvmInfoLbl.Text = sprintf('全部读取中: 已完成 %d/%d 页, 已用 %.1f s', k-1, n, toc(t0));
                drawnow;
                % drawnow 期间用户可能点了"断开": 此时 hw 已清空/已断开, 必须中止而不是继续调用
                % (否则旧版会报"此类型的变量不支持使用点进行索引"或继续落到离线仿真分支)
                if hwWasConnected && (isempty(hw) || ~isValid(hw))
                    aborted = true;
                    break;
                end
                try
                    if ~isempty(hw)
                        if strcmp(region, 'nvm')
                            w = hw.readNvmPage(base);
                        else
                            w = hw.readRamPage(base);
                        end
                    else
                        w = simPage(region, base);
                    end
                catch ME
                    if hwWasConnected && (isempty(hw) || ~isValid(hw))
                        % 读取该页途中用户点了"断开": 安全中止, 不算错误
                        aborted = true;
                        break;
                    end
                    zssc4169_ecas_log('warn', 'GUI', '全部读取: 页 0x%03X 异常: %s', base, ME.message);
                    w = nan(64,1);
                end
                w = w(:);
                st.pages{k} = w;
                st.ok(k) = any(~isnan(w));
                nOk = nOk + st.ok(k);
            end
        catch ME
            zssc4169_ecas_log('error', 'GUI', '全部读取异常: %s', ME.message);
            uialert(fig, ME.message, '读取全部失败');
        end
        if aborted
            st.allRead = false;
            zssc4169_ecas_log('warn', 'GUI', '%s 被用户中止 (连接已断开): 已读 %d/%d 页, 用时 %.1f s', lbl, nOk, n, toc(t0));
        else
            st.allRead = true;
        end
        st.mode = modeTxt;
        st.time = datestr(now,'HH:MM:SS');
        setStore(region, st);
        if ~aborted
            zssc4169_ecas_log('info', 'GUI', '%s 完成: %d/%d 页有数据, 用时 %.1f s', lbl, nOk, n, toc(t0));
        end
        % 刷新当前选中页的表格
        idx  = pageDD.Value;
        base = pageBaseOf(region, idx);
        pname = pageNameOf(region, idx);
        fillNvmTable(st.pages{idx}, base, pname, region);
        if strcmp(region, 'nvm')
            extra = ' | 0x280 ManufB 仅前 16 字(0x290+ NACK) | 0x400 保留页已跳过';
        else
            extra = ' | 0x280 仅前 16 字(0x290+ NACK)';
        end
        if isempty(hw)
            extra = [extra ' | 离线仿真: 仅 XML 定义的页有内容'];
        end
        % 本页与所选配置文件的差异字数 (v2.0)
        nDiffPage = countPageDiff(st.pages{idx}, base, region);
        % 整个区域与配置文件的差异字数 (v2.0)
        nDiffAll = 0;
        for kk = 1:numel(bases)
            nDiffAll = nDiffAll + countPageDiff(st.pages{kk}, bases(kk), region);
        end
        extra = sprintf('%s | 本页差异 %d/64 字 | 区域合计差异 %d 字', extra, nDiffPage, nDiffAll);
        if aborted
            nvmInfoLbl.Text = sprintf('读取全部已中止(连接断开): 已读 %d/%d 页 | %s | %s%s', nOk, n, modeTxt, st.time, extra);
            nvmProgLbl.Text = sprintf('已中止: %d/%d 页, %.1f s', nOk, n, toc(t0));
        else
            nvmInfoLbl.Text = sprintf('全部读取完成: %d/%d 页 | %s | %s%s', nOk, n, modeTxt, st.time, extra);
            nvmProgLbl.Text = sprintf('完成: %d/%d 页, %.1f s', nOk, n, toc(t0));
        end
        btnReadNvm2.Enable = 'on'; btnReadNvmAll.Enable = 'on'; btnExportNvm.Enable = 'on';
        drawnow;
        syncNvmToPages();
        refreshLogView();
    end

    function syncNvmToPages()
    %SYNCNVMTOPAGES NVM 读完后, 把新配置同步到 RAM 解读 / 输入增益 / Data0 系数 / 校准页
        flat = nan(1,1024);
        for k = 1:nPages
            w = nvmStore.pages{k};
            if ~isempty(w) && any(~isnan(w))
                n = min(64, numel(w));
                flat((k-1)*64 + (1:n)) = mod(round(w(1:n)'), 65536);
            end
        end
        if ~any(~isnan(flat)), return; end

        % 1) Meas 0x207 -> 输入 / 计算链 页 aPGA / rsADC
        w207 = flat(double(0x207)+1);
        if ~isnan(w207)
            try
                g  = cfg.adc.gainTable(bitand(bitshift(w207,-6),15)+1);
                rs = cfg.adc.rngTable(bitand(bitshift(w207,-4),3)+1);
                if ~isnan(g)
                    edGain.Value = g;
                    if ~isnan(rs), edRs.Value = rs; end
                end
            catch
            end
        end
        % 2) Data0 0x040 -> 实板标定系数 (供实板对比 / 输入计算链使用)
        idx40 = double(0x040) + (1:64);
        if all(~isnan(flat(idx40)))
            try
                [cfgHw, infoHw] = zssc4169_ecas_decode_data0(flat(idx40)', cfg);
                hwCfg = cfgHw; hwCfgInfo = infoHw;
            catch
            end
        end
        % 3) 校准页产品值列 (仅在真板连接时用实读 NVM 刷新)
        if ~isempty(hw)
            calibChip = zssc4169_ecas_calibsrc('flat', flat, cache.ram);
            fillCalibTables();
        end
        % 4) RAM 页解读列 (0x205 / 0x249 等配置字已更新)
        if ~isempty(cache.ram)
            fillRamTable(cache.ram);
            try
                if selRamRow >= 1 && selRamRow <= 128
                    ramDetailTxt.Value = strsplit(ramDecode(selRamRow-1, ...
                        cache.ram(selRamRow), cache.ram, true), sprintf('\n'));
                end
            catch
            end
        end
        refreshResult();
        zssc4169_ecas_log('info','GUI','NVM 读取已同步到其他页 (输入增益/Data0 系数/校准产品值/RAM 解读)');
    end

    function onExportNvm(~,~)
        region = ddRegion.Value;
        st = getStore(region);
        idx = pageDD.Value;
        bases = regionBases(region);
        if st.allRead
            pagesToSave = find(st.ok);
        elseif st.ok(idx)
            pagesToSave = idx;
        else
            uialert(fig, '当前没有可导出的数据，请先读取当前页或读取全部', '无数据');
            return;
        end
        if strcmp(region, 'nvm')
            defName = 'memDump_MATLAB_NVM.ini';
        else
            defName = 'memDump_MATLAB_ShadowRAM.ini';
        end
        [fn, fp] = uiputfile({'*.ini','瑞萨 GUI memDump 格式 (*.ini)'}, ...
            '导出为瑞萨 memDump 格式', fullfile(pwd, defName));
        if isequal(fn, 0), return; end
        fpath = fullfile(fp, fn);
        fid = fopen(fpath, 'w');
        if fid < 0
            uialert(fig, ['无法写入文件: ' fpath], '导出失败');
            return;
        end
        nWords = 0;
        for k = pagesToSave
            base = bases(k);
            w = st.pages{k};
            for j = 1:64
                if ~isnan(w(j))
                    fprintf(fid, '@%03x %04x\r\n', base + j - 1, mod(round(w(j)), 65536));
                    nWords = nWords + 1;
                end
            end
        end
        fclose(fid);
        zssc4169_ecas_log('info', 'GUI', '导出 %s memDump: %s (%d 页, %d 字)', upper(region), fpath, numel(pagesToSave), nWords);
        nvmProgLbl.Text = sprintf('已导出 %s (%d 字)', fn, nWords);
        refreshLogView();
    end

    function onImportIni(~,~)
    %ONIMPORTINI 导入瑞萨 memDump .ini (@addr hex), 按地址写入 NVM / Shadow / RAM
    %   NVM: 0x000–0x3FF (16 页, 0x280 页仅前 16 字); Shadow: 0x000–0x28F (11 页)
    %   RAM: 按 Table 23 映射 0x005→0x45, 0x008–0x036→0x48–0x76
        key = strtrim(edIniFile.Value);
        if isempty(key) || exist(key, 'file') ~= 2
            [fn0, pth] = uigetfile({'*.ini','瑞萨 GUI memDump 格式 (*.ini)'}, ...
                '选择要导入的 INI 文件');
            if isempty(fn0) || (isnumeric(fn0) && isequal(fn0,0)) || ...
                    isempty(pth) || (isnumeric(pth) && isequal(pth,0))
                return;
            end
            key = fullfile(char(pth), char(fn0));
            edIniFile.Value = key;
        end
        [~, fn] = fileparts(key);
        try
            txt = fileread(key);
            lines = strsplit(txt, {'\r\n','\n','\r'}, 'CollapseDelimiters', false);
        catch ME
            iniStatLbl.Text = '读取失败';
            iniStatLbl.FontColor = [0.75 0.2 0.2];
            uialert(fig, ME.message, '导入 INI 失败');
            return;
        end
        addrs = []; vals = []; nSkip = 0; nBad = 0;
        for k = 1:numel(lines)
            s = strtrim(lines{k});
            if isempty(s) || s(1) == ';' || s(1) == '#', continue; end
            tok = regexp(s, '^@\s*([0-9a-fA-F]+)\s+([0-9a-fA-F]+)\s*$', 'tokens', 'once');
            if isempty(tok)
                nBad = nBad + 1; continue;
            end
            a = hex2dec(tok{1}); v = hex2dec(tok{2});
            if a < 0 || a > 0x3FF || v < 0 || v > 0xFFFF
                nSkip = nSkip + 1; continue;
            end
            addrs(end+1,1) = a; %#ok<AGROW>
            vals(end+1,1)  = mod(round(v), 65536); %#ok<AGROW>
        end
        if isempty(addrs)
            iniStatLbl.Text = '无有效地址';
            iniStatLbl.FontColor = [0.75 0.2 0.2];
            uialert(fig, '未识别到 "@地址 HEX值" 格式 (地址范围 0x000–0x3FF)', '导入 INI 失败');
            return;
        end
        % 地址→数值映射 (重复地址取最后一次)
        wordMap = nan(1, 1024);
        wordMap(addrs + 1) = vals;
        hit = find(~isnan(wordMap)) - 1;

        % v3.1: INI 是配置文件 -> 只写入配置文件侧 (配置文件默认 / 配置文件值),
        %   不覆盖 nvmStore / shadowStore / cache.ram 的芯片实测值列
        nNvm = 0; nSh = 0;
        for a = hit
            pg = floor(a / 64) + 1;
            % NVM 0x000–0x3FF, 0x280 页仅 0x280–0x28F 可读 (0x290–0x2BF 跳过)
            if pg <= nPages && ~(a >= 0x290 && a <= 0x2BF)
                nNvm = nNvm + 1;
            end
            % Shadow 0x000–0x28F (11 页)
            if a <= 0x28F
                nSh = nSh + 1;
            end
        end

        % RAM 镜像字 (Table 23): NVM/Shadow 0x005 ↔ RAM 0x45,
        %   0x008–0x036 ↔ RAM 0x48–0x76 (仅填 RAM 页"配置文件默认"列)
        ramMap = nan(1, 128);
        if ~isnan(wordMap(double(0x005)+1))
            ramMap(double(0x045)+1) = wordMap(double(0x005)+1);
        end
        idx36 = double(0x008:0x036);
        ok36  = ~isnan(wordMap(idx36 + 1));
        ramMap(idx36(ok36) + double(0x040) + 1) = wordMap(idx36(ok36) + 1);
        nRam = numel(find(~isnan(ramMap)));

        iniCfg = struct('nvm', wordMap, 'ram', ramMap, 'label', fn);
        calibXml = zssc4169_ecas_calibsrc('flat', wordMap, []);
        calibXml.label = ['配置文件: INI 导入 (' fn ')'];
        calibXml.src   = 'INI';
        refreshCfgTables();     % 刷新 RAM 页与 NVM/Shadow 页的"配置文件默认"列
        fillCalibTables();      % 刷新校准页"配置文件值"列

        nvmInfoLbl.Text = sprintf('来源: INI 导入 (%s) → 配置文件默认列 | NVM %d 字, Shadow %d 字, RAM 镜像 %d 字', ...
            fn, nNvm, nSh, nRam);

        iniStatLbl.Text = sprintf('已导入 %d 字', numel(hit));
        iniStatLbl.FontColor = [0.08 0.5 0.36];
        zssc4169_ecas_log('info', 'GUI', '导入 INI (仅配置文件列): %s | 有效 %d 字 (NVM %d, Shadow %d, RAM 镜像 %d), 跳过 %d 字, 忽略异常行 %d', ...
            key, numel(hit), nNvm, nSh, nRam, nSkip, nBad);
        refreshLogView();
        drawnow;
    end

    function onIniPathEdited(~,~)
    %ONINIPATHEDITED 手动修改/清空 INI 路径时撤销 INI 配置覆盖
        iniCfg = [];
        iniStatLbl.Text = '未导入';
        iniStatLbl.FontColor = [0.45 0.5 0.55];
        refreshCfgTables();
        if ~isempty(xmlCfg) && xmlCfg.ok
            calibXml = zssc4169_ecas_calibsrc('xml', xmlCfg);
        else
            calibXml = [];
        end
        fillCalibTables();
    end

    function fillNvmTable(w, base, pname, region)
        D = cell(64,6);
        for k = 0:63
            a = base + k;
            v = w(k+1);
            if isnan(v)
                vs = '—'; hs = '----';
            else
                v = mod(round(v), 65536);
                vs = sprintf('%d', v);
                hs = sprintf('0x%04X', v);
            end
            [nm, cn] = nvmLookup(a, pname);
            D{k+1,1} = sprintf('0x%03X', a);
            D{k+1,2} = wrapCell(nm, NVM_FIX(2)-12);
            D{k+1,3} = vs;
            D{k+1,4} = hs;
            D{k+1,5} = cfgCellText(cfgDefaultNvm(region, base, k), v);
            extra = nvmNote(a, v, hs, region, base);
            if ~isnan(v) && strcmp(region, 'shadow') && base == 0 && a == 0
                extra = 'Shadow 0x000 = Out0 (RAM 专用默认输出页)；NVM 同地址为 Out1';
            end
            if isempty(cn)
                cn = defaultNvmDesc(pname, a, region);
            end
            if isempty(extra)
                D{k+1,6} = wrapCell(cn, NVM_DESC_W-12);
            else
                D{k+1,6} = wrapCell([cn ' ｜ ' extra], NVM_DESC_W-12);
            end
        end
        nvmTbl.Data = D;
        if selNvmRow >= 1 && selNvmRow <= 64
            a0 = base + selNvmRow - 1;
            hs0 = strtrim(D{selNvmRow,4});
            v0 = NaN;
            if ~strcmp(hs0, '----'), v0 = hex2dec(hs0); end
            nvmDetailTxt.Value = strsplit(nvmDecode(a0, v0, region, true), sprintf('\n'));
        end
        drawnow;
    end

    function [nm, cn] = nvmLookup(addr, pname) %#ok<INUSD>
        nm = ''; cn = '';
        for r = 1:size(defs.nvm,1)
            if defs.nvm{r,1} == addr
                nm = defs.nvm{r,3};
                cn = defs.nvm{r,4};
                break;
            end
        end
        if isempty(nm)
            if addr == 0x3F8 || addr == 0x3F9 || addr == 0x3FA
                nm = sprintf('NvmId_%d', addr-0x3F8);
                cn = '瑞萨 NVM ID (3 字拼成 12 位 HEX)';
            else
                nm = '—';
                cn = '';
            end
        end
    end

    function s = defaultNvmDesc(pname, a, region)
        % 未在 D.nvm 中列名的字的说明 (按页给出, 来源: 配置描述手册 Table 23-27 的分页用途与已列名范围)
        switch pname
            case 'Out1'
                if strcmp(region, 'shadow') && a == 0
                    s = 'Shadow 0x000 = Out0 (RAM 专用默认输出页)；NVM 同地址为 Out1';
                else
                    s = 'Out1 保留/未列出字（默认 0x0000，按 XML 配置值写入）';
                end
            case 'Data0'
                s = 'Data0 未列出字（内部配置/保留，按 XML 配置值写入，勿改）';
            case {'Data1','Data2','Data3'}
                s = sprintf('%s 未列出字（内部配置/保留，配置描述手册未列名，按 XML 值写入，勿改）', pname);
            case {'Data4','Data5'}
                s = sprintf('%s 未列出字（配置/保留，配置描述手册未列名，按 XML 值写入，勿改）', pname);
            case 'Cond0'
                s = 'Cond0 保留/未列出字（仅 0x1F3 Cond2InAddr 等跨页 Cond 配置列名，按 XML 值写入）';
            case 'Meas'
                s = 'Meas 未列出字（测量配置/保留，配置描述手册未列名，按 XML 值写入，勿改）';
            case 'AppCfg'
                s = 'AppCfg 未列出字（应用配置/保留，配置描述手册未列名，按 XML 值写入，勿改）';
            case 'ManufA'
                s = 'ManufA 厂家页保留/内部字（厂家数据，按出厂值，勿改）';
            case 'ManufB'
                s = 'ManufB 厂家页保留/内部字（实板仅 0x280~0x28F 16 字可读，按出厂值）';
            case {'User0','User1'}
                s = sprintf('%s 用户页保留（配置描述 8.1：NVM pages User0 and User1 are reserved，不参与正常运行）', pname);
            case {'User2','User3'}
                s = sprintf('%s 用户数据页（不参与正常运行，用户自定义，按 XML 值写入）', pname);
            otherwise
                s = '未列出/保留字（按 XML 配置值写入）';
        end
    end

    function s = nvmNote(addr, v, hs, region, base) %#ok<INUSD>
        s = nvmDecode(addr, v, region, false);
    end

    function s = nvmDecode(addr, v, region, full)
    %NVMDECODE  NVM/Shadow 配置字位域与物理意义解读 (v3.1 扩展半桥/桥路电压)
    %   full=false 返回单行摘要 (表格内显示); full=true 返回多行完整展开 (详情栏)
        s = '';
        if isnan(v), return; end
        v = mod(round(double(v)), 65536);
        vs = cfg.adc.vsens_V;
        sp = '；'; if full, sp = sprintf('\n'); end
        parts = {};
        try
            switch addr
                case 0x207
                    gc = bitand(bitshift(v,-6), 15); rc = bitand(bitshift(v,-4), 3);
                    parts{end+1} = sprintf('全桥 AFE: MeasBr1Gain[9:6]=%dHEX→aPGA=%.2f, MeasBr1Rngsh[5:4]=%dHEX→rsADC=%.4f', ...
                        gc, cfg.adc.gainTable(gc+1), rc, cfg.adc.rngTable(rc+1));
                    if full, parts{end+1} = sprintf('全桥 ADC 公式: Z=2^15·[(ΔV/VSENS)·aPGA+rsADC]+FB_AZ，VSENS=%.2f V', vs); end
                case 0x205
                    gc = bitand(bitshift(v,-6), 15); rc = bitand(bitshift(v,-4), 3);
                    parts{end+1} = sprintf('半桥 AFE: MeasFsBrscmPGain[9:6]=%dHEX→aPGA=%.2f, MeasFsBrscmPRngsh[5:4]=%dHEX→rsADC=%.4f', ...
                        gc, cfg.adc.gainTable(gc+1), rc, cfg.adc.rngTable(rc+1));
                    if full, parts{end+1} = sprintf('半桥 FS_BRSCM_p/_n/_AZ 三项必须用相同增益与量程 (手册 Table 2)；Z_hbrs_p=2^15·[(VBRP−VAFEDACP)/(VTOP−VBOT)·aPGA+rsADC]', vs); end
                case 0x206
                    mn = bitand(bitshift(v,-11), 15); mp = bitand(bitshift(v,-7), 15);
                    parts{end+1} = sprintf('半桥 MUX/极性: MeasFsBrscmNMuxNSel[14:11]=%dHEX, MeasFsBrscmPMuxPSel[10:7]=%dHEX', mn, mp);
                    if full, parts{end+1} = '0HEX/4HEX 对应正/负极性组合 (手册 Table 2)，决定 P2 半桥差分极性'; end
                case 0x208
                    mn = bitand(bitshift(v,-11), 15); mp = bitand(bitshift(v,-7), 15);
                    parts{end+1} = sprintf('全桥 MUX: MeasBr1MuxNSel[14:11]=%dHEX, MeasBr1MuxPSel[10:7]=%dHEX (0=BR1P, 1=BR1N)', mn, mp);
                case 0x20D
                    gc = bitand(bitshift(v,-6), 15); rc = bitand(bitshift(v,-4), 3);
                    parts{end+1} = sprintf('全桥归零 BR1_OFFSET: Gain[9:6]=%dHEX→%.2f, Rngsh[5:4]=%dHEX→%.4f (须与 0x207 相同)', ...
                        gc, cfg.adc.gainTable(gc+1), rc, cfg.adc.rngTable(rc+1));
                case 0x221
                    gc = bitand(bitshift(v,-6), 15); rc = bitand(bitshift(v,-4), 3);
                    parts{end+1} = sprintf('半桥归零 FS_BRSCM_AZ: Gain[9:6]=%dHEX→%.2f, Rngsh[5:4]=%dHEX→%.4f (须与 0x205 相同)', ...
                        gc, cfg.adc.gainTable(gc+1), rc, cfg.adc.rngTable(rc+1));
                case 0x223
                    gc = bitand(bitshift(v,-6), 15); rc = bitand(bitshift(v,-4), 3);
                    parts{end+1} = sprintf('第2次半桥 FS_BRSCM_n: Gain[9:6]=%dHEX→%.2f, Rngsh[5:4]=%dHEX→%.4f', ...
                        gc, cfg.adc.gainTable(gc+1), rc, cfg.adc.rngTable(rc+1));
                case 0x224
                    mn = bitand(bitshift(v,-11), 15); mp = bitand(bitshift(v,-7), 15);
                    parts{end+1} = sprintf('FS_BRSCM_n MUX/极性: MuxNSel[14:11]=%dHEX, MuxPSel[10:7]=%dHEX', mn, mp);
                case 0x249
                    R = zssc4169_ecas_hbref(v, vs);
                    parts{end+1} = R.note;
                    if full
                        parts{end+1} = sprintf('NVM/Shadow 0x249 (AppCfg 页), 非 RAM 输出内存地址；Table 3 范围 (5,95)%% 桥路供电，标称 (VTOP−VBOT)/2 = %.3f V', R.vNom);
                        parts{end+1} = sprintf('VAFEDACP = %.2f%% × VTOP_BOT = %.4f V（供 §7.3.1.2 半桥与共模公式使用）', R.pct, R.vRef);
                    end
                case {0x247, 0x248}
                    parts{end+1} = sprintf('AfedacSet%d: RngSel[12:10]=%d, N[9:5]=%d, P[4:0]=%d (Table 19 AFEGAIN 检查用)', ...
                        addr-0x246, bitand(bitshift(v,-10),7), bitand(bitshift(v,-5),31), bitand(v,31));
                case 0x20B
                    gc = bitand(bitshift(v,-6), 15); rc = bitand(bitshift(v,-4), 3);
                    parts{end+1} = sprintf('MeasTExt1Gain 码=%dHEX→%.1f；Rngsh 码=%dHEX→%.4f', ...
                        gc, cfg.adc.gainTable(gc+1), rc, cfg.adc.rngTable(rc+1));
                case 0x25E
                    fl = bitand(bitshift(v,-6), 1023); fd = bitand(v, 31);
                    parts{end+1} = sprintf('SentTxFrmLen=%d ticks；PauseEna=%d；SentTxFdmMd=%d', fl, bitand(bitshift(v,-5),1), fd);
                case 0x25F
                    parts{end+1} = sprintf('TickNum=%d；预分频8=%d', bitand(bitshift(v,-3), 127), bitand(bitshift(v,-2),1));
                case 0x3F5
                    parts{end+1} = sprintf('产品码 = 0x%04X', v);
                case {0x3F8, 0x3F9, 0x3FA}
                    parts{end+1} = sprintf('NVM ID 字%d = 0x%04X', addr-0x3F8, v);
                case 0x16F
                    cs = bitand(v, 511);   % Table 27: CondTempSource bits[8:0] (低 9 位)
                    if cs == hex2dec('2E'), csTxt = '片内 PTAT 温度 (0x23 T_int)';
                    elseif cs == hex2dec('30'), csTxt = '外部温度传感器/二极管 (0x25 T_ext)';
                    else, csTxt = '未定义编码'; end
                    parts{end+1} = sprintf('Table 27 bits[8:0]=0x%03X (Table 4: 0x2E=片内, 0x30=外部) → %s', cs, csTxt);
                case {0x41 0x46 0x4B 0x51 0x56 0x5B 0x6D 0x72}
                    parts{end+1} = sprintf('权重字 0x%04X → nibble 权重 C0..C3 = %d/%d/%d/%d', v, ...
                        bitand(v,15), bitand(bitshift(v,-4),15), bitand(bitshift(v,-8),15), bitand(bitshift(v,-12),15));
            end
        catch
        end
        if full
            [nm, cn] = nvmLookup(addr, '');
            space = 'NVM 配置区 (OWI 52 26, 0x000–0x3FF)';
            if strcmp(region, 'shadow')
                space = 'Shadow RAM 配置区 (OWI 52 22, 0x000–0x28F)';
            end
            head = {sprintf('地址空间: %s ｜ 地址 0x%03X ｜ 字段: %s', space, addr, nm), ...
                    sprintf('原始值: %d (0x%04X) ｜ %s', v, v, cn)};
            s = strjoin([head, parts], sprintf('\n'));
        else
            s = strjoin(parts, sp);
        end
    end

    function s = ramNote(a, v, ramv)
        s = '';
        sv = signed16(v);
        cA = baseCfg();
        try
            switch a
                case 0x00
                    hbAz = signed16(ramv(0x0E+1));
                    pHb = (sv - hbAz)/32768;
                    [aPGA_hb, rs_hb, hbRef] = hbAfeParams();
                    dvHb = cA.adc.vsens_V * (pHb - rs_hb)/aPGA_hb * 1000;   % mV
                    s = sprintf('半桥原始值 FS_BRSCM_p=%d；p_hb=(0x00-0x0E)/2^15=(%d-%d)/2^15=%.5f；反推 ΔV_hb≈%.4f mV (aPGA=%.2f, rs=%.4f, VSENS=%.1fV)', ...
                        sv, sv, hbAz, pHb, dvHb, aPGA_hb, rs_hb, cA.adc.vsens_V);
                    if ~isempty(hbRef)
                        s = [s sprintf('；半桥参考 VAFEDACP=%.2f%%×%.1fV=%.4f V (0x249)', hbRef.pct, hbRef.vBridge, hbRef.vRef)];
                    end
                case 0x01
                    fbAz = signed16(ramv(0x04+1));
                    p = (sv - fbAz)/32768;
                    vin = zssc4169_ecas_adc2mv(sv - fbAz, cA.adc);
                    s = sprintf('FB_raw=%d；p=(0x01-0x04)/2^15=(%d-%d)/2^15=%.5f；反推 ΔV≈%.2f mV；VADC_IN=VSENS·p=%.4f V (aPGA=%.2f, rs=%.4f)', ...
                        sv, sv, fbAz, p, vin, cA.adc.vsens_V*p, cA.adc.aPGA, cA.adc.rsADC);
                case 0x02
                    [~,degC] = zssc4169_ecas_temp(sv, cA.channels.IcT);
                    s = sprintf('片内 PTAT 原始温度 ADC (0x02→IcT→0x23)；raw/2^15=%.5f → %.2f °C [%s系数]；补偿变量 t 取 0x28，不是本值', ...
                        sv/32768, degC, coeffTag());
                case 0x03
                    [~,degC] = zssc4169_ecas_temp(sv, cA.channels.ExtT);
                    s = sprintf('外部二极管原始温度 ADC (0x03→ExtT→0x25)；raw/2^15=%.5f → %.2f °C [%s系数]；本板补偿用此通道 (0x28=0x25)', ...
                        sv/32768, degC, coeffTag());
                case 0x04
                    fb1 = signed16(ramv(0x01+1));
                    vin = zssc4169_ecas_adc2mv(fb1 - sv, cA.adc);
                    s = sprintf('全桥自动归零 FB_AZ=%d；p=(0x01-0x04)/2^15=(%d-%d)/2^15=%.5f；反推 ΔV≈%.2f mV；VADC_IN=VSENS·p=%.4f V', ...
                        sv, fb1, sv, (fb1 - sv)/32768, vin, cA.adc.vsens_V*(fb1 - sv)/32768);
                case 0x05
                    s = 'AFEGAIN 检查1 原始值 FS_GAIN_1';
                case 0x06
                    s = sprintf('AFEGAIN 检查2 原始值 FS_GAIN_2=%d；差值 0x06-0x05=%d 应等于 0x21=%d', ...
                        sv, sv - signed16(ramv(0x05+1)), signed16(ramv(0x21+1)));
                case 0x0E
                    hbP = signed16(ramv(0x00+1));
                    pHb = (hbP - sv)/32768;
                    [aPGA_hb, rs_hb, hbRef] = hbAfeParams();
                    dvHb = cA.adc.vsens_V * (pHb - rs_hb)/aPGA_hb * 1000;
                    s = sprintf('半桥自动归零 FS_BRSCM_AZ=%d；p_hb=(0x00-0x0E)/2^15=(%d-%d)/2^15=%.5f；反推 ΔV_hb≈%.4f mV', ...
                        sv, hbP, sv, pHb, dvHb);
                    if ~isempty(hbRef)
                        s = [s sprintf('；半桥参考 VAFEDACP=%.4f V (0x249)', hbRef.vRef)];
                    end
                case 0x0F
                    zp = signed16(ramv(0x00+1)); zn = signed16(ramv(0x0F+1));
                    zcm = (zp - zn)/2;
                    [~,~,hbRef] = hbAfeParams();
                    s = sprintf('第2次半桥 FS_BRSCM_n=%d；与 0x00(%d) 构成共模差分 Zbrscm=(Z_p−Z_n)/2=%.1f (§7.3.1.2)，共模电压=(VBRP+VBRN)/2', ...
                        zn, zp, zcm);
                    if ~isempty(hbRef)
                        s = [s sprintf('；参考反电压 VAFEDACP=%.4f V (%.2f%%×%.1fV)', hbRef.vRef, hbRef.pct, hbRef.vBridge)];
                    end
                case 0x11
                    s = sprintf('out_norm=%.5f → %.3f bar；FC1=本值>>2=%d；VADC_IN=VSENS·p=%.4f V', ...
                        sv/32768, sv/32768*100, min(floor(max(sv,0)/4),4088), cA.adc.vsens_V*sv/32768);
                case 0x15
                    hbNorm = signed16(ramv(0x2C+1));
                    s = sprintf('半桥调理输出 HB OP=%d；out_hb=%.5f → FC2=本值>>2=%d；应等于 0x2C=%d', ...
                        sv, sv/32768, min(floor(max(sv,0)/4),4088), hbNorm);
                case 0x21
                    s = sprintf('gain_diff=%d；校验 0x06-0x05=%d', sv, signed16(ramv(0x06+1)) - signed16(ramv(0x05+1)));
                case 0x23
                    s = sprintf('T_int=%.3f °C (=本值÷8=SENT 计数, 按 Eq.8 温标反算; 归一化 %.3f%%)，片内温度调理结果 (0x02→IcT)', ...
                        zssc4169_ecas_sent2deg(sv, cA.channels.IcT), sv/32768*100);
                case 0x25
                    s = sprintf('T_ext=%.3f °C (=本值÷8=SENT 计数, 按 Eq.8 温标反算; 归一化 %.3f%%)，外部温度调理结果 (0x03→ExtT)；本板补偿取此值 (0x28=0x25)', ...
                        zssc4169_ecas_sent2deg(sv, cA.channels.ExtT), sv/32768*100);
                case 0x28
                    if sv == signed16(ramv(0x25+1))
                        srcTxt = '外部温度 0x25 (T_ext, 0x03→ExtT)';
                    elseif sv == signed16(ramv(0x23+1))
                        srcTxt = '片内温度 0x23 (T_int, 0x02→IcT)';
                    else
                        srcTxt = '未匹配 0x25/0x23';
                    end
                    s = sprintf('br1_T_comp=%d（=0x25? %s ; =0x23? %s）→ 补偿源=%s；t=本值/2^15=%.5f', ...
                        sv, yn(sv==signed16(ramv(0x25+1))), yn(sv==signed16(ramv(0x23+1))), srcTxt, sv/32768);
                case 0x2A
                    s = sprintf('限幅后 FB 输出；SENT FC1=本值>>2=%d；应等于 min(0x11,16352)', min(floor(max(sv,0)/4),4088));
                case 0x2C
                    [~,~,hbRef] = hbAfeParams();
                    s = sprintf('半桥归一化 hbr1_norm=%d (out_hb=%.5f)；应等于 0x15=%d；FC2≈%d；VADC_IN=VSENS·out_hb=%.4f V', ...
                        sv, sv/32768, signed16(ramv(0x15+1)), min(floor(max(sv,0)/4),4088), cA.adc.vsens_V*sv/32768);
                    if ~isempty(hbRef)
                        s = [s sprintf('；半桥参考 VAFEDACP=%.4f V (0x249)', hbRef.vRef)];
                    end
                case 0x37
                    s = sprintf('桥路共模电压原始值 brscm_mean=%d；Zbrscm 由半桥 0x00/0x0F 差分得到 (§7.3.1.2)', sv);
                case 0x39
                    s = sprintf('共模调理结果 brscm_debug=%d；用于 BRSCMRNG 泄漏/共模故障检查', sv);
                case 0x79
                    s = sprintf('SENT FC2 输出 (0x2C>>2=%d；命令模式下常为 0 未刷新)', min(floor(max(signed16(ramv(0x2C+1)),0)/4),4088));
                case 0x7A
                    s = sprintf('SENT FC1 = %d；校验 0x2A>>2 = %d, 0x11>>2 = %d', ...
                        v, min(floor(max(signed16(ramv(0x2A+1)),0)/4),4088), ...
                              min(floor(max(signed16(ramv(0x11+1)),0)/4),4088));
                case 0x45
                    s = sprintf('failure_status = 0x%04X (0=无故障)', v);
                case 0x7F
                    s = sprintf('CRC = 0x%04X', v);
            end
        catch
        end
    end

    function w = getNvmWordCached(addr)
    %GETNVMWORDCACHED 取已读 NVM/Shadow 页中的配置字；未读时退回当前 XML 默认值
        w = NaN;
        try
            base = floor(addr/64)*64;
            idx  = base/64 + 1;
            st = nvmStore;
            if strcmp(ddRegion.Value, 'shadow'), st = shadowStore; end
            if idx <= numel(st.pages) && st.ok(idx) && ~isempty(st.pages{idx})
                k = addr - base + 1;
                if k >= 1 && k <= numel(st.pages{idx}), w = st.pages{idx}(k); end
            end
        catch
        end
        if isnan(w)
            try, w = cfgDefaultNvm(ddRegion.Value, base, addr-base); catch, end
        end
    end

    function [aPGA, rs, hbRef] = hbAfeParams()
    %HBAFEPARAMS 半桥 AFE 增益/量程 (0x205) 与半桥参考电压 (0x249)
        w205 = getNvmWordCached(0x205);
        if isnan(w205)
            aPGA = cfg.adc.aPGA; rs = cfg.adc.rsADC;
        else
            gc = bitand(bitshift(w205,-6), 15); rc = bitand(bitshift(w205,-4), 3);
            aPGA = cfg.adc.gainTable(gc+1); rs = cfg.adc.rngTable(rc+1);
            if isnan(aPGA), aPGA = cfg.adc.aPGA; end
            if isnan(rs), rs = cfg.adc.rsADC; end
        end
        w249 = getNvmWordCached(0x249);
        if ~isnan(w249)
            hbRef = zssc4169_ecas_hbref(w249, cfg.adc.vsens_V);
        else
            hbRef = [];
        end
    end

    function s = ramDecode(a, v, ramv, full)
    %RAMDECODE  RAM 输出内存寄存器完整展开解读 (v3.1): 地址空间 + 有符号值 + 位/公式/关联寄存器
        v = mod(round(double(v)), 65536);
        decV = signed16(v);
        if a >= 0x40, decV = v; end
        rc = defs.ram(a+1, 2:3);  nm = rc{1};  cn = rc{2};
        extra = ramNote(a, v, ramv);
        space = 'RAM 输出内存 (OWI 52 2A, 0x00–0x7F)';
        if a <= 0x3F
            typ = 'signed 16-bit (sint16, 补码左对齐; Table 23 §3.1, 无对应 NVM/Shadow 地址)';
        else
            mapAddr = sprintf('0x%03X', a-0x40);
            if a == 0x45, mapAddr = '0x005'; end
            typ = ['无符号 16-bit (SENT/SDM/状态); Table 23 对应 NVM/Shadow 地址 ' mapAddr];
        end
        head = {sprintf('地址空间: %s ｜ 地址 0x%02X ｜ 寄存器: %s', space, a, nm), ...
                sprintf('原始值: %d (0x%04X) ｜ 类型: %s', decV, v, typ), ...
                sprintf('字段说明: %s', cn)};
        lines = [head, {extra}];
        if full
            s = strjoin(lines, sprintf('\n'));
        else
            s = extra;
        end
    end

    function onReadLive(~,~)
        if isempty(hw)
            uialert(fig,'请先连接芯片 (顶部"连接芯片")','未连接');
            return;
        end
        liveInfoLbl.Text = '读取中...'; drawnow;
        zssc4169_ecas_log('info', 'GUI', '用户操作: 读芯片实时链路 (触发测量 + Output Memory + Data0 解码)');
        try
            ramv = mod(round(hw.readSnapshot()), 65536);
        catch ME
            liveInfoLbl.Text = '读取失败';
            zssc4169_ecas_log('error', 'GUI', '读取实时链路失败: %s', ME.message);
            uialert(fig,ME.message,'读取实时链路失败');
            refreshLogView();
            return;
        end
        % 实板 Data0 系数 (连接后首次读取; 失败则退回 XML 系数)
        usedData0 = ~isempty(hwCfg);
        if isempty(hwCfg)
            try
                d0w = hw.readNvmPage(0x040);
                [hwCfg, hwCfgInfo] = zssc4169_ecas_decode_data0(d0w, cfg);
                usedData0 = true;
                zssc4169_ecas_log('info', 'GUI', '实板 Data0 (0x040) 解码成功, 后续对比使用实板标定系数');
            catch ME
                hwCfg = []; hwCfgInfo = [];
                zssc4169_ecas_log('warn', 'GUI', '实板 Data0 读取/解码失败, 暂用 XML 系数对比: %s', ME.message);
            end
        end
        cfgUse = cfgWithEdits();
        if usedData0
            cfgUse.channels = hwCfg.channels;   % 用实板 Data0 解码系数, adc 仍取界面
            srcUse = '实板Data0系数';
        else
            srcUse = 'XML系数';
        end
        r = @(a) mod(round(ramv(a+1)),65536);
        % v3.1: Table 23 0x00~0x3F 全为 sint16 补码，统一按有符号读出 (0xFFFE → -2)
        fbraw = signed16(r(0x01)); fbaz = signed16(r(0x04));
        traw = signed16(r(0x02)); texraw = signed16(r(0x03));
        hbraw = signed16(r(0x00)); hbaz = signed16(r(0x0E));
        fbop  = signed16(r(0x11)); brnorm = signed16(r(0x2A));
        fc1raw = r(0x7A); fc2raw = r(0x79);   % SENT 快通道为无符号计数
        tint  = signed16(r(0x23)); text_ = signed16(r(0x25)); tcomp = signed16(r(0x28));
        hbop  = signed16(r(0x15)); hbnorm = signed16(r(0x2C));

        [~, IntM] = zssc4169_ecas_temp(traw, cfgUse.channels.IcT);
        [~, ExtM] = zssc4169_ecas_temp(texraw, cfgUse.channels.ExtT);
        tintDeg = zssc4169_ecas_sent2deg(tint,  cfgUse.channels.IcT);
        textDeg = zssc4169_ecas_sent2deg(text_, cfgUse.channels.ExtT);
        % 芯片实际温度补偿源: 0x28 br1_T_comp = 0x25 T_ext(外部二极管) 还是 0x23 T_int(片内 PTAT)
        if tcomp == text_
            chipSrc = 'ext'; chipSrcTxt = '外部温度 0x25 (T_ext)';
        elseif tcomp == tint
            chipSrc = 'int'; chipSrcTxt = '片内温度 0x23 (T_int)';
        else
            chipSrc = 'unknown'; chipSrcTxt = '未匹配 0x25/0x23';
        end
        if strcmp(tempSrc, 'ext'), rawSel = texraw; else, rawSel = traw; end
        % 按所选补偿源 + 对应原始 ADC + 该通道系数计算 T / T_comp / t (不再强制 T_compRaw=0x28, 便于暴露选错源)
        Rm = zssc4169_ecas_model('FB_raw', signed16(fbraw), 'FB_AZ', signed16(fbaz), ...
            'T_raw', rawSel, 'TempSource', tempSrc, 'HB_raw', hbraw, 'HB_AZ', hbaz, 'Config', cfgUse);
        Rxml = zssc4169_ecas_model('FB_raw', signed16(fbraw), 'FB_AZ', signed16(fbaz), ...
            'T_raw', rawSel, 'TempSource', tempSrc, 'HB_raw', hbraw, 'HB_AZ', hbaz, 'Config', cfgWithEdits());
        fc1calc = min(floor(max(fbop,0)/4), 4088);
        brcalc  = min(max(fbop,0), 16352);
        vin = zssc4169_ecas_adc2mv(signed16(fbraw) - signed16(fbaz), cfg.adc);
        vinM = zssc4169_ecas_adc2mv(signed16(Rm.FB_raw) - signed16(Rm.FB_AZ), cfg.adc);
        if isempty(hwDesc)
            hwDesc = sprintf('产品码 0x%04X', hw.productCode());
        end

        if strcmp(chipSrc, tempSrc)
            srcMatchTxt = '与芯片一致';
        elseif strcmp(chipSrc, 'unknown')
            srcMatchTxt = '芯片 0x28 未匹配 0x25/0x23';
        else
            srcMatchTxt = sprintf('不一致! 芯片实际用 %s', chipSrcTxt);
        end
        memo = { ...
            sprintf('读取时间        : %s   (COM %s, %s)', datestr(now,'yyyy-mm-dd HH:MM:SS'), hw.portName, hwDesc), ...
            sprintf('模型系数来源    : %s', srcUse), ...
            sprintf('0x01 FB_raw     : %5d  (0x04 自动归零=%d)  → FB_raw−FB_AZ=%d, p=(raw-AZ)/2^15=%.6f, 反推 ΔV≈%.2f mV', fbraw, signed16(fbaz), signed16(fbraw)-signed16(fbaz), (signed16(fbraw)-signed16(fbaz))/32768, vin), ...
            sprintf('0x02 T_int raw  : %5d → IcT(%s)=%.3f °C  [芯片 0x23=%d → %.3f °C]', traw, srcUse, IntM, tint, tintDeg), ...
            sprintf('0x03 T_ext raw  : %5d → ExtT(%s)=%.3f °C  [芯片 0x25=%d → %.3f °C]', texraw, srcUse, ExtM, text_, textDeg), ...
            sprintf('温度补偿源选择  : %s  模型 T=%.3f °C → T_comp=%d (t=%.5f)  [%s]', tempSrcLabel(), Rm.T_C, Rm.T_compRaw, Rm.t, srcMatchTxt), ...
            sprintf('芯片实际补偿源  : %s  [0x28=%d, =0x25? %s, =0x23? %s, t=%.5f]', chipSrcTxt, tcomp, yn(tcomp==text_), yn(tcomp==tint), tcomp/32768), ...
            sprintf('0x11 FB OP      : %5d   → 模型=%d (%.2f)   → out=%.5f → %.3f bar', fbop, Rm.FB_OP, Rm.FB_OP_float, fbop/32768, fbop/32768*100), ...
            sprintf('0x2A br1_norm   : %5d   (应=min(FB_OP,16352)=%d)   0x7A FC1=%d (应=FB_OP>>2=%d)', brnorm, brcalc, fc1raw, fc1calc), ...
            sprintf('0x15 HB OP      : %5d   → 模型=%d (%.2f)   [0x00 HB_raw=%d, 0x0E HB_AZ=%d, 0x2C=%d]', hbop, Rm.HB_OP, Rm.HB_OP, hbraw, signed16(hbaz), hbnorm), ...
            sprintf('0x23 T_int out  : %5d → %.3f °C ; 0x25 T_ext out: %d → %.3f °C', tint, tintDeg, text_, textDeg), ...
            sprintf('模型(%s): T_comp源=%s T=%.3f°C out=%.5f bar FB_OP=%d FC1=%d HB_OP=%d', ...
                srcUse, tempSrcShort(), Rm.T_C, Rm.physBar, Rm.FB_OP, Rm.FC1, Rm.HB_OP), ...
            sprintf('对照(XML系数)  : T=%.3f°C out=%.5f bar FB_OP=%d FC1=%d (实板 Data0 标定与 XML 不同, 仅参考)', ...
                Rxml.T_C, Rxml.physBar, Rxml.FB_OP, Rxml.FC1)};
        liveMemo.Value = memo;

        D = cell(16,4);
        D(1,:)  = {'FB_raw (0x01)', sprintf('%d', fbraw), sprintf('%d', Rm.FB_raw), '全桥 ADC 原始值 (模型输入=芯片值)'};
        D(2,:)  = {'FB 自动归零 (0x04)', sprintf('%d', fbaz), sprintf('%d', Rm.FB_AZ), sprintf('调理输入 p=(0x01-0x04)/2^15=(%d-%d)/2^15；净计数 FB_raw−FB_AZ=%d', fbraw, fbaz, signed16(fbraw)-signed16(fbaz))};
        D(3,:)  = {'反推 ΔV (mV)', sprintf('%.2f', vin), sprintf('%.2f', vinM), '由 p=(0x01-0x04)/2^15 按 Meas 0x207 的 aPGA/rsADC 反推'};
        D(4,:)  = {sprintf('温度 raw 输入 (%s 选定)', tempSrcShort()), sprintf('%d', rawSel), sprintf('%d', Rm.T_raw), sprintf('0x02 片内=%d, 0x03 外部=%d；当前补偿源=%s', traw, texraw, tempSrcLabel())};
        D(5,:)  = {'T_int 温度 (°C, 0x02→0x23)', sprintf('%.3f', tintDeg), sprintf('%.3f', IntM), '芯片 0x23 vs IcT 多项式(0x02 片内 raw)'};
        D(6,:)  = {'T_ext 温度 (°C, 0x03→0x25)', sprintf('%.3f', textDeg), sprintf('%.3f', ExtM), '芯片 0x25 vs ExtT 多项式(0x03 外部 raw)'};
        D(7,:)  = {'FB OP (0x11)', sprintf('%d', fbop), sprintf('%d', Rm.FB_OP), ['芯片 vs 模型(' srcUse ', p 扣自动归零)']};
        D(8,:)  = {'br1_norm (0x2A)', sprintf('%d', brnorm), sprintf('%d', Rm.br1_norm), '限幅: min(FB_OP,16352)'};
        D(9,:)  = {'SENT FC1 (0x7A)', sprintf('%d', fc1raw), sprintf('%d', Rm.FC1), '= FB_OP >> 2 (最大 4088)'};
        D(10,:) = {'FC1 链路检查', yn(fc1raw==fc1calc), '', '芯片 0x7A 是否等于 0x11>>2'};
        D(11,:) = {'br1_norm 检查', yn(brnorm==brcalc), '', '芯片 0x2A 是否等于 min(0x11,16352)'};
        D(12,:) = {'补偿温度源 0x28', sprintf('%d', tcomp), sprintf('%d', Rm.T_compRaw), sprintf('芯片实际=%s (=0x25? %s, =0x23? %s)；模型(选择%s)=%d, %s', ...
            chipSrcTxt, yn(tcomp==text_), yn(tcomp==tint), tempSrcShort(), Rm.T_compRaw, srcMatchTxt)};
        D(13,:) = {'FB 物理压力 (bar)', sprintf('%.3f', fbop/32768*100), sprintf('%.3f', Rm.physBar), 'FB_OP/32768×100'};
        D(14,:) = {'HB OP (0x15)', sprintf('%d', hbop), sprintf('%d', Rm.HB_OP), sprintf('0x00 HB_raw=%d, 0x0E AZ=%d, p_hb=(0x00-0x0E)/2^15, 0x2C=%d', hbraw, hbaz, hbnorm)};
        D(15,:) = {'SENT FC2 (0x79)', sprintf('%d', fc2raw), sprintf('%d', Rm.FC2), '半桥 FC2 (命令模式下 0x79 常未刷新为 0)'};
        D(16,:) = {'IC 状态 / 故障', sprintf('0x%X', hw.readIcStatus()), sprintf('0x%04X', r(0x45)), '芯片状态寄存器 / failure_status(0x45)'};
        for k = 1:size(D,1)
            D{k,4} = wrapCell(D{k,4}, CMP_DESC_W-12);
        end
        cmpTbl.Data = D;
        liveInfoLbl.Text = sprintf('已读取 @ %s (%s)', datestr(now,'HH:MM:SS'), srcUse);
        zssc4169_ecas_log('info', 'GUI', '实板对比完成: 补偿源=%s(芯片 %s), FB_OP 芯片=%d / 模型=%d, HB_OP 芯片=%d / 模型=%d, T_sel 模型=%.3f °C, T_int 芯片=%.3f/模型=%.3f, T_ext 芯片=%.3f/模型=%.3f, FC1=%d/%d', ...
            tempSrcLabel(), chipSrcTxt, fbop, Rm.FB_OP, hbop, Rm.HB_OP, Rm.T_C, tintDeg, IntM, textDeg, ExtM, fc1raw, Rm.FC1);
        if ~strcmp(chipSrc, tempSrc) && ~strcmp(chipSrc, 'unknown')
            zssc4169_ecas_log('warn', 'GUI', '温度补偿源选择(%s)与芯片 0x28 实际使用(%s)不一致, FB_OP 模型=%d 与芯片=%d 会存在偏差', ...
                tempSrcLabel(), chipSrcTxt, Rm.FB_OP, fbop);
        end
        refreshLogView();
    end

    function onUseData0(~,~)
        if isempty(hw)
            uialert(fig,'请先连接芯片','未连接');
            return;
        end
        liveInfoLbl.Text = '重读 Data0 ...'; drawnow;
        zssc4169_ecas_log('info', 'GUI', '用户操作: 重读实板 Data0 并解码标定系数');
        try
            d0w = hw.readNvmPage(0x040);
            [hwCfg, hwCfgInfo] = zssc4169_ecas_decode_data0(d0w, cfg);
            liveInfoLbl.Text = sprintf('Data0 已解码 @ %s', datestr(now,'HH:MM:SS'));
        catch ME
            hwCfg = []; hwCfgInfo = [];
            liveInfoLbl.Text = 'Data0 解码失败';
            zssc4169_ecas_log('error', 'GUI', 'Data0 解码失败: %s', ME.message);
            uialert(fig,ME.message,'Data0 解码失败');
        end
        refreshResult();
        refreshLogView();
    end

    function onUseHwGain(~,~)
        if isempty(hw)
            uialert(fig,'请先连接芯片','未连接');
            return;
        end
        zssc4169_ecas_log('info', 'GUI', '用户操作: 用芯片 Meas 页 0x207 更新 aPGA / rsADC');
        try
            pg = hw.readNvmPage(0x200);
            w = mod(round(pg(0x207-0x200+1)),65536);
            gc = bitand(bitshift(w,-6),15);
            rc = bitand(bitshift(w,-4),3);
            g  = cfg.adc.gainTable(gc+1);
            rs = cfg.adc.rngTable(rc+1);
            if isnan(g)
                uialert(fig,sprintf('Meas[0x207]=0x%04X 解出的增益码 %d 无效', w, gc),'无效增益码');
                return;
            end
            edGain.Value = g;
            edRs.Value   = rs;
            infoLabel.Text = sprintf('已按芯片 Meas[0x207]=0x%04X 更新: aPGA=%.2f, rsADC=%.4f', w, g, rs);
            refreshResult();
        catch ME
            zssc4169_ecas_log('error', 'GUI', '用 Meas 页更新 AFE 失败: %s', ME.message);
            uialert(fig,ME.message,'读取 Meas 页失败');
        end
        refreshLogView();
    end

    % ---------------- 计算与显示 ----------------
    function c = cfgWithEdits()
        c = cfg;
        % v3.2: 输入框允许留空 (清零本页后), 留空则回退配置默认值
        if ~isempty(edGain.Value), c.adc.aPGA  = edGain.Value; end
        if ~isempty(edRs.Value),   c.adc.rsADC = edRs.Value; end
    end

    function R = buildModel()
        trawIn = edTraw.Value;
        if isempty(trawIn), trawIn = defTraw; end
        args = {'T_raw', round(trawIn), 'TempSource', tempSrc, 'Config', baseCfg()};
        if ~isempty(simFB_raw)
            % 从芯片读入后精确回代: 直接用 0x01 原始值 (ΔV 框仅作显示)
            args = [args {'FB_raw', simFB_raw, 'FB_AZ', simFB_AZ}]; %#ok<AGROW>
        else
            vinIn = edVin.Value;
            if isempty(vinIn), vinIn = defVin; end
            args = [args {'Vin_mV', vinIn, 'FB_AZ', 0}]; %#ok<AGROW>
        end
        % 半桥 0x00/0x0E 用于计算 SENT FC2 (半桥通道), 有值即输出
        if ~isempty(edHbP.Value) && ~isempty(edHbAz.Value) && (edHbP.Value ~= 0 || edHbAz.Value ~= 0)
            args = [args {'HB_raw', round(edHbP.Value), 'HB_AZ', round(edHbAz.Value)}]; %#ok<AGROW>
        end
        R = zssc4169_ecas_model(args{:});
    end

    function refreshResult(zeroVals)
        if nargin < 1, zeroVals = false; end
        if strcmp(calcMode, 'hb')
            refreshHbResult(zeroVals);
            return;
        end
        if ~fbInputsReady()
            blankResult(zeroVals);
            return;
        end
        try
            R = buildModel();
        catch ME
            uialert(fig,ME.message,'计算失败');
            return;
        end
        [chSel, chAddr, polyName, outAddr] = tempChan(R.cfg);

        if simFB_AZ ~= 0
            pNote = sprintf('p=(FB_raw-FB_AZ)/2^15=(%d-%d)/2^15, 已扣自动归零 FB_AZ=%d (0x04)', R.FB_raw, R.FB_AZ, R.FB_AZ);
            vinNote = sprintf('VIN = adc2mv(FB_raw-FB_AZ) = adc2mv(%d), 已扣 0x04 自动归零', R.FB_diff);
            fbNote = sprintf('2^15·[(ΔV/VSENS)·aPGA + rsADC] + FB_AZ(%d)', R.FB_AZ);
            azNote = sprintf('0x04 MeasRslt4 全桥自动归零偏置(实读); 净计数 = FB_raw - FB_AZ = %d', R.FB_diff);
        else
            pNote = '归一化桥路信号 (FB_AZ=0 时 = FB_raw/2^15)';
            vinNote = 'VIN = VBRP − VBRN';
            fbNote = '2^15·[(ΔV/VSENS)·aPGA + rsADC]';
            azNote = '手动 ΔV 模式 FB_AZ=0; 从芯片读入 0x04 后自动填入';
        end

        D = cell(18,4);
        D(1,:)  = {'① ΔV 桥路差分电压', sprintf('%.4f', R.Vin_mV), 'mV', vinNote};
        D(2,:)  = {'② VADC_IN = VIN·aPGA + rs·VSENS', sprintf('%.4f', R.VADC_IN), 'V', sprintf('aPGA=%.2f, rsADC=%.4f, VSENS=%.1fV', R.aPGA, R.rsADC, R.VSENS)};
        D(3,:)  = {'③ FB_raw (FB 原始值, 0x01)', sprintf('%.1f', R.FB_raw_float), sprintf('%d / 0x%04X', R.FB_raw, mod(R.FB_raw,65536)), fbNote};
        D(4,:)  = {'④ FB_AZ (0x04 自动归零)', sprintf('%d', R.FB_AZ), sprintf('0x%04X', mod(R.FB_AZ,65536)), azNote};
        D(5,:)  = {'⑤ FB_raw − FB_AZ (净计数)', sprintf('%d', R.FB_diff), sprintf('0x%04X', mod(R.FB_diff,65536)), '③ − ④；调理前先扣自动归零，p = ⑤/2^15'};
        D(6,:)  = {'⑥ p = (FB_raw−FB_AZ)/2^15', sprintf('%.6f', R.p), '—', pNote};
        D(7,:)  = {'⑦ t = T_comp/2^15', sprintf('%.6f', R.t), '—', ...
            sprintf('补偿源=%s；T_raw(%s)=%d→%.2f °C；T_comp(0x28)=%d；系数=%s', ...
            tempSrcShort(), chAddr, R.T_raw, R.T_C, R.T_compRaw, coeffTag())};
        D(8,:)  = {'⑧ Offset(t)', sprintf('%.6f', R.offset), '—', sprintf('O0+O1·t+O2·t² = %.6f %+.6f·t %+.6f·t²', R.cfg.channels.FB.offset)};
        D(9,:)  = {'⑨ Gain(t)', sprintf('%.6f', R.gain), '—', sprintf('G0+G1·t+G2·t² = %.6f %+.6f·t %+.6f·t²', R.cfg.channels.FB.gain)};
        D(10,:) = {'⑩ Y = (p + O)/G', sprintf('%.6f', R.Y), '—', '(p + Offset)/Gain'};
        D(11,:) = {'⑪ Z = Y/2', sprintf('%.6f', R.Z), '—', '线性化多项式自变量'};
        D(12,:) = {'⑫ out = C0+C1Z+C2Z²+C3Z³', sprintf('%.6f', R.outNorm), '—', sprintf('C=[%.6g %.6g %.6g %.6g] (%s)', R.cfg.channels.FB.primary, coeffTag())};
        D(13,:) = {'⑬ 物理压力 = out × 100', sprintf('%.4f', R.physBar), 'bar', '输出标度 0..100 ↔ 0..100% FS'};
        D(14,:) = {'⑭ FB OP (0x11)', sprintf('%d', R.FB_OP), sprintf('0x%04X', mod(R.FB_OP,65536)), 'round(out·2^15)，14bit 有效 0..16352'};
        D(15,:) = {'⑮ br1_norm (0x2A)', sprintf('%d', R.br1_norm), sprintf('0x%04X', mod(R.br1_norm,65536)), 'min(FB_OP, 16352) 削顶'};
        D(16,:) = {'⑯ SENT FC1 (0x7A)', sprintf('%d', R.FC1), sprintf('0x%04X', R.FC1), 'FC1 = floor(br1_norm/4) = FB_OP >> 2'};
        D(17,:) = {sprintf('⑰ 温度输出 (%s)', outAddr), sprintf('%.2f', R.T_C), '°C', ...
            sprintf('%s out = %.6f×2^15 = %d (归一化 %.3f%%) → %d/8 SENT 计数 → Eq.8 温标 °C（补偿源=%s, 系数=%s）', ...
                polyName, R.T_norm, round(R.T_outRaw), R.T_norm*100, round(R.T_outRaw/8), tempSrcShort(), coeffTag())};
        D(18,:) = {'⑱ 状态标志', sprintf('flagADC=%d, overRange=%d', R.flagADC, R.overRange), '—', '1 表示 ADC 超 0..32767 / 输出超 100%FS(16352)'};
        resultTbl.Data = D;
        applyResStyles([8 9 12], [1 3 4 5], [2 6 7 10 11 13 14 15 16 17 18]);

        if ~isempty(simFB_raw)
            lblNet.Text = sprintf('实读: FB_raw %d − FB_AZ(0x04) %d = %d  →  p=%.6f, ΔV=%.4f mV', R.FB_raw, R.FB_AZ, R.FB_diff, R.p, R.Vin_mV);
        else
            lblNet.Text = sprintf('手动 ΔV: FB_raw %d − FB_AZ %d = %d（FB_AZ=0）→  p=%.6f', R.FB_raw, R.FB_AZ, R.FB_diff, R.p);
        end

        lblOP.Text  = sprintf('差分电压 ΔV = %.4f mV', R.Vin_mV);
        lblFC1.Text = sprintf('SENT FC1 = %d LSB', R.FC1);
        if isfinite(R.FC2)
            lblFC2.Text = sprintf('SENT FC2 = %d LSB', R.FC2);
        else
            lblFC2.Text = 'SENT FC2 = — LSB';
        end

        % 若当前 RAM 表是离线仿真来源, 自动同步刷新解读
        if isempty(hw) && ~isempty(cache.ram)
            fillRamTable(cache.ram);
        end
    end

    function switchToTab(tabHandle)
    %SWITCHTOTAB  顶部按钮读完数据后自动切到对应页签, 避免"读了但看不到"
        if isempty(tabHandle) || ~isvalid(tabHandle), return; end
        try
            tabs.SelectedTab = tabHandle;
            drawnow;
        catch
            % 页签已销毁时静默忽略
        end
    end
end

% ======================= 局部工具函数 =======================
function lightTitleBarAsync()
%LIGHTTITLEBARASYNC  v3.2: 仅独立 EXE — 清除本进程窗口的 Windows 深色标题栏
%   编译后的 EXE 在系统深色模式下由 DWM 绘制黑色标题栏 (Theme='light' 只管内容区);
%   后台 PowerShell 调 DwmSetWindowAttribute(DWMWA_USE_IMMERSIVE_DARK_MODE=20, 0) 改回浅色。
%   MATLAB 源码运行 (桌面主题可自行设浅色) 不需要, 直接跳过; 失败静默忽略。
if ~isdeployed, return; end
try
    psFile = fullfile(tempdir, 'zssc_lighttitle.ps1');
    lines = { ...
        'param([string]$TitlePart = "ZSSC4169D-14")', ...
        'Add-Type @"', ...
        'using System;', ...
        'using System.Runtime.InteropServices;', ...
        'using System.Text;', ...
        'public class ZsscTitleBar {', ...
        '  public delegate bool EnumProc(IntPtr h, IntPtr l);', ...
        '  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);', ...
        '  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder sb, int n);', ...
        '  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);', ...
        '  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);', ...
        '  [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s);', ...
        '  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);', ...
        '  public static int LightByTitle(string part) {', ...
        '    uint target = 0;', ...
        '    EnumWindows(delegate(IntPtr h, IntPtr l) {', ...
        '      if (!IsWindowVisible(h)) return true;', ...
        '      StringBuilder sb = new StringBuilder(256);', ...
        '      GetWindowText(h, sb, 256);', ...
        '      if (sb.ToString().Contains(part)) {', ...
        '        uint pid = 0;', ...
        '        GetWindowThreadProcessId(h, out pid);', ...
        '        if (pid != 0) { target = pid; return false; }', ...
        '      }', ...
        '      return true;', ...
        '    }, IntPtr.Zero);', ...
        '    if (target == 0) return 0;', ...
        '    int count = 0;', ...
        '    EnumWindows(delegate(IntPtr h, IntPtr l) {', ...
        '      if (!IsWindowVisible(h)) return true;', ...
        '      uint pid = 0;', ...
        '      GetWindowThreadProcessId(h, out pid);', ...
        '      if (pid != target) return true;', ...
        '      StringBuilder sb = new StringBuilder(8);', ...
        '      if (GetWindowText(h, sb, 8) <= 0) return true;', ...
        '      int v = 0;', ...
        '      DwmSetWindowAttribute(h, 20, ref v, 4);', ...
        '      SetWindowPos(h, IntPtr.Zero, 0, 0, 0, 0, 0x37);', ...
        '      count++;', ...
        '      return true;', ...
        '    }, IntPtr.Zero);', ...
        '    return count;', ...
        '  }', ...
        '}', ...
        '"@', ...
        '[ZsscTitleBar]::LightByTitle($TitlePart) | Out-Null'};
    fid = fopen(psFile, 'w');
    if fid < 0, return; end
    fprintf(fid, '%s\n', lines{:});
    fclose(fid);
    cmd = sprintf('start "" /b powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%s"', psFile);
    system(cmd);
catch
end
end

function applyLightTheme(c)
%APPLYLIGHTTHEME  v3.1: 强制整个 uifigure 为白色/浅色主题
%   MATLAB 深色桌面主题会使未显式设色的 uigridlayout / uitab / uitable / uitextarea
%   变成深灰黑底。这里递归统一设置容器与显示控件为白色，保留蓝/绿/橙强调按钮。
if isa(c, 'matlab.ui.Figure')
    try, c.Theme = 'light'; catch, end   % v3.2: EXE 默认跟随系统深色主题 -> 强制浅色
    c.Color = [1 1 1];
elseif isa(c, 'matlab.ui.container.GridLayout') || isa(c, 'matlab.ui.container.Tab') || ...
       isa(c, 'matlab.ui.container.Panel') || isa(c, 'matlab.ui.container.TabGroup')
    try, c.BackgroundColor = [1 1 1]; catch, end
    try, c.ForegroundColor = [0.12 0.25 0.45]; catch, end
elseif isa(c, 'matlab.ui.control.Table')
    c.BackgroundColor = [1 1 1];
    c.ForegroundColor = [0.10 0.12 0.16];
elseif isa(c, 'matlab.ui.control.TextArea') || isa(c, 'matlab.ui.control.EditField') || ...
       isa(c, 'matlab.ui.control.DropDown')
    try, c.BackgroundColor = [1 1 1]; catch, end
    try, c.FontColor = [0.12 0.15 0.20]; catch, end
elseif isa(c, 'matlab.ui.control.Button')
    try
        bg = double(c.BackgroundColor);
        if max(bg) - min(bg) < 0.06 && mean(bg) > 0.80   % 未设强调色的默认按钮
            c.BackgroundColor = [0.94 0.96 0.99];
            c.FontColor = [0.12 0.20 0.35];
        end
    catch
    end
end
try, ch = c.Children; catch, ch = []; end
for k = 1:numel(ch)
    applyLightTheme(ch(k));
end
end

function v = signed16(u)
u = mod(round(double(u)), 65536);
v = u - 65536.*(u >= 32768);
end

function openFolderOf(p)
%OPENFOLDEROF 在资源管理器中打开文件所在目录
d = fileparts(p);
try
    winopen(d);
catch ME
    fprintf('无法打开目录 %s: %s\n', d, ME.message);
end
end

function c = calib_note_lines()
%CALIB_NOTE_LINES 校准页说明文字 (手册依据 + 使用方法)
c = { ...
'【校准页使用说明】(v3.0)', ...
'', ...
'一、数据来源分列', ...
'  · "配置文件值"列: 顶部"读取配置文件"后, 来自 ECAS 产品 XML <MemoryMap><Pages> 的出厂值;', ...
'    校准页的"读取配置文件"按钮取同一份解析结果。', ...
'  · "产品值"列: 校准页的"读取产品"按钮, 从芯片实读 NVM 页 (0x040/0x140/0x1C0/0x200/0x240)', ...
'    与 Output Memory (0x00~0x7F, 已触发测量序列)。', ...
'  · 两列都按芯片 flat 地址对齐 (0x000~0x3FF), 中间值列优先取产品侧,', ...
'    与配置文件侧不一致时前缀 "≠"。', ...
'  · "中间值源"标签显示中间值列当前用的是哪一侧。', ...
'', ...
'一之二、数值列与地址列的读法', ...
'  · "配置文件值"/"产品值"列 = 该项涉及的全部寄存器的 16-bit 字 (HEX),', ...
'    多字系数块按字折行显示, 顺序: 权重字在前, 其后是系数字 (与中间值 C=[...] 顺序一致)。', ...
'  · "地址"列: 单字项为该寄存器地址; 多字项为紧凑范围 (起始-结束, 十六进制, 省略重复 0x)。', ...
'  · 例: fb_co2..co0 地址 0x041-044, 数值列依次为 权重字(0x041) 与 3 个系数字(0x044/0x043/0x042)。', ...
'', ...
'二、增益 / 量程 (单独一行)', ...
'  PGA 增益: 码 = 寄存器 [9:6], 值 2HEX=2.08 … FHEX=200 (0/1 未定义)。', ...
'  量程平移: 码 = 寄存器 [5:4], 值 0HEX=0.0625 / 1HEX=0.125 / 2HEX=0.25 / 3HEX=0.5 (×VSENS)。', ...
'  行内同时给出中间寄存器整字 (如 0x207=0x8640) 便于与瑞萨 GUI 对表。', ...
'', ...
'三、原始量换算 (VSENS = 5 V)', ...
'  压力: p = (raw − AZ)/2^15, ΔV = VSENS·(p − rsADC)/aPGA, VADC = VSENS·p', ...
'  温度: t = raw/2^15, °C = (C0+C1·t+C2·t²)·100 (系数取自对应源)', ...
'  共模: Zbrscm = (FS_BRSCM_p − FS_BRSCM_n)/2 (手册 7.3.1.4)', ...
'', ...
'四、地址依据 (2018-01-19 配置描述手册)', ...
'  Table 1  全桥 BR1 / BR1_OFFSET', ...
'  Table 2  半桥 FS_BRSCM_p / _n / _AZ', ...
'  Table 4  温度测量配置 (外部 T_EXT1 / 片内 PTAT)', ...
'  Table 24 Data0 校准数据页 (含桥共模补偿系数)', ...
'  Table 25 Meas 页测量配置分配', ...
'  Table 27 Cond 页调理配置分配', ...
'  页脚另附各通道在瑞萨 GUI 中的"可选 / 固定 / 隐藏"说明。'};
end

function s = yn(b)
if b, s = '是'; else, s = '否'; end
end

function c = help_lines()
V = zssc4169_ecas_version();
c = { ...
sprintf('【ZSSC4169D-14 ECAS 3.5M 信号链模型 & 实板调试台  %s】', V.versionTag), ...
sprintf('版本日期: %s   日志: <程序目录>/logs/zssc4169_ecas_*.log', V.date), ...
'', ...
'一、离线仿真 (无需硬件)', ...
'  1) 在"输入 / 计算链"页选择计算对象并点"从配置文件导入 / 从 INI 导入 / 从实物导入 / 自行输入"，', ...
'     再编辑 桥路差分电压 ΔV (mV) 与 温度 T_raw (或 °C)；任何输入改动都会自动重算，无需点计算按钮。', ...
'  1b) 温度补偿源必须选择: "外部温度 0x03 (外部二极管)" 或 "芯片内部 0x02 (PTAT)"。', ...
'      · 外部: T_raw=0x03 (T_ext raw) 经 ExtT 多项式 → T=0x25 (T_ext)，t=0x28/2^15 用于补偿；', ...
'      · 片内: T_raw=0x02 (T_int raw) 经 IcT  多项式 → T=0x23 (T_int)。', ...
'      · 本板 NVM 0x16F CondTempSource 低9位=0x030(外部温度传感器) 且 0x28=0x25，实际用外部二极管补偿，默认选外部。', ...
'      · 两处 ADC 原始值本来就不同 (0x02 片内 ~15850, 0x03 外部 ~19244)；不能拿 0x02 的 raw 去套外部系数或反之。', ...
'      · 已连接并解码实板 Data0 后, 离线换算自动改用实板系数 (未连接时用 XML 系数)。', ...
'  2) 结果表逐项列出 ①~⑱ 的全部中间变量及公式（含 ④ FB_AZ 与 ⑤ FB_raw−FB_AZ 净计数）；顶部大字显示 差分电压 ΔV (mV)、SENT FC1 与 SENT FC2 (LSB)。', ...
'     数值列按来源着色: 偏黄=固定校准/配置参数, 绿=实时变动/ADC 原始值, 偏灰=计算得出的值。', ...
'  3) 修改 aPGA / rsADC 可模拟不同 Meas 页配置 (默认取自 XML Meas 0x207=0x8640: 9HEX→25.0, 0HEX→0.0625)。', ...
'  3b) 左侧 ΔV 与 p 均扣除 0x04 自动归零: 净计数=FB_raw−FB_AZ (行⑤), ΔV=adc2mv(净计数), p=净计数/2^15; 从芯片读入后行③④⑤ 直接显示实读 0x01 / 0x04 及差值。', ...
'', ...
'二、三套内存空间 (v1.0 重点区分，勿混淆)', ...
'  A. RAM 输出内存 Output Memory 0x00~0x7F (OWI 52 2A, 128 字)：测量结果/调理链。', ...
'     0x00 HB_raw, 0x01 FB_raw, 0x02 T_int_raw(片内 PTAT), 0x03 T_ext_raw(外部二极管), 0x04 FB 自动归零,', ...
'     0x11 FB_OP, 0x15 HB_OP, 0x23 T_int, 0x25 T_ext, 0x28 br1_T_comp(全/半桥补偿实际用温度), 0x2A br1_norm, 0x7A FC1。', ...
'     0x28 由 NVM 0x16F CondTempSource 决定取 0x23 还是 0x25 (0x2E=片内, 0x30=外部；本板=0x30→0x25)。', ...
'  B. Shadow RAM 配置页 0x000~0x28F (OWI 52 22)：瑞萨 GUI 的 "RAM" 页签显示的就是它。', ...
'     0x000 是 RAM 专用 Out0 页 (与 NVM 的 Out1 不同)；0x040~0x28F 与 NVM 同内容；0x290+ NACK。', ...
'  C. NVM 配置页 0x000~0x3FF (OWI 52 26, 16 页 x 64 字)：0x000=Out1, 0x040=Data0, 0x200=Meas,', ...
'     0x280=ManufB (仅前 16 字 0x280~0x28F 可读, 0x290+ 回 NACK), 0x3C0=ManufA (0x3F5 产品码, 0x3F8~0x3FA NVM ID)。0x400 为保留页，芯片回 NACK，不读。', ...
'  三种 52 突发读均为大端字序(高字节在前)，与瑞萨 GUI 表一致 (0x207=0x8640)，不做字节交换。', ...
'  注: 输出内存地址一律按 ZSSC4169 配置描述手册 (Jan.19.17) Table 23 ——', ...
'      0x02=PTAT, 0x03=T_EXT1, 0x04=BR1_OFFSET, 0x05=FS_GAIN_1 ... 0x0E=FS_BRSCM_AZ, 0x0F=FS_BRSCM_n;', ...
'      本板读回 0x02≈15856/0x03≈19244/0x04≈56 与该表吻合。', ...
'  注: NVM/Shadow 页中未在配置描述手册 Table 23-27 列名的字, 界面按页给出"未列出字(内部配置/保留, 按 XML 值写入)"说明;', ...
'      Out1 页 0x000~0x03F 已按配置描述手册 Table 23 全量注释 (SDM ID/数据槽/FC 输出/CRC)。', ...
'', ...
'三、读取芯片 RAM / NVM (v1.0 新增)', ...
'  1) 顶部 COM 口为下拉框: 启动时自动扫描本机可用串口 (默认 COM3), 连接失败/断开时重新扫描; 所选项随"保存 GUI 设置"写入本地。', ...
'     点击"连接芯片" (SSC-CB 19200 8N1)。连接成功显示 产品码 0x69D3、NVM ID、IC 状态。', ...
'  2) "RAM 输出内存"页: "读取产品"= 先发测量触发序列 (1B ffff → 0B 0080 → 0E 0001×3) 再读芯片 Output Memory 0x00~0x7F (未连接时用离线仿真);', ...
'     "读取配置文件"= 读取顶部所选配置文件的 Out0/Out1 出厂值, 填入表中"配置文件默认"列 (与顶部"读取配置文件"等效)。', ...
'  3) "NVM / Shadow 配置页"页: 先选区域 (NVM 配置区 / Shadow RAM 配置区)，再选页。', ...
'     · "读取当前页"：只读当前选中的 1 页 (64 字)，约 1 秒。', ...
'     · "读取全部 NVM (16页)"：依次读 0x000~0x3C0 共 16 页 (0x280 仅前 16 字, 遇 NACK 自动停止该页)，', ...
'       过程中显示进度与耗时；完成后切换页下拉框会直接显示缓存，无需重读。', ...
'       Shadow 区域下按钮变为读取 0x000~0x280 共 11 页 (0x280 仅 16 字)。', ...
'     · "导出 INI"：把当前页(或全部已读页)导出为瑞萨 GUI memDump 格式 (@addr hex)，便于与瑞萨 GUI 对比。', ...
'  4) 未连接芯片时，上述按钮使用离线仿真数据 (NVM 为 XML 定义的 10 页 + cfg 打包的 Data0 等)。', ...
'', ...
'四、配置文件导入与默认值对比 (v2.0 新增)', ...
'  1) 顶部工具栏"配置文件"下拉框内置三套 ECAS 产品 XML, 可直接切换, 也可选"浏览其他文件..."导入任意 XML:', ...
'     · ECAS3.5M_20241024 (生产 ELTEK)', ...
'     · ECAS3.5M_20260205 250bar (BSC 样品)', ...
'     · PS200_20261106 (PS200)', ...
'  2) 解析来源: XML 的 <MemoryMap><Pages> 段 (即"写入芯片的内存内容"); base64 按 16-bit 小端装配,', ...
'     与 52 26 读回逐字一致。不用 <Configuration><Pages> 段 (那是 GUI 视图, 与实际写入值有差异)。', ...
'  3) "RAM 输出内存"表 与 "NVM / Shadow 配置页"表 新增【配置文件默认】列, 与芯片实测值不等时显示 "≠ 0xxxxx";', ...
'     NVM 页信息栏给出"本页差异 N/64 字"与"区域合计差异 N 字"。切换配置文件后两表即时刷新。', ...
'  4) 取值口径: RAM 0x00~0x3F 取 Out0 页 (上电默认输出), 0x40~0x7F 取 Out1 页;', ...
'     NVM/Shadow 按芯片 flat 地址对应 (Shadow 0x000 = Out0, NVM 0x000 = Out1)。', ...
'     量产出厂文件 (20241024 / PS200) 的 Out0 全为 0x0000, 未附实测样本 -> RAM 0x00~0x3F 显示"— 测量量";', ...
'     250bar 的 Out0 就是该样品的实测输出 -> 该区逐行标 "≠", 可直接与本板读数对比。', ...
'  5) 2026-12-22 真板实测结论 (本板 vs 三套配置):', ...
'     · 本板 Meas 页 (0x200) 与 ECAS3.5M_20241024 逐字相同 (0/64 字差异), 0x207=0x8640 / 0x20B=0x5D07 / 0x20C=0x5D10;', ...
'     · 外部温度系数块 0x071~0x075 与 20241024、250bar 完全一致; 与 PS200 不同 (PS200: 0x09BA/0x8A80/0x952A/0x629F);', ...
'     · PS200 的 CondTempSource=0x502E (片内 PTAT), 本板 0x5030 (外部二极管) —— 两者温度通道不可混用;', ...
'     · 250bar 样品的 MeasBr1Rngsh=1 (量程 0.125), 本板 =0 (量程 0.0625), 差在 0x207 的 [5:4] 位;', ...
'     · 0x3F5 ProductCode: 芯片 0x69D3, 三套 XML 该位置均为 0x0000 (未写入), 不代表产品不符。', ...
'', ...
'五、实板对比调试 (用实板 Data0 系数；补偿源与左侧下拉一致)', ...
'  1) 连接后进入"实板对比调试"页，点击"读芯片实时链路"。程序自动读 Output Memory 和 Data0 页(0x040)，', ...
'     用 zssc4169_ecas_decode_data0 解出实板 FB/HB/IcT/ExtT 系数并回代 (p 扣除 0x04 自动归零, HB 扣 0x0E)。', ...
'  1b) 实时链路同时显示两路温度: 0x02 片内 raw→IcT→0x23 与 0x03 外部 raw→ExtT→0x25，并自动判定芯片实际补偿源', ...
'     (0x28==0x25 → 外部；0x28==0x23 → 片内)。本板 0x28=0x25 (外部二极管)，左侧默认"外部温度 0x03"即可复现 FB_OP。', ...
'     2026-12-18 实测: 0x02 片内 raw≈15850→33.54 °C(0x23=10998~11002), 0x03 外部 raw=19244→18.93 °C(0x25=6202),', ...
'     0x28=6202(外部 t=0.18927), FB_OP 芯片 787~790/模型 789, HB_OP 1304~1309/模型 1305, FC1 197/197。', ...
'  2) 自动校验: FC1 == FB_OP>>2 ; br1_norm == min(FB_OP,16352) ; 0x28 来自 0x25/0x23 ; gain_diff == 0x06-0x05。', ...
'  3) "用 Meas 页更新 aPGA/rsADC"：读取 NVM 0x207 并更新模型 AFE 参数。', ...
'  4) "重读 Data0 解码系数"：强制重新读 0x040 并更新实板标定系数缓存。', ...
'  5) 实板 Data0 与产品 XML 标定: 2026-12-22 实测核对 —— 三套 ECAS XML 的片内/外部温度系数块与实板 Data0 完全一致;', ...
'     但全桥 FB 的线性化/增益/失调系数逐片校准, 每套文件与本板都不同 (本板实测 FB primary=[0 1 0 0], ', ...
'     gain=[0.516602 -0.277084 -0.377487], offset=[-0.0712128 0.045023 -0.0450172]);', ...
'     所以实板对比默认用 Data0 解码模型, XML 只作对照; "校准项"页可逐条查看差异 (≠ 标记)。', ...
'', ...
'六、运行日志', ...
'  · 所有连接/读 RAM/读 NVM/读 Shadow/Data0 解码/导出/错误都写入 logs/zssc4169_ecas_YYYYMMDD_HHMMSS.log。', ...
'  · 每行含 时间/级别/模块/内容; DATA 级别含每段 16 字 HEX, 可用于与瑞萨 GUI 逐字比对。', ...
'  · "运行日志"页可刷新查看最近 500 行、打开日志目录、复制日志路径。', ...
'', ...
'七、核心公式 (ECAS 3.5M, ZSSC4169_0500_14 v1.3)', ...
'  ADC : FB_raw = 2^15 · [ (ΔV/1000 / VSENS) · aPGA + rsADC ]，VSENS = 5V', ...
'  归一: p = FB_raw/2^15 (实板调理再扣 0x04) ; t = T_comp/2^15 (T_comp = 0x28 调理后温度计数)', ...
'  补偿: Offset(t) = O0 + O1·t + O2·t² ; Gain(t) = G0 + G1·t + G2·t²', ...
'        Y = (p + Offset)/Gain ; Z = Y/2', ...
'  线性: out = C0 + C1·Z + C2·Z² + C3·Z³', ...
'  输出: FB OP (0x11) = out·2^15 ; br1_norm (0x2A) = min(FB_OP, 16352)', ...
'        SENT FC1 (0x7A) = FB_OP >> 2 (0..4088) ; 物理压力 = out×100 bar', ...
'  温度: out = C0 + C1·t + C2·t² = sentCnt/4096 (归一化百分比/100, 非 °C/100; t = traw/2^15)', ...
'        °C 按手册 §4.2.1 Eq.8 反算: -73.025 + (sentCnt-1)·510.875/4087, sentCnt = out·4096 = 0x23/0x25/8', ...
'        片内 0x02→IcT→0x23(T_int)；外部 0x03→ExtT→0x25(T_ext)；0x28=T_int 或 T_ext (CondTempSource 选择)', ...
'        模型: T_comp(0x28) = round(out·2^15) = 0x25/0x23 计数, 压力补偿用 t = T_comp/2^15', ...
'', ...
'八、ECAS 3.5M 系数 (XML <Coefficients> cVal/weight 解码, 已用标定数据回代验证)', ...
'  FB primary : [-0.01372242, 1.0, 0.01372242, 0]', ...
'  FB offset  : [-0.2556763, 0.3013916, -0.0455818]', ...
'  FB gain    : [0.7171936, -0.5339661, -0.03000355]', ...
'  Ic Temp    : [1.4035645, -1.6052246, -0.44142151]  (注: 实板 Data0 中为 [-0.608612, 1.951904, 0])', ...
'  Ext Temp   : [0.73568726, -0.80105591, -0.22027588]', ...
'', ...
'九、文件', ...
'  zssc4169_ecas_version.m      版本信息 v3.2', ...
'  zssc4169_ecas_hbref.m        半桥参考电压 Table 3 解码 (v3.1 新增)', ...
'  zssc4169_ecas_xmlcfg.m       ECAS 产品 XML 解析 (v2.0 新增)', ...
'  zssc4169_ecas_log.m          运行日志 (文件/缓存/命令窗口)', ...
'  zssc4169_ecas_config.m       配置/系数', ...
'  zssc4169_ecas_mv2adc.m / _adc2mv.m   ΔV(mV) ↔ ADC 原始值', ...
'  zssc4169_ecas_temp.m / _inv.m        温度通道正/反算', ...
'  zssc4169_ecas_model.m        完整信号链模型 (支持 FB_AZ/HB_AZ, TempSource ext/int)', ...
'  zssc4169_ecas_decode_data0.m 实板 Data0 系数解码 → 实板 Config', ...
'  zssc4169_ecas_simram.m / _simnvm.m / _xmlpages.m  离线仿真 RAM/NVM', ...
'  zssc4169_ecas_addrdefs.m     RAM/NVM/Shadow 地址中文解释表', ...
'  zssc4169_ecas_hw.m           SSC-CB 实板读 Output/RAM Shadow/NVM 封装', ...
'  zssc4169_cbascii.m           SSC-CB ASCII 驱动 (实机验证)', ...
'  zssc4169_ecas_demo.m         模型自检/演示', ...
'  zssc4169_ecas_calibdefs.m    校准通道配置项定义 (2018 配置描述手册 Table 1/2/4/24/25/27)', ...
'  zssc4169_ecas_calibeval.m    校准项位域解码与中间值换算', ...
'  zssc4169_ecas_calibraw.m     校准通道原始 mV / 电压 / 温度反算', ...
'  zssc4169_ecas_calibsrc.m     校准页数据源 (XML / 实板)', ...
'  zssc4169_ecas_guiset.m       GUI 设置本地存取 (gui_settings.json)', ...
'  zssc4169_ecas_versionlog.m   版本日志 (VERSION_LOG.md)', ...
'  logs/                        运行日志目录', ...
'  gui_settings.json            GUI 窗口位置/大小/字号设置', ...
'  VERSION_LOG.md               版本日志', ...
'', ...
'十、v3.0 新增功能', ...
'  1) 顶部工具栏拆成两行, 新增: "读取配置文件" / "保存 GUI 设置" / "字号" / "版本日志"。', ...
'  2) 配置文件改为显式读取: 切换下拉框或点"清零"后只置"待读取", 必须点"读取配置文件"才解析 XML。', ...
'  3) "保存 GUI 设置"把窗口位置/大小、界面字号、当前页签写入 gui_settings.json, 启动自动恢复;', ...
'     "字号"框 (0.70~2.00) 实时放大全部文字与表格列宽, 提高可读性。', ...
'  4) 新增"校准项 (待校准通道)"页签: 外部温度 / 片内温度 / 全桥 / 半桥 / 桥路共模 五个大框;', ...
'     每框单列 PGA 增益与量程平移 (含中间寄存器整字与中间值), 原始 mV / 电压 / °C,', ...
'     以及逐配置项的 "项目 | 地址 | 配置文件值 | 产品值 | 中间值" 五列; 该页可单独"清零本页"。', ...
'  5) 校准页的"读取配置文件"与"读取产品"是两个独立按钮, 两列数据来源互不干扰。', ...
'', ...
'十一、v3.1 新增与修正', ...
'  1) RAM 输出内存 0x00~0x3F 按手册 §3.1/Table 23 为 signed 16-bit (sint16 补码), 值(dec) 显示有符号数:', ...
'     0xFFFE = -2 (旧版错显 65534); 0x40~0x7F SENT/SDM 保持无符号。同类问题在实板对比/报告脚本一并修正。', ...
'  2) 界面改为白色/浅色主题; 连接芯片端口不再自动清零已有读数, 需清空请手动点"清零 (清空读数)"。', ...
'  3) RAM 输出内存 / NVM-Shadow 配置页 / 校准页均支持点击任意行展开寄存器完整解读;', ...
'     "跳转到对应地址页"按 Table 23 映射在 RAM 0x45/0x48~0x76 与 NVM/Shadow 0x005/0x008~0x036 间自动切换。', ...
'  4) 半桥完整解析: ΔV_hb、VADC_IN、FC2、共模 Zbrscm; NVM/Shadow 0x205/0x206/0x221/0x223/0x224/0x249 位域解读。', ...
'  5) 半桥参考电压: NVM/Shadow 0x249 AfedacSet3 (bits12:10 RngSel, 9:5 N, 4:0 P) 按 Table 3 查得', ...
'     0x1DEF → 49.90% 桥路供电 → VAFEDACP = 49.90% × VSENS(5.0V) = 2.4950 V; 校准页半桥子页签已加载此项。', ...
'', ...
'十二、v3.2 新增与修正 (输入 / 计算链页)', ...
'  1) 顶部新增参数来源栏: "从配置文件导入"(XML) / "从 INI 导入" / "从实物导入"(COM 芯片) / "自行输入"(直接编辑),', ...
'     状态标签显示当前参数来源; 全桥取 0x207(aPGA/rsADC)+0x16F(温度补偿源), 半桥取 0x205(aPGA/rsADC)+0x249(VAFEDACP/占比)。', ...
'     "从配置文件导入"/"从 INI 导入"/"从实物导入"一次同时加载全桥与半桥两套参数 (实物导入还同时填入全桥 0x01/0x04/温度', ...
'     与半桥 0x00/0x0F/0x0E 两套 raw), 切换"计算对象"后无需再次导入。', ...
'  2) 新增本页"清零本页"按钮: 只将本页输入框清空、结果表数值列置 0 (变量名与公式说明等描述保留), 不影响 RAM/NVM/校准页与其它页签;', ...
'     顶部"清零 (清空读数)"对本页的作用与"清零本页"一致 (同样保留变量名与公式/说明列);', ...
'     输入框支持留空, 留空时不参与计算。', ...
'  3) 新增"计算对象"下拉: 全桥 BR1 压力 / 半桥 FS_BRSCM 正/负电压; 半桥模式输入 0x00(正 raw)/0x0F(负 raw)/0x0E(归零)、', ...
'     aPGA/rsADC(0x205)、VAFEDACP(0x249)、VSENS, 输出半桥正电压 VBRP−VBOT 与半桥负电压 VBRN−VBOT (均相对底部 BOT),', ...
'     以及 ΔV_hb=VBRP−VBRN、共模 (VBRP+VBRN)/2、Zbrscm=(0x00−0x0F)/2。', ...
'     公式: Z_hbrs_p=2^15[(VBRP−VAFEDACP)/VSENS·aPGA+rsADC] ⇒ VBRP=VAFEDACP+((p_hb−rsADC)/aPGA)·VSENS;', ...
'           Z_hbrs_n=2^15[(VAFEDACP−VBRN)/VSENS·aPGA+rsADC] ⇒ VBRN=VAFEDACP−((n_hb−rsADC)/aPGA)·VSENS;', ...
'           p_hb=(0x00−0x0E)/2^15, n_hb=(0x0F−0x0E)/2^15。', ...
'  4) 去掉"计算 / 刷新"、"恢复默认输入"、"按 °C 反算 T_raw"三个重复按钮; 顶部大字改为', ...
'     [差分电压 ΔV (mV, 4 位小数) | SENT FC1 | SENT FC2], 半桥模式为 [VBRP−VBOT | VBRN−VBOT | ΔV_hb (mV, 4 位小数)]。', ...
'     SENT FC2 由模型半桥通道 (HB_raw=0x00, HB_AZ=0x0E) 算出; 结果表数值列与输入框按来源配色:', ...
'     偏黄=固定校准/配置参数, 绿=实时变动/ADC 原始值, 偏灰=计算得出的值。', ...
'  5) 输入/计算链页改为单行完整显示: 加宽标签与变量列, 取消单元格折行; 其它页签列宽按全宽重算;', ...
'     "从芯片读全桥 raw"/"从芯片读半桥 raw"按钮改为紧凑宽度。', ...
};
end

function tf = isValid(h)
%ISVALID hw 句柄是否仍处于已连接可用状态 (断开后 hw.cb 为空)
tf = ~isempty(h) && isvalid(h) && ~isempty(h.cb) && h.connected;
end

function c = wrapCell2(s, maxPx)
%WRAPCELL2  按词折行: 空格分词, 整词换行; 单个词本身超宽时才在标点/字符处切
%
%   c = wrapCell2(s, maxPx)
%     s     : 原始文本 (char 行向量)
%     maxPx : 单元格可用像素宽度
%
%   与 wrapCell 的区别: wrapCell 在累积超宽的位置就地找断点, 会把 "-0.07121"
%   这样的数值从中间劈成 "-0.071" + "21"; wrapCell2 先按空格分词再整词换行,
%   因此数值、寄存器字段名、HEX 字都不会被截断。
%   宽度估算按校准页表格的 10pt 字号: ASCII 约 6.3 px, 中文/全角约 13 px。
if ~ischar(s) || isempty(s) || ~isfinite(maxPx) || maxPx <= 0
    c = s; return;
end
words = strsplit(strtrim(s), ' ');
lines = {};
cur   = '';
for i = 1:numel(words)
    wd = words{i};
    if ~isempty(cur) && (pxw(cur) + 6.3 + pxw(wd)) > maxPx
        lines{end+1} = cur; %#ok<AGROW>
        cur = '';
    end
    if isempty(cur)
        cur = wd;
    else
        cur = [cur ' ' wd];
    end
    while pxw(cur) > maxPx          % 单个词本身超宽 -> 标点优先, 否则按字符宽切
        [hd, tl] = cutFirst(cur, maxPx);
        lines{end+1} = hd; %#ok<AGROW>
        cur = tl;
    end
end
if ~isempty(cur), lines{end+1} = cur; end
c = strjoin(lines, newline);
end

function w = pxw(s)
%PXW  文本像素宽度 (ASCII 6.3 px, 中文/全角 13 px)
w = 0;
for i = 1:numel(s)
    if double(s(i)) > 127, w = w + 13; else, w = w + 6.3; end
end
end

function [hd, tl] = cutFirst(s, maxPx)
%CUTFIRST  在不超过 maxPx 的前提下切出第一行 (标点优先, 否则按字符宽)
n = numel(s);
cw = 0; kmax = 0;
for i = 1:n
    d = 6.3; if double(s(i)) > 127, d = 13; end
    if cw + d > maxPx, break; end
    cw = cw + d; kmax = i;
end
if kmax >= n, hd = s; tl = ''; return; end
if kmax == 0, kmax = 1; end      % 防止死循环
k = 0;
for q = 1:kmax
    if isBreakChar(s(q)), k = q; end
end
if k == 0, k = kmax; end
hd = strtrim(s(1:k));
tl = strtrim(s(k+1:end));
end

function c = wrapCell(s, maxPx)
%WRAPCELL  按像素宽度把长文本折成多行 (uitable 单元格内嵌换行符), 避免被截断
%
%   c = wrapCell(s, maxPx)
%     s     : 原始文本 (char 行向量)
%     maxPx : 该单元格可用像素宽度
%     返回  : 短文本原样返回; 超宽文本用 char(10) 连接的折行文本,
%             uitable 会自动加高对应行, 从而完整显示
%
%   注: uitable 不渲染 char 矩阵单元格 (只长高不显示字), 必须用内嵌换行符。
%   宽度估算: ASCII 约 7 px, 中文/全角约 14 px (11pt Microsoft YaHei)
if ~ischar(s) || isempty(s) || ~isfinite(maxPx) || maxPx <= 0
    c = s; return;
end
n = numel(s);
w = zeros(1, n);
for i = 1:n
    if double(s(i)) > 127, w(i) = 14; else, w(i) = 7; end
end
if sum(w) <= maxPx
    c = s; return;
end
lines = {};
cur = ''; cw = 0; cwi = zeros(1,0);
for i = 1:n
    if cw + w(i) > maxPx && ~isempty(cur)
        % 断点候选: 空格 / 中文标点; 取累计宽度最大且不超 maxPx 的那个
        k = 0; bw = -1;
        for q = 1:numel(cur)
            if isBreakChar(cur(q))
                qw = sum(cwi(1:q));
                if qw <= maxPx && qw > bw
                    bw = qw; k = q;
                end
            end
        end
        if k > 0
            lines{end+1} = strtrim(cur(1:k)); %#ok<AGROW>
            cur = cur(k+1:end); cwi = cwi(k+1:end); cw = sum(cwi);
        else
            lines{end+1} = cur; %#ok<AGROW>
            cur = ''; cwi = zeros(1,0); cw = 0;
        end
    end
    cur(end+1) = s(i); cwi(end+1) = w(i); cw = cw + w(i); %#ok<AGROW>
end
if ~isempty(cur), lines{end+1} = strtrim(cur); end
c = strjoin(lines, newline);
end

function tf = isBreakChar(ch)
%ISBREAKCHAR 是否可作为折行断点 (空格 / 中文与英文标点)
tf = any(ch == [' ' '，' '、' '｜' '。' '；' '：' ',' ';' '/' '|' '(' ')']);
end
