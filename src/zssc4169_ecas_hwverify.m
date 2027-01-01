function zssc4169_ecas_hwverify(varargin)
%ZSSC4169_ECAS_HWVERIFY  真板链路回代验证 (v2.0)
%
%   zssc4169_ecas_hwverify()                    % COM3, 报告写到工作区
%   zssc4169_ecas_hwverify('COM4')              % 指定串口
%   zssc4169_ecas_hwverify('COM3','out.txt')    % 指定串口与报告路径
%
%   读取: Output Memory 0x00~0x7F (52 2A) + NVM Data0 页 0x040 (52 26)
%   验证: 用芯片自身 Data0 标定系数 + 芯片 ADC 原始值, 回代模型, 与芯片输出逐项比对
%         温度链 0x02→0x23 / 0x03→0x25, 压力链 0x01→0x11, SENT 0x7A, 补偿源 0x28
%   产出: 文本报告, 每项给出 芯片值 / 模型值 / 误差 / 结论

portName = 'COM3';
outPath  = '';
if nargin >= 1 && ~isempty(varargin{1}), portName = varargin{1}; end
if nargin >= 2 && ~isempty(varargin{2}), outPath  = varargin{2}; end
if isempty(outPath), outPath = fullfile(pwd, '真板链路验证.txt'); end

cfg = zssc4169_ecas_config();

fprintf('连接 %s ...\n', portName);
hw = zssc4169_ecas_hw(portName);
[ok, msg] = hw.connect();
if ~ok, error('zssc4169_ecas_hwverify:connect', '连接失败: %s', msg); end

rep = fopen(outPath, 'w', 'n', 'UTF-8');
if rep < 0, error('zssc4169_ecas_hwverify:open', '无法写入报告: %s', outPath); end
c = onCleanup(@() fclose(rep));

