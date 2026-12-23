function [txt, path] = zssc4169_ecas_versionlog(action, varargin)
%ZSSC4169_ECAS_VERSIONLOG  版本日志文件 (VERSION_LOG.md) 的写入与读取  v1.0
%
%   zssc4169_ecas_versionlog('write')     % 按当前版本信息重写版本日志文件
%   zssc4169_ecas_versionlog('append')    % 追加一条运行记录 (日期/版本/操作)
%   txt = zssc4169_ecas_versionlog('read') % 读取全文 (cellstr)
%   [~, p] = zssc4169_ecas_versionlog('file') % 文件路径 (本函数第一个输出是 txt)
%
%   文件: <程序目录>/VERSION_LOG.md
%   内容: 版本号 / 日期 / 变更明细 (取自 zssc4169_ecas_version 的 changelog)
%          末尾记录每次启动的运行印记

logFile = fullfile(fileparts(mfilename('fullpath')), 'VERSION_LOG.md');

if nargin < 1 || isempty(action), action = 'read'; end

switch lower(action)
    case 'file'
        path = logFile; txt = {};
    case 'write'
        V = zssc4169_ecas_version();
        path = logFile;
        lines = {};
        lines{end+1} = '# ZSSC4169 ECAS 调试程序 版本日志';
        lines{end+1} = '';
        lines{end+1} = sprintf('- 程序: %s', V.name);
        lines{end+1} = sprintf('- 当前版本: %s (%s)', V.versionTag, V.date);
        lines{end+1} = sprintf('- 生成时间: %s', datestr(now, 'yyyy-mm-dd HH:MM:SS'));
        lines{end+1} = '';
        lines{end+1} = '## 变更明细';
        lines{end+1} = '';
        for k = 1:numel(V.changelog)
            lines{end+1} = V.changelog{k}; %#ok<AGROW>
        end
        lines{end+1} = '';
        lines{end+1} = '## 运行印记';
        lines{end+1} = '';
        old = {};
        if exist(logFile, 'file')
            try
                old = fileread(logFile);
                idx = strfind(old, '## 运行印记');
                if ~isempty(idx)
                    tail = old(idx(1):end);
                    parts = regexp(tail, '\n(.*)$', 'tokens', 'once');
                    if ~isempty(parts)
                        old = strsplit(parts{1}, newline);
                    else
                        old = {};
                    end
                end
            catch
                old = {};
            end
        end
        for k = 1:numel(old)
            s = strtrim(old{k});
            if ~isempty(s) && ~strncmp(s, '## ', 3)
                lines{end+1} = s; %#ok<AGROW>
            end
        end
        lines{end+1} = sprintf('- %s | v%s | MATLAB %s | 启动', ...
            datestr(now, 'yyyy-mm-dd HH:MM:SS'), V.version, version);
        txt = lines;
        writeLines(logFile, lines);
    case 'append'
        V = zssc4169_ecas_version();
        path = logFile;
        if nargin >= 2 && ~isempty(varargin{1})
            note = varargin{1};
        else
            note = '运行';
        end
        if ~exist(logFile, 'file')
            zssc4169_ecas_versionlog('write');
        end
        fid = fopen(logFile, 'a', 'n', 'UTF-8');
        if fid < 0, error('无法追加: %s', logFile); end
        c = onCleanup(@() fclose(fid));
        fprintf(fid, '- %s | v%s | %s\n', datestr(now, 'yyyy-mm-dd HH:MM:SS'), V.version, note);
        txt = {};
    case 'read'
        path = logFile;
        if ~exist(logFile, 'file')
            zssc4169_ecas_versionlog('write');
        end
        try
            raw = fileread(logFile);
            txt = strsplit(raw, newline);
        catch ME
            txt = {sprintf('读取失败: %s', ME.message)};
        end
    otherwise
        error('zssc4169:versionlog', '未知动作: %s', action);
end
end

% ======================= 局部函数 =======================
function writeLines(f, lines)
fid = fopen(f, 'w', 'n', 'UTF-8');
if fid < 0, error('无法写入: %s', f); end
c = onCleanup(@() fclose(fid));
for k = 1:numel(lines)
    fprintf(fid, '%s\n', lines{k});
end
end
