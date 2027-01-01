function rep = zssc4169_ecas_topdiff(varargin)
%ZSSC4169_ECAS_TOPDIFF  顶部"读 RAM"/"读 NVM 页"读取来源核验 (v2.0)
%
%   zssc4169_ecas_topdiff()                  % 用内置生产配置 + COM3, 报告写到工作区
%   zssc4169_ecas_topdiff('COM4')            % 指定串口
%   zssc4169_ecas_topdiff('COM3','out.txt')  % 指定串口与报告路径
%
%   目的: 用真板证明 GUI 顶部两个按钮读到的是"芯片真值", 而不是 PC 端 XML 配置文件的镜像。
%
%   核验原理:
%     1) GUI 表格有两列来源:
%          "值(dec)/值(hex)"  <- 芯片实读 (OWI 52 2A / 52 26 / 52 22 真实串口报文)
%          "配置文件默认"      <- PC 端 ECAS XML <MemoryMap><Pages> 解析值 (镜像)
%     2) 逐页比对两者: 若全等, 说明可能是镜像; 出现差异即证明读到的是芯片独立数据
%        (芯片独有的出厂标定值: Data0 校准系数 / User0 用户区 / ManufA 厂家区等)
%     3) 同时记录 OWI 原始报文与 PC 端 XML 快照来源, 便于交叉核对
%
%   产出: 文本报告 (每页差异明细 + 汇总 + RAM 输出内存对比)

portName = 'COM3';
outPath  = '';
if nargin >= 1 && ~isempty(varargin{1}), portName = varargin{1}; end
if nargin >= 2 && ~isempty(varargin{2}), outPath  = varargin{2}; end
if isempty(outPath)
    outPath = fullfile(pwd, '顶部按钮读取来源核验.txt');
end

cfgRoot = 'D:\001_ASIC\004_Renesas\100_41 Series_IC Configuration\002_4169\';
cfgFiles = { ...
  [cfgRoot '001_ECAS_Production_ELTEK\ZSSC4169_0500_14_v1.3_ECAS3.5M_20241024.xml'], ...
  [cfgRoot '003_ELTEK BSC_Samples\ZSSC4169_0500_14_v1.3_ECAS3.5M_20260205(250bar-Zhou)_202600306.xml'], ...
  [cfgRoot '004_PS200\ZSSC4169_0500_14_v1.3_PS200_20261106.xml'] };

% ---- 选一个已存在的配置文件作为 PC 端镜像 ----
xmlPath = '';
for k = 1:numel(cfgFiles)
    if exist(cfgFiles{k}, 'file'), xmlPath = cfgFiles{k}; break; end
end
if isempty(xmlPath)
    error('zssc4169_ecas_topdiff:cfg', '未找到任何 ECAS XML 配置文件 (期望目录: %s)', cfgRoot);
end
X = zssc4169_ecas_xmlcfg(xmlPath);

defs = zssc4169_ecas_addrdefs();

fprintf('连接 %s ...\n', portName);
hw = zssc4169_ecas_hw(portName);
[ok, msg] = hw.connect();
if ~ok
    error('zssc4169_ecas_topdiff:connect', '连接失败: %s', msg);
end

rep = fopen(outPath, 'w', 'n', 'UTF-8');
if rep < 0, error('zssc4169_ecas_topdiff:open', '无法写入报告: %s', outPath); end
c = onCleanup(@() fclose(rep));

