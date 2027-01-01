function cfg = zssc4169_ecas_config()
%ZSSC4169_ECAS_CONFIG  ZSSC4169D-14 ECAS 3.5M 产品配置(系数/增益/输出标度)  v1.0
%
%   数据来源:
%     ZSSC4169_0500_14_v1.3_ECAS3.5M_20241024.xml
%     (ZSSC4169_0500_14 v1.3, 2024-10-24, ECAS_Production_ELTEK)
%   地址口径: ZSSC4169 - 0500 -14 Config-Descript 配置描述手册 (2018-01-19)
%     表23 Output Memory 0x00~0x7F；表24 Data0 系数块 0x040~0x075；表25 Meas 0x205~0x224
%
%   所有系数均由 XML 的 (cVal, weight) 解码而来, 并与 XML 的 MeasData/Targets
%   标定数据回代验证 (见 zssc4169_ecas_demo.m):
%     压力 7 点(3 温度) 目标值复现误差 < 0.002 bar
%     温度 3 点目标值复现误差 < 0.02 degC (SENT 温标换算, 见 §4.2.1 Eq.8)
%
%   cfg.adc      : 模拟前端 (AFE) 参数: aPGA / rsADC / VSENS 及码表
%   cfg.channels : FB / HB / IcT / ExtT 四个通道的系数与地址
%       .primary [C0 C1 C2 C3]  线性化(primary)多项式 (FB/HB 自变量 Z=Y/2)
%       .gain    [G0 G1 G2]     温度补偿增益多项式 Gain(T)  (自变量 t)
%       .offset  [O0 O1 O2]     温度补偿失调多项式 Offset(T)(自变量 t)
%       .cVal/.w                原始 (系数,权重) 对, 便于显示与仿真写 NVM
%
%   本配置关键结论 (实测/标定数据验证):
%     * FB 通道: Meas 0x207 = 0x8640 -> 增益码 9HEX -> aPGA=25.0, 量程平移码 0 -> rsADC=0.0625
%       (注意: 0x4086 是 0x8640 的字节交换结果, 曾因 NVM 突发读多做了 swapbytes 而误判为码 2/2.08)
%     * 温度补偿变量 t = T_comp/2^15, T_comp = 温度通道调理输出计数 0x28
%       (= 0x25/0x23 同量纲, 是 SENT 归一化百分比/100, 不是 degC/100), 不是原始 ADC 0x02/0x03
%     * 调理链: p=raw/2^15, t=T_comp/2^15
%                Offset=O0+O1*t+O2*t^2 ; Gain=G0+G1*t+G2*t^2
%                Y=(p+Offset)/Gain ; Z=Y/2
%                out=C0+C1*Z+C2*Z^2+C3*Z^3   (out_norm, ×100 = 物理量 bar)
%                FB OP = out_norm*2^15 ; SENT FC1 = FB OP >> 2 (上限 4088)
%     * 温度通道: out=C0+C1*t+C2*t^2 = sentCnt/4096 (SENT 归一化百分比/100);
%       ×100 得到的是百分比, 不是 °C; °C 须按 XML 每通道 SENT 温标反算:
%         T[°C] = deg1 + (sentCnt-cnt1)*(deg2-deg1)/(cnt2-cnt1), sentCnt = out*4096
%         IcT: -55..200 °C (斜率 255/4087 ≈ 0.0624 °C/count);
%         ExtT: -73..438 °C (斜率 511/4087 ≈ 0.1250 °C/count);
%         sentCnt 1..4088 (XML CalChannel DataSet; 手册 Eq.8 默认示例 -73.025..437.85 °C)

H = @(s) hex2dec(s);

cfg = struct();
cfg.name     = 'ZSSC4169_0500_14_v1.3_ECAS3.5M_20241024';
cfg.version  = 'v1.0';
cfg.versionDate = '2026-12-18';
cfg.product  = 'ZSSC4169D-14 (productCode 0x69D3)';
cfg.xmlFile  = 'ZSSC4169_0500_14_v1.3_ECAS3.5M_20241024.xml';
cfg.normBits = 15;
cfg.zero2one = false;

% ---------------- 模拟前端 AFE -----------------------------------------
adc = struct();
adc.vsens_V  = 5.0;      % 桥路激励 VTOP_BOT (V), 比例式基准
adc.gainCode = 9;        % MeasBr1Gain 码 (0x207[9:6]); 0x8640 -> 9HEX = 25.0
adc.aPGA     = 25.0;     % 由 gainCode 查表得到
adc.rngCode  = 0;        % MeasBr1Rngsh 码 (0x207[5:4]) -> 0HEX = 0.0625
adc.rsADC    = 0.0625;   % 由 rngCode 查表得到
% 增益码表 (码 0/1 未定义 -> NaN; 2..F: 2.08 .. 200)
adc.gainTable = [NaN NaN 2.08 3.15 4.31 6.25 8.31 12.6 17.3 25.0 ...
                 33.2 50.4 69.0 100.0 138.0 200.0];
