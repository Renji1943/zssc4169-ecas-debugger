function S = zssc4169_ecas_guiset(action, varargin)
%ZSSC4169_ECAS_GUISET  GUI 设置 (窗口位置/大小/字号缩放/当前页签) 本地保存  v1.0
%
%   S = zssc4169_ecas_guiset('load')          % 读取设置 (文件不存在返回默认)
%   S = zssc4169_ecas_guiset('save', S)        % 保存设置到 <程序目录>/gui_settings.json
%   f = zssc4169_ecas_guiset('file')           % 设置文件路径
%
%   设置项:
%     .pos      [1x4] 窗口位置与大小 (left bottom width height)
%     .fontScale 界面字号缩放 (0.7 ~ 2.0, 1 = 默认)
%     .lastTab  上次停留的页签索引 (1-based)
%     .cfgFile  上次选择的配置文件路径
%     .split    左右分栏宽度 (左栏像素)
%     .stamp    保存时间

setFile = fullfile(fileparts(mfilename('fullpath')), 'gui_settings.json');

if nargin < 1 || isempty(action), action = 'load'; end

switch lower(action)
    case 'file'
        S = setFile;
    case 'load'
        S = defaultSet();
        if ~exist(setFile, 'file')
            return;
        end
        try
            txt = fileread(setFile);
            raw = jsondecode(txt);
        catch ME
            warning('zssc4169:guiset', '读取 GUI 设置失败: %s', ME.message);
            return;
        end
        if isfield(raw, 'pos') && numel(raw.pos) == 4
            S.pos = double(raw.pos(:)');
        end
        if isfield(raw, 'fontScale') && isfinite(raw.fontScale)
            S.fontScale = double(raw.fontScale);
        end
        if isfield(raw, 'lastTab') && isfinite(raw.lastTab)
            S.lastTab = double(raw.lastTab);
        end
        if isfield(raw, 'cfgFile') && ischar(raw.cfgFile)
            S.cfgFile = raw.cfgFile;
        end
        if isfield(raw, 'split') && isfinite(raw.split)
            S.split = double(raw.split);
        end
        if isfield(raw, 'stamp') && ischar(raw.stamp)
            S.stamp = raw.stamp;
        end
    case 'save'
        if isempty(varargin) || ~isstruct(varargin{1})
            error('zssc4169:guiset', 'save 需要一个 struct 设置');
        end
        S = varargin{1};
        S = defaultSet_merge(S);
        try
            fid = fopen(setFile, 'w', 'n', 'UTF-8');
            if fid < 0, error('无法写入: %s', setFile); end
            c = onCleanup(@() fclose(fid));
            fprintf(fid, '%s', jsonencode(S));
        catch ME
            error('zssc4169:guiset:write', '保存 GUI 设置失败: %s', ME.message);
        end
    otherwise
        error('zssc4169:guiset', '未知动作: %s', action);
end
end

% ======================= 局部函数 =======================
function S = defaultSet()
S = struct('pos', [30 60 1500 860], 'fontScale', 1.0, 'lastTab', 1, ...
    'cfgFile', '', 'split', 0, 'stamp', '');
end

function S = defaultSet_merge(S)
d = defaultSet();
f = fieldnames(d);
for k = 1:numel(f)
    if ~isfield(S, f{k}) || isempty(S.(f{k}))
        S.(f{k}) = d.(f{k});
    end
end
end
