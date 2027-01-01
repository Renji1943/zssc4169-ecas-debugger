function D = zssc4169_ecas_calibeval(it, getWord, cfg)
%ZSSC4169_ECAS_CALIBEVAL  校准配置项 -> 中间值 / 中间寄存器解码  v1.0
%
%   D = zssc4169_ecas_calibeval(item, getWord, cfg)
%
%   输入:
%     item     : zssc4169_ecas_calibdefs 的单个配置项 struct
%     getWord  : 函数句柄 getWord(addr) -> 该 flat 地址的 16-bit 字 (无则 NaN)
%     cfg      : zssc4169_ecas_config() (增益/量程码表)
%
%   输出 D struct:
%     .hasVal  该项是否有可读数值
%     .dec     十进制原值 (无则 NaN)
%     .hex     十六进制原值 (无则 '—')
%     .hexAll  涉及的全部寄存器的 16-bit 字 (多字系数块用空格分隔; 单字项为空)
%     .mid     中间值/解码说明 (多行文本)
%     .midNum  中间数值 (标量; 无则 NaN)  —— 供表格显示
%     .midUnit 中间值单位
%
%   解码规则 (依据 2018 配置描述手册):
%     gain   : [9:6] 码 -> cfg.adc.gainTable (2HEX=2.08 … FHEX=200)
%     rngsh  : [5:4] 码 -> cfg.adc.rngTable (0HEX=0.0625 … 3HEX=0.5)
%     系数块 : Ck = s16(c_k) * 2^(w_k - E_k), E = [24 25 25]
%     共模   : ao=2^-15*c_o0, bo=2^(-40+w_o1)*c_o1, co=2^(-25+w_o2)*c_o2, do=2^(-9+w_o3)*c_o3
%              ag=2^-15*c_g0, bg=2^(-40+w_g1)*c_g1, cg=2^(-25+w_g2)*c_g2, dg=2^(-9+w_g3)*c_g3

D = struct('hasVal', false, 'dec', NaN, 'hex', '—', 'hexAll', '', 'mid', '', 'midNum', NaN, 'midUnit', '', 'midShort', '');

if it.addr == 0
    % 无地址的固定项 (如 PTAT 任务)
    D.mid = it.desc;
    D.midShort = '固定项';
    return;
end

v = getWord(it.addr);
if isempty(v) || (isnumeric(v) && (isnan(v) || ~isfinite(v)))
    D.mid = '未读取';
    D.midShort = '—';
    return;
end
v = mod(round(double(v)), 65536);
D.hasVal = true;
D.dec    = v;
D.hex    = sprintf('0x%04X', v);
D.hexAll = multiHex(it, getWord);