adc.rngTable  = [0.0625 0.125 0.25 0.5];
% 温度通道 AFE 设置 (Meas 0x20B = 0x5D07): gain 码 4 (4.31), rngsh 码 0 (0.0625)
adc.tempGainCode = 4;    % 0x20B[9:6]
adc.tempRngCode  = 0;    % 0x20B[5:4]
adc.tempGain     = 4.31; % 4HEX(4) -> 4.31 (仅记录; 温度调理用多项式, 不需反算)
adc.tempRng      = 0.0625;
cfg.adc = adc;

% ---------------- 通道 1: 满桥压力 FB Pressure --------------------------
fb = struct();
fb.name      = 'FB Pressure';
fb.kind      = 'bridge';
fb.rawAddr   = 0x01;    % FB Raw (表23 0x01 MeasRslt1)
fb.azAddr    = 0x04;    % BR1_OFFSET
fb.tempAddr  = 0x28;    % br1_T_comp = 补偿温度变量 (温度调理输出 0x25/0x23 计数)
fb.opAddr    = 0x11;    % br1_interm_lin (FB OP)
fb.calAddr   = 0x2A;    % br1_norm
fb.fcAddr    = 0x7A;    % SentTxFdm0 (SENT FC1)
%   调理系数取自本板真板 NVM Data0 页 (0x040~0x07F) 实测值, 2026-12-22 COM3 实读:
%     FB 失调  w=0x0666 c=[B714 5C35 A3CE] -> [-0.071213 0.045023 -0.045017]
%     FB 增益  w=0x0999 c=[4220 B911 9F5D] -> [ 0.516602 -0.277084 -0.377487]
%     FB 线性化 w=0x00B0 c=[0000 4000 0000 0000] -> out = Z (C1=1)
%   (块布局: 每块 = [阶数, 权重字, c(n-1) ... c(1), c(0)]; 系数按 C0..C(n-1) 顺序存放)
fb.cValPrimary = [H('0000') H('4000') H('0000') H('0000')];
fb.wPrimary    = [0 11 0 0];
fb.cValGain    = [H('4220') H('B911') H('9F5D')];
fb.wGain       = [9 9 9];
fb.cValOffset  = [H('B714') H('5C35') H('A3CE')];
fb.wOffset     = [6 6 6];
fb.primary = decode_coef(fb.cValPrimary, fb.wPrimary, 'primary');
fb.gain    = decode_coef(fb.cValGain,    fb.wGain,    'comp');
fb.offset  = decode_coef(fb.cValOffset,  fb.wOffset,  'comp');
fb.compSrcRaw  = 0x28;  % 补偿温度变量 = 0x28 调理后温度计数 (非原始 ADC 0x02/0x03)
fb.sentCnt     = [1 4088];
fb.sentDeg     = [-73.025 437.85];
fb.physPerUnit = 100;   % out_norm × 100 = bar
fb.unit        = 'bar';
fb.outMax      = 16352; % br1_norm 削顶值 (108% * 0x2A 目标)
fb.opMax       = 32767;

% ---------------- 通道 2: 半桥压力 HB Pressure --------------------------
hb = struct();
hb.name      = 'HB Pressure';
hb.kind      = 'bridge';
hb.rawAddr   = 0x00;
hb.azAddr    = 0x0E;    % HB_AZ (表23 0x0E FS_BRSCM_AZ; 0x0F 为 FS_BRSCM_n 第二次半桥测量)
hb.opAddr    = 0x15;
hb.calAddr   = 0x2C;
hb.fcAddr    = 0x79;
hb.cValPrimary = [H('0000') H('4000') H('0000') H('0000')];
hb.wPrimary    = [0 11 0 0];
hb.cValGain    = [H('487C') H('0000') H('0000')];
hb.wGain       = [9 0 0];
hb.cValOffset  = [H('9239') H('0000') H('0000')];
hb.wOffset     = [7 0 0];
hb.primary = decode_coef(hb.cValPrimary, hb.wPrimary, 'primary');
hb.gain    = decode_coef(hb.cValGain,    hb.wGain,    'comp');
hb.offset  = decode_coef(hb.cValOffset,  hb.wOffset,  'comp');
hb.compSrcRaw  = 0x28;
hb.sentCnt     = [1 4088];
hb.sentDeg     = [-73.025 437.85];
hb.physPerUnit = 100;
hb.unit        = 'bar';
hb.outMax      = 16352;

