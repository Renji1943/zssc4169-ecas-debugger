function out = zssc4169_ecas_calibverify(portName, reportFile)
%ZSSC4169_ECAS_CALIBVERIFY  真板校准页数据核验 (COM3, 无 GUI)  v1.0
%
%   out = zssc4169_ecas_calibverify('COM3', '真板校准核验.txt')
%
%   作用:
%     ① 用真板实读 NVM (0x040/0x140/0x1C0/0x200/0x240) 与输出内存 (0x00~0x7F)
%        复现"校准项"页的每一个配置项, 并与三套配置文件 (ECAS XML) 逐项对照;
%     ② 核验五个通道的 PGA 增益 / 量程平移 (中间值 + 中间寄存器整字);
%     ③ 核验原始量换算 (ΔV mV / 输入电压 / 温度);
%     ④ 核验八个多项式系数块 (全桥/半桥线性化+增益+失调, 片内/外部温度)
%        的真板解码结果与 zssc4169_ecas_config 硬编码系数是否一致 (不一致会明确标出)。
%
%   输出: 文本报告写到 reportFile, 同时返回结构体 out。

if nargin < 1 || isempty(portName), portName = 'COM3'; end
if nargin < 2 || isempty(reportFile), reportFile = '真板校准核验.txt'; end

cfg = zssc4169_ecas_config();
C   = zssc4169_ecas_calibdefs();
L   = {};

L{end+1} = '=============================================================='; %#ok<AGROW>
L{end+1} = ' ZSSC4169 校准项 真板核验报告'; %#ok<AGROW>
L{end+1} = sprintf(' 生成时间: %s', datestr(now, 'yyyy-mm-dd HH:MM:SS')); %#ok<AGROW>
L{end+1} = sprintf(' 串口    : %s', portName); %#ok<AGROW>
L{end+1} = '=============================================================='; %#ok<AGROW>
L{end+1} = ''; %#ok<AGROW>

out = struct('ok', false, 'msg', '', 'rows', {{}});

% ---------------- 连接 + 读取 ----------------
hw = zssc4169_ecas_hw(portName);
[ok, msg] = hw.connect();
if ~ok
    L{end+1} = sprintf('!! 连接失败: %s', msg); %#ok<AGROW>
    writeReport(reportFile, L);
    out.msg = msg;
    return;
end
L{end+1} = sprintf('已连接 %s', hw.portName); %#ok<AGROW>
try
    L{end+1} = sprintf('产品码 0x%04X | NVM ID %s', hw.productCode(), hw.nvmId()); %#ok<AGROW>
catch ME
    L{end+1} = sprintf('(产品码/NVM ID 读取失败: %s)', ME.message); %#ok<AGROW>
end

Sc = zssc4169_ecas_calibsrc('chip', hw);
if ~Sc.ok
    L{end+1} = sprintf('!! 读取芯片数据失败: %s', Sc.err); %#ok<AGROW>
    writeReport(reportFile, L);
    out.msg = Sc.err;
    hw.disconnect();
    return;
end
L{end+1} = sprintf('芯片数据源: %s', Sc.label); %#ok<AGROW>
L{end+1} = ''; %#ok<AGROW>

% ---------------- 配置文件 ----------------
cfgRoot = 'D:\001_ASIC\004_Renesas\100_41 Series_IC Configuration\002_4169\';
xmlList = { [cfgRoot '001_ECAS_Production_ELTEK\ZSSC4169_0500_14_v1.3_ECAS3.5M_20241024.xml'], ...
            [cfgRoot '003_ELTEK BSC_Samples\ZSSC4169_0500_14_v1.3_ECAS3.5M_20260205(250bar-Zhou)_202600306.xml'], ...
            [cfgRoot '004_PS200\ZSSC4169_0500_14_v1.3_PS200_20261106.xml'] };

xmlSrc = cell(1, numel(xmlList));
xmlName = cell(1, numel(xmlList));
for k = 1:numel(xmlList)
    X = zssc4169_ecas_xmlcfg(xmlList{k});
    if ~X.ok
        L{end+1} = sprintf('[XML%d] 载入失败: %s', k, X.err); %#ok<AGROW>
        continue;
    end
    xmlSrc{k}  = zssc4169_ecas_calibsrc('xml', X);
    xmlName{k} = X.name;
end

% ---------------- 逐通道逐项: 芯片 vs 各配置文件 ----------------
L{end+1} = '=============================================================='; %#ok<AGROW>
L{end+1} = ' 一、校准项逐条对照 (产品值 vs 配置文件值)'; %#ok<AGROW>
L{end+1} = '=============================================================='; %#ok<AGROW>

