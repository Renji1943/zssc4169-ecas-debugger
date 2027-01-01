function [outNorm, degC, outRaw] = zssc4169_ecas_temp(traw, ch, normBits)
%ZSSC4169_ECAS_TEMP  温度通道调理 (Ic Temp / Ext Temp)
%
%   [outNorm, degC, outRaw] = zssc4169_ecas_temp(traw, ch)
%
%   traw    : 温度 ADC 原始值 (sint16, 0..32767 有效)
%   ch      : cfg.channels.IcT 或 cfg.channels.ExtT
%   outNorm : 归一化输出 (有符号), out_norm = sentCnt/4096 (SENT 归一化百分比/100)
%   degC    : 物理温度 (°C), 按手册 Eq.8 的 SENT 温标换算 (不是 outNorm*100)
%   outRaw  : 写回输出内存 0x23 / 0x25 的 16 位有符号值 = outNorm*2^15
%
%   公式 (ZSSC4169 数据手册 温度调理; 系数块地址见配置描述 表24 0x06D~0x075):
%       t   = traw / 2^15
%       out = C0 + C1*t + C2*t^2
%   系数解码: Ck = s16(cVal) * 2^(w - 24 - min(k,1))
%
%   注意: 本芯片 PTAT 原始值随温度升高而减小, 所以 C1 为负。

if nargin < 3 || isempty(normBits)
    normBits = 15;
end
if isnumeric(ch)
    cfg = zssc4169_ecas_config();
    if ch == 1
        ch = cfg.channels.IcT;
    else
        ch = cfg.channels.ExtT;
    end
end

t = s16(traw) ./ 2^normBits;
outNorm = polyv(ch.primary, t);
outRaw  = outNorm .* 2^normBits;
degC    = zssc4169_ecas_sent2deg(outNorm, ch, true);
end

function v = s16(u)
u = mod(double(u), 65536);
v = u - 65536 .* (u >= 32768);
end

function y = polyv(c, x)
c = c(:);
y = zeros(size(x));
y(:) = c(end);
for k = numel(c)-1:-1:1
    y = y .* x + c(k);
end
end