switch it.kind
    case 'gain'
        code = bitand(bitshift(v, -it.lo), 2^(it.hi-it.lo+1)-1);
        g = cfg.adc.gainTable(code+1);
        if isnan(g)
            D.mid = sprintf('增益码 %dHEX 无效 (码 0/1 未定义)', code);
            D.midShort = '码无效';
        else
            D.midNum = g;  D.midUnit = '×';
            D.mid = sprintf('增益码 %dHEX → PGA 增益 %.2f (中间值 aPGA=%.2f)', code, g, g);
            D.midShort = sprintf('%.2f×', g);
        end
    case 'rngsh'
        code = bitand(bitshift(v, -it.lo), 2^(it.hi-it.lo+1)-1);
        rs = cfg.adc.rngTable(code+1);
        D.midNum = rs; D.midUnit = '×VSENS';
        D.mid = sprintf('量程码 %dHEX → rsADC %.4f (中间值 rsADC=%.4f)', code, rs, rs);
        D.midShort = sprintf('%.4f', rs);
    case 'hbref'
        R = zssc4169_ecas_hbref(v, cfg.adc.vsens_V);
        D.midNum = R.vRef; D.midUnit = 'V';
        D.mid = R.note;
        D.midShort = sprintf('%.2f%% → %.3f V', R.pct, R.vRef);
    case 'muxBr'
        code = bitand(bitshift(v, -it.lo), 2^(it.hi-it.lo+1)-1);
        D.midNum = code;
        D.mid = sprintf('输入选择码 %dHEX → %s', code, muxBrTxt(code));
        D.midShort = muxBrTxt(code);
    case 'muxHb'
        code = bitand(bitshift(v, -it.lo), 2^(it.hi-it.lo+1)-1);
        D.midNum = code;
        D.mid = sprintf('MUX/极性码 %dHEX → %s', code, muxHbTxt(code));
        D.midShort = muxHbTxt(code);
    case 'muxChk'
        code = bitand(bitshift(v, -it.lo), 2^(it.hi-it.lo+1)-1);
        D.midNum = code;
        D.mid = sprintf('连接检查 MUX-N 码 %dHEX (0=BR1P, 1=BR1N)', code);
        D.midShort = sprintf('码%d', code);
    case 'muxT'
        code = bitand(bitshift(v, -it.lo), 2^(it.hi-it.lo+1)-1);
        D.midNum = code;
        if code == 11, t = 'TS1 引脚 (二极管/RTD)';
        elseif code == 12, t = 'TS2 引脚 (二极管/RTD)';
        else, t = '保留码'; end
        D.mid = sprintf('传感器输入选择码 %dHEX → %s', code, t);
        D.midShort = t;
    case 'condSrc'
        code = bitand(bitshift(v, -it.lo), 2^(it.hi-it.lo+1)-1);
        D.midNum = code;
        if code == hex2dec('2E'), t = '片内 PTAT (0x23 T_int)';
        elseif code == hex2dec('30'), t = '外部温度传感器 (0x25 T_ext)';
        else, t = '未定义编码'; end
        D.mid = sprintf('CondTempSource=0x%03X → %s', code, t);
        D.midShort = t;
    case 'bit'
        b = bitand(bitshift(v, -it.lo), 1);
        D.midNum = b;
        D.mid = sprintf('位 %d = %d', it.lo, b);
        D.midShort = sprintf('位%d=%d', it.lo, b);
    case 'inAddr'
        code = bitand(bitshift(v, -it.lo), 2^(it.hi-it.lo+1)-1);
        D.midNum = code;
        D.mid = sprintf('输入任务地址 = 0x%03X (flat 地址)', code);
        D.midShort = sprintf('0x%03X', code);
    case 'limit'
        D.midNum = v;
        D.mid = sprintf('限值计数 = %d (0x%04X)', v, v);
        D.midShort = sprintf('%d', v);
    case 'polyN'
        D.midNum = v;
        D.mid = sprintf('多项式阶数 = %d', v);
        D.midShort = sprintf('%d', v);
    case 'polyW'
        [txt, wtxt] = decodePoly(it, getWord, [24 25 25]);
        D.mid = sprintf('权重字 %s ; %s', wtxt, txt);
        D.midShort = wtxt;
    case 'polyW4'
        [txt, wtxt] = decodePoly(it, getWord, [24 25 26 27]);
        D.mid = sprintf('权重字 %s ; %s', wtxt, txt);
        D.midShort = wtxt;
    case 'polyC'
        [dec, wtxt, dshort] = decodePoly(it, getWord, [24 25 25]);
        D.mid = sprintf('系数 %s ; 权重 %s', dec, wtxt);
        D.midShort = dshort;
    case 'polyC4'
        [dec, wtxt, dshort] = decodePoly(it, getWord, [24 25 26 27]);
        D.mid = sprintf('系数 %s ; 权重 %s', dec, wtxt);
        D.midShort = dshort;
    case 'coefO'
        [a,b,c,d, wtxt] = decodeBrscm(it, getWord, 'o');
        D.mid = sprintf('ao=%.6g bo=%.6g co=%.6g do=%.6g ; 权重 %s', a, b, c, d, wtxt);
        D.midNum = a;
        D.midShort = sprintf('ao=%.4g bo=%.4g co=%.4g do=%.4g', a, b, c, d);
    case 'coefO2'
        D.mid = sprintf('c_brscm_o2=0x%04X c_o1=0x%04X c_o0=0x%04X c_o3=0x%04X (ao=2^-15*c_o0 等)', ...
            wd(getWord, it.cAddrs(1)), wd(getWord, it.cAddrs(2)), ...
            wd(getWord, it.cAddrs(3)), wd(getWord, it.cAddrs(4)));
        D.midShort = sprintf('o0=%04X o1=%04X o2=%04X o3=%04X', ...
            wd(getWord, it.cAddrs(3)), wd(getWord, it.cAddrs(2)), ...
            wd(getWord, it.cAddrs(1)), wd(getWord, it.cAddrs(4)));
    case 'coefG'
        [a,b,c,d, wtxt] = decodeBrscm(it, getWord, 'g');
        D.mid = sprintf('ag=%.6g bg=%.6g cg=%.6g dg=%.6g ; 权重 %s', a, b, c, d, wtxt);
        D.midNum = a;
        D.midShort = sprintf('ag=%.4g bg=%.4g cg=%.4g dg=%.4g', a, b, c, d);
    case 'coefG2'
        D.mid = sprintf('c_brscm_g2=0x%04X c_g1=0x%04X c_g0=0x%04X c_g3=0x%04X (ag=2^-15*c_g0 等)', ...
            wd(getWord, it.cAddrs(1)), wd(getWord, it.cAddrs(2)), ...
            wd(getWord, it.cAddrs(3)), wd(getWord, it.cAddrs(4)));
        D.midShort = sprintf('g0=%04X g1=%04X g2=%04X g3=%04X', ...
            wd(getWord, it.cAddrs(3)), wd(getWord, it.cAddrs(2)), ...
            wd(getWord, it.cAddrs(1)), wd(getWord, it.cAddrs(4)));
    otherwise
        D.mid = it.desc;
        D.midShort = '—';
end
end

