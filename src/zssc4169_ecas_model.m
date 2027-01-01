function R = zssc4169_ecas_model(varargin)
%ZSSC4169_ECAS_MODEL  ZSSC4169D-14 (ECAS 3.5M 配置) 完整信号链模型  v1.0
%
%   R = zssc4169_ecas_model('Vin_mV', 32.82, 'Temp_C', 25)
%   R = zssc4169_ecas_model('FB_raw', 8026, 'T_compRaw', 6320)
%   R = zssc4169_ecas_model('FB_raw', 2820, 'FB_AZ', 56, 'T_raw', 19244, ...
%                           'TempSource', 'ext', 'T_compRaw', 6202, 'HB_raw', 8512, 'HB_AZ', 8, 'Config', cfgHw)
%   R = zssc4169_ecas_model('Vin_mV', ..., 'Temp_C', 25)
%
%   输入 (Name-Value, 任选其一/全部可选, 有默认演示值)
%     'Vin_mV'  桥路差分电压 (mV)            -> 先算 ADC 原始值 FB_raw
%     'FB_raw'  直接给全桥 ADC 原始值        (优先于 Vin_mV)
%     'FB_AZ'   全桥自动归零值 (0x04 MeasRslt4) -> 调理输入 p=(FB_raw-FB_AZ)/2^15
%               (XML 离线算例默认 0; 实板回代时填 0x04, 可复现 FB_OP 到 ~1 LSB)
%               给 Vin_mV 时: FB_raw = round(mv2adc(Vin_mV)) + FB_AZ, 即 Vin_mV 是
%               已扣除 0x04 自动归零的真实桥路差分电压, p=(FB_raw-FB_AZ)/2^15=mv2adc(Vin_mV)/2^15
%     'HB_raw'  半桥原始值 (0x00)            -> 顺便算 HB_OP / FC2
%     'HB_AZ'   半桥自动归零值 (0x0E)        -> phb=(HB_raw-HB_AZ)/2^15 (默认 0)
%     'T_raw'   温度 ADC 原始值 traw -> 经所选温度通道多项式得 T_C, 再算 T_comp
%               ('TempSource'='ext' 时是 0x03 外部二极管原始值; 'int' 时是 0x02 片内 PTAT 原始值)
%     'TempSource' 温度通道选择: 'ext' = 外部温度 (0x03 -> ExtT -> 0x25, 本板实板用此通道)
%                                'int' = 片内温度 (0x02 -> IcT  -> 0x23, 默认, 兼容旧调用)
%     'Temp_C'  温度 (°C)                    -> 按所选通道反解 T_raw (T_raw 优先)
%     'T_compRaw' 补偿温度计数 (0x28, 调理后温度 out*2^15) -> 直接作 t 的分子
%               (标定回代时用, 优先于由 T_C 推导的默认值; 留空则 T_comp = round(T_outRaw))
%     'Config'  zssc4169_ecas_config() 结构 (可改 aPGA/rsADC 后传入)
%
%   输出 R 的字段 (完整数据链, 每一步都可画在 GUI 上):
%     --- AFE/ADC ---
%     R.Vin_mV     桥路差分电压 (mV) (真实桥路 VIN, 已扣除 0x04 自动归零)
%     R.VADC_IN    ADC 输入脚电压 (V) = VIN*aPGA + rsADC*VSENS (不含自动归零偏置)
%     R.FB_raw     ADC 原始值 (0x01, 含自动归零) = 2^15*[(VIN/VSENS)*aPGA+rsADC] + FB_AZ
%     R.FB_AZ      全桥自动归零偏置 (0x04 MeasRslt4, 输入参数 FB_AZ 回显; 手动 ΔV 默认 0)
%     R.FB_diff    FB 净计数 = FB_raw - FB_AZ (调理前扣除自动归零; p = FB_diff / 2^15)
%     R.p          (FB_raw - FB_AZ) / 2^15  (归一化桥路输入, 已扣 0x04 自动归零)
%     --- 温度 ---
%     R.T_raw      温度 ADC 原始值 traw (0x02 片内 PTAT / 0x03 外部 T_EXT1, 表23)
%     R.TempSource 温度通道 'ext'|'int' (本次计算所用补偿温度源)
%     R.T_C        温度 (°C) = SENT 温标反算 poly(所选通道, traw/2^15)  (ext->ExtT, int->IcT)
%     R.T_compRaw  温度补偿计数 (0x28) = round(T_outRaw) = 0x25(ext)/0x23(int) 调理后温度
%     R.t          T_compRaw / 2^15  (温度补偿变量 = SENT 归一化百分比/100, 不是 T_C/100)
%     R.T_outRaw   温度调理输出计数 (0x23 片内 / 0x25 外部) = out*2^15
%     --- 温度补偿 ---
%     R.offset     Offset(t) = O0 + O1*t + O2*t^2
%     R.gain       Gain(t)   = G0 + G1*t + G2*t^2
%     R.Y          (p + Offset)/Gain
%     R.Z          Y/2  (线性化多项式自变量)
%     --- 线性化/输出 ---
%     R.outNorm    C0 + C1*Z + C2*Z^2 + C3*Z^3  (归一化, 1.0 = 100 bar)
%     R.physBar    outNorm * 100  (bar)
%     R.FB_OP      0x11 br1_interm_lin = round(outNorm*2^15) 夹在 0..32767
%     R.br1_norm   0x2A br1_norm = min(FB_OP, 16352)
%     R.FC1        SENT FC1 = floor(br1_norm/4)  (0..4088)
%     R.FB_OP_float 未取整值
%     R.overRange  true 表示超过 100% FS(16352) 或低于 0
%     R.flagADC    raw 超出 [0, 32767]
%
%   公式汇总:
%     VIN            = 桥路差分电压 (V)
%     FB_raw         = 2^15 * [ (VIN/VSENS)*aPGA + rsADC ]       (VSENS=5V, aPGA=25.0, rsADC=0.0625)
%     p = (FB_raw - FB_AZ)/2^15   (FB_AZ=0x04 全桥自动归零; 真实 ΔV 由 p 反推: adc2mv(FB_raw-FB_AZ))
%     温度链: traw(0x03 外部 / 0x02 片内) -> out=poly(ExtT/IcT) -> T_C 按 SENT 温标 Eq.8 反算
%             -> T_comp(0x28) = round(out*2^15) (芯片由 NVM 0x16F CondTempSource 选择通道:
%                0x2E=片内 PTAT -> 0x23 ; 0x30=外部温度传感器 -> 0x25)
%     t = T_comp/2^15 = sentCnt/4096 (SENT 归一化百分比/100, 不是 T_C/100, 也不是原始 raw/2^15)
%     Offset(t)      = O0 + O1*t + O2*t^2
%     Gain(t)        = G0 + G1*t + G2*t^2
%     Y              = (p + Offset)/Gain,   Z = Y/2
%     out            = C0 + C1*Z + C2*Z^2 + C3*Z^3
%     FB_OP(0x11)    = out * 2^15     (14 bit 有效 0..16352 对应 0..100%FS)
%     SENT FC1 (0x7A)= FB_OP >> 2     (0..4088; FB_OP>16352 时仍为 4088 削顶)
%     物理压力       = out * 100 bar
%
%   验证: zssc4169_ecas_demo.m 用 ECAS 标定数据 7 点(3 温度)回代,
%         目标值最大误差 < 0.002 bar (仅为目标存储舍入)。

