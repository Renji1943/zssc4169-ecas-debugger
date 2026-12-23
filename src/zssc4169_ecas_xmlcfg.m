function X = zssc4169_ecas_xmlcfg(xmlPath)
%ZSSC4169_ECAS_XMLCFG  解析 ECAS 产品 XML 的 <MemoryMap><Pages> -> 芯片地址视图  v1.0
%
%   X = zssc4169_ecas_xmlcfg(xmlPath)
%
%   输出:
%     X.ok          解析成功 (logical)
%     X.err         错误说明 (ok=false 时)
%     X.file        文件绝对路径
%     X.name        文件名
%     X.productCode XML 根元素 productCode (如 0x69D0)
%     X.pageNames   {1xN} 解析到的页名
%     X.nvm(1x1024) 芯片 NVM flat 地址 0x000~0x3FF 的配置默认值 (NaN = 该 XML 无此页)
%     X.out(1x128)  RAM 输出内存 0x00~0x7F 的配置默认值 (Out0 -> 0x00~0x3F, Out1 -> 0x40~0x7F)
%     X.outHasSample  true = XML 的 Out0 页含实测样本 (该区默认值可与芯片实测值对比)
%
%   地址口径: ZSSC4169 - 0500 -14 Config-Descript 配置描述手册 (2018-01-19) Table 23-27
%     Out1 0x000 | Data0 0x040 | Data1 0x080 | Data2 0x0C0 | Data3 0x100 |
%     Data4 0x140 | Data5 0x180 | Cond0 0x1C0 | Meas  0x200 | AppCfg 0x240 |
%     ManufB 0x280 | User0 0x2C0 | User1 0x300 | User2 0x340 | User3 0x380 | ManufA 0x3C0
%     (XML 的 Out0 页只存在于 Shadow RAM 0x000~0x03F, 芯片 NVM 同地址是 Out1)
%
%   取页规则: 只取 <MemoryMap><Pages> 段 —— 该段即"写入芯片的内存内容"。
%     不取 <Configuration><Pages> 段 (GUI 的"配置"视图, 与实际写入值存在差异:
%     实测 PS200 / 20241024 / 250bar 三份文件 Out1 差 33~43 字、Data0 差 20~28 字、
%     Meas 差 8 字、AppCfg 差 9~10 字)。
%     核对: <MemoryMap><Pages> 与实板 memDump-ecas-normal.ini 逐字 64/64 全等。
%
%   字节序: XML 的 base64 字节为小端(低字节在前), 解出后按 16-bit 小端装配
%     (b0 + 256*b1), 与瑞萨 GUI 表、MATLAB 52 26 读取结果一致, 不要再 swapbytes。

X = struct('ok', false, 'err', '', 'file', '', 'name', '', ...
    'productCode', '', 'pageNames', {{}}, 'nvm', nan(1, 1024), 'out', nan(1, 128), ...
    'outHasSample', false);

if nargin < 1 || isempty(xmlPath)
    X.err = '未指定 XML 路径';
    return;
end
if ~ischar(xmlPath) && ~isstring(xmlPath)
    X.err = 'XML 路径必须是字符向量';
    return;
end
if ~exist(xmlPath, 'file')
    X.err = sprintf('文件不存在: %s', char(xmlPath));
    return;
end

try
    txt = fileread(xmlPath);
catch ME
    X.err = sprintf('读取失败: %s', ME.message);
    return;
end

% ---------------- 根元素 productCode ----------------
m = regexp(txt, '<ZSSC[0-9A-Za-z]*[^>]*productCode\s*=\s*"([0-9A-Fa-fxX]+)"', ...
    'tokens', 'once');
if ~isempty(m)
    X.productCode = m{1};
end

% ---------------- <MemoryMap><Pages> 段 ----------------
iMM = strfind(txt, '<MemoryMap>');
jPE = strfind(txt, '</Pages>');
if isempty(iMM) || isempty(jPE)
    X.err = '未找到 <MemoryMap>/<Pages> 段';
    return;
end
iMM = iMM(1);
jPE = jPE(jPE > iMM);
if isempty(jPE)
    X.err = '未找到 <Pages> 结束标签';
    return;
end
blk = txt(iMM:jPE(1));

tok = regexp(blk, '<([A-Za-z0-9_]+)\s+data\s*=\s*"([A-Za-z0-9+/=]+)"', 'tokens');
if isempty(tok)
    X.err = '<Pages> 段内未找到 data 属性';
    return;
end

% ---------------- 页名 -> 芯片 flat 基址 ----------------
%   注意: MATLAB 的十六进制字面量 0x40 会被解析成 uint8 / 0x3C0 解析成 uint16,
%   与 double 混用做冒号运算会报 "冒号操作数必须均为同一类型"。
%   故这里一律写十进制 double。
baseMap = containers.Map( ...
    {'Out1', 'Data0', 'Data1', 'Data2', 'Data3', 'Data4', 'Data5', 'Cond0', ...
     'Meas', 'AppCfg', 'ManufB', 'User0', 'User1', 'User2', 'User3', 'ManufA'}, ...
    {0, 64, 128, 192, 256, 320, 384, 448, 512, 576, 640, 704, 768, 832, 896, 960});

names = cell(1, numel(tok));
for i = 1:numel(tok)
    names{i} = tok{i}{1};
    w = decodePage(tok{i}{2});
    if numel(w) < 64
        w(end+1:64) = 0;
    end
    w = w(1:64);
    if strcmp(names{i}, 'Out0')
        % Out0 = Shadow RAM 0x000~0x03F 的 RAM 默认输出页 -> RAM 输出内存 0x00~0x3F
        X.out(1:64) = w;
    elseif baseMap.isKey(names{i})
        b = baseMap(names{i});
        X.nvm(b+1 : b+64) = w;
        if strcmp(names{i}, 'Out1')
            % Out1 = NVM 0x000~0x03F, 上电装载到 RAM 输出内存 0x40~0x7F (SENT/SDM 区)
            X.out(65:128) = w;
        end
    end
end
X.pageNames = names;
X.file = char(xmlPath);
[~, nm, ext] = fileparts(char(xmlPath));
X.name = [nm ext];
% Out0 页若全为 0, 说明该配置文件未附带实测样本 (量产出厂文件即是如此);
% 此时 RAM 0x00~0x3F 的"测量量默认值"无参考意义, 界面显示"— 测量量"而非逐行标 ≠。
X.outHasSample = any(X.out(1:64) ~= 0) && ~all(isnan(X.out(1:64)));
X.ok = true;
end

% =====================================================================
function w = decodePage(b64)
% base64 -> 64 个 16-bit 字 (小端装配: b0 + 256*b1)
b = matlab.net.base64decode(char(b64));
b = double(b(:));
w = b(1:2:end) + 256 * b(2:2:end);
end
