function ecas_report_data(outFile)
%ECAS_REPORT_DATA  Export numeric tables used by the summary PPT / Excel.
cfg = zssc4169_ecas_config();
% 汇总表/PPT 的示例与标定回代采用 XML 系数 (与 XML Targets 同源);
% cfg.channels.FB 为 2026-12-22 按真板 Data0 回填的系数, 用于实板调试。
cfgXml = cfg;
cfgXml.channels.FB.primary = [-0.013722419738769531 1 0.013722419738769531 0];
cfgXml.channels.FB.gain    = [0.717193603515625 -0.533966064453125 -0.03000354766845703];
cfgXml.channels.FB.offset  = [-0.25567626953125 0.3013916015625 -0.045581817626953125];
out = struct();

% ---- 1) chain example: Vin=32.818 mV, 25 degC ----
R = zssc4169_ecas_model('Vin_mV', 32.818, 'Temp_C', 25, 'TempSource', 'ext', 'Config', cfgXml);
e = struct();
e.Vin_mV = R.Vin_mV;  e.VADC_IN = R.VADC_IN;  e.aPGA = R.aPGA; e.rsADC = R.rsADC;
e.VSENS = R.VSENS;    e.FB_raw = R.FB_raw;    e.FB_raw_float = R.FB_raw_float;
e.p = R.p;            e.T_raw = R.T_raw;      e.t = R.t;       e.T_C = R.T_C;
e.T_compRaw = R.T_compRaw;
e.T_outRaw = R.T_outRaw; e.offset = R.offset; e.gain = R.gain;
e.Y = R.Y;            e.Z = R.Z;              e.outNorm = R.outNorm;
e.physBar = R.physBar; e.FB_OP_float = R.FB_OP_float; e.FB_OP = R.FB_OP;
e.br1_norm = R.br1_norm; e.FC1 = R.FC1;
out.example = e;

% ---- 2) mV sweep at 25 degC ----
mv = 0:5:185;   % aPGA=25 时满量程约 187.5 mV (FB_raw 上限 32767)
sw = struct('Vin_mV', mv, 'FB_raw', zeros(size(mv)), 'p', zeros(size(mv)), ...
            'offset', zeros(size(mv)), 'gain', zeros(size(mv)), 'Z', zeros(size(mv)), ...
            'outNorm', zeros(size(mv)), 'physBar', zeros(size(mv)), ...
            'FB_OP', zeros(size(mv)), 'FC1', zeros(size(mv)), 'overRange', zeros(size(mv)));
for k = 1:numel(mv)
    r = zssc4169_ecas_model('Vin_mV', mv(k), 'Temp_C', 25, 'Config', cfgXml);
    sw.FB_raw(k) = r.FB_raw;  sw.p(k) = r.p;  sw.offset(k) = r.offset; sw.gain(k) = r.gain;
    sw.Z(k) = r.Z;  sw.outNorm(k) = r.outNorm;  sw.physBar(k) = r.physBar;
    sw.FB_OP(k) = r.FB_OP;  sw.FC1(k) = r.FC1;  sw.overRange(k) = double(r.overRange);
end
out.sweep = sw;

% ---- 3) temperature sweep at Vin=32.818 mV ----
tc = -40:10:130;
ts = struct('Temp_C', tc, 'T_raw', zeros(size(tc)), 'T_compRaw', zeros(size(tc)), 't', zeros(size(tc)), ...
            'offset', zeros(size(tc)), 'gain', zeros(size(tc)), ...
            'outNorm', zeros(size(tc)), 'physBar', zeros(size(tc)), ...
            'FB_OP', zeros(size(tc)), 'FC1', zeros(size(tc)));
for k = 1:numel(tc)
    r = zssc4169_ecas_model('Vin_mV', 32.818, 'Temp_C', tc(k), 'TempSource', 'ext', 'Config', cfgXml);
    ts.T_raw(k) = r.T_raw;  ts.T_compRaw(k) = r.T_compRaw;  ts.t(k) = r.t;  ts.offset(k) = r.offset;  ts.gain(k) = r.gain;
    ts.outNorm(k) = r.outNorm;  ts.physBar(k) = r.physBar;
    ts.FB_OP(k) = r.FB_OP;  ts.FC1(k) = r.FC1;
end
out.tsweep = ts;

% ---- 4) calibration back-check ----
cal = struct();
cal.fb.praw = cfg.calib.fb.praw;  cal.fb.traw = cfg.calib.fb.tcomp;
cal.fb.target = cfg.calib.fb.target;  cal.fb.valid = double(cfg.calib.fb.valid);
cal.fb.model = zeros(size(cfg.calib.fb.target));
cal.fb.err = NaN(size(cfg.calib.fb.target));
cal.fb.op = zeros(size(cfg.calib.fb.target));
for i = 1:size(cfg.calib.fb.praw, 1)
    for j = 1:size(cfg.calib.fb.praw, 2)
        if cfg.calib.fb.valid(i, j)
            r = zssc4169_ecas_model('FB_raw', cfg.calib.fb.praw(i,j), 'T_compRaw', cfg.calib.fb.tcomp(i), 'Config', cfgXml);
            cal.fb.model(i,j) = r.physBar;
            cal.fb.err(i,j) = r.physBar - cfg.calib.fb.target(j);
            cal.fb.op(i,j) = r.FB_OP;
        end
    end
