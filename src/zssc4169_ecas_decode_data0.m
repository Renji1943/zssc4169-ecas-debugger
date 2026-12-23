function [cfgHw, info] = zssc4169_ecas_decode_data0(words, cfg)
%ZSSC4169_ECAS_DECODE_DATA0  v1.0 从实板 Data0 页解码标定系数, 重建运行 Config
%
%   [cfgHw, info] = zssc4169_ecas_decode_data0(words64, cfg)
%     words64 : 实板读回的 Data0 页 64 字 (NVM/Shadow 地址 0x040~0x07F)
%     cfg     : 基础配置 (默认 zssc4169_ecas_config()), 只替换各通道多项式系数
%     cfgHw   : 替换 FB/HB/IcT/ExtT 系数后的 Config (adc 等其它字段保持不变)
%     info    : 各系数块的解析明细 (order/weights/cVal/coef) 与校验标记 valid
%
%   Data0 系数块布局 (每块 = [阶数, 权重字, c(n-1), ..., c(1), c(0)]):
%     0x040 FB 失调 (order=2, 3 系数)   0x045 FB 增益 (order=2, 3 系数)
%     0x04A FB 线性化 (order=3, 4 系数)
%     0x050 HB 失调 (order=2, 3 系数)   0x055 HB 增益 (order=2, 3 系数)
%     0x05A HB 线性化 (order=3, 4 系数)
%     0x06C 片内温度 IcT (order=2, 3 系数)  0x071 外部温度 ExtT (order=2, 3 系数)
%   权重字低到高第 k 个 nibble (k=0..) = C_k 的权重; cVal 按高位在前存放 (c(n-1)..c0).
%   解码规则与 XML (cVal, weight) 相同:
%     primary : Ck = s16(c_k) * 2^(w_k - 24 - k)
%     comp/temp: Ck = s16(c_k) * 2^(w_k - E_k),  E = [24 25 25 25]
%
%   实板示例 (2026-12-18, COM3, NVM ID 0A68A3632920):
%     FB offset  w=0x0666  c=[B714 5C35 A3CE] -> [-0.071213, 0.045023, -0.045017]
%     FB gain    w=0x0999  c=[4220 B911 9F5D] -> [ 0.516602,-0.277084, -0.377487]
%     FB primary w=0x00B0  c=[0000 4000 0000 0000] -> out = Z (C1=1)
%     IcT        w=0x00C9  c=[B219 3E76 0000] -> [-0.608612, 1.951904, 0]
%     ExtT       w=0x08A9  c=[5E2B 9977 8F38] -> [ 0.735687,-0.801056, -0.220276]
%   (注意: 2026-12-22 实测核对 —— 三套 ECAS 产品 XML (20241024 / 250bar / PS200) 的
%     IcT 系数块与实板 Data0 完全一致, IcT/ExtT 系数三者相同;
%     全桥 FB 调理系数则每套文件/每片芯片都不同 (逐片校准), 须以芯片 Data0 为准.)

if nargin < 1 || isempty(words)
    error('zssc4169:badInput', 'zssc4169_ecas_decode_data0 需要 Data0 页 64 字');
end
if nargin < 2 || isempty(cfg)
    cfg = zssc4169_ecas_config();
end
if numel(words) < 64
    error('zssc4169:badInput', 'Data0 页应为 64 字, 实际 %d 字', numel(words));
end
w = double(words(:));
if any(isnan(w))
    error('zssc4169:badPage', 'Data0 页含 NaN (读取失败), 无法解码');
end

cfgHw = cfg;
info = struct();
info.valid = true;
info.blocks = struct();

% {字段名, 块起始地址, 系数个数, 解码类型, 目标通道/字段}
blk = { ...
    'fb_offset',  0x040, 3, 'comp',    'FB',      'offset';  ...
    'fb_gain',    0x045, 3, 'comp',    'FB',      'gain';    ...
    'fb_primary', 0x04A, 4, 'primary', 'FB',      'primary'; ...
    'hb_offset',  0x050, 3, 'comp',    'HB',      'offset';  ...
    'hb_gain',    0x055, 3, 'comp',    'HB',      'gain';    ...
    'hb_primary', 0x05A, 4, 'primary', 'HB',      'primary'; ...
    'ic_temp',    0x06C, 3, 'temp',    'IcT',     'primary'; ...
    'ext_temp',   0x071, 3, 'temp',    'ExtT',    'primary'};

Eprim = [24 25 26 27];
Ecomp = [24 25 25 25];

for b = 1:size(blk, 1)
    name = blk{b,1};  a = blk{b,2};  ncoef = blk{b,3};
    kind = blk{b,4};  ch = blk{b,5}; field = blk{b,6};
    r    = a - 0x040;                 % 页内 0 基偏移
    order = round(w(r+1));            % 块首字: 多项式阶数
    ww    = mod(round(w(r+2)), 65536);% 权重字
    ws    = zeros(1, ncoef);
    cv    = zeros(1, ncoef);          % cVal 按 C0..C(n-1) 排列
    sv    = zeros(1, ncoef);          % 有符号 cVal
    for k = 0:ncoef-1
        ws(k+1) = bitand(bitshift(ww, -4*k), 15);
        rawc = mod(round(w(r + 2 + ncoef - k)), 65536);   % c(n-1) ... c0
        cv(k+1) = rawc;
        if rawc >= 32768, sv(k+1) = rawc - 65536; else, sv(k+1) = rawc; end
    end
    if strcmp(kind, 'primary')
        dec = sv .* pow2(ws - Eprim(1:ncoef));
    else
        dec = sv .* pow2(ws - Ecomp(1:ncoef));
    end
    blkInfo = struct('addr', a, 'order', order, 'weights', ws, 'weightWord', ww, ...
                     'cVal', cv, 'cValSigned', sv, 'coef', dec);
    info.blocks.(name) = blkInfo;
    cfgHw.channels.(ch).(field) = dec;
    if any(~isfinite(dec)), info.valid = false; end
end

if info.valid
    zssc4169_ecas_log('data', 'D0', 'Data0 解码: FB O=[%.6f %.6f %.6f] G=[%.6f %.6f %.6f] P=[%.4g %.4g %.4g %.4g]', ...
        cfgHw.channels.FB.offset, cfgHw.channels.FB.gain, cfgHw.channels.FB.primary);
    zssc4169_ecas_log('data', 'D0', 'Data0 解码: HB O=[%.6f %.6f %.6f] G=[%.6f %.6f %.6f] P=[%.4g %.4g %.4g %.4g]', ...
        cfgHw.channels.HB.offset, cfgHw.channels.HB.gain, cfgHw.channels.HB.primary);
    zssc4169_ecas_log('data', 'D0', 'Data0 解码: IcT=[%.6f %.6f %.6f]  ExtT=[%.6f %.6f %.6f]', ...
        cfgHw.channels.IcT.primary, cfgHw.channels.ExtT.primary);
else
    zssc4169_ecas_log('warn', 'D0', 'Data0 解码结果含非有限值, 请检查 Data0 页读取是否正确');
end
end
