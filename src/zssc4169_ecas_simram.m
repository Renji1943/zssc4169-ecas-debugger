function ram = zssc4169_ecas_simram(cfg, R)
%ZSSC4169_ECAS_SIMRAM  离线仿真: 由模型结果合成 Output Memory (0x00~0x7F, 128 字)
%
%   ram = zssc4169_ecas_simram(cfg, R)   % uint16 1x128
%
%   仅填充关键寄存器(其余为0), 用于 GUI 在未连芯片时演示 "读 RAM":
%     0x01 FB_raw, 0x04 FB 自动归零 (FB_AZ), 0x0E HB 自动归零 (HB_AZ),
%     0x02 T_raw (片内 PTAT) 或 0x03 T_raw (外部 T_EXT1) —— 按 R.TempSource 选其一,
%     0x11 FB OP, 0x23 T_int out 或 0x25 T_ext out —— 只写所选温度通道,
%     0x28 br1_T_comp (= 调理后温度计数), 0x2A br1_norm, 0x7A SENT FC1
%   地址按 Config-Descript 表23 Output Memory。
%   注: 0x04 必须与 R.FB_AZ 一致, 否则离线 RAM 表按 (0x01-0x04)/2^15 反算的 p 会与模型不符

if nargin < 2 || isempty(R)
    R = zssc4169_ecas_model('Config', cfg);
end
ram = zeros(1,128,'uint16');
put(0x01, R.FB_raw);
put(0x04, R.FB_AZ);                       % 全桥自动归零 0x04 (模型 p=(0x01-0x04)/2^15)
if isfield(R, 'HB_AZ'), put(0x0E, R.HB_AZ); end   % 半桥自动归零 0x0E (若模型算了 HB)
isExt = isfield(R, 'TempSource') && strcmpi(R.TempSource, 'ext');
if isExt
    put(0x03, R.T_raw);                   % 表23 0x03 MeasRslt3 T_EXT1 raw
    put(0x25, round(R.T_outRaw));         % 表23 0x25 T_ext 调理结果
else
    put(0x02, R.T_raw);                   % 表23 0x02 MeasRslt2 PTAT raw
    put(0x23, round(R.T_outRaw));         % 表23 0x23 T_int 调理结果
end
put(0x11, R.FB_OP);
put(0x28, R.T_compRaw);
put(0x2A, R.br1_norm);
put(0x7A, R.FC1);
put(0x7F, 0x0000);

    function put(a, v)
        ram(a+1) = uint16(mod(round(double(v)), 65536));
    end
end