for k = 1:numel(C.channels)
    ch = C.channels(k);
    L{end+1} = ''; %#ok<AGROW>
    L{end+1} = sprintf('### %s   (%s)', ch.title, ch.sub); %#ok<AGROW>
    L{end+1} = sprintf('    瑞萨 GUI: %s', ch.guiNote); %#ok<AGROW>
    giC = gainInfoOf(ch, Sc, cfg);
    L{end+1} = sprintf('    PGA/量程  产品: %s', gainOne(giC)); %#ok<AGROW>
    for xi = 1:numel(xmlSrc)
        if isempty(xmlSrc{xi}), continue; end
        giX = gainInfoOf(ch, xmlSrc{xi}, cfg);
        L{end+1} = sprintf('    PGA/量程  配置[%s]: %s', shortName(xmlName{xi}), gainOne(giX)); %#ok<AGROW>
    end
    L{end+1} = sprintf('    %-4s %-26s %-8s %-8s %-8s %-8s %s', ...
        '标记', '项目', '地址', '产品值', 'XML1', 'XML2', '中间值(产品)'); %#ok<AGROW>
    for i = 1:numel(ch.items)
        itm = ch.items{i};
        Dc = zssc4169_ecas_calibeval(itm, Sc.getWord, cfg);
        vx = cell(1, numel(xmlSrc));
        for xi = 1:numel(xmlSrc)
            if isempty(xmlSrc{xi})
                vx{xi} = '—';
            else
                vx{xi} = zssc4169_ecas_calibeval(itm, xmlSrc{xi}.getWord, cfg).hex;
            end
        end
        marks = repmat('=', 1, numel(xmlSrc));
        for xi = 1:numel(xmlSrc)
            if isempty(xmlSrc{xi}), continue; end
            Dx = zssc4169_ecas_calibeval(itm, xmlSrc{xi}.getWord, cfg);
            if Dc.hasVal && Dx.hasVal
                if Dc.dec ~= Dx.dec, marks(xi) = '≠'; end
            elseif Dc.hasVal ~= Dx.hasVal
                marks(xi) = '≠';
            end
        end
        vx2 = '—';
        if numel(vx) >= 2, vx2 = vx{2}; end
        L{end+1} = sprintf('    %-4s %-26s 0x%03X  %-8s %-8s %-8s %s', ...
            strjoin(cellstr(marks), ' '), itm.name, itm.addr, Dc.hex, vx{1}, vx2, Dc.midShort); %#ok<AGROW>
    end
end

% ---------------- 原始量 ----------------
L{end+1} = ''; %#ok<AGROW>
L{end+1} = '=============================================================='; %#ok<AGROW>
L{end+1} = sprintf(' 二、原始量换算 (VSENS = %.1f V, 源: 芯片输出内存)', cfg.adc.vsens_V); %#ok<AGROW>
L{end+1} = '=============================================================='; %#ok<AGROW>
for k = 1:numel(C.channels)
    ch = C.channels(k);
    gi = gainInfoOf(ch, Sc, cfg);
    R = zssc4169_ecas_calibraw(ch, Sc.ram, cfg, ...
        struct('aPGA', gi.aPGA, 'rsADC', gi.rsADC, 'src', '芯片'));
    L{end+1} = ''; %#ok<AGROW>
    L{end+1} = sprintf('### %s', ch.title); %#ok<AGROW>
    for i = 1:numel(R.lines)
        L{end+1} = sprintf('    %s', R.lines{i}); %#ok<AGROW>
    end
end

% ---------------- 多项式系数块: 真板 vs config 硬编码 ----------------
L{end+1} = ''; %#ok<AGROW>
L{end+1} = '=============================================================='; %#ok<AGROW>
L{end+1} = ' 三、多项式系数块: 真板 Data0 解码  vs  zssc4169_ecas_config 硬编码'; %#ok<AGROW>
L{end+1} = '=============================================================='; %#ok<AGROW>
blk = { ...
  'FB 线性化(主多项式)', 0x04B, [0x04F 0x04E 0x04D 0x04C], [24 25 26 27], cfg.channels.FB.primary; ...
  'FB 增益  ',            0x046, [0x049 0x048 0x047], [24 25 25],     cfg.channels.FB.gain; ...
  'FB 失调  ',            0x041, [0x044 0x043 0x042], [24 25 25],     cfg.channels.FB.offset; ...
  'HB 线性化(主多项式)', 0x05B, [0x05F 0x05E 0x05D 0x05C], [24 25 26 27], cfg.channels.HB.primary; ...
  'HB 增益  ',            0x056, [0x059 0x058 0x057], [24 25 25],     cfg.channels.HB.gain; ...
  'HB 失调  ',            0x051, [0x054 0x053 0x052], [24 25 25],     cfg.channels.HB.offset; ...
  'IcT 温度  ',           0x06D, [0x070 0x06F 0x06E], [24 25 25],     cfg.channels.IcT.primary; ...
  'ExtT 温度',           0x072, [0x075 0x074 0x073], [24 25 25],     cfg.channels.ExtT.primary };
