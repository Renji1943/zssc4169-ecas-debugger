classdef zssc4169_ecas_hw < handle
%ZSSC4169_ECAS_HW  ECAS 实板调试封装 (SSC-CB V4 + OWI 命令模式)  v1.01
%
%   依赖同目录下的 zssc4169_cbascii (已实机验证的 SSC-CB ASCII 驱动)。
%   只使用 "读" 命令, 不会修改芯片 NVM/配置。所有读写动作均写入 zssc4169_ecas_log。
%
%   用法:
%     hw = zssc4169_ecas_hw('COM3');
%     [ok,msg] = hw.connect();
%     ram  = hw.readRam();             % 128 字 Output Memory (0x00~0x7F, OWI 52 2A)
%     [ram,~] = hw.readSnapshot();     % 触发一次测量序列后读 Output Memory
%     pg   = hw.readNvmPage(0x200);    % 64 字 NVM 页 (OWI 52 26, 0x000~0x3FF)
%     sh   = hw.readRamPage(0x200);    % 64 字 Shadow RAM 配置页 (OWI 52 22, 0x000~0x28F)
%     hw.disconnect();
%
%   三套内存空间 (v1.0 明确区分, 对应瑞萨 GUI 的 RAM / NVM 视图):
%     ① Output Memory 输出内存 0x00~0x7F : 52 2A, 128 字 = 测量结果/调理链 (GUI "RAM 输出内存")
%     ② Shadow RAM 配置页     0x000~0x28F: 52 22, 0x000 为 RAM 专用 Out0, 0x040~0x28F 与 NVM 同
%        (0x280 ManufB 仅前 16 字 0x280~0x28F 可读; 0x290 及以上 NACK)
%     ③ NVM 配置页            0x000~0x3FF: 52 26, 16 页 x 64 字 (0x000 为 Out1; 0x3C0 ManufA)
%        (0x280 ManufB 实板也仅前 16 字 0x280~0x28F 可读, 0x290+ NACK; 0x400 为保留页, 芯片回 NACK: A6 40, 读回 NaN)
%
%   字节序: 52 2A / 52 22 / 52 26 三种突发读均为大端(高字节在前),
%           与 Renesas GUI 的 NVM/RAM 表一致 (例如 0x207 = 0x8640), 不做 swapbytes。
%
%   关键命令 (OWI 地址 0x28, 19200 8N1, DTR/RTS 拉高):
%     进命令模式 : T_050 + OWT28003727EA9 + OR_28001 -> "72"
%     读输出内存 : 52 2A <addr:4hex> <n-1:4hex>  (每段最多16字)
%     读 Shadow  : 52 22 <addr:4hex> <n-1:4hex>  (每段最多16字)
%     读 NVM     : 52 26 <addr:4hex> <n-1:4hex>  (每段最多16字)
%     测量触发   : 1B ffff -> 0B 0080 -> 0E 0001 x3  (triggerMeasSeq)

    properties
        cb = [];
        portName = 'COM3';
        connected = false;
        info = '';
        version = 'v1.01';
    end

    methods
        function obj = zssc4169_ecas_hw(portName)
            if nargin >= 1 && ~isempty(portName)
                obj.portName = portName;
            end
        end

        function [ok, msg] = connect(obj)
            ok = false; msg = '';
            zssc4169_ecas_log('info', 'HW', '连接 %s (19200 8N1, SSC-CB V4) ...', obj.portName);
            try
                obj.cb = zssc4169_cbascii(obj.portName, false);
                obj.cb.verbose = false;
                [ok, msg] = obj.cb.probe();
            catch ME
                msg = sprintf('连接失败: %s', ME.message);
                ok = false; obj.cb = [];
                zssc4169_ecas_log('error', 'HW', '连接 %s 异常: %s', obj.portName, ME.message);
                return;
            end
            obj.connected = ok;
            obj.info = msg;
            if ok
                zssc4169_ecas_log('info', 'HW', '连接成功 %s | 产品码 0x%04X', obj.portName, obj.cb.productCode);
            else
                zssc4169_ecas_log('error', 'HW', '连接失败 %s: %s', obj.portName, strrep(msg, char(10), ' | '));
            end
        end

        function disconnect(obj)
            if ~isempty(obj.cb)
                try
                    obj.cb.close();
                catch
                end
                zssc4169_ecas_log('info', 'HW', '已断开 %s', obj.portName);
            end
            obj.cb = [];
            obj.connected = false;
        end

        function delete(obj)   %#ok<DEFNU>
        %DELETE  析构: 自动断开并释放串口 (GUI 被程序化关闭时不会残留端口占用)
            try
                obj.disconnect();
            catch
            end
        end

        function code = productCode(obj)
            code = -1;
            if ~isempty(obj.cb), code = obj.cb.productCode; end
        end

        function id = nvmId(obj)
            id = '';
            if isempty(obj.cb) || ~obj.connected, return; end
            try
                id = obj.cb.readNvmId();
            catch
            end
        end

        function icStatus = readIcStatus(obj)
            icStatus = -1;
            if isempty(obj.cb) || ~obj.connected, return; end
            try
                icStatus = obj.cb.readIcStatus();
            catch
            end
        end

        function ram = readRam(obj)
            % READRAM 读 Output Memory 0x00~0x7F (128 字, OWI 52 2A), uint16 -> double
            ram = nan(1,128);
            if isempty(obj.cb) || ~obj.connected
                error('zssc4169:notConnected', '未连接芯片');
            end
            okAll = true;
            for k = 0:7
                addr = k*16;
                w = obj.cb.readOutputBurst(addr, 15);   % 返回 16 字 (52 2A, 大端)
                if numel(w) == 16
                    ram(addr+(1:16)) = w;
                    zssc4169_ecas_log('data', 'HW', 'OUT  52 2A @0x%02X (16字): %s', ...
                        addr, strtrim(sprintf('%04X ', w)));
                else
                    okAll = false;
                    zssc4169_ecas_log('warn', 'HW', 'OUT 52 2A @0x%02X 读取失败 (段 %d/8)', addr, k+1);
                    break;
                end
            end
            if ~okAll
                % 回退: 命令 2C 读输出内存 39 字 (兼容旧驱动)
                try
                    zssc4169_ecas_log('warn', 'HW', '输出内存突发读失败, 尝试回退命令 2C ...');
                    v = obj.cb.readAllAdc();
                    n = min(numel(v), 128);
                    ram(1:n) = v(1:n)';
                    okAll = true;
                    zssc4169_ecas_log('info', 'HW', '回退命令 2C 成功, 读回 %d 字', n);
                catch ME
                    zssc4169_ecas_log('error', 'HW', '回退命令 2C 失败: %s', ME.message);
                end
            end
            if ~okAll
                error('zssc4169:readRamFailed', '读取 Output Memory 失败 (检查 OWI 接线/供电)');
            end
            zssc4169_ecas_log('info', 'HW', 'Output Memory 读取完成: 128 字 | 0x01 FB_raw=%d 0x02 T_raw=%d 0x11 FB_OP=%d 0x2A=%d 0x7A FC1=%d', ...
                ram(0x01+1), ram(0x02+1), ram(0x11+1), ram(0x2A+1), ram(0x7A+1));
        end

        function words = readNvmPage(obj, baseAddr)
            % READNVMPAGE 读 NVM 页 (OWI 52 26, 每段 16 字, 大端)
            %   v1.01 修正: 实板 0x280 (ManufB) 仅前 16 字 0x280~0x28F 可读, 0x290 起芯片回 NACK (A6 40);
            %   看到 NACK 立即停止该页后续段, 且不再逐字回退 (旧版对 48 字 x 8 次重试, 会卡 1 分钟以上)。
            words = nan(64,1);
            if isempty(obj.cb) || ~obj.connected
                error('zssc4169:notConnected', '未连接芯片');
            end
            if baseAddr == 0x280
                nseg = 1;   % ManufB: NVM/Shadow 均仅前 16 字可读
            else
                nseg = 4;
            end
            zssc4169_ecas_log('debug', 'HW', 'readNvmPage(0x%03X) 开始: OWI 52 26, %d 段 x16 字', baseAddr, nseg);
            nNack = 0; nCommuFail = 0;
            for k = 0:nseg-1
                if isempty(obj.cb) || ~obj.connected
                    error('zssc4169:notConnected', '连接已断开, 读取 NVM 页 0x%03X 中止', baseAddr);
                end
                addr = baseAddr + k*16;
                [w, nack] = obj.burstRead('26', addr, 15);
                if numel(w) == 16
                    % 字节序: 52 26 与 52 2A/52 22 相同, 均为大端(高字节在前);
                    % 与 Renesas GUI 的 NVM 表一致 (0x207: 8640), 不做 swapbytes
                    words(k*16+(1:16)) = double(w(:));
                    zssc4169_ecas_log('data', 'HW', 'NVM  52 26 @0x%03X (16字): %s', ...
                        addr, strtrim(sprintf('%04X ', w)));
                else
                    if nack
                        nNack = nNack + 1;
                        zssc4169_ecas_log('warn', 'HW', 'NVM 52 26 @0x%03X 芯片回 NACK (A6): 地址未实现/保留, 该段及后续段不再读取', addr);
                        break;
                    else
                        nCommuFail = nCommuFail + 1;
                        zssc4169_ecas_log('warn', 'HW', 'NVM 52 26 @0x%03X 读取失败 (段 %d/%d, 无有效应答)', addr, k+1, nseg);
                    end
                end
            end
            if nCommuFail > 0 && nNack == 0
                % 回退: 逐字 RdNvmWord (慢); 连续 2 字无应答视为地址未实现, 立即中止
                nFallback = 0; nConsec = 0;
                zssc4169_ecas_log('info', 'HW', 'NVM 页 0x%03X 突发读有 %d 段无应答, 尝试逐字命令 24 回退 ...', baseAddr, nCommuFail);
                for k = 1:64
                    if isnan(words(k))
                        if isempty(obj.cb) || ~obj.connected
                            error('zssc4169:notConnected', '连接已断开, 读取 NVM 页 0x%03X 中止', baseAddr);
                        end
                        w = obj.cb.readNvmWord(baseAddr + k - 1);
                        if w >= 0
                            words(k) = w;
                            nFallback = nFallback + 1;
                            nConsec = 0;
                        else
                            nConsec = nConsec + 1;
                            if nConsec >= 2
                                zssc4169_ecas_log('warn', 'HW', 'NVM 页 0x%03X 逐字回退连续 2 字无应答, 中止回退', baseAddr);
                                break;
                            end
                        end
                    end
                end
                zssc4169_ecas_log('info', 'HW', 'NVM 页 0x%03X 逐字回退补读 %d 字', baseAddr, nFallback);
            end
            nValid = sum(~isnan(words));
            if nValid == 0
                zssc4169_ecas_log('warn', 'HW', 'NVM 页 0x%03X 读取结果: 全部失败/未实现 (NaN)', baseAddr);
            elseif nValid < 64
                zssc4169_ecas_log('info', 'HW', 'NVM 页 0x%03X 读取完成: 有效 %d/64 字 (部分页: 其余地址芯片 NACK/未实现) | 首 4 字 %s', ...
                    baseAddr, nValid, strtrim(sprintf('%04X ', mod(round(words(1:4)),65536))));
            else
                zssc4169_ecas_log('info', 'HW', 'NVM 页 0x%03X 读取完成: 有效 %d/64 字 | 首 4 字 %s', ...
                    baseAddr, nValid, strtrim(sprintf('%04X ', mod(round(words(1:4)),65536))));
            end
        end

        function words = readRamPage(obj, baseAddr)
            % READRAMPAGE 读 Shadow RAM 配置页 (OWI 52 22, 页 0x000~0x280)
            %   0x000 = RAM 专用 Out0 页; 0x040~0x280 与 NVM 同内容;
            %   0x280 (ManufB) 仅前 16 字 (0x280~0x28F) 可读; 0x290 及以上芯片 NACK。
            words = nan(64,1);
            if isempty(obj.cb) || ~obj.connected
                error('zssc4169:notConnected', '未连接芯片');
            end
            if baseAddr > 0x280
                zssc4169_ecas_log('warn', 'HW', 'Shadow RAM 页 0x%03X 不存在 (可读范围 0x000~0x28F, ManufA/User 页仅 NVM 有)', baseAddr);
                return;
            end
            nseg = 4;
            if baseAddr == 0x280, nseg = 1; end   % 仅 0x280~0x28F 16 字
            zssc4169_ecas_log('debug', 'HW', 'readRamPage(0x%03X) 开始: OWI 52 22, %d 段 x16 字', baseAddr, nseg);
            nfail = 0;
            for k = 0:nseg-1
                if isempty(obj.cb) || ~obj.connected
                    error('zssc4169:notConnected', '连接已断开, 读取 Shadow RAM 页 0x%03X 中止', baseAddr);
                end
                addr = baseAddr + k*16;
                [w, nack] = obj.burstRead('22', addr, 15);
                if numel(w) == 16
                    words(k*16+(1:16)) = double(w(:));
                    zssc4169_ecas_log('data', 'HW', 'SHDW 52 22 @0x%03X (16字): %s', ...
                        addr, strtrim(sprintf('%04X ', w)));
                else
                    nfail = nfail + 1;
                    if nack
                        zssc4169_ecas_log('warn', 'HW', 'SHDW 52 22 @0x%03X 芯片回 NACK (A6): 后续段不再读取', addr);
                        break;
                    end
                    zssc4169_ecas_log('warn', 'HW', 'SHDW 52 22 @0x%03X 读取失败 (段 %d/%d)', addr, k+1, nseg);
                end
            end
            if all(isnan(words))
                zssc4169_ecas_log('warn', 'HW', 'Shadow RAM 页 0x%03X 读取结果: 全部失败 (NaN)', baseAddr);
            else
                zssc4169_ecas_log('info', 'HW', 'Shadow RAM 页 0x%03X 读取完成: 有效 %d/64 字', baseAddr, sum(~isnan(words)));
            end
        end

        function [ram, words] = readSnapshot(obj)
            % READSNAPSHOT 触发测量序列(1B/0B/0E)后读 Output Memory
            if isempty(obj.cb) || ~obj.connected
                error('zssc4169:notConnected', '未连接芯片');
            end
            zssc4169_ecas_log('info', 'HW', '触发测量序列 (1B ffff -> 0B 0080 -> 0E 0001 x3) 并读取 Output Memory ...');
            obj.cb.triggerMeasSeq();
            pause(0.15);
            ram = obj.readRam();
            words = ram;
        end

        function [w, nack] = burstRead(obj, subCmd, addr, nMinus1)
            % BURSTREAD OWI 52 <subCmd> <addr:4hex> <len-1:4hex>
            %   返回 1 x (nMinus1+1) 字, 失败返回 []
            %   nack = true 表示芯片明确回 NACK (首字节 0xA6: 地址未实现/保留), 调用方应立即停止, 不要再重试
            %   字节序: 所有 52 突发读(2A/22/26)都按大端装配(uint16 = b1*256+b2),
            %   与 Renesas GUI / XML MemoryMap 显示一致, 不要再做 swapbytes
            w = []; nack = false;
            cmd = sprintf('OW_28005%s%04X%04X', subCmd, addr, nMinus1);
            need = 2*(nMinus1+1) + 1;
            orCmd = sprintf('OR_280%02X', min(need + 0x12, 0xF8));
            first = hex2dec(subCmd);
            for tryk = 1:5
                if isempty(obj.cb) || ~obj.connected
                    error('zssc4169:notConnected', '连接已断开, 突发读中止');
                end
                r = obj.cb.send(cmd, 0.3);
                if ~obj.cb.isAck(r)
                    zssc4169_ecas_log('debug', 'HW', 'burstRead %s 第 %d 次: 命令无 ACK', cmd, tryk);
                    pause(0.05); continue;
                end
                r = obj.cb.send(orCmd, 1.0);
                b = obj.cb.asciiHexToBytes(obj.cb.asciiText(r));
                if ~isempty(b) && b(1) == 166   % 0xA6: OWI NACK
                    nack = true;
                    zssc4169_ecas_log('debug', 'HW', 'burstRead %s: 芯片回 NACK (首字节 0xA6, 地址未实现/保留)', cmd);
                    return;
                end
                if numel(b) >= nMinus1 + 2 && b(1) == first
                    d = b(2 : 1+2*(nMinus1+1));
                    if numel(d) >= 2*(nMinus1+1)
                        w = zeros(1, nMinus1+1);
                        for k = 0:nMinus1
                            w(k+1) = d(2*k+1)*256 + d(2*k+2);
                        end
                        return;
                    end
                end
                if isempty(b)
                    zssc4169_ecas_log('debug', 'HW', 'burstRead %s 第 %d 次: 空应答', cmd, tryk);
                else
                    zssc4169_ecas_log('debug', 'HW', 'burstRead %s 第 %d 次: 首字节 0x%02X (期望 0x%02X), 共 %d 字节', ...
                        cmd, tryk, b(1), first, numel(b));
                end
                pause(0.05);
            end
            zssc4169_ecas_log('debug', 'HW', 'burstRead %s 连续 5 次失败, 返回空', cmd);
        end
    end
end