try
    ram = mod(round(hw.readSnapshot()), 65536);
    d0  = hw.readNvmPage(0x040);
    [hwCfg, hwInfo] = zssc4169_ecas_decode_data0(d0, cfg);

    r = @(a) mod(round(ram(a+1)), 65536);
    s16 = @(v) double(mod(v, 65536)) - 65536*double(mod(v,65536) >= 32768);

    fbraw = r(0x01); fbaz = r(0x04); traw = r(0x02); texraw = r(0x03);
    hbraw = s16(r(0x00)); hbaz = s16(r(0x0E));
    tint  = s16(r(0x23)); text_ = s16(r(0x25)); tcomp = s16(r(0x28));
    fbop  = s16(r(0x11)); brnorm = r(0x2A); fc1raw = r(0x7A);

    [IntNorm, IntM, IntRaw] = zssc4169_ecas_temp(traw,  hwCfg.channels.IcT);
    [ExtNorm, ExtM, ExtRaw] = zssc4169_ecas_temp(texraw, hwCfg.channels.ExtT);
    cfgUse = cfg; cfgUse.channels = hwCfg.channels;
    Rm = zssc4169_ecas_model('FB_raw', s16(fbraw), 'FB_AZ', s16(fbaz), ...
        'T_raw', texraw, 'TempSource', 'ext', 'HB_raw', hbraw, 'HB_AZ', hbaz, ...
        'Config', cfgUse);

    fprintf(rep, '===== ZSSC4169 真板链路回代验证 =====\n');
    fprintf(rep, '生成时间: %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS'));
    fprintf(rep, '串口 %s | 产品码 0x%04X | NVM ID %s | IC 状态 0x%X\n\n', ...
        portName, hw.productCode(), num2str(hw.nvmId()), hw.readIcStatus());

    fprintf(rep, '--- 系数来源: 芯片 Data0 页 0x040 实板标定 ---\n');
    b = hwInfo.blocks.ext_temp;
    fprintf(rep, '  ExtT: 阶数=%d  w=%s  c=[%s %s %s]  解码系数=[%.6f %.6f %.6f]\n', ...
        b.order, hexs(b.weightWord), hexs(b.cVal(3)), hexs(b.cVal(2)), hexs(b.cVal(1)), b.coef);
    b = hwInfo.blocks.ic_temp;
    fprintf(rep, '  IcT : 阶数=%d  w=%s  c=[%s %s %s]  解码系数=[%.6f %.6f %.6f]\n\n', ...
        b.order, hexs(b.weightWord), hexs(b.cVal(3)), hexs(b.cVal(2)), hexs(b.cVal(1)), b.coef);

    fprintf(rep, '--- 温度链 (核心验证) ---\n');
    fprintf(rep, '  外部温度 0x03 raw = %d\n', texraw);
    fprintf(rep, '    t = raw/2^15 = %.9f\n', texraw/32768);
    fprintf(rep, '    out = C0 + C1*t + C2*t^2 = %.9f  (归一化 %.4f%%, sentCnt=%.3f)\n', ...
        ExtNorm, ExtNorm*100, ExtNorm*4096);
    fprintf(rep, '    0x25 = out*2^15 = %.4f   芯片 0x25 = %d   误差 = %+d LSB\n', ...
        ExtRaw, text_, round(ExtRaw) - text_);
    fprintf(rep, '    温度(手册 Eq.8 SENT 温标) = %.4f °C   (芯片 0x25 折算 %.4f °C)\n', ...
        ExtM, zssc4169_ecas_sent2deg(text_, hwCfg.channels.ExtT));
    fprintf(rep, '  片内温度 0x02 raw = %d -> 0x23 = %.4f   芯片 0x23 = %d   误差 = %+d LSB   (%.4f °C)\n', ...
        traw, IntRaw, tint, round(IntRaw) - tint, IntM);
    fprintf(rep, '  温度补偿源 0x28 = %d : %s\n\n', tcomp, ...
        tern(tcomp == text_, '= 0x25 (外部温度)', tern(tcomp == tint, '= 0x23 (片内温度)', '未匹配 0x25/0x23')));

    fprintf(rep, '--- 压力链 / SENT ---\n');
    fprintf(rep, '  FB_raw 0x01 = %d, FB_AZ 0x04 = %d -> p = %d/2^15 = %.8f\n', ...
        fbraw, fbaz, s16(fbraw)-s16(fbaz), (s16(fbraw)-s16(fbaz))/32768);
    fprintf(rep, '  FB_OP 0x11 : 芯片 = %d   模型 = %d   差 = %+d\n', fbop, Rm.FB_OP, Rm.FB_OP - fbop);
    fprintf(rep, '  物理压力     : 芯片 = %.4f bar   模型 = %.4f bar\n', fbop/32768*100, Rm.physBar);
    fprintf(rep, '  br1_norm 0x2A: 芯片 = %d   模型 = %d   (应 = min(FB_OP,16352))\n', brnorm, Rm.br1_norm);
    fprintf(rep, '  SENT FC1 0x7A: 芯片 = %d   模型 = %d   (应 = FB_OP>>2 = %d)\n', fc1raw, Rm.FC1, floor(max(fbop,0)/4));
    fprintf(rep, '  HB OP 0x15   : 芯片 = %d   模型 = %d   (0x00=%d, 0x0E=%d)\n\n', ...
        s16(r(0x15)), Rm.HB_OP, hbraw, hbaz);

    fprintf(rep, '--- 结论 ---\n');
    e1 = round(ExtRaw) - text_;
    e2 = round(IntRaw) - tint;
    fprintf(rep, '  外部温度链 0x03->0x25 : %s (误差 %+d LSB)\n', verdict(e1, 2), e1);
    fprintf(rep, '  片内温度链 0x02->0x23 : %s (误差 %+d LSB)\n', verdict(e2, 2), e2);
    fprintf(rep, '  压力链 0x01->0x11      : %s (误差 %+d)\n', verdict(Rm.FB_OP - fbop, 3), Rm.FB_OP - fbop);
    fprintf(rep, '  SENT 0x7A = 0x11>>2   : %s\n', tern(fc1raw == floor(max(fbop,0)/4), '通过', '不通过'));
    fprintf(rep, '  0x2A = min(0x11,16352): %s\n', tern(brnorm == min(max(fbop,0),16352), '通过', '不通过'));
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

function s = tern(c, a, b)
if c, s = a; else, s = b; end
end

function s = verdict(err, tol)
if abs(err) <= tol, s = '通过'; else, s = '不通过'; end
end
