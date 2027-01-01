function R = zssc4169_ecas_calibraw(ch, ramv, cfg, gainInfo)
%ZSSC4169_ECAS_CALIBRAW  各校准通道的原始 mV / 电压 / 中间值换算  v1.0
%
%   R = zssc4169_ecas_calibraw(ch, ramv, cfg, gainInfo)
%
%   输入:
%     ch       : zssc4169_ecas_calibdefs 的通道 struct
%     ramv     : 1x128 输出内存 (0x00~0x7F), 未读取处 NaN
%     cfg      : zssc4169_ecas_config()
%     gainInfo : struct, 由调用方给出的本通道 AFE 增益/量程:
%                  .aPGA   PGA 增益 (NaN = 未知)
%                  .rsADC  量程平移 (NaN = 未知)
%                  .src    'XML' / '芯片' / '—'
%
%   输出 R struct (字段按通道不同):
%     .title   通道名
%     .lines   cellstr, 每行 '标签 : 数值  单位  (说明)'
%     .mv      主要 mV 量 (压力通道) 或 NaN
%     .volt    主要电压量 (V)
%     .temp    温度 (°C) 或 NaN
%
%   换算依据 (2018 配置描述手册):
%     压力通道: FB_raw = 2^15·[(ΔV/VSENS)·aPGA + rsADC] + FB_AZ
%               ΔV = VSENS·(Z/2^15 − rsADC)/aPGA   (Z = raw − AZ)
%     温度通道: t = raw/2^15,  °C = (C0+C1·t+C2·t²)·100
%               传感器侧输入电压反算: V = VSENS·(raw/2^15 − rsADC)/aPGA
%     共模    : Zbrscm = (FS_BRSCM_p − FS_BRSCM_n)/2  (手册 7.3.1.4)

R = struct('title', ch.title, 'lines', {{}}, 'mv', NaN, 'volt', NaN, 'temp', NaN, ...
    'raw', NaN, 'raw2', NaN, 'az', NaN, 'net', NaN, 'op', NaN, 'opAddr', ch.opAddr);
if nargin < 4 || isempty(gainInfo)
    gainInfo = struct('aPGA', NaN, 'rsADC', NaN, 'src', '—');
end

