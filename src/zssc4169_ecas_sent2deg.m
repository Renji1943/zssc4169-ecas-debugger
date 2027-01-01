function [degC, sentCnt, outNorm] = zssc4169_ecas_sent2deg(outVal, ch, isNorm)
%ZSSC4169_ECAS_SENT2DEG  温度调理输出计数 -> 物理温度 (°C)
%
%   [degC, sentCnt, outNorm] = zssc4169_ecas_sent2deg(outVal, ch)
%   [degC, sentCnt, outNorm] = zssc4169_ecas_sent2deg(outNorm, ch, true)
%
%   outVal  : 16-bit 调理输出计数 (0x23 T_int / 0x25 T_ext / 0x28 br1_T_comp)
%             或归一化输出 outNorm = outVal/2^15 (isNorm=true 时)
%   ch      : cfg.channels.IcT 或 cfg.channels.ExtT
%   degC    : 物理温度 (°C)
%   sentCnt : 对应 SENT 计数值 (1..4088) = outVal/8
%   outNorm : 归一化输出 = outVal/2^15 = sentCnt/4096
%
%   依据: ZSSC4169D-14 Calibration Configuration (X0122818 Rev.1.0) §4.2.1
%     Eq.8  ICTEMP[counts] = (4088-1)/(tmax-tmin)*(T-tmin) + 1
%     Eq.9  ICTEMP[%]      = ICTEMP[counts]*8/2^15   (= outNorm*100, 不是 °C)
%     Eq.10 br1_T_comp     = ICTEMP[counts]*8        (= outNorm*2^15)
%   本板 XML CalChannel DataSet (sentCnt 1..4088):
%     IcT : -55..200 °C  (T = -55 + (sentCnt-1)*255/4087)
%     ExtT: -73..438 °C  (T = -73 + (sentCnt-1)*511/4087)
%
%   注意: outNorm*100 只是 SENT 满量程百分比, 与 °C 之间差零点和比例; 不可直接当作 °C。

if nargin < 3 || isempty(isNorm)
    isNorm = false;
end
if ischar(ch) || (isnumeric(ch) && isscalar(ch))
    cfg = zssc4169_ecas_config();
    if isnumeric(ch) && ch == 1, ch = cfg.channels.IcT;
    elseif ischar(ch) && strcmpi(ch,'IcT'), ch = cfg.channels.IcT;
    else, ch = cfg.channels.ExtT;
    end
end

if isNorm
    outNorm = double(outVal);
else
    outNorm = double(outVal) ./ 32768;
end
sentCnt = outNorm .* 4096;
degC = ch.sentDeg(1) + (sentCnt - ch.sentCnt(1)) .* ...
      (ch.sentDeg(2) - ch.sentDeg(1)) ./ (ch.sentCnt(2) - ch.sentCnt(1));
end
