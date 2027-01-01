function zssc4169_ecas_cfgdiff(varargin)
%ZSSC4169_ECAS_CFGDIFF  真板 vs ECAS 产品配置文件默认值 逐字比对 (v2.0)
%
%   zssc4169_ecas_cfgdiff()                 % 用内置三套配置, COM3, 报告写到工作区
%   zssc4169_ecas_cfgdiff('COM4')           % 指定串口
%   zssc4169_ecas_cfgdiff('COM3', 'out.txt')% 指定串口与报告路径
%   zssc4169_ecas_cfgdiff(xmlPath)          % 只比指定的一个 XML (不连芯片, 用已有快照)
%
%   读取: Output Memory 0x00~0x7F (52 2A) + NVM 0x000~0x3FF 16 页 (52 26) + Shadow 0x000 (52 22)
%   对比: 与 zssc4169_ecas_xmlcfg 解析出的 <MemoryMap><Pages> 出厂值逐字比对
%   产出: 文本报告 (RAM 差异 / NVM 分页差异 / 关键寄存器 / Data0 温度系数块 / Shadow Out0)

portName = 'COM3';
outPath  = '';
if nargin >= 1 && ~isempty(varargin{1}), portName = varargin{1}; end
if nargin >= 2 && ~isempty(varargin{2}), outPath  = varargin{2}; end
if isempty(outPath)
    outPath = fullfile(pwd, '真板对比_配置文件默认值.txt');
end

cfgRoot = 'D:\001_ASIC\004_Renesas\100_41 Series_IC Configuration\002_4169\';
cfgFiles = { ...
  [cfgRoot '001_ECAS_Production_ELTEK\ZSSC4169_0500_14_v1.3_ECAS3.5M_20241024.xml'], ...
  [cfgRoot '003_ELTEK BSC_Samples\ZSSC4169_0500_14_v1.3_ECAS3.5M_20260205(250bar-Zhou)_202600306.xml'], ...
  [cfgRoot '004_PS200\ZSSC4169_0500_14_v1.3_PS200_20261106.xml'] };

fprintf('连接 %s ...\n', portName);
hw = zssc4169_ecas_hw(portName);
[ok, msg] = hw.connect();
if ~ok
    error('zssc4169_ecas_cfgdiff:connect', '连接失败: %s', msg);
end

rep = fopen(outPath, 'w', 'n', 'UTF-8');
if rep < 0, error('zssc4169_ecas_cfgdiff:open', '无法写入报告: %s', outPath); end
c = onCleanup(@() fclose(rep));   % 注意: 必须用 fclose, close() 会被当成关闭图窗

