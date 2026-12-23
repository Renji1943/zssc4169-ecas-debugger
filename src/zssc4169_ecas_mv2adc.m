function [Z, info] = zssc4169_ecas_mv2adc(vin_mV, adc)
%ZSSC4169_ECAS_MV2ADC  桥路差分电压(mV) -> ADC 原始值 Z (0..32767)
%
%   [Z, info] = zssc4169_ecas_mv2adc(vin_mV, adc)
%
%   vin_mV : 桥路差分输入电压 VIN = VBRP - VBRN, 单位 mV
%   adc    : cfg.adc (含 aPGA, rsADC, vsens_V)
%
%   数据手册 5.2 节 (DS_033):
%       VADC_IN = VIN * aPGA + rsADC * VSENS
%   ADC 以 VSENS(=VTOP-VBOT) 为比例基准, 16 位结果满度 2^15:
%       Z = 2^15 * VADC_IN / VSENS
%         = 2^15 * [ (VIN/VSENS)*aPGA + rsADC ]
%
%   说明:
%     * VIN 是差分电压(伏), 除以桥路激励 VSENS 后是比例值, 因此结果与
%       VSENS 绝对值无关(比例式测量)。
%     * VIN = 0 时 Z = 2^15 * rsADC (本配置 0.0625 -> 2048), 即量程平移。
%     * 本函数输出的 Z 不含 0x04 自动归零偏置; 芯片 0x01 FB_raw = round(Z) + FB_AZ。
%     * 有效窗口 0.05~0.95 VSENS (aPGA>100 时 0.10~0.90)。
%     * 本配置 aPGA=25.0, rsADC=0.0625 (Meas 页 0x207 = 0x8640:
%       bits[9:6]=9HEX -> 25.0, bits[5:4]=0HEX -> 0.0625)

if nargin < 2 || isempty(adc)
    cfg = zssc4169_ecas_config();
    adc = cfg.adc;
end

VIN     = vin_mV ./ 1000;                        % V
VADC_IN = VIN .* adc.aPGA + adc.rsADC .* adc.vsens_V;

Z = (2^15) .* (VADC_IN ./ adc.vsens_V);          % = 2^15*((VIN/VSENS)*aPGA+rsADC)

info = struct();
info.VIN_V     = VIN;
info.VADC_IN_V = VADC_IN;
info.norm      = Z ./ 2^15;                      % p = Z/2^15 (进入调理链)
info.inWindow  = (VADC_IN./adc.vsens_V >= 0.05) & (VADC_IN./adc.vsens_V <= 0.95);
info.aPGA      = adc.aPGA;
info.rsADC     = adc.rsADC;
info.vsens_V   = adc.vsens_V;
end
