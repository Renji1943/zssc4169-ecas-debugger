function [traw, ok] = zssc4169_ecas_temp_inv(degC, ch, normBits)
%ZSSC4169_ECAS_TEMP_INV  温度(degC) -> 温度 ADC 原始值 traw (反解二次多项式)
%
%   [traw, ok] = zssc4169_ecas_temp_inv(degC, ch)
%
%   out_norm = C0 + C1*t + C2*t^2 = sentCnt/4096,  t = traw/2^15
%   sentCnt 按手册 Eq.8 的 SENT 温标由 degC 换算 (不是 degC/100*4096):
%     sentCnt = cnt1 + (degC - tmin)/(tmax - tmin)*(cnt2 - cnt1)
%   解二次方程 C2*t^2 + C1*t + (C0 - target) = 0, 取 t 在 [0, 2) 内的根。
%   若 degC 超出该通道温度范围则 ok=false, traw=NaN。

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

C = ch.primary;
sentCnt = ch.sentCnt(1) + (degC - ch.sentDeg(1)) ./ ...
          (ch.sentDeg(2) - ch.sentDeg(1)) .* (ch.sentCnt(2) - ch.sentCnt(1));
target = sentCnt ./ 4096;

traw = NaN(size(degC));
ok   = false(size(degC));

if numel(C) >= 3 && abs(C(3)) > 1e-12
    r = roots([C(3), C(2), C(1)-target]);
elseif numel(C) >= 2
    r = (target - C(1)) / C(2);
else
    r = [];
end

% 取落在 [0, 2) 的实根; 若多个, 取最接近 [0,1] 的
cand = real(r(abs(imag(r)) < 1e-9));
cand = cand(cand >= 0 & cand < 2.0);
if isempty(cand)
    return;
end
% 优先 [0,1]
c1 = cand(cand >= 0 & cand <= 1.0);
if ~isempty(c1)
    t = min(c1);
else
    t = min(cand);
end
traw = round(t .* 2^normBits);
ok = true;
end
