function R = zssc4169_ecas_hbref(arg, vsens_V)
%ZSSC4169_ECAS_HBREF  半桥参考电压 (AFEDAC / Table 3) 解码与查表  v3.1
%
%   R = zssc4169_ecas_hbref(word)            从 NVM/Shadow 0x249 的 16-bit 字解码
%   R = zssc4169_ecas_hbref(word, vsens_V)   并换算到伏特 (默认 vsens_V = 5.0 V)
%   R = zssc4169_ecas_hbref('49.90')         从百分比反查 (RngSel, N, P)
%   T = zssc4169_ecas_hbref('table')         返回手册 Table 3 全表 [pct, rngSel, nVal, pVal]
%
%   手册依据: ZSSC4169 - 0500 -14 Config-Descript (2018-01-19)
%     §3.3 / Table 3 "Half-Bridge Reference Trimming":
%       半桥内部参考电位标称 (VTOP-VBOT)/2，可由电阻 DAC 在桥路供电 (5,95)% 内微调；
%       参考百分比由 AfedacSet3 (NVM/Shadow 0x249, AppCfg 页) 的三位域决定:
%         bits 12:10  AfedacSet3AfedacRngSel
%         bits  9:5   AfedacSet3AfedacNVal
%         bits  4:0   AfedacSet3AfedacPVal
%         bits 15:13  Reserved (0)
%       本板 0x249 = 0x1DEF (7663) = (7<<10)|(15<<5)|15 -> 49.90% 桥路供电。
%     §7.3.1.2: VAFEDACP = 半桥测量的反电压，由内部 DAC 产生:
%       VAFEDACP = pct/100 * (VTOP - VBOT),  VTOP-VBOT 即桥路激励 VSENS。
%     §3.2/3.3: VREF = VTOP - VBOT (比例式基准)。
%
%   输出 R 字段:
%     .word     16-bit 原始字 (uint16 double)
%     .rngSel   bits 12:10
%     .nVal     bits 9:5
%     .pVal     bits 4:0
%     .pct      半桥参考占桥路供电的百分比 (%)
%     .vBridge  桥路激励电压 (V, 默认 5.0 V)
%     .vRef     半桥参考电压 VAFEDACP (V) = pct/100 * vBridge
%     .vNom     标称半桥参考 (VTOP-VBOT)/2 (V)
%     .tableHit 是否精确命中 Table 3 (1/0)
%     .note     中文解读

if nargin < 2 || isempty(vsens_V), vsens_V = 5.0; end
if ischar(arg) || isstring(arg)
    s = char(arg);
    if strcmpi(s, 'table')
        R = hbref_table();
        return;
    end
    pct = str2double(strrep(s, '%', ''));
    T = hbref_table();
    [d, k] = min(abs(T(:,1) - pct));
    if d <= 0.011
        R = decodeWord(T(k,1), T(k,2), T(k,3), T(k,4), vsens_V, true);
    else
        R = struct('word', NaN, 'rngSel', NaN, 'nVal', NaN, 'pVal', NaN, ...
            'pct', pct, 'vBridge', vsens_V, 'vRef', pct/100*vsens_V, ...
            'vNom', vsens_V/2, 'tableHit', false, ...
            'note', sprintf('%.2f%% 不在 Table 3 离散档位内 (最近档 %.2f%%)', pct, T(k,1)));
    end
    return;
end
w = mod(round(double(arg)), 65536);
rngSel = bitand(bitshift(w, -10), 7);
nVal   = bitand(bitshift(w,  -5), 31);
pVal   = bitand(w, 31);
T = hbref_table();
k = find(T(:,2) == rngSel & T(:,3) == nVal & T(:,4) == pVal, 1);
if ~isempty(k)
    R = decodeWord(w, rngSel, nVal, pVal, vsens_V, true);
    R.pct = T(k,1);
    R.vRef = R.pct/100 * vsens_V;
    R.note = sprintf('AfedacSet3 RngSel=%d, N=%d, P=%d → Table 3 半桥参考 %.2f%% × VSENS %.2f V = %.4f V (VAFEDACP)', ...
        rngSel, nVal, pVal, R.pct, vsens_V, R.vRef);
else
    R = decodeWord(w, rngSel, nVal, pVal, vsens_V, false);
    R.note = sprintf('AfedacSet3 RngSel=%d, N=%d, P=%d (Table 3 未列此组合, 按 N/P 估算 %.2f%%)', ...
        rngSel, nVal, pVal, R.pct);
end
end

