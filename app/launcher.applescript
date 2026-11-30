on run
    -- Persisted run-handler globals would modify the signed script.
    local configCommand, bootstrapScript, machineFile, commandText, errorMessage, errorNumber, launchResult
    set configCommand to @@COMMAND@@
    set bootstrapScript to POSIX path of (path to resource "launch.command" in directory "Bootstrap")
    set machineFile to @@MACHINE@@
    set commandText to "/bin/zsh " & quoted form of bootstrapScript & " --claude-config " & quoted form of configCommand & " --machine " & quoted form of machineFile
    try
        set launchResult to do shell script commandText
        if launchResult starts with "Claude Bootstrap · 配置未同步" then
            try
                display notification "已保留现有设置并请求启动 Claude；偏好接口待核验，本次未同步配置。" with title "Claude Bootstrap · 配置未同步"
            end try
        end if
        return launchResult
    on error errorMessage number errorNumber
        activate
        display alert "Claude Bootstrap · 未能完成启动" message errorMessage as warning buttons {"好"} default button "好"
    end try
end run
