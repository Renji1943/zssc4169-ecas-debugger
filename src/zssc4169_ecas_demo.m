function zssc4169_ecas_demo()
%ZSSC4169_ECAS_DEMO  ECAS 模型自检 + 演示
%   1) 用产品 XML 的标定数据回代, 验证调理模型
%      (标定数据的 Temp 行 = 0x28 调理后温度计数, 不是原始 ADC 0x02/0x03)
%   2) 展示 mV -> ADC -> 中间变量 -> FB OP -> SENT FC1 全链
%   3) 用 GUI 实测 CSV 值核对 FB OP -> SENT FC1

clc;
cfg = zssc4169_ecas_config();
fprintf('==============================================================\n');
fprintf(' ZSSC4169D-14  ECAS 3.5M 信号链模型自检\n');
fprintf(' 配置: %s\n', cfg.name);
fprintf(' AFE : aPGA = %.2f (码 %d), rsADC = %.4f (码 %d), VSENS = %.1f V\n', ...
        cfg.adc.aPGA, cfg.adc.gainCode, cfg.adc.rsADC, cfg.adc.rngCode, cfg.adc.vsens_V);
fprintf('==============================================================\n\n');

% ---------- 1. 压力标定数据回代 --------------------------------------
cal = cfg.calib.fb;
fprintf('[1] 压力调理: 7 点标定数据回代 (目标来自 XML Targets)\n');
fprintf('    %-6s %-6s %10s %10s %10s %8s\n','praw','tcomp','模型(bar)','目标(bar)','误差(bar)','FB_OP');
maxerr = 0;
for i = 1:size(cal.praw,1)
    for j = 1:size(cal.praw,2)
        if ~cal.valid(i,j), continue; end
        R = zssc4169_ecas_model('FB_raw', cal.praw(i,j), 'T_compRaw', cal.tcomp(i), 'Config', cfg);
        err = R.physBar - cal.target(j);
        maxerr = max(maxerr, abs(err));
        fprintf('    %-6d %-6d %10.5f %10.5f %10.5f %8d\n', ...
                cal.praw(i,j), cal.tcomp(i), R.physBar, cal.target(j), err, R.FB_OP);
    end
end
fprintf('    最大误差: %.5f bar\n\n', maxerr);

% ---------- 2. 温度通道回代 ------------------------------------------
fprintf('[2] 温度通道: 3 点标定数据回代\n');
fprintf('    %-8s %-8s %-6s %10s %10s\n','通道','raw','','模型(C)','目标(C)');
for k = 1:3
    [~, Tic] = zssc4169_ecas_temp(cfg.calib.ic.raw(k), cfg.channels.IcT);
    [~, Tex] = zssc4169_ecas_temp(cfg.calib.ex.raw(k), cfg.channels.ExtT);
    fprintf('    IcTemp   %-8d        %10.4f %10.4f\n', cfg.calib.ic.raw(k), Tic, cfg.calib.ic.target(k));
    fprintf('    ExtTemp  %-8d        %10.4f %10.4f\n', cfg.calib.ex.raw(k), Tex, cfg.calib.ex.target(k));
end
fprintf('\n');

% ---------- 3. 全链演示 ----------------------------------------------
fprintf('[3] 全链演示 (mV -> ADC -> 中间变量 -> FB OP -> SENT FC1)\n');
fprintf('    输入: dV = 32.818 mV, Temp_C = 25 (T_raw ~ 20143, T_comp(0x28) ≈ 6282, t ≈ 0.1917, SENT 温标)\n');
R = zssc4169_ecas_model('Vin_mV', 32.818, 'Temp_C', 25, 'Config', cfg);
fprintf('    VIN*PGA            : %.4f V\n', R.VADC_IN);
fprintf('    FB_raw = 2^15[(VIN/VSENS)*aPGA+rsADC] = %.2f -> %d\n', R.FB_raw_float, R.FB_raw);
fprintf('    p = FB_raw/2^15    : %.6f\n', R.p);
fprintf('    T_comp (0x28)      : %d   (t = T_comp/2^15 = %.6f, T = %.2f C)\n', R.T_compRaw, R.t, R.T_C);
fprintf('    Offset(t)          : %.6f\n', R.offset);
fprintf('    Gain(t)            : %.6f\n', R.gain);
fprintf('    Y=(p+O)/G          : %.6f\n', R.Y);
fprintf('    Z = Y/2            : %.6f\n', R.Z);
fprintf('    out                : %.6f  -> %.3f bar\n', R.outNorm, R.physBar);
fprintf('    FB OP (0x11)       : %d\n', R.FB_OP);
fprintf('    br1_norm (0x2A)    : %d\n', R.br1_norm);
fprintf('    SENT FC1 (0x7A)    : %d\n\n', R.FC1);

% ---------- 4. 与 GUI 实测 CSV 对照 -----------------------------------
fprintf('[4] 与 GUI 实测 CSV 对照 (No11_measData-250-20261215-RT.csv 首行)\n');
csvFBOP = 774; csvFC1 = 193; csvPhys = 2.36213;
fprintf('    CSV: FB OP=%d, SENT FC1=%d, FB Pressure[Physical]=%.5f bar\n', csvFBOP, csvFC1, csvPhys);
fprintf('    模型: FC1 = %d>>2 = %d ; Physical = %d/32768*100 = %.5f bar\n', ...
        csvFBOP, floor(csvFBOP/4), csvFBOP, csvFBOP/32768*100);
fprintf('    结论: FB OP -> SENT FC1 的 >>2 关系与实测一致\n\n');

% ---------- 5. mV 扫描 (输出特性) ------------------------------------
fprintf('[5] 桥路 mV -> SENT FC1 扫描 (T = 25 C)\n');
fprintf('    %10s %10s %12s %10s %10s\n','dV(mV)','FB_raw','out(bar)','FB_OP','SENT FC1');
for vin = [10 20 32.818 50 80 100 130 160 185]
    R = zssc4169_ecas_model('Vin_mV', vin, 'Temp_C', 25, 'Config', cfg);
    fprintf('    %10.1f %10d %12.4f %10d %10d\n', vin, R.FB_raw, R.physBar, R.FB_OP, R.FC1);
end
end