try
    fprintf(rep, '===== GUI 顶部按钮读取来源核验 =====\n');
    fprintf(rep, '生成时间: %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS'));
    fprintf(rep, '真板串口: %s   产品码: 0x%04X   NVM ID: %s\n\n', ...
        portName, hw.productCode(), mat2str(hw.nvmId()));

    fprintf(rep, '--- 来源说明 ---\n');
    fprintf(rep, '  GUI 表格第 3/4 列 "值(dec)/值(hex)" = 芯片实读:\n');
    fprintf(rep, '    RAM 输出内存 0x000~0x07F : OWI 52 2A (读前触发 1B/0B/0E 测量序列)\n');
    fprintf(rep, '    NVM 配置页 (0x000~0x3FF)  : OWI 52 26 (每段 16 字, 大端)\n');
    fprintf(rep, '    Shadow RAM 配置页           : OWI 52 22\n');
    fprintf(rep, '  GUI 表格第 5 列 "配置文件默认" = PC 端 XML 镜像:\n');
    fprintf(rep, '    来源文件: %s\n', xmlPath);
    fprintf(rep, '    解析结果: <MemoryMap><Pages> 每页 64 字, 装配为 1x%d flat 默认值\n\n', numel(X.nvm));

    % ================= RAM 输出内存 =================
    fprintf(rep, '--- RAM 输出内存 0x000~0x07F (OWI 52 2A) 对比 ---\n');
    ram = mod(round(hw.readSnapshot()), 65536);
    ramDiff = 0; ramCmp = 0; ramFirst = '';
    for a = 0:127
        xd = NaN;
        if a+1 <= numel(X.out), xd = X.out(a+1); end
        if isnan(ram(a+1)) || isnan(xd), continue; end
        ramCmp = ramCmp + 1;
        if ram(a+1) ~= xd
            ramDiff = ramDiff + 1;
            if numel(ramFirst) < 200
                ramFirst = [ramFirst sprintf(' @0x%02X 芯片=0x%04X 镜像=0x%04X', a, ram(a+1), xd)];
            end
        end
    end
    fprintf(rep, '  实时测量量 (0x00~0x3F, sint16 补码; 0x7A FC1 无符号):\n');
    s16 = @(x) mod(double(x)+32768,65536) - 32768;
    fprintf(rep, '    0x00=%d  0x01 FB_raw=%d  0x02 PTAT=%d  0x03 T_ext_raw=%d  0x04 FB_AZ=%d  0x0E HB_AZ=%d\n', ...
        s16(ram(1)), s16(ram(2)), s16(ram(3)), s16(ram(4)), s16(ram(5)), s16(ram(15)));
    fprintf(rep, '    0x11 FB_OP=%d  0x23 T_int=%d  0x25 T_ext=%d  0x28 br1_T_comp=%d  0x7A FC1=%d\n', ...
        s16(ram(0x12)), s16(ram(0x24)), s16(ram(0x26)), s16(ram(0x29)), ram(0x7B));
    fprintf(rep, '  与 XML 镜像可比 %d 字, 不同 %d 字\n', ramCmp, ramDiff);
    if ramDiff > 0, fprintf(rep, '%s\n', ramFirst); end

    % ================= NVM 逐页 =================
    fprintf(rep, '\n--- NVM 配置页逐页对比 (OWI 52 26) ---\n');
    totDiff = 0; totCmp = 0; diffPages = {};
    for k = 1:size(defs.pages,1)
        b = defs.pages{k,1}; pname = defs.pages{k,2};
        try
            w = hw.readNvmPage(b);
        catch ME
            fprintf(rep, '  0x%03X %-10s 读取失败: %s\n', b, pname, ME.message);
            continue;
        end
        if all(isnan(w))
            fprintf(rep, '  0x%03X %-10s 保留页 (芯片回 NACK, 未实现)\n', b, pname);
            continue;
        end
        ndiff = 0; ncmp = 0; firsts = '';
        for j = 1:numel(w)
            xd = X.nvm(b+j);
            if isnan(w(j)) || isnan(xd), continue; end
            ncmp = ncmp + 1;
            if w(j) ~= xd
                ndiff = ndiff + 1;
                if numel(firsts) < 200
                    firsts = [firsts sprintf(' @0x%03X 芯片=0x%04X 镜像=0x%04X', b+j-1, w(j), xd)];
                end
            end
        end
        totDiff = totDiff + ndiff; totCmp = totCmp + ncmp;
        if ndiff > 0
            fprintf(rep, '  0x%03X %-10s 差异 %d/%d 字\n%s\n', b, pname, ndiff, ncmp, firsts);
            diffPages{end+1} = sprintf('0x%03X %s (%d/%d)', b, pname, ndiff, ncmp); %#ok<AGROW>
        else
            fprintf(rep, '  0x%03X %-10s 差异 0/%d 字 (完全一致)\n', b, pname, ncmp);
        end
    end

    fprintf(rep, '\n=== 结论 ===\n');
    fprintf(rep, '  NVM 共 %d 字可比, 其中 %d 字与 PC 端 XML 镜像不同\n', totCmp, totDiff);
    fprintf(rep, '  存在差异的页 (%d 个):\n', numel(diffPages));
    for k = 1:numel(diffPages)
        fprintf(rep, '    %s\n', diffPages{k});
    end
    fprintf(rep, '  RAM 输出内存可比 %d 字, 不同 %d 字\n', ramCmp, ramDiff);
    if totDiff > 0 || ramDiff > 0
        fprintf(rep, '  >> 判定: 顶部按钮读到的是【芯片真值】, 不是 PC 端配置文件镜像。\n');
        fprintf(rep, '     芯片独有的出厂标定值 (Data0 校准系数 / User0 用户区 / ManufA 厂家区)\n');
        fprintf(rep, '     在 XML 镜像中不存在或不同, 证明数据来自串口实读 (OWI 52 26/52 22/52 2A)。\n');
    else
        fprintf(rep, '  >> 判定: 所有可比字与 XML 镜像完全一致, 本次未获得区分性证据。\n');
    end
    fprintf(rep, '\n  注: 表格第 5 列 "配置文件默认" 本身【就是】PC 端 XML 镜像, 这是设计如此;\n');
    fprintf(rep, '      它与第 3/4 列芯片实测值并列显示, 差异处标记 "≠ 0xXXXX"。\n');
catch ME
    fprintf(rep, '\nERROR: %s\n', ME.message);
    rethrow(ME);
end
hw.disconnect();
fprintf('报告已写入: %s\n', outPath);
end
