function fig = zssc4169_ecas_gui()
%ZSSC4169_ECAS_GUI  ZSSC4169D-14 (ECAS 3.5M) 模型与实板调试 GUI  v3.0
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
%     ⑨ 配置文件显式读取 (v3.0): 切换下拉框或清零后只置"待读取", 需点"读取配置文件"才解析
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
xmlCfg    = [];                  % 当前导入的配置文件 (zssc4169_ecas_xmlcfg 结果)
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
    'Position', figPos, 'Color', [0.94 0.955 0.975]);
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
RES_FIX = [156 112 92];                   % 中间变量表前 3 列固定宽
CALIB_FIX = [62 74 95 95 104];            % 校准页表 5 列基准宽 (项目/地址/配置值/产品值/中间值)
calibCols = CALIB_FIX;                   % 校准页表实际列宽 (随窗口宽度更新)
RAM_DESC_W = max(240, TBL_W - sum(RAM_FIX) - 24);
NVM_DESC_W = max(200, TBL_W - sum(NVM_FIX) - 24);
CMP_DESC_W = max(260, TBL_W - sum(CMP_FIX) - 24);
RES_W      = LEFT_W - 20;                 % 中间变量表可用宽
RES_DESC_W = RES_W - sum(RES_FIX) - 24;

root = uigridlayout(fig,[2 1]);
root.RowHeight   = {104,'1x'};
root.Padding     = [10 8 10 8];
root.RowSpacing  = 8;

% ====================== 顶部工具栏 (v3.0: 拆成两行) ======================
% 注意: 必须用 2 行 uigridlayout 作容器。若用 uipanel 直接挂两个 uigridlayout,
%       uipanel 不会自动分行, 两个 grid 都撑满 panel 且互相重叠, 后建的 tgTop2
%       会把第一行(连接芯片/断开/读RAM/读NVM页/清零)完全盖住 —— 按钮明明存在却点不到。
top = uigridlayout(root,[2 1]);
top.RowHeight = {52,52};
top.Padding = [0 0 0 0];
top.RowSpacing = 0;
top.BackgroundColor = [1 1 1];
tgTop1 = uigridlayout(top,[1 10]);
tgTop2 = uigridlayout(top,[1 9]);
tgTop1.ColumnWidth = {104,76,88,64,88,82,104,66,'1x',150};
tgTop2.ColumnWidth = {78,250,112,170,46,78,118,96,'1x'};
tgTop1.Padding = [12 4 12 4];
tgTop2.Padding = [12 4 12 4];
tgTop1.ColumnSpacing = 6;
tgTop2.ColumnSpacing = 6;

lampLabel = uilabel(tgTop1,'Text','● 未连接','FontName','Microsoft YaHei', ...
    'FontSize',13,'FontWeight','bold','FontColor',[0.55 0.55 0.55]);
portEdit = uieditfield(tgTop1,'text','Value','COM3','FontName','Consolas', ...
    'FontSize',12,'HorizontalAlignment','center');
btnConnect = uibutton(tgTop1,'push','Text','连接芯片','FontName','Microsoft YaHei', ...
    'FontSize',12,'BackgroundColor',[0.12 0.37 0.68],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onConnect);
btnDisconnect = uibutton(tgTop1,'push','Text','断开','FontName','Microsoft YaHei', ...
    'FontSize',12,'Enable','off','ButtonPushedFcn',@onDisconnect);
btnReadRamTop = uibutton(tgTop1,'push','Text','读 RAM','FontName','Microsoft YaHei', ...
    'FontSize',12,'ButtonPushedFcn',@onReadRam);
btnReadNvmTop = uibutton(tgTop1,'push','Text','读 NVM 页','FontName','Microsoft YaHei', ...
    'FontSize',12,'ButtonPushedFcn',@onReadNvm);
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
    'ItemsData',[cfgPaths, {''}],'Value',cfgPaths{1}, ...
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
lg = uigridlayout(left,[6 1]);
lg.RowHeight = {22,156,36,40,'1x',86};   % 中间变量表随窗口伸缩, 底部提示固定
lg.Padding = [10 6 10 8];
lg.RowSpacing = 6;

lbl1 = uilabel(lg,'Text','输入(离线仿真): 桥路 ΔV 与温度 (温度补偿源可选 外部 0x03 二极管 / 片内 0x02)', ...
    'FontName','Microsoft YaHei','FontSize',11,'FontColor',[0.3 0.35 0.4],'WordWrap','on');

ig = uigridlayout(lg,[5 4]);
ig.RowHeight = {28,28,28,28,26};
ig.ColumnWidth = {130,95,120,95};
ig.Padding = [0 0 0 0];
ig.ColumnSpacing = 6;
ig.RowSpacing = 4;