r  = @(a) ramAt(ramv, a);
s16 = @(a) signed16(ramAt(ramv, a));
switch ch.key
    case 'FB'
        raw = s16(0x01); az = s16(0x04);
        Z = raw - az;
        p = Z / 2^15;
        vin = nan; vinc = nan;
        if isfinite(gainInfo.aPGA) && gainInfo.aPGA > 0
            vin  = cfg.adc.vsens_V * (p - gainInfo.rsADC) / gainInfo.aPGA;
            vinc = cfg.adc.vsens_V * p;
        end
        op = s16(0x11);
        R.raw = raw; R.az = az; R.net = Z; R.op = op;
        R.mv = vin*1000; R.volt = vinc;
        R.lines = { ...
            sprintf('原始 FB_raw (0x01)      : %d  (0x%04X)', raw, mod(raw,65536)), ...
            sprintf('自动归零 FB_AZ (0x04)   : %d  (0x%04X)', az,  mod(az,65536)), ...
            sprintf('净计数 raw−AZ          : %d   → p = %d/2^15 = %.6f', Z, Z, p), ...
            sprintf('VADC_IN = VSENS·p       : %.6f V   (VSENS = %.1f V)', vinc, cfg.adc.vsens_V), ...
            sprintf('ΔV 桥路差分电压        : %.4f mV   [按 aPGA=%.2f, rsADC=%.4f (%s)]', vin*1000, gainInfo.aPGA, gainInfo.rsADC, gainInfo.src), ...
            sprintf('调理输出 0x11 FB OP     : %d  → %.4f bar', op, op/32768*100)};
    case 'HB'
        raw = s16(0x00); az = s16(0x0E); rawN = s16(0x0F);
        Z = raw - az;
        p = Z / 2^15;
        vin = nan; vinc = nan;
        if isfinite(gainInfo.aPGA) && gainInfo.aPGA > 0
            vin  = cfg.adc.vsens_V * (p - gainInfo.rsADC) / gainInfo.aPGA;
            vinc = cfg.adc.vsens_V * p;
        end
        op = s16(0x15);
        Zcm = (raw - rawN) / 2;
        R.raw = raw; R.az = az; R.net = Z; R.op = op; R.raw2 = rawN;
        R.mv = vin*1000; R.volt = vinc;
        R.lines = { ...
            sprintf('原始 FS_BRSCM_p (0x00)   : %d  (0x%04X)', raw, mod(raw,65536)), ...
            sprintf('自动归零 FS_BRSCM_AZ(0x0E): %d  (0x%04X)', az, mod(az,65536)), ...
            sprintf('第二次半桥 FS_BRSCM_n(0x0F): %d  (0x%04X)', rawN, mod(rawN,65536)), ...
            sprintf('净计数 p−AZ             : %d   → p = %d/2^15 = %.6f', Z, Z, p), ...
            sprintf('VADC_IN = VSENS·p       : %.6f V', vinc), ...
            sprintf('ΔV 半桥差分电压        : %.4f mV   [按 aPGA=%.2f, rsADC=%.4f (%s)]', vin*1000, gainInfo.aPGA, gainInfo.rsADC, gainInfo.src), ...
            sprintf('共模 Zbrscm=(0x00−0x0F)/2: %.1f   (手册 7.3.1.4)', Zcm), ...
            sprintf('调理输出 0x15 HB OP     : %d', op)};
    case 'ExtT'
        raw = s16(0x03);
        t = raw / 2^15;
        [~, degC] = zssc4169_ecas_temp(raw, cfg.channels.ExtT);
        volt = nan;
        if isfinite(gainInfo.aPGA) && gainInfo.aPGA > 0
            volt = cfg.adc.vsens_V * (t - gainInfo.rsADC) / gainInfo.aPGA;
        end
        out = s16(0x25);
        R.raw = raw; R.op = out;
        R.temp = degC; R.volt = volt;
        R.lines = { ...
            sprintf('原始 T_EXT1 raw (0x03)   : %d  (0x%04X)', raw, mod(raw,65536)), ...
            sprintf('归一化 t = raw/2^15     : %.6f', t), ...
            sprintf('传感器侧输入电压(反算)  : %.6f V   [按 aPGA=%.2f, rsADC=%.4f (%s)]', volt, gainInfo.aPGA, gainInfo.rsADC, gainInfo.src), ...
            sprintf('ExtT 换算温度          : %.3f °C   [XML 系数 + SENT 温标 Eq.8]', degC), ...
            sprintf('调理输出 0x25 T_ext     : %d (归一化 %.3f%%) → %.3f °C [Eq.8]', out, out/32768*100, zssc4169_ecas_sent2deg(out, cfg.channels.ExtT))};
    case 'IcT'
        raw = s16(0x02);
        t = raw / 2^15;
        [~, degC] = zssc4169_ecas_temp(raw, cfg.channels.IcT);
        out = s16(0x23);
        R.raw = raw; R.op = out;
        R.temp = degC;
        R.lines = { ...
            sprintf('原始 PTAT raw (0x02)     : %d  (0x%04X)', raw, mod(raw,65536)), ...
            sprintf('归一化 t = raw/2^15     : %.6f', t), ...
            sprintf('IcT 换算温度           : %.3f °C   [XML 系数 + SENT 温标 Eq.8]', degC), ...
            sprintf('调理输出 0x23 T_int     : %d (归一化 %.3f%%) → %.3f °C [Eq.8]', out, out/32768*100, zssc4169_ecas_sent2deg(out, cfg.channels.IcT)), ...
            'PTAT 测量任务按默认设置配置, 无独立 Gain/Rngsh 可反算输入电压'};
    case 'CM'
        rp = s16(0x00); rn = s16(0x0F); az = s16(0x0E);
        mean37 = s16(0x37); dbg39 = s16(0x39);
        Zcm = (rp - rn) / 2;
        t = Zcm / 2^15;
        volt = nan;
        if isfinite(gainInfo.aPGA) && gainInfo.aPGA > 0
            volt = cfg.adc.vsens_V * (t - gainInfo.rsADC) / gainInfo.aPGA;
        end
        R.volt = volt;
        R.raw = rp; R.az = az; R.net = Zcm; R.raw2 = rn;
        R.lines = { ...
            sprintf('FS_BRSCM_p (0x00)      : %d', rp), ...
            sprintf('FS_BRSCM_n (0x0F)      : %d', rn), ...
            sprintf('FS_BRSCM_AZ (0x0E)     : %d', az), ...
            sprintf('Zbrscm=(p−n)/2         : %.1f   → 归一化 %.6f', Zcm, t), ...
            sprintf('共模输入电压(反算)     : %.6f V   [按 aPGA=%.2f, rsADC=%.4f (%s)]', volt, gainInfo.aPGA, gainInfo.rsADC, gainInfo.src), ...
            sprintf('0x37 brscm_mean        : %d  (桥路共模电压原始值)', mean37), ...
            sprintf('0x39 brscm_debug       : %d  (共模调理调试值)', dbg39)};
end

if isempty(R.lines)
    R.lines = {'本通道无独立原始量'};
end
end

% ======================= 局部函数 =======================
function v = ramAt(ramv, a)
v = NaN;
if isempty(ramv) || a+1 > numel(ramv), return; end
x = ramv(a+1);
if isnan(x), return; end
v = mod(round(double(x)), 65536);
end

function v = signed16(u)
if isnan(u), v = NaN; return; end
u = mod(round(double(u)), 65536);
v = u - 65536.*(u >= 32768);
end