end
cal.ic.raw = cfg.calib.ic.raw;  cal.ic.target = cfg.calib.ic.target;
% IcTemp 回代用与 XML Targets 配套的标定系数；实时通道 cfg.channels.IcT 已按真板 Data0 回填，口径不同
chIcXml = cfg.channels.IcT;
chIcXml.primary = cfg.calib.ic.xmlPrimary;
cal.ic.model = zeros(size(cal.ic.raw));
for k = 1:numel(cal.ic.raw)
    [~, cal.ic.model(k)] = zssc4169_ecas_temp(cal.ic.raw(k), chIcXml);
end
cal.ic.err = cal.ic.model - cal.ic.target;
cal.ex.raw = cfg.calib.ex.raw;  cal.ex.target = cfg.calib.ex.target;
cal.ex.model = zeros(size(cal.ex.raw));
for k = 1:numel(cal.ex.raw)
    [~, cal.ex.model(k)] = zssc4169_ecas_temp(cal.ex.raw(k), cfg.channels.ExtT);
end
cal.ex.err = cal.ex.model - cal.ex.target;
out.cal = cal;

% ---- 5) channel coefficients ----
chs = {'FB','HB','IcT','ExtT'};
co = struct();
for c = 1:numel(chs)
    ch = cfgXml.channels.(chs{c});
    s = struct();
    s.name = ch.name;  s.kind = ch.kind;
    s.primary = ch.primary;
    if isfield(ch, 'gain'),   s.gain = ch.gain;     else, s.gain = [];     end
    if isfield(ch, 'offset'), s.offset = ch.offset; else, s.offset = [];   end
    if isfield(ch, 'cValGain'),   s.cValGain = ch.cValGain;     else, s.cValGain = [];     end
    if isfield(ch, 'wGain'),      s.wGain = ch.wGain;           else, s.wGain = [];        end
    if isfield(ch, 'cValOffset'), s.cValOffset = ch.cValOffset; else, s.cValOffset = [];   end
    if isfield(ch, 'wOffset'),    s.wOffset = ch.wOffset;       else, s.wOffset = [];      end
    if isfield(ch, 'cValPrimary'), s.cValPrimary = ch.cValPrimary; else, s.cValPrimary = []; end
    if isfield(ch, 'wPrimary'),    s.wPrimary = ch.wPrimary;       else, s.wPrimary = [];     end
    co.(chs{c}) = s;
end
out.coef = co;

% ---- 6) ADC examples ----
av = [32.818 36.5 42.0 0 180];
az = zeros(size(av)); avin = zeros(size(av)); anorm = zeros(size(av));
for k = 1:numel(av)
    [z, info] = zssc4169_ecas_mv2adc(av(k), cfg.adc);
    az(k) = z; avin(k) = info.VADC_IN_V; anorm(k) = info.norm;
end
out.adc = struct('Vin_mV', av, 'Z', az, 'VADC_IN_V', avin, 'norm', anorm, ...
                 'aPGA', cfg.adc.aPGA, 'rsADC', cfg.adc.rsADC, 'VSENS', cfg.adc.vsens_V, ...
                 'gainCode', cfg.adc.gainCode, 'rngCode', cfg.adc.rngCode, ...
                 'gainTable', cfg.adc.gainTable, 'rngTable', cfg.adc.rngTable, ...
                 'tempGainCode', cfg.adc.tempGainCode, 'tempRngCode', cfg.adc.tempRngCode, ...
                 'tempGain', cfg.adc.tempGain, 'tempRng', cfg.adc.tempRng);

% ---- 7) live board measured values (from 2026-12 test on COM3) ----
lv = struct();
lv.addr = [1 2 3 17 35 37 40 42 44 121 122];
lv.name = {'FB_raw','T_int_raw','T_ext_raw','FB_OP','T_int_out','T_ext_out','br1_T_comp','br1_norm','hbr1_norm','FC2','FC1'};
lv.value = [2914 15072 19976 788 9476 5422 5422 788 1308 0 197];
lv.note = {'FB Raw (MeasRslt1)','T_int raw','T_ext raw','FB OP 0x11','T_int out 0x23','T_ext out 0x25','br1_T_comp = 0x25 (comp source = conditioned temp)','br1_norm = min(FB_OP,16352)','hbr1_norm','FC2 = 0','FC1 = 788 >> 2 = 197'};
out.live = lv;

txt = jsonencode(out);
fid = fopen(outFile, 'w');
fwrite(fid, txt, 'char');
fclose(fid);
fprintf('WROTE %s (%d bytes)\n', outFile, numel(txt));
end