function R = decodeWord(w, rngSel, nVal, pVal, vsens_V, hit)
% 表外组合的估算公式: Table 3 中 N=P，每档约 3.09% / RngSel 步进 8 档
% 取同 RngSel 的行做线性插值，保证表外也给出合理近似值并标注 tableHit=0
T = hbref_table();
if hit
    pct = T(T(:,2)==rngSel & T(:,3)==nVal & T(:,4)==pVal, 1);
    pct = pct(1);
else
    sub = T(T(:,2) == rngSel, :);
    if isempty(sub), sub = T; end
    pct = interp1(sub(:,3), sub(:,1), (nVal+pVal)/2, 'linear', 'extrap');
    pct = min(max(pct, 0), 100);
end
R = struct('word', w, 'rngSel', rngSel, 'nVal', nVal, 'pVal', pVal, ...
    'pct', pct, 'vBridge', vsens_V, 'vRef', pct/100*vsens_V, ...
    'vNom', vsens_V/2, 'tableHit', hit, 'note', '');
end

function T = hbref_table()
% Table 3 离散档位 [pct(%), RngSel, N, P]，共 127 项，按 (RngSel,N,P) 排序
% 来源: ZSSC4169 - 0500 -14 Config-Descript 2018-01-19 Table 3 (PDF 文本提取)
T = [ ...
    5.18 0 1 1   8.27 0 2 2  11.36 0 3 3  14.45 0 4 4
   17.54 0 5 5  20.64 0 6 6  23.73 0 7 7  26.82 0 8 8
   29.91 0 9 9  33.00 0 10 10  36.09 0 11 11  39.18 0 12 12
   42.27 0 13 13  45.36 0 14 14  48.45 0 15 15  10.61 1 0 0
   13.15 1 1 1  15.69 1 2 2  18.23 1 3 3  20.77 1 4 4
   23.31 1 5 5  25.86 1 6 6  28.40 1 7 7  30.94 1 8 8
   33.48 1 9 9  36.02 1 10 10  38.56 1 11 11  41.10 1 12 12
   43.65 1 13 13  46.19 1 14 14  48.73 1 15 15  17.82 2 0 0
   19.90 2 1 1  21.97 2 2 2  24.05 2 3 3  26.13 2 4 4
   28.20 2 5 5  30.28 2 6 6  32.35 2 7 7  34.43 2 8 8
   36.51 2 9 9  38.58 2 10 10  40.66 2 11 11  42.73 2 12 12
   44.81 2 13 13  46.89 2 14 14  48.96 2 15 15  24.18 3 0 0
   25.84 3 1 1  27.51 3 2 2  29.18 3 3 3  30.84 3 4 4
   32.51 3 5 5  34.17 3 6 6  35.84 3 7 7  37.51 3 8 8
   39.17 3 9 9  40.84 3 10 10  42.50 3 11 11  44.17 3 12 12
   45.84 3 13 13  47.50 3 14 14  49.17 3 15 15  30.01 4 0 0
   32.59 4 2 2  33.88 4 3 3  35.17 4 4 4  36.46 4 5 5
   37.75 4 6 6  39.04 4 7 7  40.33 4 8 8  41.62 4 9 9
   42.91 4 10 10  44.20 4 11 11  45.49 4 12 12  46.78 4 13 13
   48.07 4 14 14  49.36 4 15 15  35.57 5 0 0  36.50 5 1 1
   37.43 5 2 2  38.37 5 3 3  39.30 5 4 4  40.23 5 5 5
   42.09 5 7 7  43.02 5 8 8  43.95 5 9 9  44.88 5 10 10
   45.81 5 11 11  46.74 5 12 12  47.67 5 13 13  48.60 5 14 14
   49.53 5 15 15  41.13 6 0 0  41.70 6 1 1  42.27 6 2 2
   42.85 6 3 3  43.42 6 4 4  43.99 6 5 5  44.56 6 6 6
   45.14 6 7 7  45.71 6 8 8  46.28 6 9 9  46.85 6 10 10
   47.42 6 11 11  48.00 6 12 12  48.57 6 13 13  49.14 6 14 14
   49.71 6 15 15  50.29 6 16 16  46.93 7 0 0  47.32 7 2 2
   47.52 7 3 3  47.72 7 4 4  47.92 7 5 5  48.12 7 6 6
   48.31 7 7 7  48.51 7 8 8  48.71 7 9 9  48.91 7 10 10
   49.11 7 11 11  49.31 7 12 12  49.50 7 13 13  49.70 7 14 14
   49.90 7 15 15  50.10 7 16 16  50.30 7 17 17  NaN NaN NaN NaN];
T = reshape(T.', 4, 4, []);             % 4 x 4 x 32: [pct,rng,n,p; 组; 行]
T = reshape(permute(T, [1 3 2]), 4, [])';  % 128 x 4
T = T(~isnan(T(:,1)), :);
T = sortrows(T, [2 3 4]);
end
