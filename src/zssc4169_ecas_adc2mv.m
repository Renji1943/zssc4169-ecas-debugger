function [vin_mV, VADC_IN] = zssc4169_ecas_adc2mv(Z, adc)
%ZSSC4169_ECAS_ADC2MV  ADC 原始值 -> 桥路差分电压(mV)  (mv2adc 的逆运算)
%
%   [vin_mV, VADC_IN] = zssc4169_ecas_adc2mv(Z, adc)
%
%   Z = 2^15 * [ (VIN/VSENS)*aPGA + rsADC ]
%   =>  VIN = (VSENS/aPGA) * ( Z/2^15 - rsADC )
%
%   vin_mV : 桥路差分电压 (mV)
%   VADC_IN: ADC 输入脚电压 (V)
%
%   注意: 若 Z 来自 0x01 FB_raw, 应先扣除 0x04 自动归零: adc2mv(FB_raw - FB_AZ, adc),
%         否则反推的 ΔV 会多出 FB_AZ/2^15 对应的偏置 (实板约 0.3 mV)。

if nargin < 2 || isempty(adc)
    cfg = zssc4169_ecas_config();
    adc = cfg.adc;
end

VADC_IN = adc.vsens_V .* (double(Z) ./ 2^15);    % 实际加在 ADC 输入端的电压
VIN     = (VADC_IN - adc.rsADC .* adc.vsens_V) ./ adc.aPGA;
vin_mV  = VIN .* 1000;
end