% ---------------- 通道 3: 内部温度 Ic Temp -----------------------------
it = struct();
it.name      = 'Ic Temp';
it.kind      = 'temp';
it.rawAddr   = 0x02;    % PTAT raw (表23 0x02 MeasRslt2)
it.calAddr   = 0x23;    % T_int (表23 0x23)
it.cValPrimary = [H('B219') H('3E76') H('0000')];
it.wPrimary    = [9 12 0];
it.primary     = decode_coef(it.cValPrimary, it.wPrimary, 'temp');
it.sentCnt     = [1 4088];
it.sentDeg     = [-55 200];          % XML CalChannel Ic Temp sentDeg1/sentDeg2
it.physPerUnit = 100;   % out_norm × 100 = SENT 归一化百分比 (非 °C)
it.unit        = 'degC';

% ---------------- 通道 4: 外部温度 Ext Temp ----------------------------
et = struct();
et.name      = 'Ext Temp';
et.kind      = 'temp';
et.rawAddr   = 0x03;    % T_EXT1 raw (表23 0x03 MeasRslt3)
et.calAddr   = 0x25;    % T_ext (表23 0x25)
et.cValPrimary = [H('5E2B') H('9977') H('8F38')];
et.wPrimary    = [9 10 8];
et.primary     = decode_coef(et.cValPrimary, et.wPrimary, 'temp');
et.sentCnt     = [1 4088];
et.sentDeg     = [-73 438];          % XML CalChannel Ext Temp sentDeg1/sentDeg2 (斜率 8 counts/°C)
et.physPerUnit = 100;   % out_norm × 100 = SENT 归一化百分比 (非 °C)
et.unit        = 'degC';

cfg.channels = struct('FB', fb, 'HB', hb, 'IcT', it, 'ExtT', et);
cfg.order = {'FB','HB','IcT','ExtT'};

% ---------------- 标定数据 (用于自检/演示) -----------------------------
cal = struct();
cal.fb.praw   = [8026 26058 17072; 9002 28482 0; 6108 21142 0];
cal.fb.tcomp  = [6320 3348 12381];   % 0x28 补偿温度计数 (调理后温度 out*2^15), 非 0x02 ADC 原始值
cal.fb.target = [2.355957 47.558594 24.963379];
cal.fb.valid  = [true true true; true true false; true true false];
cal.ic.raw    = [21846 19172 13205];
cal.ic.target = [-19.999986 25.000038 119.999864]; % °C (XML p1..p3 13.719751/31.328044/68.501019 是归一化百分比，按 IcT 温标 −55…200 折算)
cal.ic.xmlPrimary = [1.403564453125 -1.605224609375 -0.4414215087890625]; % XML IcT 标定系数（与该组 Targets 配套；实时通道 it.primary 已按真板 Data0 系数）
cal.ex.raw    = [21846 19172 13205];
cal.ex.target = [-20.012967 24.976028 119.952791]; % °C (XML p1..p3 10.373444/19.160357/37.710506 是归一化百分比，按 ExtT 温标 −73…438 折算)
cfg.calib = cal;

cfg.notes = struct( ...
    'formula', 'ADC: Z=2^15*[(VIN/VSENS)*aPGA+rsADC]', ...
    'chain',   't=T_comp/2^15 (T_comp=0x28 调理后温度计数); O=O0+O1t+O2t^2; G=G0+G1t+G2t^2; Y=(p+O)/G; Z=Y/2; out=C0+C1Z+C2Z^2+C3Z^3', ...
    'lsb',     'FB_OP=round(out*2^15); SENT_FC1=min(floor(FB_OP/4),4088); phys=out*100 bar');

end

% =====================================================================
function c = decode_coef(cVal, w, kind)
% 与 zssc4169_decodecoef 相同的解码规则:
%   primary : Ck = s16(cVal) * 2^(w - 24 - k)     k=0..3
%   comp/temp: Ck = s16(cVal) * 2^(w - 24 - min(k,1)) k=0..2
cVal = double(cVal(:))';
w    = double(w(:))';
n    = numel(cVal);
switch lower(kind)
    case 'primary'
        E = [24 25 26 27];
    otherwise
        E = [24 25 25];
end
E = E(1:n);
u = mod(cVal, 65536);
s = u - 65536 .* (u >= 32768);
c = s .* pow2(w - E);
end