p_in = inputParser;
p_in.addParameter('Vin_mV', [], @(x)isnumeric(x)&&isscalar(x));
p_in.addParameter('FB_raw', [], @(x)isnumeric(x)&&isscalar(x));
p_in.addParameter('FB_AZ', 0, @(x)isnumeric(x)&&isscalar(x));
p_in.addParameter('T_raw',  [], @(x)isnumeric(x)&&isscalar(x));
p_in.addParameter('TempSource', 'int', @(x)(ischar(x)&&any(strcmpi(x,{'int','ext'})))||(isstring(x)&&isscalar(x)));
p_in.addParameter('Temp_C', [], @(x)isnumeric(x)&&isscalar(x));
p_in.addParameter('T_compRaw', [], @(x)isnumeric(x)&&isscalar(x));
p_in.addParameter('Config', [], @(x)isempty(x)||isstruct(x));
p_in.addParameter('HB_raw', [], @(x)isnumeric(x)&&isscalar(x));
p_in.addParameter('HB_AZ', 0, @(x)isnumeric(x)&&isscalar(x));
p_in.parse(varargin{:});
o = p_in.Results;

cfg = o.Config;
if isempty(cfg), cfg = zssc4169_ecas_config(); end
fb  = cfg.channels.FB;
nb  = cfg.normBits;

% ---------------- 温度通道选择 (补偿温度源) ----------------
tempSrc = lower(char(o.TempSource));
if strcmp(tempSrc, 'ext')
    tch  = cfg.channels.ExtT;           % 外部二极管: 0x03 -> ExtT -> 0x25
    ttag = '外部温度(ExtT)';
else
    tch  = cfg.channels.IcT;            % 片内 PTAT: 0x02 -> IcT -> 0x23
    ttag = '片内温度(IcT)';
end

% ---------------- 温度输入 ----------------
if isempty(o.T_raw) && isempty(o.Temp_C)
    o.Temp_C = 25;                      % 默认 25 degC
end
if ~isempty(o.T_raw)
    Tra = double(o.T_raw);
else
    [Tra, ok] = zssc4169_ecas_temp_inv(o.Temp_C, tch, nb);
    if ~ok
        error('zssc4169:tempRange', 'Temp_C=%g 超出%s可表示范围', o.Temp_C, ttag);
    end
