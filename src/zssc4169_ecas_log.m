function out = zssc4169_ecas_log(action, varargin)
%ZSSC4169_ECAS_LOG  v1.0 运行日志 (文件 + 内存缓存 + 命令窗口)
%
%   用法:
%     zssc4169_ecas_log('init')                  % 在 <程序目录>/logs 下新建会话日志
%     zssc4169_ecas_log('init', logDir)          % 指定日志目录
%     zssc4169_ecas_log('info',  'HW', 'fmt', args...)
%     zssc4169_ecas_log('data',  'HW', 'fmt', args...)   % 读数明细 (落盘 + GUI 日志页)
%     zssc4169_ecas_log('warn',  'HW', 'fmt', args...)
%     zssc4169_ecas_log('error', 'HW', 'fmt', args...)
%     zssc4169_ecas_log('debug', 'HW', 'fmt', args...)
%     txt = zssc4169_ecas_log('tail', n)         % 最近 n 行 (cellstr, 列向量)
%     f   = zssc4169_ecas_log('file')            % 当前日志文件路径
%     zssc4169_ecas_log('open')                  % 资源管理器中打开日志目录
%     zssc4169_ecas_log('close')
%
%   日志行格式: [2026-12-18 14:30:12.345] [INFO ] [HW  ] 消息
%   级别: DEBUG / INFO / DATA / WARN / ERROR
%   INFO/WARN/ERROR 默认同时打印到命令窗口; DATA/DEBUG 只落盘并进入 GUI 日志页缓存.

persistent P
if isempty(P)
    P = struct('inited', false, 'file', '', 'fid', -1, 'cache', {{}}, ...
               'maxCache', 4000, 'echo', true);
end

if nargin < 1 || isempty(action), action = 'file'; end
out = [];

switch lower(action)
    case 'init'
        if P.fid > 0
            try, fclose(P.fid); catch, end
        end
        if isempty(varargin) || isempty(varargin{1})
            logDir = fullfile(fileparts(mfilename('fullpath')), 'logs');
        else
            logDir = varargin{1};
        end
        init_file(logDir);
        V = zssc4169_ecas_version();
        log_emit('INFO', 'SYS', '%s', V.full);
        log_emit('INFO', 'SYS', 'MATLAB %s | 平台 %s | 日志文件 %s', version, computer, P.file);
        out = P.file;

    case 'info'
        auto_init();
        log_emit('INFO', varargin{:});

    case 'data'
        auto_init();
        log_emit('DATA', varargin{:});

    case 'warn'
        auto_init();
        log_emit('WARN', varargin{:});

    case 'error'
        auto_init();
        log_emit('ERROR', varargin{:});

    case 'debug'
        auto_init();
        log_emit('DEBUG', varargin{:});

    case 'tail'
        if isempty(varargin), n = 200; else, n = varargin{1}; end
        if isempty(P.cache)
            out = {''};
        else
            c = P.cache(:);
            if numel(c) > n, c = c(end-n+1:end); end
            out = c;
        end

    case 'file'
        out = P.file;

    case 'open'
        if isempty(P.file)
            auto_init();
        end
        try
            winopen(fileparts(P.file));
        catch ME
            log_emit('WARN', 'LOG', '打开日志目录失败: %s', ME.message);
        end

    case 'setecho'
        if ~isempty(varargin), P.echo = logical(varargin{1}); end

    case 'close'
        if P.fid > 0
            try, fclose(P.fid); catch, end
        end
        P.fid = -1;
        P.inited = false;

    otherwise
        error('zssc4169:logAction', '未知日志动作: %s', action);
end

% ===================== 嵌套辅助函数 (共享 P) =====================
    function init_file(logDir)
        if ~exist(logDir, 'dir'), mkdir(logDir); end
        P.file = fullfile(logDir, sprintf('zssc4169_ecas_%s.log', datestr(now, 'yyyymmdd_HHMMSS')));
        P.fid  = fopen(P.file, 'a', 'n', 'UTF-8');
        if P.fid < 0
            error('zssc4169:logOpen', '无法创建日志文件: %s', P.file);
        end
        P.inited = true;
        P.cache  = {};
    end

    function auto_init()
        if P.inited, return; end
        init_file(fullfile(fileparts(mfilename('fullpath')), 'logs'));
        log_emit('INFO', 'SYS', '%s', zssc4169_ecas_version().full);
    end

    function log_emit(level, module, fmt, varargin)
        if isempty(fmt)
            msg = '';
        elseif isempty(varargin)
            msg = fmt;
        else
            try
                msg = sprintf(fmt, varargin{:});
            catch
                msg = fmt;
            end
        end
        ts   = datestr(now, 'yyyy-mm-dd HH:MM:SS.FFF');
        line = sprintf('[%s] [%-5s] [%-5s] %s', ts, level, module, msg);
        if P.fid > 0
            fprintf(P.fid, '%s\r\n', line);
        end
        P.cache{end+1, 1} = line;
        if numel(P.cache) > P.maxCache
            P.cache = P.cache(end-P.maxCache+1:end);
        end
        if P.echo && any(strcmp(level, {'INFO', 'WARN', 'ERROR'}))
            fprintf('%s\n', line);
        end
    end
end