try
    ram = mod(round(hw.readSnapshot()), 65536);
    fprintf(rep, '===== 真板 (%s) 与 ECAS 配置文件默认值逐字比对 =====\n', portName);
    fprintf(rep, '生成时间: %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS'));
    fprintf(rep, '产品码 = %s   NVM ID = %s\n\n', num2str(hw.productCode()), num2str(hw.nvmId()));
    fprintf(rep, '--- RAM 输出内存关键值 (实测, 0x00~0x3F 为 sint16 补码; 0x7A 无符号) ---\n');
    s16 = @(x) mod(double(x)+32768,65536) - 32768;
    fprintf(rep, '  0x01 FB_raw=%d   0x02 PTAT=%d   0x03 T_ext_raw=%d   0x04 FB_AZ=%d   0x0E HB_AZ=%d\n', ...
        s16(ram(0x02)), s16(ram(0x03)), s16(ram(0x04)), s16(ram(0x05)), s16(ram(0x0F)));
    fprintf(rep, '  0x11 FB_OP=%d   0x23 T_int=%d   0x25 T_ext=%d   0x28 br1_T_comp=%d   0x7A FC1=%d\n\n', ...
        s16(ram(0x12)), s16(ram(0x24)), s16(ram(0x26)), s16(ram(0x29)), ram(0x7B));

    bases = 0:64:960;
    nvm = nan(1024,1);
    for b = bases
        nvm(b+1:b+64) = hw.readNvmPage(b);
    end
    shadow0 = hw.readRamPage(0);
    fprintf(rep, 'NVM 读取: 有效 %d/1024 字;  Shadow 0x000: 有效 %d/64 字\n\n', ...
        sum(~isnan(nvm)), sum(~isnan(shadow0)));

    for cf = 1:numel(cfgFiles)
        X = zssc4169_ecas_xmlcfg(cfgFiles{cf});
        fprintf(rep, '\n%s\n', repmat('=', 100, 1));
        fprintf(rep, '配置文件 %d: %s\n', cf, X.name);
        fprintf(rep, '  productCode = %s   解析页数 = %d\n', X.productCode, numel(X.pageNames));

        % ---- RAM 输出内存 ----
        nD = 0;
        for a = 0:127
            xd = X.out(a+1);
            if ~isnan(xd) && ram(a+1) ~= xd, nD = nD + 1; end
        end
        fprintf(rep, '\n  [RAM 输出内存 0x00~0x7F] 与配置默认不同: %d/128 字\n', nD);
        fprintf(rep, '      %-6s %-12s %-12s\n', '地址', '芯片实测', '配置默认');
        for a = [0x00 0x01 0x02 0x03 0x04 0x11 0x23 0x25 0x28 0x48 0x7A]
            xd = X.out(a+1);
            mk = '  ';
            if ~isnan(xd) && ram(a+1) ~= xd, mk = '≠ '; end
            fprintf(rep, '      0x%02X  %s0x%04X     0x%04X\n', a, mk, ram(a+1), xd);
        end

        % ---- NVM 分页差异 ----
        per = zeros(16,1);
        nD = 0;
        for b = bases
            for k = 0:63
                a = b + k;
                if isnan(nvm(a+1)) || isnan(X.nvm(a+1)), continue; end
                if nvm(a+1) ~= X.nvm(a+1)
                    nD = nD + 1;
                    per(b/64+1) = per(b/64+1) + 1;
                end
            end
        end
        fprintf(rep, '\n  [NVM 0x000~0x3FF] 与配置默认不同: %d 字\n', nD);
        for b = bases
            if per(b/64+1) > 0
                fprintf(rep, '      页 0x%03X (%-10s): %2d 字不同\n', b, pageName(b), per(b/64+1));
            end
        end

        % ---- 关键寄存器 ----
        fprintf(rep, '\n      关键寄存器逐项:\n');
        for a = [0x071 0x072 0x073 0x074 0x075 0x06D 0x06E 0x06F 0x070 ...
                 0x16F 0x207 0x20B 0x20C 0x243 0x3F5]
            fprintf(rep, '        0x%03X %-30s %s芯片=%s  配置=%s\n', a, keyName(a), ...
                diffMark(nvm(a+1), X.nvm(a+1)), hexs(nvm(a+1)), hexs(X.nvm(a+1)));
        end

        % ---- Data0 温度系数块全量 ----
        fprintf(rep, '\n      Data0 温度系数块 (0x06D~0x075) 全量:\n');
        for a = 0x06D:0x075
            fprintf(rep, '        0x%03X %-18s %s芯片=%s  配置=%s\n', a, keyName(a), ...
                diffMark(nvm(a+1), X.nvm(a+1)), hexs(nvm(a+1)), hexs(X.nvm(a+1)));
        end

        % ---- Shadow Out0 ----
        nD = 0;
        for k = 0:63
            if isnan(shadow0(k+1)), continue; end
            if shadow0(k+1) ~= X.out(k+1), nD = nD + 1; end
        end
        fprintf(rep, '\n      [Shadow 0x000 (Out0)] 与配置默认不同: %d/64 字\n', nD);
    end
catch ME
    fprintf(rep, '\n!!! 异常: %s\n', ME.message);
    for k = 1:numel(ME.stack)
        fprintf(rep, '    %s (%d)\n', ME.stack(k).name, ME.stack(k).line);
    end
end

hw.disconnect();
fprintf('报告已写入: %s\n', outPath);
end

% ==================== 局部函数 ====================
function s = hexs(v)
if isnan(v), s = '    —'; else, s = sprintf('0x%04X', v); end
end

function s = diffMark(cv, xv)
if ~isnan(cv) && ~isnan(xv) && cv ~= xv, s = '≠ '; else, s = '  '; end
end

function n = pageName(b)
switch b
    case 0x000, n='Out1';
    case 0x040, n='Data0';
    case 0x080, n='Data1';
    case 0x0C0, n='Data2';
    case 0x100, n='Data3';
    case 0x140, n='Data4/C2';
    case 0x180, n='Data5';
    case 0x1C0, n='Cond0';
    case 0x200, n='Meas';
    case 0x240, n='AppCfg';
    case 0x280, n='ManufB';
    case 0x2C0, n='User0';
    case 0x300, n='User1';
    case 0x340, n='User2';
    case 0x380, n='User3';
    case 0x3C0, n='ManufA';
    otherwise, n='?';
end
end

function n = keyName(a)
switch a
    case 0x06D, n='w_tsi_2/1/0';
    case 0x06E, n='c_tsi_2';
    case 0x06F, n='c_tsi_1';
    case 0x070, n='c_tsi_0';
    case 0x071, n='ext 阶数';
    case 0x072, n='w_tse_2/1/0';
    case 0x073, n='c_tse_2';
    case 0x074, n='c_tse_1';
    case 0x075, n='c_tse_0';
    case 0x16F, n='CondTempSource';
    case 0x207, n='MeasBr1Gain/MeasBr1Rngsh';
    case 0x20B, n='MeasTExt1Gain/MeasTExt1Rngsh';
    case 0x20C, n='MeasTExt1AfebgBufGain/MuxNsel';
    case 0x243, n='Ts1/Ts2CurEna/Md';
    case 0x3F5, n='ProductCode';
    otherwise, n='';
end
end
