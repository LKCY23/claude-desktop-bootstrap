// Consume the public claude-config report. Never read or merge native settings.
ObjC.import('Foundation');
ObjC.import('stdlib');

function reportLocation(report) {
    const artifacts = report.artifacts || {};
    return artifacts.saved && typeof artifacts.json_path === 'string'
        ? '\n完整 JSON：' + artifacts.json_path : '';
}

function failure(message, report) {
    throw new Error(message + (report ? reportLocation(report) : ''));
}

// Render only the supported Desktop preferences from the framework report.
// This is a display mapping, not another settings reader or merge policy.
const preferenceNames = {
    chatTabEnabled: 'Chat 入口', autoModeEnabled: 'Auto 模式',
    builtinBrowserEnabled: '内置浏览器', userThemeMode: '主题', locale: '界面语言', desktopHome: '统一主界面'
};

function preferenceValue(row, side) {
    if (row[side + '_exists'] === false) return '未设置';
    const value = row[side];
    if (typeof value === 'boolean') return value ? '开启' : '关闭';
    if (typeof value !== 'string') return '详见报告';
    if (row.path[1] === 'userThemeMode') {
        return {system: '跟随系统', light: '浅色', dark: '深色'}[value] || '详见报告';
    }
    if (row.path[1] === 'desktopHome') return {standard: '统一 Claude（Chat/Cowork）', off: '仅 Code'}[value] || '详见报告';
    return row.path[1] === 'locale' && /^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$/.test(value)
        ? value : '详见报告';
}

function preferenceSummary(report, applied) {
    const lines = [];
    for (const row of report.decisions || []) {
        if (!Array.isArray(row.path) || row.path.length !== 2 || row.path[0] !== 'settings'
            || !Object.prototype.hasOwnProperty.call(preferenceNames, row.path[1])) continue;
        let status;
        if (row.action === 'unchanged') status = '已一致';
        else if (row.action === 'add') status = applied ? '已新增' : '待新增';
        else if (row.action === 'overwrite') status = applied ? '已更新' : '待更新';
        else if (row.action === 'preserve') status = '按策略保留本机值';
        else if (row.action === 'residual') status = 'Profile 已移除声明，本机值保留';
        else if (row.action === 'conflict') status = '有冲突，未修改';
        else status = '处理方式详见报告';
        const before = preferenceValue(row, 'before');
        const value = ['add', 'overwrite'].includes(row.action)
            ? before + ' → ' + preferenceValue(row, 'after') : before;
        let line = preferenceNames[row.path[1]] + '：' + value + '（' + status + '）';
        if (row.path[1] === 'chatTabEnabled') {
            const semantics = (report.checks || []).find(check => check.name === 'claude_desktop_home_semantics');
            if (semantics && semantics.state === 'overridden') line += '；存储值已被统一主界面配置覆盖，实际界面未验证';
            else if (semantics && semantics.state === 'default_not_verified') line += '；统一主界面默认行为与实际界面未验证';
            else if (semantics && semantics.state === 'unrecognized') line += '；统一主界面存储值无法识别，实际界面未验证';
        }
        if (['preserve', 'conflict'].includes(row.action) && row.incoming_exists === true) {
            line += '；Profile 要求：' + preferenceValue(row, 'incoming');
        }
        lines.push(line);
    }
    return lines.length ? '\n' + lines.join('\n') : '\n报告未列出可展示的偏好明细，请查看完整 JSON。';
}

// This exception authorizes opening the existing binding, never a write.
// The probe stage proves identity was checked; a generic capability error does not.
function configurationUnavailable(report, exitCode) {
    const blockers = report.blockers, checks = report.checks;
    if (exitCode !== '1' || report.status !== 'blocked' || report.ready !== false
        || !Array.isArray(report.errors) || report.errors.length
        || !Array.isArray(blockers) || blockers.length !== 1
        || blockers[0].name !== 'app_preference_interface' || blockers[0].code !== 'capability_unknown'
        || !Array.isArray(checks) || !Array.isArray(report.conflicts) || report.conflicts.length
        || !Array.isArray(report.results) || report.results.length
        || report.preview_only !== true || !report.execution
        || report.execution.started !== false || report.execution.status !== 'preview') return false;
    const blocked = checks.filter(row => ['blocked', 'failed'].includes(row.status));
    return blocked.length === 1 && blocked[0].name === 'app_preference_interface'
        && blocked[0].status === 'blocked' && blocked[0].code === 'capability_unknown'
        && blocked[0].stage === 'preference_interface'
        && checks.some(row => row.name === 'file_preflight' && row.status === 'passed');
}