% ======================= 局部函数 =======================
function s = multiHex(it, getWord)
%MULTIHEX  汇总该项涉及的全部寄存器的 16-bit 字, 供表格逐字对比
%   系数块类配置项 (权重字 + n 个系数字) 必须整块显示, 只显示首字会漏掉关键系数
%   (例: c_brscm_o0 在 0x064, 若只显示 0x062 会误判为"没有校准值")
%   顺序: 权重字在前, 其后按 cAddrs 顺序 —— 与中间值列 C=[...] 的顺序一一对应
%   权重类项 (polyW/polyW4/coefO/coefG) 只显示权重字, 系数类项才展开全部系数字,
%   避免同一系数块在相邻两行重复显示同一串数字
isW = any(strcmp(it.kind, {'polyW','polyW4','coefO','coefG'}));
if isW
    seq = [];
    if isfield(it,'wAddr') && it.wAddr > 0, seq(end+1) = it.wAddr; end
    if isfield(it,'addr')  && it.addr  > 0 && ~any(seq == it.addr), seq(end+1) = it.addr; end
else
    seq = [];
    if isfield(it,'wAddr')  && it.wAddr  > 0, seq(end+1) = it.wAddr;  end
    if isfield(it,'cAddrs') && ~isempty(it.cAddrs), seq = [seq, it.cAddrs(:)']; end
    if isfield(it,'addr')   && it.addr   > 0 && ~any(seq == it.addr), seq(end+1) = it.addr; end
end
if numel(seq) < 2, s = ''; return; end   % 单字项沿用 D.hex
parts = cell(1, numel(seq));
for k = 1:numel(seq)
    x = getWord(seq(k));
    if isempty(x) || (isnumeric(x) && (isnan(x) || ~isfinite(x))), x = 0; end
    parts{k} = sprintf('0x%04X', mod(round(double(x)), 65536));
end
s = strjoin(parts, ' ');
end

function v = wd(getWord, addr)
%WD  读取一个 flat 地址的 16-bit 字 (NaN 视为 0)
v = getWord(addr);
if isnan(v), v = 0; end
v = mod(round(double(v)), 65536);
end

function s = muxBrTxt(code)
switch code
    case 0, s = 'BR1P';
    case 1, s = 'BR1N';
    otherwise, s = '保留码';
end
end

function s = muxHbTxt(code)
switch code
    case 0, s = 'BR1P';
    case 1, s = 'BR1N';
    case 4, s = '内部半桥参考 (VTOP-VBOT)/2';
    otherwise, s = '保留码';
end
end

function [txt, wtxt, decShort] = decodePoly(it, getWord, E)
%DECODEPOLY  系数块解码 (权重字 nibble + n 个系数字)
%   E = 指数基准向量: 温度/增益/失调 [24 25 25]; 线性化(主多项式) [24 25 26 27]
%   decShort = 表格用的紧凑系数串 (4 位有效数字), txt = 完整精度说明
ww = getWord(it.wAddr);
if isnan(ww), ww = 0; end
ww = mod(round(double(ww)), 65536);
n = numel(it.cAddrs);
if numel(E) < n, E = [E, repmat(E(end), 1, n-numel(E))]; end
w = zeros(1,n);
c = zeros(1,n);
for k = 0:n-1
    w(k+1) = bitand(bitshift(ww, -4*k), 15);
end
for k = 0:n-1
    cv = getWord(it.cAddrs(k+1));
    if isnan(cv), cv = 0; end
    cv = mod(round(double(cv)), 65536);
    if cv >= 32768, cv = cv - 65536; end
    c(k+1) = cv;
end
dec = c .* pow2(w - E(1:n));
txt = sprintf('C=[%s]', strtrim(sprintf('%.6g ', dec)));
decShort = sprintf('C=[%s]', strtrim(sprintf('%.4g ', dec)));
wtxt = sprintf('w=[%s]', strtrim(sprintf('%d ', w)));
end

function [aa, bb, cc, dd, wtxt] = decodeBrscm(it, getWord, kind)
%DECODEBRSCM  桥共模补偿系数解码 (手册 7.3.1.4)
ww = getWord(it.wAddr);
if isnan(ww), ww = 0; end
ww = mod(round(double(ww)), 65536);
w = zeros(1,4);
for k = 0:3
    w(k+1) = bitand(bitshift(ww, -4*k), 15);
end
cv = zeros(1,4);
for k = 1:4
    x = getWord(it.cAddrs(k));
    if isnan(x), x = 0; end
    x = mod(round(double(x)), 65536);
    if x >= 32768, x = x - 65536; end
    cv(k) = x;
end
% cAddrs 顺序: o2 o1 o0 o3  ->  c0=cv(3), c1=cv(2), c2=cv(1), c3=cv(4)
c0 = cv(3); c1 = cv(2); c2 = cv(1); c3 = cv(4);
if strcmp(kind, 'o')
    aa = 2^-15 * c0;
    bb = 2^(-40 + w(2)) * c1;
    cc = 2^(-25 + w(3)) * c2;
    dd = 2^(-9  + w(4)) * c3;
else
    aa = 2^-15 * c0;
    bb = 2^(-40 + w(2)) * c1;
    cc = 2^(-25 + w(3)) * c2;
    dd = 2^(-9  + w(4)) * c3;
end
wtxt = sprintf('[w0=%d w1=%d w2=%d w3=%d]', w(1), w(2), w(3), w(4));
end