end
% ---------------- 桥路 ADC 输入 ----------------
if isempty(o.FB_raw)
    if isempty(o.Vin_mV)
        o.Vin_mV = 32.818;              % 默认: 25 degC 下对应 out≈2.36 bar (FB_OP≈774, FC1≈193); aPGA=25
    end
    [Zadc, adcInfo] = zssc4169_ecas_mv2adc(o.Vin_mV, cfg.adc);
    FBrawF = Zadc + double(o.FB_AZ);      % 0x01 原始 ADC 含 0x04 自动归零偏置
    adcInfo.norm = FBrawF/2^nb;
else
    FBrawF = double(o.FB_raw);
end
FBraw = round(FBrawF);
if ~isempty(o.FB_raw)
    % 真实桥路差分电压须先扣除 0x04 自动归零 (p=(FB_raw-FB_AZ)/2^15)
    [vin_mV, VADC_IN] = zssc4169_ecas_adc2mv(FBraw - double(o.FB_AZ), cfg.adc);
    adcInfo = struct('VIN_V', vin_mV/1000, 'VADC_IN_V', VADC_IN, ...
                     'norm', (FBraw - double(o.FB_AZ))/2^nb, 'inWindow', true, ...
                     'aPGA', cfg.adc.aPGA, 'rsADC', cfg.adc.rsADC, ...
                     'vsens_V', cfg.adc.vsens_V);
    o.Vin_mV = vin_mV;
end
FBraw = min(max(FBraw, -32768), 32767);
p = (FBraw - double(o.FB_AZ)) ./ 2^nb;

% ---------------- 温度通道调理 ----------------
[Tnorm, T_C, T_outRaw] = zssc4169_ecas_temp(Tra, tch, nb);
if isempty(o.T_compRaw)
    Tcomp = round(T_outRaw);                % 0x28 = 调理后温度计数 (0x25/0x23 同量纲)
else
    Tcomp = double(o.T_compRaw);
end
t = Tcomp ./ 2^nb;

% ---------------- 压力调理链 ----------------
R = struct();
R.channel   = fb.name;
R.Vin_mV    = o.Vin_mV;
R.VADC_IN   = adcInfo.VADC_IN_V;
R.aPGA      = cfg.adc.aPGA;
R.rsADC     = cfg.adc.rsADC;
R.VSENS     = cfg.adc.vsens_V;
R.FB_raw    = FBraw;
R.FB_raw_float = FBrawF;
R.FB_AZ     = double(o.FB_AZ);
R.FB_diff   = FBraw - double(o.FB_AZ);   % 净计数: 调理前先扣 0x04 自动归零
R.p         = p;
R.TempSource = tempSrc;
R.T_raw     = Tra;
R.T_compRaw = Tcomp;
R.t         = t;
R.T_C       = T_C;
R.T_norm    = Tnorm;
R.T_outRaw  = T_outRaw;
R.offset    = polyv(fb.offset, t);
R.gain      = polyv(fb.gain,   t);
R.Y         = (p + R.offset) ./ R.gain;
R.Z         = R.Y ./ 2;
R.outNorm   = polyv(fb.primary, R.Z);
R.physBar   = R.outNorm .* fb.physPerUnit;
R.FB_OP_float = R.outNorm .* 2^nb;
R.FB_OP     = min(max(round(R.FB_OP_float), 0), fb.opMax);
R.br1_norm  = min(R.FB_OP, fb.outMax);
R.FC1       = min(floor(R.br1_norm ./ 4), 4088);
R.overRange = (R.FB_OP_float > fb.outMax) || (R.FB_OP_float < 0);
R.flagADC   = (FBrawF < 0) || (FBrawF > 32767);
R.unit      = fb.unit;
R.cfg       = cfg;

% 如果给了 HB 原始值, 顺便算 FC2 (半桥通道)
if ~isempty(o.HB_raw)
    hb = cfg.channels.HB;
    phb = (double(o.HB_raw) - double(o.HB_AZ))./2^nb;
    R.HB_AZ = double(o.HB_AZ);
    Ohb = polyv(hb.offset, t);
    Ghb = polyv(hb.gain, t);
    Yhb = (phb + Ohb)./Ghb;
    outH = polyv(hb.primary, Yhb./2);
    R.HB_OP = min(max(round(outH*2^nb), 0), 32767);
    R.br2_norm = min(R.HB_OP, hb.outMax);
    R.FC2 = min(floor(R.br2_norm/4), 4088);
else
    R.HB_OP = NaN; R.FC2 = NaN; R.br2_norm = NaN;
end
end

function y = polyv(c, x)
c = c(:);
y = zeros(size(x));
y(:) = c(end);
for k = numel(c)-1:-1:1
    y = y .* x + c(k);
end
end
