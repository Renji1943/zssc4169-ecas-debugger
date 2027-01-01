function S = zssc4169_ecas_calibsrc(mode, varargin)
%ZSSC4169_ECAS_CALIBSRC  校准页的数据源: 配置文件 (XML) 或 实板产品 (NVM)  v1.0
%
%   S = zssc4169_ecas_calibsrc('xml', xmlCfg)
%   S = zssc4169_ecas_calibsrc('chip', hw)
%
%   输出 S struct:
%     .ok       读取成功
%     .err      错误说明
%     .label    来源标签 (显示在页面上)
%     .getWord  函数句柄 getWord(addr) -> flat 地址的 16-bit 字 (无则 NaN)
%     .flat     1x1024 flat NVM 地址视图 (0x000~0x3FF), NaN = 无
%     .ram      1x128 输出内存 (仅实板有)
%     .gainWord 通道 AFE 增益/量程来源地址说明
%
%   实板读取用到的 NVM 页 (OWI 52 26):
%     0x040 Data0 (校准系数/BRSCMRNG 限值)  0x140 Data4/Cond2 (CondTempSource/Cond61InAddr)
%     0x1C0 Cond0 (Cond2InAddr)               0x200 Meas (各通道 Gain/Rngsh/Mux)
%     0x240 AppCfg (TS1/TS2 恒流源)

S = struct('ok', false, 'err', '', 'label', '', 'getWord', @(a) NaN, ...
    'flat', nan(1,1024), 'ram', nan(1,128), 'src', '');

switch lower(mode)
    case 'xml'
        if isempty(varargin) || isempty(varargin{1})
            S.err = '未提供 XML 配置解析结果'; S.label = '配置文件 (未载入)'; return;
        end
        X = varargin{1};
        if ~isfield(X, 'ok') || ~X.ok
            S.err = 'XML 配置未成功解析'; S.label = '配置文件 (未载入)'; return;
        end
        f = X.nvm(:)';
        S.flat   = f;
        S.ok     = true;
        S.label  = sprintf('配置文件: %s', X.name);
        S.src    = 'XML';
        S.getWord = @(a) flatGet(f, a);
        S.ram    = nan(1,128);
    case 'flat'
        % 直接由已读 NVM 缓存(1x1024 flat)构造产品内部数据源, 避免重复串口读取
        if isempty(varargin) || isempty(varargin{1})
            S.err = '未提供 NVM flat 缓存'; S.label = '产品内部 (未读取)'; return;
        end
        f = varargin{1};
        S.flat = f(:)';
        S.ok   = true;
        S.label = '产品内部: NVM 全页缓存';
        S.src   = '芯片';
        S.getWord = @(a) flatGet(S.flat, a);
        if numel(varargin) > 1 && ~isempty(varargin{2})
            S.ram = varargin{2};
        end
    case 'chip'
        if isempty(varargin) || isempty(varargin{1})
            S.err = '未连接芯片'; S.label = '产品内部 (未连接)'; return;
        end
        hw = varargin{1};
        S.label = sprintf('产品内部: %s', hw.portName);
        S.src   = '芯片';
        pages = [0x040 0x140 0x1C0 0x200 0x240];
        flat = nan(1,1024);
        nRead = 0;
        for k = 1:numel(pages)
            try
                w = hw.readNvmPage(pages(k));
            catch ME
                S.err = sprintf('读取 NVM 页 0x%03X 失败: %s', pages(k), ME.message);
                continue;
            end
            w = w(:)';
            n = min(64, numel(w));
            flat(pages(k)+1 : pages(k)+n) = mod(round(w(1:n)), 65536);
            nRead = nRead + 1;
        end
        if nRead == 0
            S.err = '未能读取任何 NVM 页';
            return;
        end
        % 输出内存 (含原始测量值)
        ram = nan(1,128);
        try
            ram = mod(round(hw.readSnapshot()), 65536);
        catch ME
            S.err = sprintf('读取输出内存失败: %s', ME.message);
        end
        S.flat = flat;
        S.ram  = ram;
        S.ok   = true;
        S.getWord = @(a) flatGet(flat, a);
    otherwise
        S.err = sprintf('未知数据源: %s', mode);
end
end

% ======================= 局部函数 =======================
function v = flatGet(flat, a)
if isempty(flat) || a < 0 || a+1 > numel(flat)
    v = NaN; return;
end
v = flat(a+1);
end