function readReport(path, exitCode, operation, machineFile, allowUnavailable) {
    let report;
    try {
        const text = $.NSString.stringWithContentsOfFileEncodingError($(path), $.NSUTF8StringEncoding, null);
        report = JSON.parse(ObjC.unwrap(text));
    } catch (error) {
        failure('claude-config 未返回有效 JSON；请查看本次原始输出。');
    }
    if (!report || report.schema_version !== 1) failure('不支持此报告格式，请更新 claude-config。');
    if (!(allowUnavailable && operation === 'plan' && configurationUnavailable(report, exitCode))
        && (exitCode !== '0' || report.status !== 'ok' || report.ready !== true || (report.errors || []).length
            || (report.blockers || []).length)) {
        const issues = (report.errors || []).concat(report.blockers || []);
        let reason = issues.length ? (issues[0].reason || issues[0].code) : '配置检查或应用未完成。';
        if (issues.some(issue => issue.code === 'app_running')) reason = '本次需要写入偏好，但 Claude 仍在运行。请保存工作并用 ⌘Q 正常退出，再点击启动器；不会自动强退应用。';
        if (issues.some(issue => issue.name === 'claude_deployment_scope')) reason = '当前绑定不是已配置好的第三方部署；不会切换部署模式。';
        failure('未启动 Claude：' + reason + (operation === 'plan' ? preferenceSummary(report, false) : ''), report);
    }
    if (report.operation !== operation) failure('配置工具返回了不同的操作结果，已停止启动。', report);
    const target = report.targets && report.targets.length === 1 ? report.targets[0] : null;
    if (!target || target.app !== 'claude-desktop' || typeof target.application !== 'string'
        || !target.application.startsWith('/') || !target.application.endsWith('.app')
        || typeof target.data_root !== 'string' || !target.data_root.startsWith('/')
        || typeof target.machine_file !== 'string' || !target.machine_file.startsWith('/')
        || target.machine_file !== machineFile
        || typeof target.profile !== 'string' || !target.profile.trim()) {
        failure('报告缺少明确的 Claude 启动绑定；请使用支持 Bootstrap 的 claude-config 0.1.4 或更新版本。', report);
    }
    if (target.deployment_mode !== '3p') {
        failure('此启动器用于已配置好的第三方 Claude Desktop。当前绑定不是第三方部署，已停止；不会切换部署模式。', report);
    }
    if (target.data_root !== target.default_third_party_data_root) {
        failure('Machine 绑定的数据目录不是 Claude 原生的第三方目录；普通启动无法选择自定义数据目录，已停止。', report);
    }
    if (!report.artifacts || report.artifacts.saved !== true
        || typeof report.artifacts.json_path !== 'string' || !report.artifacts.json_path.startsWith('/')) {
        failure('完整报告未保存，已停止启动。', report);
    }
    return report;
}

function samePlanTarget(before, after) {
    for (const key of ['machine_file', 'profile', 'application', 'data_root', 'deployment_mode', 'default_third_party_data_root']) {
        if (before.targets[0][key] !== after.targets[0][key]) failure('检查与后续操作的目标绑定不一致，已停止启动。', after);
    }
    if (before.plan_id !== after.plan_id) failure('配置或应用已变化，原计划已失效；请重新启动检查。', after);
}

function openDesktop(application, report) {
    const task = $.NSTask.alloc.init;
    task.launchPath = '/usr/bin/open';
    task.arguments = ['-a', application];
    try {
        task.launch;
        task.waitUntilExit;
        if (task.terminationStatus !== 0) failure('macOS 未能打开绑定的 Claude，请查看本次报告。', report);
    } catch (error) {
        failure('macOS 未能打开绑定的 Claude，请查看本次报告。', report);
    }
}

function run(args) {
    try {
        const mode = args[0];
        if (!['check', 'preview', 'launch', 'launch-unapplied'].includes(mode)) failure('无效的启动器操作。');
        const plan = readReport(args[1], args[2], 'plan', args[3], mode !== 'launch');
        if (!/^[0-9a-f]{64}$/.test(plan.plan_id || '')) failure('报告没有可校验的计划标识。', plan);
        if (plan.preview_only !== true || !plan.execution || plan.execution.started !== false
            || plan.execution.status !== 'preview') failure('预览报告的执行状态不正确，已停止。', plan);
        const unavailable = configurationUnavailable(plan, args[2]);
        if (mode === 'check') return (unavailable ? 'skip:' : '') + plan.plan_id;
        if (mode === 'preview' && unavailable) return 'Claude Bootstrap · 配置未同步\n'
            + '应用身份和第三方绑定已核对，偏好接口尚未核验；普通启动将保留现有配置并跳过写入。'
            + '\n本次仅预览，未应用配置、未启动 Claude。' + preferenceSummary(plan, false) + reportLocation(plan);
        if (mode === 'preview') return 'Claude Bootstrap · 配置预览\n' + plan.summary.changes
            + ' 项配置差异；未应用配置、未启动 Claude。' + preferenceSummary(plan, false) + reportLocation(plan);
        if (mode === 'launch-unapplied') {
            const rechecked = readReport(args[4], args[5], 'plan', args[3], true);
            if (!unavailable || !configurationUnavailable(rechecked, args[5])) failure('启动条件已变化，请重新检查。', rechecked);
            samePlanTarget(plan, rechecked);
            openDesktop(rechecked.targets[0].application, rechecked);
            return 'Claude Bootstrap · 配置未同步\n偏好接口尚未核验；已跳过配置写入，保留现有设置并请求启动绑定的 Claude。'
                + '\n此提示指偏好接口审计；本次未检查 macOS 代码签名或界面效果。' + reportLocation(rechecked);
        }
        const applied = readReport(args[4], args[5], 'apply', args[3]);
        samePlanTarget(plan, applied);
        if (applied.plan_id !== plan.plan_id || applied.preview_only !== false
            || !applied.execution || !['completed', 'unchanged'].includes(applied.execution.status)
            || applied.execution.started !== true) {
            failure('配置计划未完整执行，已停止启动。', applied);
        }
        openDesktop(applied.targets[0].application, applied);
        return 'Claude Bootstrap · 第三方 Desktop\n'
            + (applied.execution.status === 'unchanged' ? '配置无需修改，已请求启动 Claude。' : '配置已应用，已请求启动 Claude。')
            + preferenceSummary(applied, true)
            + '\n界面实际生效尚未验证；本工具不检查网络或切换供应商。' + reportLocation(applied);
    } catch (error) {
        $.NSFileHandle.fileHandleWithStandardError.writeData($(String(error.message) + '\n').dataUsingEncoding($.NSUTF8StringEncoding));
        $.exit(1);
    }
}
