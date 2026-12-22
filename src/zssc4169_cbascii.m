classdef zssc4169_cbascii < handle
%ZSSC4169_CBASCII  SSC-CB V4.23 ASCII 控制器协议驱动 (真实硬件)
%
%   ===== 实测验证结论 (2026-11-20, COM3, 固件 V4.23) =====
%     - 串口: 19200 8N1, 命令终止符 CR (0x0D), CB 应答 CRLF 结尾
%     - CB 不是透明串口: 发 ASCII 命令, CB 转成 OWI/I2C 时序
%     - ★ CB 读数据返回 ASCII-HEX 文本, 不是二进制! 如 "72"/"7C69D3"
%     - ★ 进入命令模式必须用带 trigger 的 OWT: T_050 + OWT28003727EA9
%         (普通 OW_ 无法建立 ZACwire 启动时序, 会读到浮空乱码)
%     - ★ 进入命令模式后, 后续命令用不带 trigger 的 OW_ (OWT 会重新断电!)
%
%   已验证的命令与响应:
%     V_HW                        -> ACK + "SSC CB V4.1 ... : SSC EB ---- - not connected"
%                                    (注: V_HW 报 not connected 是常态, 不影响 OWI 读芯片)
%     T_050                       -> ACK
%     OWT28003727EA9 + OR_28001   -> ACK + "72"        进入命令模式成功
%     OW_280017C + OR_28003       -> ACK + "7C69D3"    产品码 0x69D3
%     OW_2800160 + OR_28003       -> ACK + "600000"    IC 状态 (无错误)
%     OW_2800322007F + OR_28257   -> ACK + 514 hex字符  Shadow memory burst
%     OW_280012C + OR_28079       -> ACK + "2C2528..."  Output memory (2C=成功)
%     OW_28003096400 + OR_28001   -> ACK + "09"         测量完成
%
%   命令语法:
%     OW_aa bb dd..     OWI 写 (aa=地址28, bb=字节数, dd=数据)
%     OWTaa bb dd..     OWI 写 + trigger (断电->上电->发命令), 仅用于进入命令模式
%     OR_aa bb          OWI 读 bb 字节 (返回 2*bb 个 ASCII-hex 字符)
%     IW_ / IWT / IR_   I2C 对应命令 (本芯片用 OWI, I2C 通路 NAK)
%
%   用法:
%     cb = zssc4169_cbascii('COM3', false);
%     [ok,msg] = cb.probe();
%     info = cb.getHardwareInfo();
%     code = cb.readProductCode();      % 0x69D3
%     data = cb.readOutputMemory();     % Output memory 字节数组
%     cb.close();

    properties
        portName = 'COM3';
        baud = 19200;
        simMode = false;
        verbose = true;
        port = [];
        lastRx = [];
        connected = false;       % 评估板/芯片是否响应
        fwInfo = '';
        fwVersion = '';
        startSeqDone = false;
        productCode = -1;
        nvmId = '';              % NVM ManufA ID (0x3F8/9/A -> 如 0431F859274E)
        icStatus = -1;
        % 仿真: 与真实 CB "命令->应答"语义对齐的内部状态
        simCmdEcho = -1;         % 最近写命令的回显字节 (OR_28001 返回此字节)
        simReadKind = '';        % 下一次 OR_28003 应答的数据种类 (7C/60/2E/20/14)
        % 仿真慢通道内存: 真实芯片实测 (0x48=0x1001 -> ID 1/16; 0x5A=0x0308; 0x7A=0x00CB)
        % 0x48-0x7A 范围内未列出的地址返回 0x0000 (槽位关闭)
        simSlowMem;
        % ★ v2.0.2: SENT 直读命令 (从 GUI 活动日志 zssc41xxLog.txt 实录确认)
        % ★ v3.2: 默认串口命令模式(cmd), 可选 owi / normal
        sentMode = 'cmd';
        sentDirectCmd = 'EO_1000000000F800';  % EO_ 配置命令 (可配置, 随芯片 SENT 配置变化)
        sentRdCmd = 'ER_002';                 % 读快通道 8 字节 (FC1/FC2)
        sentRdSdm = 'ES_004';                 % 读慢通道 SDM 批量 (4 条)
        sdmAccum;                     % Normal 模式 SDM 累积: containers.Map(sdmId->dataWord)
        simSentCycle = 0;             % 仿真: SDM ID 轮换计数
        % ★ v3.2: 自检用应答注入 (containers.Map cmd -> ASCII-hex 字符串), 空则走正常仿真
        testSendMap;
    end

    methods
        function obj = zssc4169_cbascii(portName, simMode)
            if nargin>=1, obj.portName = portName; end
            if nargin>=2, obj.simMode = simMode; end
            obj.simSlowMem = containers.Map([0x48 0x5A 0x7A], [0x1001 0x0308 0x00CB]);
            obj.sdmAccum = containers.Map('KeyType','double','ValueType','double');
        end

        function open(obj)
            if obj.simMode
                if obj.verbose, fprintf('[CB-ASCII] 仿真模式\n'); end
                return;
            end
            % 幂等: 已打开则直接返回 (避免 probe() 重复打开同一端口)
            if ~isempty(obj.port) && isvalid(obj.port)
                return;
            end
            obj.port = serialport(obj.portName, obj.baud, 'Timeout', 1.2);
            flush(obj.port);
            % ★ v3.2 修正: CB 板依赖 DTR/RTS 拉高才应答 (pyserial 默认拉高, MATLAB 默认不拉)
            %   实测 COM3: DTR/RTS=false 时 V/EO_/ER_002 全无应答; true 时正常应答。
            try
                setDTR(obj.port, true);
                setRTS(obj.port, true);
            catch MEpin
                if obj.verbose, fprintf('[CB-ASCII] setDTR/setRTS 忽略: %s\n',MEpin.message); end
            end
            if obj.verbose, fprintf('[CB-ASCII] 已打开 %s @ %d\n',obj.portName,obj.baud); end
        end

        function close(obj)
            if obj.simMode, return; end
            if ~isempty(obj.port) && isvalid(obj.port)
                delete(obj.port); obj.port = [];
            end
        end

        function delete(obj)   %#ok<DEFNU>
        %DELETE  析构: 句柄被回收时自动释放串口, 避免 COM 口被占死
        %   (GUI 被程序化 delete 掉时 CloseRequestFcn 不会触发, 端口会残留)
            try
                if ~obj.simMode && ~isempty(obj.port) && isvalid(obj.port)
                    delete(obj.port);
                end
            catch
            end
        end

        function r = send(obj, cmd, waitSec)
        %SEND 发 ASCII 命令 (自动加 CR), 返回原始响应字节(double)
        %   ★ 仿真与真实共用同一段收尾(lastRx / verbose), 便于逐条对比应答
        %   ★ v1.4: 轮询就绪替代固定 pause — 实测 OWI 应答仅 ~32ms,
        %     原固定等 0.3~0.6s 浪费 14 倍。收到 LF/CR 完整帧即返回,
        %     waitSec 作超时上限(默认 1.0s)。外层首字节校验+重试不变。
            if nargin<3, waitSec = 1.0; end
            if obj.simMode
                r = double(obj.simResponse(cmd));
            else
                write(obj.port, [uint8(cmd) 13], 'uint8');
                r = [];
                t0 = tic;
                while toc(t0) < waitSec
                    if obj.port.NumBytesAvailable > 0
                        r = [r double(read(obj.port, obj.port.NumBytesAvailable, 'uint8'))]; %#ok<AGROW>
                        % ★ 只在 CRLF 完整时返回; 半帧(仅CR或仅LF)继续等, 避免残留污染下一次 send
                        if numel(r)>=2 && r(end-1)==13 && r(end)==10
                            break;
                        end
                    else
                        pause(0.001);
                    end
                end
            end
            obj.lastRx = r;
            if obj.verbose
                fprintf('  > %s\r   < %s\n', cmd, obj.hex(r));
            end
        end

        function ok = isAck(obj, r)
            ok = ~isempty(r) && r(1) == 6;
        end

        function s = hex(obj, r)
            if isempty(r), s = '(无响应)'; else, s = strtrim(reshape(sprintf('%02X ',r),1,[])); end
        end

        % ============ ASCII-HEX 响应解析 ============
        function t = asciiText(obj, r)
        %ASCIITEXT 从 CB 响应中提取 ASCII-hex 文本 (去掉 ACK 0x06 与 CRLF)
            if isempty(r), t = ''; return; end
            r = double(r);
            r(r==6 | r==13 | r==10 | r<32) = [];   % 去 ACK/CR/LF/控制字符
            t = char(r);
        end

        function b = asciiHexToBytes(obj, t)
        %ASCIIHEXTOBYTES 将 ASCII-hex 字符串转为字节数组
        %   "7C69D3" -> [0x7C 0x69 0xD3]
            t = strtrim(char(t));
            % 只保留合法 hex 字符
            ok = isstrprop(t,'xdigit');
            t = t(ok);
            if mod(numel(t),2)~=0, t = t(1:end-1); end
            b = [];
            for k = 1:2:numel(t)
                b(end+1) = hex2dec(t(k:k+1));
            end
        end

        function info = getHardwareInfo(obj)
            r = obj.send('V_HW', 0.4);
            txt = strtrim(obj.asciiText(r));
            r2 = obj.send('V', 0.3);
            obj.fwVersion = strtrim(obj.asciiText(r2));
            % V_HW 中 "SSC EB ---- - not connected" 在实测中即使芯片在线也会出现,
            % 因此不再以此判断连接, 改为以命令模式是否成功为准。
            obj.fwInfo = txt;
            info = txt;
        end

        % ============ 命令模式 ============
        function ok = startCommandMode(obj)
        %STARTCOMMANDMODE 进入命令模式
        %   关键: 用带 trigger 的 OWT, 普通 OW_ 无法建立 ZACwire 启动时序
            obj.send('T_050', 0.3);                    % switch-off 50ms
            obj.send('OWT28003727EA9', 0.6);           % PowerOn + StartCmdMd (72 7E A9)
            r = obj.send('OR_28001', 0.5);             % 期望 ACK + ASCII "72"
            t = strtrim(obj.asciiText(r));
            ok = strcmp(t,'72');
            obj.startSeqDone = ok;
            if obj.verbose && ok
                fprintf('[CB-ASCII] ✓ ASIC 已进入命令模式 (响应 72)\n');
            end
        end

        function code = readProductCode(obj)
        %READPRODUCTCODE 读产品码, 返回数值 (实测 0x69D3)
        %   ★ 与 readOutWord 对齐: 校验首字节=7C, 遇到残留响应自动重试
            if ~obj.startSeqDone
                obj.startCommandMode();
            end
            code = -1;
            for tryk = 1:8
                obj.send('OW_280017C', 0.3);           % cmd 7C (不带 trigger!)
                r = obj.send('OR_28003', 0.5);         % 期望 "7C69D3"
                b = obj.asciiHexToBytes(obj.asciiText(r));
                if numel(b)>=3 && b(1)==0x7C
                    code = b(2)*256 + b(3);
                    break;
                end
                pause(0.1);
            end
            obj.productCode = code;
        end

        function w = readNvmWord(obj, addr)
        %READNVMWORD 读 NVM 单字 (cmd 24): OW_2800324<hi><lo> -> OR_28003
        %   addr: NVM 字地址, 如 0x3F8/0x3F9/0x3FA (ManufA 页)
        %   响应: 24 <hi> <lo>, 校验首字节=24, 跳过残留响应
            w = -1;
            hi = floor(addr/256); lo = mod(addr,256);
            cmd = sprintf('OW_2800324%02X%02X',hi,lo);
            for k = 1:8
                obj.send(cmd, 0.3);
                r = obj.send('OR_28003', 0.6);
                b = obj.asciiHexToBytes(obj.asciiText(r));
                if numel(b)>=3 && b(1)==0x24
                    w = b(2)*256 + b(3);
                    return;
                end
                pause(0.1);
            end
        end

        function id = readNvmId(obj)
        %READNVMID 读瑞萨 ID: NVM ManufA 页 0x3F8/0x3F9/0x3FA 三个字, 拼成 12 位 ASCII-HEX
        %   实测: 0431 F859 274E -> '0431F859274E'
        %   ★ 这是真正的瑞萨 ID; 产品码 0x69D3 只是器件型号, 不是 ID
            if ~obj.startSeqDone, obj.startCommandMode(); end
            % ★ MATLAB 不支持 0x 字面量, 必须用 hex2dec (否则 0x3F8 被误解析)
            w1 = obj.readNvmWord(hex2dec('3F8'));
            w2 = obj.readNvmWord(hex2dec('3F9'));
            w3 = obj.readNvmWord(hex2dec('3FA'));
            if w1>=0 && w2>=0 && w3>=0
                id = sprintf('%04X%04X%04X', w1, w2, w3);
            else
                id = '';
            end
            obj.nvmId = id;
        end

        function status = readIcStatus(obj)
        %READICSTATUS 读 IC 状态寄存器 (期望 0x000000)
            obj.send('OW_2800160', 0.3);
            r = obj.send('OR_28003', 0.5);
            b = obj.asciiHexToBytes(obj.asciiText(r));
            status = -1;
            if numel(b)>=3 && b(1)==0x60
                status = b(2)*256 + b(3);
            end
            obj.icStatus = status;
        end

        function data = readShadowBurst(obj)
        %READSHADOWBURST 读 Shadow memory 全部 (cmd 22, 128 字)
            obj.send('OW_2800322007F', 0.4);
            r = obj.send('OR_28257', 0.9);
            data = obj.asciiHexToBytes(obj.asciiText(r));
        end

        function data = readOutputMemory(obj)
        %READOUTPUTMEMORY 读 Output memory (cmd 2C, 39 字)
            obj.send('OW_280012C', 0.4);
            r = obj.send('OR_28079', 0.8);
            data = obj.asciiHexToBytes(obj.asciiText(r));
        end

        function raw = readAdcValue(obj, measAddr)
        %READADCVALUE 读 Output memory 中某个测量值 (2字节)
        %   measAddr: Output memory 字地址 (0..38)
        %   实测: 0x00=9528, 0x01=4504, 0x02=15572, 0x03=19272 ...
        %   采用 burst 读全表后按地址索引, 避免单字读命令格式歧义
            if nargin<2, measAddr = 0; end
            persistent cache;
            d = obj.readOutputMemory();      % [0x2C, word0_hi, word0_lo, ...]
            idx = 2 + measAddr*2;            % word N 的高字节在 d(2+2N)
            if idx+1 <= numel(d)
                raw = d(idx)*256 + d(idx+1);
            else
                raw = -1;
            end
        end

        function vals = readAllAdc(obj)
        %READALLADC 一次性读回 Output memory 全部 39 个字
            d = obj.readOutputMemory();     % d(1)=0x2C, 之后每2字节一个字
            nw = floor((numel(d)-1)/2);
            vals = zeros(nw,1);
            for k = 1:nw
                idx = 2 + (k-1)*2;          % 第 k 个字高字节位置
                if idx+1 <= numel(d)
                    vals(k) = d(idx)*256 + d(idx+1);
                end
            end
        end

        function v = readOutWord(obj, addr)
        %READOUTWORD 读 Output memory 指定地址单字 (cmd 2E)
        %   命令格式: OW_280032E<addr>00  -> OR_28003   (实测验证)
        %   响应: 2E <hi> <lo>, 即 2EXXXX
        %   ★ 会跳过残留响应 (如产品码 7C69D3), 自动重试直到首字节=2E
            v = -1;
            cmd = sprintf('OW_280032E%02X00', addr);
            for tryk = 1:8
                obj.send(cmd, 0.3);
                r = obj.send('OR_28003', 0.6);
                b = obj.asciiHexToBytes(obj.asciiText(r));
                if numel(b) >= 3 && b(1) == 0x2E
                    v = b(2)*256 + b(3);
                    return;
                end
                pause(0.1);
            end
        end

        function triggerMeasSeq(obj)
        %TRIGGERMEASSEQ v1.6: 按瑞萨 GUI 每次读数前的测量触发序列 (1B -> 0B -> 0E x3)
        %   实测: 不触发时 Output memory 慢通道数据区(@0x59-0x7A)全为 0x0000,
        %   只有 ID 表(@0x48=0x1001)有值; 发完此序列后数据立即产生(0x5A=0x030F 等)。
        %   仿真模式跳过。
            if obj.simMode, return; end
            cmds = {'OW_280031Bffff','OW_280030B0080', ...
                    'OW_280030E0001','OW_280030E0001','OW_280030E0001'};
            waits = [0.3 0.4 0.4 0.4 0.4];
            for k = 1:numel(cmds)
                obj.send(cmds{k}, waits(k));
                obj.send('OR_28001', 0.5);
            end
        end

        function rows = readSlowChannel(obj)
        %READSLOWCHANNEL 读 SENT 慢通道 SDM (与 Python read_slow_channel 对齐)
        %   ID 表 @0x48 起, 每字打包 2 个 ID (lo=偶槽, hi=奇槽);
        %   数据字 @0x59 起, 每槽一个 16-bit 值。
        %   返回 26 行 struct 数组: slot/sdmId/name/dataWord/dataByte/enabled
        %   ★ v1.6: 读前先触发 GUI 测量序列, 否则数据区全 0 (见 triggerMeasSeq)。
        %   ★ 不同 SDM ID 携带不同信号内容 (查 SDM_ID_NAME), ID=0 为关闭槽位。
            obj.triggerMeasSeq();
            SDM_ID_NAME = containers.Map( ...
                {3,1,5,4,7,6,8,2,9,35,11,10,128,129,43,42,44,27,13,12,14,147,148,149,150,151}, ...
                {'FB_OP','T_int','FC1','HB_OP','BRSCM','FC2','T_ext','Diag0','Status','Sdm9', ...
                 'Vdd','Vic','Res1','Res2','Res3','Res4','Res5','Res6','Res7','Res8','Res9', ...
                 'Res10','Res11','Res12','Res13','Res14'});
            % ★ v1.4: 3 次 burst 取代 52 次逐字读 (~0.5s vs 5.4s)。
            %   CB 单次最多 16 字: ID 表 16 字 + 数据区拆 16/18 字两段。
            idWords = obj.readOutputBurst(0x48, 15);      % 0x48-0x57, 16 字
            d1 = obj.readOutputBurst(0x59, 15);           % 0x59-0x68, 16 字
            d2 = obj.readOutputBurst(0x69, 17);           % 0x69-0x7A, 18 字
            dataWords = [d1 d2];
            rows = struct('slot',{},'sdmId',{},'name',{},'dataWord',{},'dataByte',{},'enabled',{});
            if numel(idWords) < 13 || numel(dataWords) < 26
                return;   % burst 失败, 上层显示空表
            end
            for slot = 0:25
                idWord = idWords(floor(slot/2)+1);
                if mod(slot,2)==0
                    id = bitand(idWord,255);
                else
                    id = bitshift(idWord,-8);
                end
                dw = dataWords(slot+1);
                if id > 0 && SDM_ID_NAME.isKey(id)
                    nm = SDM_ID_NAME(id);
                elseif id > 0
                    nm = 'Reserved';
                else
                    nm = '(off)';
                end
                rows(end+1) = struct('slot',slot,'sdmId',id,'name',nm, ...
                    'dataWord',dw,'dataByte',bitand(dw,255),'enabled',id>0); %#ok<AGROW>
            end
        end

        function words = readOutputBurst(obj, addr, n)
        %READOUTPUTBURST v1.4: 按瑞萨 GUI 日志的 cmd 52 2A 突发读 Output memory
        %   GUI 实际发 OW_280052A<addr:4hex><n:4hex> + OR_280<字节数>, 一次读 n+1 字。
        %   ★ CB 单次最多返回 16 字(GUI 日志亦 16 字上限), 更多需分段。
        %   仿真模式按 simSlowMem 逐字拼装, 与真实语义对齐。
            if obj.simMode
                words = zeros(1, n+1);
                for k = 0:n
                    a = addr + k;
                    if a==0x2A, words(k+1)=0x0332;
                    elseif a==0x2C, words(k+1)=0x033C;
                    elseif a>=0x48 && a<=0x7A
                        if isKey(obj.simSlowMem,a), words(k+1)=obj.simSlowMem(a); end
                    end
                end
                return;
            end
            words = [];
            cmd = sprintf('OW_280052A%04X%04X', addr, n);
            need = 2*(n+1)+1;
            orCmd = sprintf('OR_280%02X', min(need+0x12, 0xF8));
            for tryk = 1:8
                obj.send(cmd, 0.3);
                r = obj.send(orCmd, 1.0);
                b = obj.asciiHexToBytes(obj.asciiText(r));
                if numel(b) >= n+2 && b(1)==0x2A
                    d = b(2:1+2*(n+1));
                    if numel(d) >= 2*(n+1)
                        words = double(zeros(1,n+1));
                        for k = 0:n
                            words(k+1) = d(2*k+1)*256 + d(2*k+2);
                        end
                        return;
                    end
                end
                pause(0.05);
            end
        end

        function fc1 = readFc1(obj)
        %READFC1 从真实 ASIC 读 SENT 快通道1 (FC1) — v1.4: 一次 burst 读 0x2A-0x2C
            w = obj.readOutputBurst(0x2A, 2);
            if numel(w) < 3, fc1 = -1; return; end
            fc1 = round(w(1) / 4);
        end

        function fc2 = readFc2(obj)
        %READFC2 读 SENT 快通道2 (FC2) — v1.4: 一次 burst 读 0x2A-0x2C
            w = obj.readOutputBurst(0x2A, 2);
            if numel(w) < 3, fc2 = -1; return; end
            fc2 = round(w(3) / 4);
        end

        function done = startMeasurement(obj)
        %STARTMEASUREMENT 启动测量周期 (cmd 09), 返回是否完成
            obj.send('OW_28003096400', 0.4);   % 09 + 64 (avg8, autozero) + 00
            r = obj.send('OR_28001', 0.5);
            done = strcmp(strtrim(obj.asciiText(r)),'09');
        end

        % ============ ★ v2.0.2: Normal 模式硬件直读 SENT (真实命令序列) ============
        function enterNormalMode(obj)
        %ENTERNORMALMODE 进入 SENT 硬件直读模式 (GUI 活动日志实录序列)
        %   OS_11 (CB SENT 设置) + OW_2800103 (StrtCycShdw 启动测量循环+SENT)
        %   + EO_ 配置 (打开 CB SENT 解码器)。必须先在命令模式。
            if ~obj.startSeqDone
                obj.startCommandMode();
            end
            obj.send('OS_11', 0.3);                 % CB 输出/SENT 解码设置
            obj.send('OW_2800103', 0.5);            % 0x03=StrtCycShdw 启动循环+SENT
            eo = obj.sentDirectCmd;
            if isempty(eo), eo = 'EO_1000000000F800'; end
            obj.send(eo, 0.5);                      % EO_ 配置: CB SENT 解码器
            pause(0.15);
            obj.sdmAccum = containers.Map('KeyType','double','ValueType','double');
        end

        function ok = exitNormalMode(obj)
        %EXITNORMALMODE 退出直读模式回命令模式 (GUI Quit: 0x07 停循环 + StrtCmdMd)
            obj.send('OW_2800107', 0.4);
            obj.send('OWT28003727EA9', 0.6);
            r = obj.send('OR_28001', 0.5);
            ok = strcmp(strtrim(obj.asciiText(r)),'72');
            obj.startSeqDone = ok;
        end

        function ok = restartSentLoop(obj)
        %RESTARTSENTLOOP ★ v4.2: 串口命令模式 ER_002 NAK 后重建 SENT 循环
        %   OWI 慢通道触发序列(1B/0B/0E)或模式切换会停掉 StrtCycShdw,
        %   重发 OW_2800103 + EO_ 即可恢复, 不必重新 probe()。
            ok = false;
            if obj.simMode, ok = true; return; end
            obj.send('OW_2800103', 0.5);
            eo = obj.sentDirectCmd;
            if isempty(eo), eo = 'EO_1000000000F800'; end
            obj.send(eo, 0.5);
            pause(0.15);
            ok = true;
        end

        function [fc1,fc2,sdmId,sdmData,status] = readSentFcAuto(obj)
        %READSENTFCFAUTO ★ v4.2: 无论 OWI/Normal/串口命令模式, FC1/FC2 一律走 ER_002 SENT 解码器
        %   - normal/cmd: 直接 readSentDirect() (CB SENT 解码器常开)
        %   - owi: 临时 enterNormalMode() -> 读 ER_002 -> exitNormalMode() 恢复命令模式
        %   ★ v4.2: cmd/normal 若 ER_002 NAK (SENT 循环被 OWI 读/切换打断), 自动重建循环后重试一次
            if obj.simMode
                [fc1,fc2,sdmId,sdmData,status] = readSentDirect(obj); return;
            end
            modeWas = obj.sentMode;
            seqWas = obj.startSeqDone;
            needRestore = ~any(strcmp(modeWas,{'normal','cmd'}));
            if needRestore, enterNormalMode(obj); end
            try
                [fc1,fc2,sdmId,sdmData,status] = readSentDirect(obj);
                if fc1 < 0 && ~needRestore
                    if strcmp(modeWas,'normal')
                        enterNormalMode(obj);
                    else
                        restartSentLoop(obj);
                    end
                    [fc1,fc2,sdmId,sdmData,status] = readSentDirect(obj);
                end
            catch ME
                if needRestore
                    try, exitNormalMode(obj); catch, end
                    obj.startSeqDone = seqWas;
                end
                rethrow(ME);
            end
            if needRestore
                exitNormalMode(obj);
                obj.startSeqDone = seqWas;
            end
        end

        function [fc1,fc2,sdmId,sdmData,status] = readSentDirect(obj)
        %READSENTDIRECT Normal 模式硬件直读 SENT 值 (v2.0.2 真实命令)
        %   ER_002 -> 8 字节: FC1_word(2B) AUX1(2B) FC2_word(2B) AUX2(2B)
        %            FC = word & 0x0FFF (12bit), 高 4 位 = SENT 状态 nibble
        %   ES_004 -> 4 条 SDM, 每条 4 字节: ID(1B) DATA(2B) EXTRA(1B)
        %   SDM 自动累积进 obj.sdmAccum。
            fc1=-1; fc2=-1; sdmId=0; sdmData=0; status=-1;
            % ★ v4.2: 已知 SDM ID 表 — ES_004 偶发串入 ER_002 应答(如 0x30/0xB0/0xF0),
            %   只接受表内 ID, 避免温度页累积到伪 ID 导致"未读到数据"。
            validIds = [3 1 5 4 7 6 8 2 9 35 11 10 16 128 129 43 42 44 27 13 12 14 147 148 149 150 151];
            if obj.simMode
                obj.simSentCycle = obj.simSentCycle + 1;
                if mod(obj.simSentCycle,2)==1
                    sdmId = 0x01; sdmData = 0x0A00;
                else
                    sdmId = 0x10; sdmData = 0x0319;
                end
                if sdmId > 0
                    obj.sdmAccum(sdmId) = sdmData;
                end
                fc1 = 207; fc2 = 0; status = 0;
                return;
            end
            for k = 1:4
                % 快通道: ER_002 -> 8 字节
                r1 = obj.send(obj.sentRdCmd, 0.6);
                b1 = obj.asciiHexToBytes(obj.asciiText(r1));
                if numel(b1) >= 8
                    % ★ v4.2 定稿: ER_002 = 连续2帧, 每帧4字节
                    %   byte0[7:4]=status, byte0[3:0]+byte1=FC1(12bit)
                    %   FC2 三个 nibble 低位在前打包 (瑞萨官方说明), 由 parseSentFastFrame 解析:
                    %     b(3)[7:4]=FC2[3:0], b(3)[3:0]=FC2[7:4], b(4)[7:4]=FC2[11:8]
                    %   旧公式把 nibble 读反, FC2 在 47/303/3871 间乱跳; 修正后稳定 3870~3874。
                    fc1 = bitand(b1(1)*256 + b1(2), 0x0FFF);
                    [fc2, status] = zssc4169_cbascii.parseSentFastFrame(b1, fc1);
                    % 慢通道: ES_004 -> 4 条 SDM (II:DDDD:EE, asciiHex 自动去冒号)
                    r2 = obj.send(obj.sentRdSdm, 0.6);
                    b2 = obj.asciiHexToBytes(obj.asciiText(r2));
                    for retry = 1:3
                        if ~isempty(b2) && any(ismember(b2(1:4:end),validIds)), break; end
                        pause(0.05);
                        r2 = obj.send(obj.sentRdSdm, 0.6);
                        b2 = obj.asciiHexToBytes(obj.asciiText(r2));
                    end
                    sdmId = 0; sdmData = 0;
                    for i = 1:4:numel(b2)-3
                        sid = b2(i);
                        sdata = b2(i+1)*256 + b2(i+2);
                        if sid > 0 && any(sid==validIds)
                            obj.sdmAccum(sid) = sdata;
                            if sdmId == 0
                                sdmId = sid; sdmData = sdata;
                            end
                        end
                    end
                    return;
                end
                pause(0.05);
            end
        end

        function rows = readSlowChannelDirect(obj)
        %READSLOWCHANNELDIRECT Normal 模式慢通道 SDM — 由硬件直读累积构建
        %   SENT 帧逐帧携带一条 SDM, 累积后按 ID 去重。返回与 readSlowChannel 同构。
            SDM_ID_NAME = containers.Map( ...
                {3,1,5,4,7,6,8,2,9,35,11,10,128,129,43,42,44,27,13,12,14,147,148,149,150,151}, ...
                {'FB_OP','T_int','FC1','HB_OP','BRSCM','FC2','T_ext','Diag0','Status','Sdm9', ...
                 'Vdd','Vic','Res1','Res2','Res3','Res4','Res5','Res6','Res7','Res8','Res9', ...
                 'Res10','Res11','Res12','Res13','Res14'});
            rows = struct('slot',{},'sdmId',{},'name',{},'dataWord',{},'dataByte',{},'enabled',{});
            keys = sort(cell2mat(obj.sdmAccum.keys));
            for i = 1:numel(keys)
                id = keys(i);
                dw = obj.sdmAccum(id);
                if id > 0 && SDM_ID_NAME.isKey(id)
                    nm = SDM_ID_NAME(id);
                elseif id > 0
                    nm = 'Reserved';
                else
                    nm = '(off)';
                end
                rows(end+1) = struct('slot',i-1,'sdmId',id,'name',nm, ...
                    'dataWord',dw,'dataByte',bitand(dw,255),'enabled',id>0); %#ok<AGROW>
            end
        end

        % ============ 标定专用命令 (Calibration) ============
        function done = runMeasCyc(obj, opts)
        %RUNMEASCYC 启动测量周期 (cmd 0B) 并按配置跑所有测量任务
        %   opts: bit7=avg, bit6=autozero 等, 默认 0x64
            if nargin<2||isempty(opts), opts = 0x64; end
            obj.send(sprintf('OW_280030B%02X00', opts), 0.4);
            r = obj.send('OR_28001', 0.6);
            done = strcmp(strtrim(obj.asciiText(r)),'0B');
        end

        function done = runCondCyc(obj)
        %RUNCONDCYC 启动调理周期 (cmd 0E), 含初始化
            obj.send('OW_280030E0000', 0.4);
            r = obj.send('OR_28001', 0.6);
            done = strcmp(strtrim(obj.asciiText(r)),'0E');
        end

        function w = readShdwWord(obj, addr)
        %READSHDWWORD 读 Shadow 单字 (cmd 20): OW_2800320<addr>00 -> OR_28003
            w = -1;
            cmd = sprintf('OW_2800320%02X00', addr);
            for k = 1:6
                obj.send(cmd,0.25);
                r = obj.send('OR_28003',0.5);
                b = obj.asciiHexToBytes(obj.asciiText(r));
                if numel(b)>=3 && b(1)==0x20
                    w = b(2)*256+b(3); return;
                end
                pause(0.1);
            end
        end

        function ok = writeShdwWord(obj, addr, val)
        %WRITESHDWWORD 写 Shadow 单字 (cmd 21): OW_2800321<addr><hi><lo>
            hi = bitshift(bitand(val,0xFF00),-8); lo = bitand(val,0xFF);
            obj.send(sprintf('OW_2800321%02X%02X%02X',addr,hi,lo), 0.3);
            r = obj.send('OR_28001',0.4);
            ok = ~isempty(r);
        end

        function data = readShdwBurst(obj)
        %READSHDWBURST 读 Shadow 全部 (cmd 22), 返回字节数组
            obj.send('OW_2800322' ,0.3);
            % 读 128 字 = 256 字节, 分段读 (C6 = 198 字节上限, 分两次)
            r1 = obj.send('OR_282C6', 1.0);
            b1 = obj.asciiHexToBytes(obj.asciiText(r1));
            r2 = obj.send('OR_2820A', 0.8);
            b2 = obj.asciiHexToBytes(obj.asciiText(r2));
            data = [b1 b2];
        end

        function ok = writeShdwBurst(obj, words)
        %WRITESHDWBURST 写 Shadow burst (cmd 23)
        %   words: 字数组, 从 shadow 页起始地址连续写入
        %   ★ 实际页基址/长度依标定字段分布, 由调用方按手册给全页数据
        %   命令: OW_2800323<startLo><count-1><data...>  (简化: 从0起写)
            if nargin<2||isempty(words), ok=false; return; end
            n = numel(words);
            bytes = zeros(1,2*n);
            for k=1:n
                bytes(2*k-1)=bitshift(bitand(words(k),0xFF00),-8);
                bytes(2*k)  =bitand(words(k),0xFF);
            end
            % 分块, 每块 <= 0xC6 字节 (198)
            ok = true;
            pos = 1; startAddr = 0;
            while pos <= numel(bytes)
                chunk = bytes(pos:min(pos+198-1,end));
                cmd = sprintf('OW_2800323%02X%02X', mod(startAddr,256), numel(chunk)-1);
                cmd = [cmd sprintf('%02X',chunk)];
                obj.send(cmd, 0.5);
                startAddr = startAddr + numel(chunk);
                pos = pos + numel(chunk);
            end
        end

        function valid = nvmWrAuthValid(obj)
        %NVMWRAuthVALID 检查 NVM 写授权 (cmd 14): 返回 140000=禁用 / 140001=启用
            obj.send('OW_28003140000', 0.3);
            r = obj.send('OR_28003', 0.6);
            t = strtrim(obj.asciiText(r));
            valid = ~isempty(strfind(t,'140001'));
        end

        function ok = nvmWrAuth(obj, keyHex)
        %NVMWRAuth 写 NVM 写授权 (cmd 15), 默认 key = 3c5b
        %   手册示例: 15 3c5b 授权; 之后 14 140001 检查为 Enabled
            if nargin<2||isempty(keyHex), keyHex = '3c5b'; end
            keyHex = lower(strrep(char(keyHex),' ',''));
            obj.send(sprintf('OW_2800315%s', keyHex), 0.4);
            ok = obj.nvmWrAuthValid();
        end

        function ok = cpShdwToNvm(obj, pageCode)
        %CPSHDTONVM 将 Shadow 页固化到 NVM (cmd 1A), 轮询直到完成
        %   pageCode: '0001'=OUT1 '0002'=DATA0 ... '0080'=COND0 '0100'=MEAS '0200'=APPL
        %   返回时页 CRC 自动更新; 固化期间返回 00, 完成返回 1A
            obj.send(sprintf('OW_280031A%s', upper(char(pageCode))), 0.4);
            for k = 1:40
                r = obj.send('OR_28001', 0.5);
                t = strtrim(obj.asciiText(r));
                if ~isempty(strfind(t,'1A')), ok = true; return; end
                pause(0.2);
            end
            ok = false;
        end

        function [ok, msg] = probe(obj)
        %PROBE 完整探测: 打开->硬件信息->进入命令模式->读产品码
            ok = false;
            obj.open();
            info = obj.getHardwareInfo();
            msg = info;
            if ~obj.startCommandMode()
                msg = sprintf('%s\n错误: ASIC 未响应命令模式 (检查 OWI 接线/上拉/K7跳线)', info);
                return;
            end
            code = obj.readProductCode();
            if code < 0
                msg = sprintf('%s\n错误: 读产品码失败', info);
            else
                ok = true;
                msg = sprintf('%s\n产品码: 0x%04X (ZSSC4169 系列)', info, code);
            end
        end

        function r = simResponse(obj, cmd)
        %SIMRESPONSE 仿真应答 (ASCII-hex 格式, 与真实 CB 命令-应答语义对齐)
        %   ★ 真实硬件语义: OR_28001 回显"最近写命令字节", OR_28003 返回
        %     "最近读命令指定的数据块"。仿真用 simCmdEcho/simReadKind 记录命令
        %     意图, 使 readProductCode/readIcStatus/readFc1/readFc2/runMeasCyc/
        %     startMeasurement 等在仿真与真实下走同一套判定逻辑。
            c = char(cmd);
            r = [6 13 10];   % 默认 ACK
            % ★ v3.2: testSendMap 命中时优先返回注入的 ASCII-hex (自检回归真实帧用)
            if ~isempty(obj.testSendMap) && obj.testSendMap.isKey(c)
                r = [6 double(char(obj.testSendMap(c))) 13 10];
                return;
            end

            % ---- 写命令: 记录 OR_28001 回显字节 + OR_28003 待返回数据种类 ----
            if strcmp(c,'OWT28003727EA9')
                obj.simCmdEcho = 0x72;                       % StartCmdMd
            elseif strcmp(c,'OW_28003096400')
                obj.simCmdEcho = 0x09;                       % StartMeasurement
            elseif strncmp(c,'OW_280030B',10)
                obj.simCmdEcho = 0x0B;                       % RunMeasCyc
            elseif strcmp(c,'OW_280030E0000')
                obj.simCmdEcho = 0x0E;                       % RunCondCyc
            elseif strcmp(c,'OW_280017C')
                obj.simCmdEcho = 0x7C; obj.simReadKind = '7C';  % 产品码
            elseif strcmp(c,'OW_2800160')
                obj.simCmdEcho = 0x60; obj.simReadKind = '60';  % IC 状态
            end
            % NVM 单字读 cmd 24: OW_2800324<hi><lo> (实测 ManufA ID @3F8/9/A)
            tok24 = regexp(c,'^OW_2800324([0-9A-Fa-f]{2})([0-9A-Fa-f]{2})$','tokens');
            if ~isempty(tok24)
                a = hex2dec([tok24{1}{1} tok24{1}{2}]);
                obj.simCmdEcho = 0x24;
                if a==0x3F8,      obj.simReadKind = '2403F8';    % 0431
                elseif a==0x3F9,  obj.simReadKind = '2403F9';    % F859
                elseif a==0x3FA,  obj.simReadKind = '2403FA';    % 274E
                else,             obj.simReadKind = '24';
                end
            end
            tok = regexp(c,'^OW_280032E([0-9A-Fa-f]{2})00$','tokens');
            if ~isempty(tok)
                a = hex2dec(tok{1}{1});
                obj.simCmdEcho = 0x2E;
                if a==0x2A,      obj.simReadKind = '2E2A';    % br1_norm -> FC1
                elseif a==0x2C,  obj.simReadKind = '2E2C';    % hbr1_norm -> FC2
                elseif a>=0x48 && a<=0x7A
                                 obj.simReadKind = sprintf('2EMEM%02X',a);  % 慢通道
                else,            obj.simReadKind = '2E';
                end
            end

            % ---- 固定文本应答 ----
            switch c
                case 'V',     r = [6 double('V4.23 ZMD AG 2024') 13 10];
                case 'V_HW',  r = [6 double('SSC CB V4.1 : SSC EB N032 - ZSSC4169') 13 10];
                case 'T_050', r = [6 13 10];
                case 'OWT28003727EA9', r = [6 13 10];
            end

            % ---- 读应答: 与真实命令-应答语义一致 ----
            if strcmp(c,'OR_28001')
                if obj.simCmdEcho < 0
                    r = [6 double('72') 13 10];              % 未记录命令时回退到进入命令模式响应
                else
                    r = [6 double(sprintf('%02X',obj.simCmdEcho)) 13 10];
                end
            elseif strcmp(c,'OR_28003')
                if strncmp(obj.simReadKind,'2EMEM',5)
                    a = hex2dec(obj.simReadKind(6:end));
                    if obj.simSlowMem.isKey(a)
                        v = obj.simSlowMem(a);
                    else
                        v = 0;                               % 未列出的慢通道地址=关
                    end
                    r = [6 double(sprintf('2E%04X',v)) 13 10];
                else
                    switch obj.simReadKind
                        case '2E2A', r = [6 double('2E0332') 13 10];  % 0x0332=818 -> FC1=205
                        case '2E2C', r = [6 double('2E033C') 13 10];  % 0x033C=828 -> FC2=207
                        case '7C',   r = [6 double('7C69D3') 13 10];  % 产品码 (与真实芯片一致)
                        case '60',   r = [6 double('600000') 13 10];  % IC 状态: 无错误
                        case '2403F8', r = [6 double('240431') 13 10];  % NVM ManufA ID 字0 (实测)
                        case '2403F9', r = [6 double('24F859') 13 10];  % NVM ManufA ID 字1 (实测)
                        case '2403FA', r = [6 double('24274E') 13 10];  % NVM ManufA ID 字2 (实测)
                        otherwise,   r = [6 double('7C69D3') 13 10];
                    end
                end
                obj.simReadKind = '';                        % 单次读后复位
            elseif strcmp(c,'OR_28079')
                r = [6 double('2C2528115C3C384B5C004E194E659A4260420005F') 13 10];
            end

            % ★ v2.0.2: CB 设置/芯片启停循环 + SENT 硬件直读仿真
            if any(strcmp(c, {'T00000','T11050','T01005','IS_07','OS_11','OW_2800103','OW_2800107'})) ...
                    || strncmp(c,'EO_',3)
                r = [6 13 10];   % 仅 ACK
            elseif strncmp(c,'ER_',3)
                % ★ v2.0.2: 快通道 — ER_002 -> 8 字节 (FC1_word AUX1 FC2_word AUX2)
                r = [6 double('00CD000000CF000C') 13 10];
            elseif strncmp(c,'ES_',3)
                % ★ v2.0.2: 慢通道 — ES_004 -> 4 条 SDM (II:DDDD:EE 格式)
                obj.simSentCycle = obj.simSentCycle + 1;
                if mod(obj.simSentCycle,2)==1
                    sdmId = 0x01; sdmData = 0x0308; otherId = 0x10; otherData = 0x00CB;
                else
                    sdmId = 0x10; sdmData = 0x00CB; otherId = 0x01; otherData = 0x0308;
                end
                if sdmId > 0
                    obj.sdmAccum(sdmId) = sdmData;
                end
                hexStr = sprintf('%02X:%04X:00%02X:%04X:00%02X:%04X:00%02X:%04X:00', ...
                    sdmId, sdmData, otherId, otherData, sdmId, sdmData, otherId, otherData);
                r = [6 double(hexStr) 13 10];
            end
        end
    end

    methods (Static)
        function [fc2, status] = parseSentFastFrame(b, fc1) %#ok<INUSD>
        %PARSESENTFASTFRAME 从 ER_002 快通道第1帧解析 FC2 / status (v4.2 定稿)
        %   瑞萨官方解析说明 (与 Python v4.2 同口径, 只用 ER_002 应答):
        %     返回 40C4D1FD: 4=状态位, 0C4=快通1(196), D1F->快通2=0xF1D(3869), D=校验码
        %     即 SENT 快通道 FC2 的 3 个 nibble 是【低位在前】打包:
  		  %       b(3)[7:4] = FC2[3:0]   (低位 nibble 先发)
  		  %       b(3)[3:0] = FC2[7:4]
  		  %       b(4)[7:4] = FC2[11:8]  (高位 nibble 后发)
  		  %       FC2 = FC2[11:8]*256 + FC2[7:4]*16 + FC2[3:0]
  		  % 旧公式 ((b3<<8|b4)>>4) 把 nibble 顺序读反, FC2 在 47/303/3871 乱跳。
            b = double(b);   % 避免字面量 uint8 与算术类型冲突
            status = floor(b(1)/16);
            n4 = floor(b(3)/16);            % b(3)[7:4] = FC2[3:0]
            n5 = mod(b(3),16);            % b(3)[3:0] = FC2[7:4]
            n6 = floor(mod(b(4),256)/16); % b(4)[7:4] = FC2[11:8]
            fc2 = n6*256 + n5*16 + n4;
        end
    end
end