maxDev = 0;
for k = 1:size(blk,1)
    nm = blk{k,1}; wa = blk{k,2}; ca = blk{k,3}; E = blk{k,4}; ref = blk{k,5};
    n = numel(ca);
    ww = Sc.getWord(wa);
    if isnan(ww)
        L{end+1} = sprintf('  %-22s 真板未读到权重字 0x%03X', nm, wa); %#ok<AGROW>
        continue;
    end
    w = zeros(1,n);
    for j = 0:n-1, w(j+1) = bitand(bitshift(ww,-4*j),15); end
    cv = zeros(1,n);
    for j = 1:n
        x = Sc.getWord(ca(j));
        if isnan(x), x = 0; end
        x = mod(round(double(x)),65536);
        if x >= 32768, x = x - 65536; end
        cv(j) = x;
    end
    dec = cv .* pow2(w - E(1:n));
    nr = min(numel(ref), n);            % config 里系数个数可能少于寄存器槽位, 只比对共有部分
    dev = max(abs(dec(1:nr) - ref(1:nr)));
    maxDev = max(maxDev, dev);
    flag = '一致';
    if dev > 1e-9, flag = sprintf('不一致 (最大偏差 %.4g)', dev); end
    L{end+1} = sprintf('  %-22s w=[%s] C=[%s]', nm, sprintf('%d ',w), sprintf('%.6g ',dec)); %#ok<AGROW>
    L{end+1} = sprintf('  %-22s config C=[%s]  -> %s', '', sprintf('%.6g ',ref), flag); %#ok<AGROW>
end

% ---------------- 结论 ----------------
L{end+1} = ''; %#ok<AGROW>
L{end+1} = '=============================================================='; %#ok<AGROW>
L{end+1} = ' 结论'; %#ok<AGROW>
L{end+1} = '=============================================================='; %#ok<AGROW>
if maxDev > 1e-9
    L{end+1} = sprintf('  * zssc4169_ecas_config 硬编码系数与真板 Data0 不一致 (最大偏差 %.4g)。', maxDev); %#ok<AGROW>
    L{end+1} = '    → 校准页"产品值"列以真板 Data0 为准; 离线模型用的 config 系数需同步更新。'; %#ok<AGROW>
else
    L{end+1} = '  * zssc4169_ecas_config 硬编码系数与真板 Data0 完全一致。'; %#ok<AGROW>
end
L{end+1} = '  * 校准页"配置文件值"列与"产品值"列的差异, 以上面各表的 "≠" 标记为准。'; %#ok<AGROW>
L{end+1} = ''; %#ok<AGROW>

writeReport(reportFile, L);
out.ok = true;
out.msg = sprintf('真板校准核验完成, 报告: %s', reportFile);
out.rows = L;
hw.disconnect();
fprintf('%s\n', out.msg);
end

% ======================= 局部函数 =======================
function writeReport(f, L)
fid = fopen(f, 'w', 'n', 'UTF-8');
if fid < 0
    warning('zssc4169:calibverify', '无法写入报告: %s', f);
    return;
end
c = onCleanup(@() fclose(fid));
for k = 1:numel(L)
    fprintf(fid, '%s\n', L{k});
end
end

function s = shortName(n)
if isempty(n), s = '—'; return; end
s = strrep(n, 'ZSSC4169_0500_14_v1.3_', '');
s = strrep(s, '.xml', '');
end

function gi = gainInfoOf(ch, src, cfg)
gi = struct('ok', false, 'aPGA', NaN, 'rsADC', NaN, 'gCode', NaN, 'rCode', NaN, ...
    'gWord', NaN, 'rWord', NaN, 'gAddr', ch.gainAddr, 'rAddr', ch.rngAddr);
if isempty(src) || ~src.ok || ch.gainAddr <= 0, return; end
gw = src.getWord(ch.gainAddr);
if isnan(gw), return; end
gi.gWord = gw;
gi.gCode = bitand(bitshift(gw, -ch.gainLo), 2^(ch.gainHi-ch.gainLo+1)-1);
g = cfg.adc.gainTable(gi.gCode+1);
if isnan(g), return; end
gi.aPGA = g; gi.ok = true;
rw = src.getWord(ch.rngAddr);
if ~isnan(rw)
    gi.rWord = rw;
    gi.rCode = bitand(bitshift(rw, -ch.rngLo), 2^(ch.rngHi-ch.rngLo+1)-1);
    gi.rsADC = cfg.adc.rngTable(gi.rCode+1);
end
end

function s = gainOne(gi)
if ~gi.ok
    s = '— (未读取)';
    return;
end
s = sprintf('PGA %dHEX→%.2f×, 量程 %dHEX→%.4f (0x%03X=0x%04X)', ...
    gi.gCode, gi.aPGA, gi.rCode, gi.rsADC, gi.gAddr, gi.gWord);
end
