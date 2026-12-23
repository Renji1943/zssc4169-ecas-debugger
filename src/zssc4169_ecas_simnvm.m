function words = zssc4169_ecas_simnvm(cfg, pageBase)
%ZSSC4169_ECAS_SIMNVM  离线仿真: 按页基址生成 64 字 NVM 页内容
%
%   words = zssc4169_ecas_simnvm(cfg, pageBase)   % 64x1 uint16
%
%   pageBase : 页起始地址 (0x000 Out1, 0x040 Data0, ..., 0x200 Meas, 0x240 AppCfg ...)
%
%   数据来源:
%     * Data0 (0x040): 由 cfg.channels 的 (cVal,weight) 按寄存器布局打包
%       (与芯片内部布局一致: 权重 4bit 打包, 系数 sint16)
%     * Out1/Meas/AppCfg/Cond0: 直接取产品 XML <MemoryMap><Pages> 的页字
%     * ManufA 0x3F8~0x3FA 填入示例 NVM ID (真实 ID 需读芯片)
%   仅用于离线演示; 实机调试请以芯片读回为准。

words = zeros(64,1,'uint16');

% ---- XML 页面 (含 Out1/Meas/AppCfg/Cond0) ----
P = zssc4169_ecas_xmlpages();
k = find(P.base == pageBase, 1);
if ~isempty(k)
    words = uint16(P.words{k}(:));
end

% ---- Data0 页: 校准系数 ----
if pageBase == 0x040
    w = zeros(64,1,'uint16');
    fb = cfg.channels.FB;  hb = cfg.channels.HB;
    it = cfg.channels.IcT; et = cfg.channels.ExtT;

    % --- 系数块首字: 多项式阶数 (v1.0 按实板 Data0 布局补齐) ---
    w(0x40-0x40+1) = 2;  w(0x45-0x40+1) = 2;  w(0x4A-0x40+1) = 3;
    w(0x50-0x40+1) = 2;  w(0x55-0x40+1) = 2;  w(0x5A-0x40+1) = 3;
    w(0x6C-0x40+1) = 2;  w(0x71-0x40+1) = 2;

    % --- FB ---
    w(0x41-0x40+1) = pack3(fb.wOffset(3), fb.wOffset(2), fb.wOffset(1), 0);
    w(0x42-0x40+1) = uint16(mod(fb.cValOffset(3),65536));
    w(0x43-0x40+1) = uint16(mod(fb.cValOffset(2),65536));
    w(0x44-0x40+1) = uint16(mod(fb.cValOffset(1),65536));
    w(0x46-0x40+1) = pack3(fb.wGain(3), fb.wGain(2), fb.wGain(1), 0);
    w(0x47-0x40+1) = uint16(mod(fb.cValGain(3),65536));
    w(0x48-0x40+1) = uint16(mod(fb.cValGain(2),65536));
    w(0x49-0x40+1) = uint16(mod(fb.cValGain(1),65536));
    w(0x4B-0x40+1) = uint16(fb.wPrimary(4)*4096 + fb.wPrimary(3)*256 + fb.wPrimary(2)*16 + fb.wPrimary(1));
    w(0x4C-0x40+1) = uint16(mod(fb.cValPrimary(4),65536));
    w(0x4D-0x40+1) = uint16(mod(fb.cValPrimary(3),65536));
    w(0x4E-0x40+1) = uint16(mod(fb.cValPrimary(2),65536));
    w(0x4F-0x40+1) = uint16(mod(fb.cValPrimary(1),65536));

    % --- HB ---
    w(0x51-0x40+1) = pack3(0, 0, hb.wOffset(1), 0);
    w(0x52-0x40+1) = 0; w(0x53-0x40+1) = 0;
    w(0x54-0x40+1) = uint16(mod(hb.cValOffset(1),65536));
    w(0x56-0x40+1) = pack3(0, 0, hb.wGain(1), 0);
    w(0x57-0x40+1) = 0; w(0x58-0x40+1) = 0;
    w(0x59-0x40+1) = uint16(mod(hb.cValGain(1),65536));
    w(0x5B-0x40+1) = uint16(hb.wPrimary(4)*4096 + hb.wPrimary(3)*256 + hb.wPrimary(2)*16 + hb.wPrimary(1));
    w(0x5C-0x40+1) = uint16(mod(hb.cValPrimary(4),65536));
    w(0x5D-0x40+1) = uint16(mod(hb.cValPrimary(3),65536));
    w(0x5E-0x40+1) = uint16(mod(hb.cValPrimary(2),65536));
    w(0x5F-0x40+1) = uint16(mod(hb.cValPrimary(1),65536));

    % --- 温度 ---
    w(0x6D-0x40+1) = pack3(it.wPrimary(3), it.wPrimary(2), it.wPrimary(1), 0);
    w(0x6E-0x40+1) = uint16(mod(it.cValPrimary(3),65536));
    w(0x6F-0x40+1) = uint16(mod(it.cValPrimary(2),65536));
    w(0x70-0x40+1) = uint16(mod(it.cValPrimary(1),65536));
    w(0x72-0x40+1) = pack3(et.wPrimary(3), et.wPrimary(2), et.wPrimary(1), 0);
    w(0x73-0x40+1) = uint16(mod(et.cValPrimary(3),65536));
    w(0x74-0x40+1) = uint16(mod(et.cValPrimary(2),65536));
    w(0x75-0x40+1) = uint16(mod(et.cValPrimary(1),65536));

    words = w;
end

% ---- ManufA: NVM ID 示例 ----
if pageBase == 0x3C0
    words(0x3F8-0x3C0+1) = uint16(hex2dec('0431'));
    words(0x3F9-0x3C0+1) = uint16(hex2dec('F859'));
    words(0x3FA-0x3C0+1) = uint16(hex2dec('274E'));
end

end

function v = pack3(b2, b1, b0, r)
v = uint16(mod(b2,16)*256 + mod(b1,16)*16 + mod(b0,16) + r);
end