lblVin = uilabel(ig,'Text','桥路 ΔV (mV)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblVin.Layout.Row = 1; lblVin.Layout.Column = 1;
edVin = uieditfield(ig,'numeric','Value',defVin,'FontName','Consolas','FontSize',12, ...
    'Limits',[-2000 2000],'ValueDisplayFormat','%.2f','ValueChangedFcn',@onVinChanged);
edVin.Layout.Row = 1; edVin.Layout.Column = 2;
lblGain = uilabel(ig,'Text','aPGA (增益)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblGain.Layout.Row = 1; lblGain.Layout.Column = 3;
edGain = uieditfield(ig,'numeric','Value',cfg.adc.aPGA,'FontName','Consolas','FontSize',12, ...
    'Limits',[0.1 500],'ValueDisplayFormat','%.2f','ValueChangedFcn',@onAdcChanged);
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
    'Limits',[0 32767],'RoundFractionalValues','on','ValueDisplayFormat','%.0f','ValueChangedFcn',@onTrawChanged);   % %.0f: 20143 不再显示成 2.014e+04
edTraw.Layout.Row = 3; edTraw.Layout.Column = 2;
lblRs = uilabel(ig,'Text','rsADC (量程平移)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblRs.Layout.Row = 3; lblRs.Layout.Column = 3;
edRs = uieditfield(ig,'numeric','Value',cfg.adc.rsADC,'FontName','Consolas','FontSize',12, ...
    'Limits',[0 0.5],'ValueDisplayFormat','%.4f','ValueChangedFcn',@onAdcChanged);
edRs.Layout.Row = 3; edRs.Layout.Column = 4;

lblTemp = uilabel(ig,'Text','温度 T (°C)','FontName','Microsoft YaHei','FontSize',12,'HorizontalAlignment','right');
lblTemp.Layout.Row = 4; lblTemp.Layout.Column = 1;
edTemp = uieditfield(ig,'numeric','Value',defTemp,'FontName','Consolas','FontSize',12, ...
    'Limits',[-80 250],'ValueDisplayFormat','%.2f','ValueChangedFcn',@onTempChanged);
edTemp.Layout.Row = 4; edTemp.Layout.Column = 2;
btnTemp2Raw = uibutton(ig,'push','Text','按 °C 反算 T_raw','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onTempToRaw);
btnTemp2Raw.Layout.Row = 4; btnTemp2Raw.Layout.Column = [3 4];

% 显式显示 FB_raw − FB_AZ 净计数 (从芯片读入后为实读 0x01/0x04; 手动 ΔV 模式 FB_AZ=0)
lblNet = uilabel(ig,'Text','FB_raw − FB_AZ = 净计数（从芯片读入后显示；手动 ΔV 模式 FB_AZ=0）', ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontWeight','bold','FontColor',[0.12 0.33 0.62], ...
    'HorizontalAlignment','left');
lblNet.Layout.Row = 5; lblNet.Layout.Column = [1 4];

bg = uigridlayout(lg,[1 3]);
bg.ColumnWidth = {'1x','1x','1x'};
bg.Padding = [0 0 0 0];
bg.ColumnSpacing = 6;
btnCalc    = uibutton(bg,'push','Text','计算 / 刷新','FontName','Microsoft YaHei', ...
    'FontSize',12,'FontWeight','bold','BackgroundColor',[0.12 0.37 0.68],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onCalc);
btnReadIn  = uibutton(bg,'push','Text','从芯片读 FB_raw/T_raw','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onReadInputs);
btnReset   = uibutton(bg,'push','Text','恢复默认输入','FontName','Microsoft YaHei', ...
    'FontSize',11,'ButtonPushedFcn',@onReset);

% 结果大标签
sumGrid = uigridlayout(lg,[1 2]);
sumGrid.ColumnWidth = {'1x','1x'};
sumGrid.Padding = [0 0 0 0];
sumGrid.ColumnSpacing = 6;
lblOP  = uilabel(sumGrid,'Text','FB OP = —','FontName','Consolas','FontSize',16, ...
    'FontWeight','bold','FontColor',[0.12 0.33 0.62],'HorizontalAlignment','center', ...
    'BackgroundColor',[0.92 0.95 1.0]);
lblFC1 = uilabel(sumGrid,'Text','SENT FC1 = — LSB','FontName','Consolas','FontSize',16, ...
    'FontWeight','bold','FontColor',[0.75 0.25 0.1],'HorizontalAlignment','center', ...
    'BackgroundColor',[1.0 0.95 0.90]);

% 中间变量表
resultTbl = uitable(lg,'Data',cell(18,4), ...
    'ColumnName',{'变量','数值','单位 / HEX','公式 / 说明'}, ...
    'ColumnWidth',{RES_FIX(1),RES_FIX(2),RES_FIX(3),RES_DESC_W}, ...
    'FontName','Microsoft YaHei','FontSize',11,'RowName',[]);

% 底部提示
noteLabel = uilabel(lg,'Text',['提示: ΔV=桥路差分电压(VBRP-VBRN, 已扣 0x04 自动归零)。ADC: FB_raw=2^15[(ΔV/VSENS)·aPGA+rsADC]+FB_AZ；' ...
    '调理: p=(FB_raw-FB_AZ)/2^15, t=T_comp/2^15 (0x28 调理后温度计数, ≈°C/100), Y=(p+O(t))/G(t), out=C0+C1Z+C2Z²+C3Z³, FB_OP=out·2^15, FC1=FB_OP>>2'], ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontColor',[0.35 0.4 0.45],'WordWrap','on');

% ===== Tab 1: RAM 输出内存 =====
tabRam = uitab(tabs,'Title','  RAM 输出内存 (0x00–0x7F)  ');
rg = uigridlayout(tabRam,[3 1]);
rg.RowHeight = {36,'1x',74};   % 底部说明留足行高, 配合 WordWrap
rg.Padding = [8 8 8 8];
rg.RowSpacing = 6;
rbar = uigridlayout(rg,[1 5]);
rbar.ColumnWidth = {150,150,'1x',320,40};
rbar.Padding = [0 0 0 0];
rbar.ColumnSpacing = 8;
btnReadRam2 = uibutton(rbar,'push','Text','读取 RAM (芯片 / 仿真)','FontName','Microsoft YaHei', ...
    'FontSize',12,'FontWeight','bold','BackgroundColor',[0.12 0.37 0.68],'FontColor',[1 1 1], ...
    'ButtonPushedFcn',@onReadRam);
uibutton(rbar,'push','Text','仅刷新解读(不重读)','FontName','Microsoft YaHei','FontSize',11, ...
    'ButtonPushedFcn',@onRefreshRamView);
ramInfoLbl = uilabel(rbar,'Text','尚未读取 (点击左侧按钮)','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontColor',[0.35 0.4 0.45]);
keyLbl = uilabel(rbar,'Text','关键: FB_raw / FB_AZ / FB_raw−FB_AZ / FB_OP / FC1','FontName','Microsoft YaHei', ...
    'FontSize',11,'FontColor',[0.2 0.45 0.3],'HorizontalAlignment','right');
ramTbl = uitable(rg,'Data',cell(128,6), ...
    'ColumnName',{'地址','寄存器','值(dec)','值(hex)','配置文件默认','中文解释 / 实时解读'}, ...
    'ColumnWidth',{RAM_FIX(1),RAM_FIX(2),RAM_FIX(3),RAM_FIX(4),RAM_FIX(5),RAM_DESC_W}, ...
    'FontName','Microsoft YaHei','FontSize',11,'RowName',[]);
ramFoot = uilabel(rg,'Text','RAM 输出内存 = Output Memory (OWI 52 2A)：0x00–0x0F 原始测量，0x11–0x3A 调理结果，0x40–0x7F 为 SENT/SDM 区(上电由 NVM Out1 装载)。注意：瑞萨 GUI 的 "RAM" 页签是 Shadow 配置 RAM (0x000–0x28F, 52 22)，请到 "NVM / Shadow 配置页" 把区域切到 Shadow RAM 查看。【配置文件默认】列 = 所选 ECAS 产品 XML <MemoryMap><Pages> 的出厂值：0x00–0x3F 取 Out0 页(上电默认输出)，0x40–0x7F 取 Out1 页；"≠" 表示与芯片实测值不同。量产出厂文件(20241024 / PS200)的 Out0 全为 0x0000(未附实测样本)，故 0x00–0x3F 测量区显示"— 测量量"；250bar 的 Out0 即该样品的实测输出，该区会逐行标 "≠"。', ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontColor',[0.4 0.45 0.5],'WordWrap','on');

% ===== Tab 2: NVM / Shadow 配置页 =====
tabNvm = uitab(tabs,'Title','  NVM / Shadow 配置页  ');
ng = uigridlayout(tabNvm,[4 1]);
ng.RowHeight = {34,34,'1x',74};   % 底部说明留足行高
ng.Padding = [8 8 8 8];
ng.RowSpacing = 6;

nbar = uigridlayout(ng,[1 7]);
nbar.ColumnWidth = {42,196,28,'1x',104,150,90};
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
    'FontName','Microsoft YaHei','FontSize',11,'RowName',[]);
nvmFoot = uilabel(ng,'Text','NVM: OWI 52 26 <addr> <n-1>，大端字序(高字节在前)，与瑞萨 GUI 表一致，不做字节交换。全部读取 = 16 页 0x000–0x3C0；其中 0x280 ManufB 仅前 16 字可读 (0x290–0x2BF 芯片回 NACK, 自动跳过)，0x400 保留页同样 NACK 已跳过。Shadow RAM: OWI 52 22，范围 0x000–0x28F (0x000 为 RAM 专用 Out0；0x280 仅 16 字；0x290+ NACK)。"配置文件默认" 列 = 所选 ECAS 产品 XML <MemoryMap><Pages> 对应页的出厂值，"≠" 表示与芯片实测值不同。', ...
    'FontName','Microsoft YaHei','FontSize',10.5,'FontColor',[0.4 0.45 0.5],'WordWrap','on');

% ===== Tab 3: 实板对比 =====
tabHw = uitab(tabs,'Title','  实板对比调试  ');
hg = uigridlayout(tabHw,[4 1]);
hg.RowHeight = {36,'1x',250,50};   % 对比表 + 底部说明
hg.Padding = [8 8 8 8];
hg.RowSpacing = 6;
hbar = uigridlayout(hg,[1 5]);
hbar.ColumnWidth = {180,170,130,'1x',110};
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
cg = uigridlayout(tabCalib,[2 1]);
cg.RowHeight = {34,'1x'};
cg.Padding = [8 8 8 8];
cg.RowSpacing = 6;

cbar = uigridlayout(cg,[1 6]);
cbar.ColumnWidth = {112,112,100,'1x',360,150};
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
        'ColumnName',{'项目','地址','配置文件值','产品值','中间值'}, ...
        'ColumnWidth',{116,56,78,78,84}, ...
        'FontName','Microsoft YaHei','FontSize',10,'RowName',[]);
end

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
% v3.0: 启动时载入配置文件 —— 优先上次保存的 (gui_settings.json 的 cfgFile),
%   否则用默认的第 1 个 (ECAS3.5M_20241024)。只解析一次, 不重复读。
try
    cf = guiSet.cfgFile;
    if ~(ischar(cf) && ~isempty(cf) && any(strcmp(cfgPaths, cf)))
        cf = cfgPaths{1};
    end
    ddCfgFile.Value = cf;
    loadCfgFile(cf);
catch
    loadCfgFile(cfgPaths{1});
end
onReadRam();
refreshLogView();
calibNoteTxt.Value = calib_note_lines();
blankCalibTables();
captureFontBase();             % v3.0: 记录基准字号
applyFontScale();              % v3.0: 应用界面字号 (含上次保存的设置)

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
    zssc4169_ecas_versionlog('append', 'GUI 启动 (v3.0)');
catch
end

% =====================================================================
%                          嵌套回调函数
% =====================================================================

    function onCalc(~,~)
        refreshResult();
    end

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
        ch = tempChan(baseCfg());
        [tr, ok] = zssc4169_ecas_temp_inv(edTemp.Value, ch);
        if ok, edTraw.Value = tr; end
        zssc4169_ecas_log('info', 'GUI', '温度补偿源切换为: %s (保持 T=%.2f °C → T_raw=%d, 系数:%s)', ...
            tempSrcLabel(), edTemp.Value, edTraw.Value, coeffTag());
        refreshResult();
        refreshLogView();
    end

    function onTrawChanged(~,~)
        ch = tempChan(baseCfg());
        [~,degC] = zssc4169_ecas_temp(edTraw.Value, ch);
        edTemp.Value = round(degC*100)/100;
        refreshResult();
    end

    function onTempChanged(~,~)
        ch = tempChan(baseCfg());
        [tr,ok] = zssc4169_ecas_temp_inv(edTemp.Value, ch);
        if ok
            edTraw.Value = tr;
        else
            uialert(fig,sprintf('温度 %.1f °C 超出 %s 可表示范围', edTemp.Value, tempSrcLabel()),'温度超限');
        end
        refreshResult();
    end

    function onTempToRaw(~,~)
        onTempChanged();
    end

    function onReset(~,~)
        edVin.Value  = defVin;
        simFB_AZ = 0;
        simFB_raw = [];
        edGain.Value = cfg.adc.aPGA;
        edRs.Value   = cfg.adc.rsADC;
        edTemp.Value = defTemp;
        ch = tempChan(baseCfg());
        [tr, ok] = zssc4169_ecas_temp_inv(defTemp, ch);
        if ~ok, tr = defTraw; end
        edTraw.Value = tr;
        refreshResult();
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
    %ONCLEARALL 清零: 清空所有读数缓存与表格数值 (不清连接, 不改配置文件)
    %
    %   清除范围:
    %     * RAM 输出内存缓存 (cache.ram) -> RAM 表恢复为占位
    %     * NVM / Shadow 全部页缓存      -> NVM 表恢复为"尚未读取"
    %     * 实板对比表 18 行             -> 恢复为占位
    %     * 从芯片读入的 FB 归零值 (simFB_AZ / simFB_raw)
    %   不动: 串口连接状态、当前配置文件、左侧手动输入参数
        cache.ram = [];
        cache.ramMode = '';
        nvmStore    = struct('pages', {cell(1, nPages)},    'ok', false(1, nPages),    'allRead', false, 'time', '', 'mode', '');
        shadowStore = struct('pages', {cell(1, numel(shadowIdx))}, 'ok', false(1, numel(shadowIdx)), 'allRead', false, 'time', '', 'mode', '');
        simFB_AZ = 0;
        simFB_raw = [];

        % RAM 表: 恢复为"尚未读取"占位
        ramInfoLbl.Text = '已清零 — 点击"读 RAM"重新读取芯片输出内存';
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

        % v3.0: 配置文件置"待读取" —— 需点顶部"读取配置文件"重新解析
        cfgPending = true;
        cfgStatLbl.Text = '待读取 (点"读取配置文件")';
        cfgStatLbl.FontColor = [0.85 0.45 0.1];

        % v3.0: 校准页一并清空
        calibXml = []; calibChip = [];
        blankCalibTables();
        calibInfoLbl.Text = '已清零 —— 点"读取配置文件"与"读取产品"分别填入两列';
        calibSrcLbl.Text = '中间值源: —';

        zssc4169_ecas_log('info', 'GUI', '用户操作: 清零 (清空 RAM/NVM/对比表/校准页读数与缓存, 配置文件置待读取)');
        refreshLogView();
        drawnow;
    end

    % ================= v3.0: 配置文件显式读取 =================
    function onReadCfgFile(~,~)
    %ONREADCFGFILE 顶部"读取配置文件"按钮: 真正解析当前选中的 ECAS XML 并刷新各表
        if isempty(curCfgKey)
            uialert(fig,'请先在顶部下拉框选择配置文件','读取配置文件');
            return;
        end
        loadCfgFile(curCfgKey);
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
            'Position',[max(20, ss(3)-900-40) max(20, ss(4)-640-40) 900 640],'Color',[1 1 1]);
        g2 = uigridlayout(f2,[3 1]);
        g2.RowHeight = {34,22,'1x'};
        g2.Padding = [10 8 10 8];
        b2 = uibutton(g2,'push','Text','打开 VERSION_LOG.md 所在文件夹','FontName','Microsoft YaHei', ...
            'FontSize',12,'ButtonPushedFcn',@(s,e) openFolderOf(p));
        uilabel(g2,'Text',p,'FontName','Consolas','FontSize',11,'FontColor',[0.35 0.4 0.45]);
        ta2 = uitextarea(g2,'Value',txt,'Editable','off','FontName','Consolas','FontSize',11);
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
            if isempty(curCfgKey)
                uialert(fig,'请先在顶部下拉框选择配置文件并点"读取配置文件"','校准页');
                return;
            end
            loadCfgFile(curCfgKey);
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
            RES_DESC_W = max(160, rw - 60 - sum(resFix) - 24);
            ramTbl.ColumnWidth    = [num2cell(ramFix(1:5)),  {'auto'}];
            nvmTbl.ColumnWidth    = [num2cell(nvmFix(1:5)),  {'auto'}];
            cmpTbl.ColumnWidth    = [num2cell(cmpFix(1:3)),  {'auto'}];
            resultTbl.ColumnWidth = [num2cell(resFix(1:3)),  {'auto'}];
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

    function onConnect(~,~)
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
            % 连接成功后: 丢弃离线镜像缓存并清空表格, 强制用户重新读芯片
            % (否则表格会继续显示未连接时读入的 XML 镜像, 容易被误当成芯片实测值)
            hadData = ~isempty(cache.ram) || any(nvmStore.ok) || any(shadowStore.ok) ...
                       || ~strcmp(ramTbl.Data{1,3}, '—');
            cache.ram = []; cache.ramMode = '';
            nvmStore    = struct('pages', {cell(1, nPages)},    'ok', false(1, nPages),    'allRead', false, 'time', '', 'mode', '');
            shadowStore = struct('pages', {cell(1, numel(shadowIdx))}, 'ok', false(1, numel(shadowIdx)), 'allRead', false, 'time', '', 'mode', '');
            ramTbl.Data = blankRamTable();
            ramInfoLbl.Text = '已连接 — 请点击"读 RAM"重新读取芯片输出内存';
            region = ddRegion.Value; idx = pageDD.Value;
            clearNvmTable(pageBaseOf(region, idx), pageNameOf(region, idx), region);
            nvmInfoLbl.Text = sprintf('已连接 — 页 0x%03X (%s) 尚未读取芯片', pageBaseOf(region, idx), pageNameOf(region, idx));
            % v3.0: 校准页的产品值缓存作废 (仍是上一次的芯片真值, 易误读)
            calibChip = [];
            blankCalibTables();
            calibInfoLbl.Text = '已连接 — 点"读取产品"读取芯片内部值';
            calibSrcLbl.Text = '中间值源: —';
            if hadData
                zssc4169_ecas_log('info', 'GUI', '已连接: 丢弃离线镜像缓存, RAM/NVM 表已清空待重读');
            end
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
        drawnow;
        refreshLogView();
    end

    function onDisconnect(~,~)
        if ~isempty(hw)
            hw.disconnect();
        end
        hw = [];
        hwCfg = []; hwCfgInfo = []; hwDesc = '';
        simFB_AZ = 0; simFB_raw = [];
        srcTag = '离线仿真';
        % 断开后: 丢弃芯片真值缓存并清空表格, 避免把旧芯片数据当成离线仿真值看
        hadData = ~isempty(cache.ram) || any(nvmStore.ok) || any(shadowStore.ok) ...
                   || ~strcmp(ramTbl.Data{1,3}, '—');
        cache.ram = []; cache.ramMode = '';
        nvmStore    = struct('pages', {cell(1, nPages)},    'ok', false(1, nPages),    'allRead', false, 'time', '', 'mode', '');
        shadowStore = struct('pages', {cell(1, numel(shadowIdx))}, 'ok', false(1, numel(shadowIdx)), 'allRead', false, 'time', '', 'mode', '');
        ramTbl.Data = blankRamTable();
        ramInfoLbl.Text = '已断开 — 点击"读 RAM"读取离线仿真 (未读芯片)';
        region = ddRegion.Value; idx = pageDD.Value;
        clearNvmTable(pageBaseOf(region, idx), pageNameOf(region, idx), region);
        nvmInfoLbl.Text = sprintf('已断开 — 页 0x%03X (%s) 尚未读取', pageBaseOf(region, idx), pageNameOf(region, idx));
        % v3.0: 校准页的产品值缓存作废
        calibChip = [];
        blankCalibTables();
        calibInfoLbl.Text = '已断开 — 点"读取产品"重新读取芯片内部值';
        calibSrcLbl.Text = '中间值源: —';
        if hadData
            zssc4169_ecas_log('info', 'GUI', '已断开: 丢弃芯片真值缓存, RAM/NVM 表已清空');
        end
        lampLabel.Text = '● 未连接';
        lampLabel.FontColor = [0.55 0.55 0.55];
        btnDisconnect.Enable = 'off';
        btnConnect.Enable = 'on';
        portEdit.Enable = 'on';
        infoLabel.Text = '已断开，RAM/NVM 按钮将使用离线仿真数据';
        srcLabel.Text = '来源: 离线仿真';
        zssc4169_ecas_log('info', 'GUI', '用户操作: 断开芯片连接');
        refreshLogView();
    end

    function onReadInputs(~,~)
        if isempty(hw)
            uialert(fig,'请先点击"连接芯片"','未连接');
            return;
        end
        zssc4169_ecas_log('info', 'GUI', '用户操作: 从芯片读 FB_raw / 温度 raw 填入离线仿真输入 (补偿源: %s)', tempSrcLabel());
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
            refreshLogView();
            return;
        end
        r = mod(ramv, 65536);
        fbraw = signed16(r(0x01+1));
        fbaz  = signed16(r(0x04+1));
        cNow  = baseCfg();
        chSel = tempChan(cNow);
        if strcmp(tempSrc, 'ext')
            traw = r(0x03+1);        % 外部二极管温度 ADC (本板补偿源)
        else
            traw = r(0x02+1);        % 片内 PTAT 温度 ADC
        end
        simFB_AZ = fbaz;             % 模型 p=(FB_raw-FB_AZ)/2^15, 与芯片调理口径一致
        simFB_raw = fbraw;           % 保留芯片原始 0x01, 避免 ΔV 两位小数舍入引入 ~1.6 LSB 误差
        [vin_mV,~] = zssc4169_ecas_adc2mv(fbraw - fbaz, cNow.adc);   % 真实桥路 ΔV: 扣除 0x04 自动归零
        edVin.Value = round(vin_mV*100)/100;
        edTraw.Value = traw;
        [~,degC] = zssc4169_ecas_temp(traw, chSel);
        edTemp.Value = round(degC*100)/100;
        [~,degI] = zssc4169_ecas_temp(r(0x02+1), cNow.channels.IcT);
        [~,degE] = zssc4169_ecas_temp(r(0x03+1), cNow.channels.ExtT);
        infoLabel.Text = sprintf('已读入[%s]: FB_raw=%d, FB_AZ(0x04)=%d, FB_raw−FB_AZ=%d, ΔV=%.2fmV, T_raw=%d→%.2f°C (片内%.2f/外部%.2f, %s)', ...
            tempSrcShort(), fbraw, fbaz, fbraw-fbaz, vin_mV, traw, degC, degI, degE, coeffTag());
        zssc4169_ecas_log('info', 'GUI', '离线输入已更新[%s]: FB_raw=%d FB_AZ=%d FB_raw-FB_AZ=%d p=(FB-AZ)/2^15=%.6f ΔV=%.2f mV (已扣0x04), T_raw=%d→%.2f °C (片内=%.2f °C, 外部=%.2f °C; 系数:%s)', ...
            tempSrcShort(), fbraw, fbaz, fbraw-fbaz, (fbraw-fbaz)/32768, vin_mV, traw, degC, degI, degE, coeffTag());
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
            ramInfoLbl.Text = sprintf('来源: 离线仿真 (模型计算, 未读芯片) | %s', datestr(now,'HH:MM:SS'));
        else
            ramInfoLbl.Text = sprintf('来源: %s | %s', modeTxt, datestr(now,'HH:MM:SS'));
        end
        refreshLogView();
        % 顶部按钮读完自动切到 RAM 页签, 否则停在别的页签上会看不到结果
        switchToTab(tabRam);
    end

    function onRefreshRamView(~,~)
        if isempty(cache.ram)
            onReadRam();
            return;
        end
        fillRamTable(cache.ram);
    end

    function fillRamTable(ramv)
        D = cell(128,6);
        for a = 0:127
            v = mod(round(ramv(a+1)), 65536);
            D{a+1,1} = sprintf('0x%02X', a);
            D{a+1,2} = wrapCell(defs.ram{a+1,2}, RAM_FIX(2)-12);
            D{a+1,3} = sprintf('%d', v);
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
        drawnow;
    end

    % ---------------- v2.0: 配置文件导入与默认值对比 ----------------
    function onCfgFileChanged(~,~)
        key = ddCfgFile.Value;
        if isempty(key)
            % "浏览其他文件..." 项
            [fn, pth] = uigetfile('*.xml', '选择 ECAS 产品配置文件 (XML)');
            if isempty(fn)
                ddCfgFile.Value = curCfgKey;      % 取消 -> 恢复原选择
                return;
            end
            key = fullfile(pth, fn);
            lbl = ['自定义: ' fn];
            idx = find(strcmp(cfgPaths, key), 1);
            if isempty(idx)
                cfgLabels{end+1} = lbl;
                cfgPaths{end+1}  = key;
            else
                cfgLabels{idx} = lbl;
            end
            ddCfgFile.Items     = [cfgLabels, {'浏览其他文件...'}];
            ddCfgFile.ItemsData = [cfgPaths, {''}];
            ddCfgFile.Value     = key;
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
        curCfgKey = key;             % v3.0: 记录当前生效的配置文件, 供"保存 GUI 设置"写入
        cfgPending = false;
        cfgStatLbl.Text = sprintf('已载入 %d 页', numel(X.pageNames));
        cfgStatLbl.FontColor = [0.08 0.5 0.36];
        zssc4169_ecas_log('info', 'GUI', '导入配置文件: %s (%d 页, %.2f s)', ...
            X.name, numel(X.pageNames), toc(t0));
        refreshCfgTables();
        % 校准页若已读过配置文件, 同步刷新其"配置文件值"列
        if ~isempty(calibXml) && calibXml.ok
            calibXml = zssc4169_ecas_calibsrc('xml', xmlCfg);
            fillCalibTables();
        end
    end

    function refreshCfgTables()
        if ~isempty(cache.ram)
            fillRamTable(cache.ram);
        end
        showCachedOrClear();
    end

    function xd = cfgDefaultRam(a)
        % RAM 输出内存默认值: 0x00-0x3F 取 XML Out0 页, 0x40-0x7F 取 XML Out1 页
        xd = NaN;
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
        xd = NaN;
        if isempty(xmlCfg), return; end
        if strcmp(region, 'shadow') && base == 0
            if k+1 <= numel(xmlCfg.out), xd = xmlCfg.out(k+1); end
        else
            a = base + k;
            if a >= 0 && a < numel(xmlCfg.nvm), xd = xmlCfg.nvm(a+1); end
        end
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
        refreshLogView();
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
        s = '';
        if isnan(v), return; end
        try
            if addr == 0x207
                gc = bitand(bitshift(v,-6), 15);
                rc = bitand(bitshift(v,-4), 3);
                g  = cfg.adc.gainTable(gc+1);
                rs = cfg.adc.rngTable(rc+1);
                s = sprintf('MeasBr1Gain 码=%dHEX→aPGA=%.2f；MeasBr1Rngsh 码=%dHEX→rsADC=%.4f', gc, g, rc, rs);
            elseif addr == 0x20B
                gc = bitand(bitshift(v,-6), 15);
                rc = bitand(bitshift(v,-4), 3);
                s = sprintf('MeasTExt1Gain 码=%dHEX→%.1f；Rngsh 码=%dHEX→%.4f', ...
                    gc, cfg.adc.gainTable(gc+1), rc, cfg.adc.rngTable(rc+1));
            elseif addr == 0x25E
                fl = bitand(bitshift(v,-6), 1023);
                fd = bitand(v, 31);
                s = sprintf('SentTxFrmLen=%d ticks；PauseEna=%d；SentTxFdmMd=%d', fl, bitand(bitshift(v,-5),1), fd);
            elseif addr == 0x25F
                s = sprintf('TickNum=%d；预分频8=%d', bitand(bitshift(v,-3), 127), bitand(bitshift(v,-2),1));
            elseif addr == 0x3F5
                s = sprintf('产品码 = 0x%04X', v);
            elseif addr == 0x3F8 || addr == 0x3F9 || addr == 0x3FA
                s = sprintf('NVM ID 字%d = 0x%04X', addr-0x3F8, v);
            elseif addr == 0x16F
                cs = bitand(v, 511);   % CondTempSource 为 16 位字低 9 位 (bits 8:0)
                if cs == hex2dec('2E')
                    csTxt = '片内 PTAT 温度 (0x23 T_int)';
                elseif cs == hex2dec('30')
                    csTxt = '外部温度传感器/二极管 (0x25 T_ext)';
                else
                    csTxt = '未定义编码';
                end
                s = sprintf('CondTempSource=0x%03X → %s（低9位; 0x2E=片内 PTAT, 0x30=外部温度传感器）', cs, csTxt);
            elseif any(addr == [0x41 0x46 0x4B 0x51 0x56 0x5B 0x6D 0x72])
                s = sprintf('权重字 0x%04X → nibble 权重 C0..C3 = %d/%d/%d/%d', v, ...
                    bitand(v,15), bitand(bitshift(v,-4),15), bitand(bitshift(v,-8),15), bitand(bitshift(v,-12),15));
            end
        catch
        end
    end

    function s = ramNote(a, v, ramv)
        s = '';
        sv = signed16(v);
        cA = baseCfg();
        try
            switch a
                case 0x00
                    s = sprintf('半桥原始值 HB_raw=%d；p_hb=(0x00-0x0E)/2^15=%.5f (HB_AZ=%d)', sv, ...
                        (sv - signed16(ramv(0x0E+1)))/32768, signed16(ramv(0x0E+1)));
                case 0x01
                    vin = zssc4169_ecas_adc2mv(sv - signed16(ramv(0x04+1)), cA.adc);
                    s = sprintf('FB_raw=%d；p=(0x01-0x04)/2^15=%.5f (FB_AZ=%d)；反推 ΔV≈%.2f mV (aPGA=%.2f, rs=%.4f)', ...
                        sv, (sv - signed16(ramv(0x04+1)))/32768, signed16(ramv(0x04+1)), vin, cA.adc.aPGA, cA.adc.rsADC);
                case 0x02
                    [~,degC] = zssc4169_ecas_temp(v, cA.channels.IcT);
                    s = sprintf('片内 PTAT 原始温度 ADC (0x02→IcT→0x23)；raw/2^15=%.5f → %.2f °C [%s系数]；补偿变量 t 取 0x28，不是本值', ...
                        v/32768, degC, coeffTag());
                case 0x03
                    [~,degC] = zssc4169_ecas_temp(v, cA.channels.ExtT);
                    s = sprintf('外部二极管原始温度 ADC (0x03→ExtT→0x25)；raw/2^15=%.5f → %.2f °C [%s系数]；本板补偿用此通道 (0x28=0x25)', ...
                        v/32768, degC, coeffTag());
                case 0x04
                    fb1 = signed16(ramv(0x01+1));
                    vin = zssc4169_ecas_adc2mv(fb1 - sv, cA.adc);
                    s = sprintf('全桥自动归零 FB_AZ=%d；p=(0x01-0x04)/2^15=(%d-%d)/2^15=%.5f；反推 ΔV≈%.2f mV', ...
                        sv, fb1, sv, (fb1 - sv)/32768, vin);
                case 0x05
                    s = 'AFEGAIN 检查1 原始值 FS_GAIN_1';
                case 0x06
                    s = sprintf('AFEGAIN 检查2 原始值 FS_GAIN_2；差值 0x06-0x05=%d 应等于 0x21=%d', v - ramv(0x05+1), signed16(ramv(0x21+1)));
                case 0x0E
                    s = sprintf('半桥自动归零 HB_AZ=%d；p_hb=(0x00-0x0E)/2^15=(%d-%d)/2^15=%.5f', ...
                        sv, signed16(ramv(0x00+1)), sv, (signed16(ramv(0x00+1)) - sv)/32768);
                case 0x0F
                    s = '半桥第二测量 FS_BRSCM_n（与 0x00 一起用于共模检查）';
                case 0x11
                    s = sprintf('out_norm=%.5f → %.3f bar；FC1=本值>>2=%d', sv/32768, sv/32768*100, min(floor(max(sv,0)/4),4088));
                case 0x15
                    s = sprintf('半桥调理输出 HB OP=%d；应等于 0x2C=%d', sv, signed16(ramv(0x2C+1)));
                case 0x21
                    s = sprintf('gain_diff=%d；校验 0x06-0x05=%d', sv, signed16(ramv(0x06+1)) - signed16(ramv(0x05+1)));
                case 0x23
                    s = sprintf('T_int=%.3f °C (=本值÷32768×100)，片内温度调理结果 (0x02→IcT)', sv/32768*100);
                case 0x25
                    s = sprintf('T_ext=%.3f °C (=本值÷32768×100)，外部温度调理结果 (0x03→ExtT)；本板补偿取此值 (0x28=0x25)', sv/32768*100);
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
                    s = sprintf('半桥归一化 hbr1_norm；应等于 0x15=%d；FC2≈%d', signed16(ramv(0x15+1)), min(floor(max(sv,0)/4),4088));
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
        fbraw = r(0x01); fbaz = r(0x04); traw = r(0x02); texraw = r(0x03);
        hbraw = signed16(r(0x00)); hbaz = signed16(r(0x0E));   % 带符号, 与模型 p_hb=(HB_raw-HB_AZ)/2^15 一致
        fbop  = signed16(r(0x11)); brnorm = r(0x2A); fc1raw = r(0x7A); fc2raw = r(0x79);
        tint  = signed16(r(0x23)); text_ = signed16(r(0x25)); tcomp = signed16(r(0x28));
        hbop  = signed16(r(0x15)); hbnorm = r(0x2C);

        [~, IntM] = zssc4169_ecas_temp(traw, cfgUse.channels.IcT);
        [~, ExtM] = zssc4169_ecas_temp(texraw, cfgUse.channels.ExtT);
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
            sprintf('0x02 T_int raw  : %5d → IcT(%s)=%.3f °C  [芯片 0x23=%d → %.3f °C]', traw, srcUse, IntM, tint, tint/32768*100), ...
            sprintf('0x03 T_ext raw  : %5d → ExtT(%s)=%.3f °C  [芯片 0x25=%d → %.3f °C]', texraw, srcUse, ExtM, text_, text_/32768*100), ...
            sprintf('温度补偿源选择  : %s  模型 T=%.3f °C → T_comp=%d (t=%.5f)  [%s]', tempSrcLabel(), Rm.T_C, Rm.T_compRaw, Rm.t, srcMatchTxt), ...
            sprintf('芯片实际补偿源  : %s  [0x28=%d, =0x25? %s, =0x23? %s, t=%.5f]', chipSrcTxt, tcomp, yn(tcomp==text_), yn(tcomp==tint), tcomp/32768), ...
            sprintf('0x11 FB OP      : %5d   → 模型=%d (%.2f)   → out=%.5f → %.3f bar', fbop, Rm.FB_OP, Rm.FB_OP_float, fbop/32768, fbop/32768*100), ...
            sprintf('0x2A br1_norm   : %5d   (应=min(FB_OP,16352)=%d)   0x7A FC1=%d (应=FB_OP>>2=%d)', brnorm, brcalc, fc1raw, fc1calc), ...
            sprintf('0x15 HB OP      : %5d   → 模型=%d (%.2f)   [0x00 HB_raw=%d, 0x0E HB_AZ=%d, 0x2C=%d]', hbop, Rm.HB_OP, Rm.HB_OP, hbraw, signed16(hbaz), hbnorm), ...
            sprintf('0x23 T_int out  : %5d → %.3f °C ; 0x25 T_ext out: %d → %.3f °C', tint, tint/32768*100, text_, text_/32768*100), ...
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
        D(5,:)  = {'T_int 温度 (°C, 0x02→0x23)', sprintf('%.3f', tint/32768*100), sprintf('%.3f', IntM), '芯片 0x23 vs IcT 多项式(0x02 片内 raw)'};
        D(6,:)  = {'T_ext 温度 (°C, 0x03→0x25)', sprintf('%.3f', text_/32768*100), sprintf('%.3f', ExtM), '芯片 0x25 vs ExtT 多项式(0x03 外部 raw)'};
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
            tempSrcLabel(), chipSrcTxt, fbop, Rm.FB_OP, hbop, Rm.HB_OP, Rm.T_C, tint/32768*100, IntM, text_/32768*100, ExtM, fc1raw, Rm.FC1);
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
        c.adc.aPGA  = edGain.Value;
        c.adc.rsADC = edRs.Value;
    end

    function R = buildModel()
        if ~isempty(simFB_raw)
            % 从芯片读入后精确回代: 直接用 0x01 原始值 (ΔV 框仅显示, 两位小数舍入不影响 p)
            R = zssc4169_ecas_model('FB_raw', simFB_raw, 'FB_AZ', simFB_AZ, ...
                'T_raw', round(edTraw.Value), 'TempSource', tempSrc, 'Config', baseCfg());
        else
            R = zssc4169_ecas_model('Vin_mV', edVin.Value, 'FB_AZ', 0, ...
                'T_raw', round(edTraw.Value), 'TempSource', tempSrc, 'Config', baseCfg());
        end
    end

    function refreshResult()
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
        D(1,:)  = {'① ΔV 桥路差分电压', sprintf('%.2f', R.Vin_mV), 'mV', vinNote};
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
            sprintf('%s out = %.6f×2^15 = %d（温度补偿源=%s, 系数=%s）', polyName, R.T_norm, round(R.T_outRaw), tempSrcShort(), coeffTag())};
        D(18,:) = {'⑱ 状态标志', sprintf('flagADC=%d, overRange=%d', R.flagADC, R.overRange), '—', '1 表示 ADC 超 0..32767 / 输出超 100%FS(16352)'};
        for k = 1:size(D,1)
            D{k,1} = wrapCell(D{k,1}, RES_FIX(1)-12);
            D{k,2} = wrapCell(D{k,2}, RES_FIX(2)-12);
            D{k,3} = wrapCell(D{k,3}, RES_FIX(3)-12);
            D{k,4} = wrapCell(D{k,4}, RES_DESC_W-12);
        end
        resultTbl.Data = D;

        if ~isempty(simFB_raw)
            lblNet.Text = sprintf('实读: FB_raw %d − FB_AZ(0x04) %d = %d  →  p=%.6f, ΔV=%.2f mV', R.FB_raw, R.FB_AZ, R.FB_diff, R.p, R.Vin_mV);
        else
            lblNet.Text = sprintf('手动 ΔV: FB_raw %d − FB_AZ %d = %d（FB_AZ=0）→  p=%.6f', R.FB_raw, R.FB_AZ, R.FB_diff, R.p);
        end

        lblOP.Text  = sprintf('FB OP = %d', R.FB_OP);
        lblFC1.Text = sprintf('SENT FC1 = %d LSB', R.FC1);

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
'  1) 在左侧输入 桥路差分电压 ΔV (mV) 与 温度 T_raw (或 °C)，点击"计算 / 刷新"。', ...
'  1b) 温度补偿源必须选择: "外部温度 0x03 (外部二极管)" 或 "芯片内部 0x02 (PTAT)"。', ...
'      · 外部: T_raw=0x03 (T_ext raw) 经 ExtT 多项式 → T=0x25 (T_ext)，t=0x28/2^15 用于补偿；', ...
'      · 片内: T_raw=0x02 (T_int raw) 经 IcT  多项式 → T=0x23 (T_int)。', ...
'      · 本板 NVM 0x16F CondTempSource 低9位=0x030(外部温度传感器) 且 0x28=0x25，实际用外部二极管补偿，默认选外部。', ...
'      · 两处 ADC 原始值本来就不同 (0x02 片内 ~15850, 0x03 外部 ~19244)；不能拿 0x02 的 raw 去套外部系数或反之。', ...
'      · 已连接并解码实板 Data0 后, 离线换算自动改用实板系数 (未连接时用 XML 系数)。', ...
'  2) 结果表逐项列出 ①~⑱ 的全部中间变量及公式（含 ④ FB_AZ 与 ⑤ FB_raw−FB_AZ 净计数）；顶部大字显示 FB OP 与 SENT FC1 (LSB)。', ...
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
'  1) 点击顶部"连接芯片" (默认 COM3, SSC-CB 19200 8N1)。连接成功显示 产品码 0x69D3、NVM ID、IC 状态。', ...
'  2) "RAM 输出内存"页: 先发测量触发序列 (1B ffff → 0B 0080 → 0E 0001×3)，再读 Output Memory 0x00~0x7F。', ...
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
'  温度: out = C0 + C1·t + C2·t² ; °C = out×100  (IcT 与 ExtT 同形式; t = traw/2^15)', ...
'        片内 0x02→IcT→0x23(T_int)；外部 0x03→ExtT→0x25(T_ext)；0x28=T_int 或 T_ext (CondTempSource 选择)', ...
'        模型: T_comp(0x28) = round(T_C/100·2^15) = 0x25/0x23 计数, 压力补偿用 t = T_comp/2^15', ...
'', ...
'八、ECAS 3.5M 系数 (XML <Coefficients> cVal/weight 解码, 已用标定数据回代验证)', ...
'  FB primary : [-0.01372242, 1.0, 0.01372242, 0]', ...
'  FB offset  : [-0.2556763, 0.3013916, -0.0455818]', ...
'  FB gain    : [0.7171936, -0.5339661, -0.03000355]', ...
'  Ic Temp    : [1.4035645, -1.6052246, -0.44142151]  (注: 实板 Data0 中为 [-0.608612, 1.951904, 0])', ...
'  Ext Temp   : [0.73568726, -0.80105591, -0.22027588]', ...
'', ...
'九、文件', ...
'  zssc4169_ecas_version.m      版本信息 v3.0', ...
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
