# TeleAgent Ctyun Windows 后台服务版

支持 Windows 10/11 64 位、Windows Server 2016 及更新版本，需要 .NET Framework 4.7.2 或更新版本。Windows 11 通常已自带；不支持 Windows 7/8 或 ARM64 原生运行。

## 安装

1. 从本仓库 **Releases** 下载 `teleagent-ctyun-windows-x64-v*.zip`，完整解压。不要下载 GitHub 自动生成的 Source code 包。
2. 双击解压目录里的 `Install.cmd`，允许管理员权限提示。
3. 打开 `http://127.0.0.1:8590`，首次设置面板管理员密码，然后添加云电脑账号并登录。保留账号密码并开启自动续期。
4. 在面板确认保活轮次、心跳次数和最近成功时间更新。

程序复制到 `C:\Program Files\TeleAgentCtyun`，Windows 服务名为 `TeleAgentCtyun`，自动延迟启动。安装后可以关闭浏览器、注销用户和断开远程桌面；开机后无需登录 Windows 即可恢复运行。安装包已带 Node.js，无需安装 Docker、Node.js、npm 或 Git。安装和启动均无需下载其他组件。

开始菜单里的 **TeleAgent Ctyun** 可重新打开面板。默认只监听本机，不开放防火墙端口。

## 数据与日志

- 账号和面板配置：`C:\ProgramData\TeleAgentCtyun\data`
- 平台业务日志：上面数据目录里的 `logs`
- 服务和守护进程日志：`C:\ProgramData\TeleAgentCtyun\logs`，按 10 MB 轮转，保留 5 份历史文件。
- 安装配置：`C:\Program Files\TeleAgentCtyun\windows-config.json`

服务使用权限较低的 `LocalService` 账号。数据目录限制为管理员、SYSTEM 和 LocalService 访问；账号密码加密文件与密钥均在该目录，备份需要完整保留，不能对外分享。不同 LocalService 服务仍共享该系统身份。

## 升级与卸载

下载并解压新版 Windows ZIP，再运行 `Install.cmd`。安装前会检查文件 SHA256，停止服务后更新程序，数据目录、面板密码和账号配置保留。旧版源码启动器需要先退出，避免占用同一端口。

双击 `Uninstall.cmd` 删除服务和开始菜单快捷方式。默认保留程序文件和账号数据；确认无需保留后可手动删除上述两个目录。旧的注册表自启动项、计划任务和手工运行的进程不会被自动删除。

`Status.cmd` 检查服务与本机面板是否响应。平台登录与保活是否成功请查看面板；本机 HTTP 服务正常不代表平台接受了所有心跳。

管理员 PowerShell 中也可以执行：

```powershell
# 使用其他端口；后续升级自动沿用，打开面板也会读取保存的端口
.\windows\manage.ps1 -Action Install -Port 8591

# 查看状态、重启、卸载
.\windows\manage.ps1 -Action Status
.\windows\manage.ps1 -Action Restart
.\windows\manage.ps1 -Action Uninstall
```

自定义安装目录或数据目录可传 `-InstallDir` 和 `-DataRoot`（必须分开）。使用自定义安装目录时，后续管理命令也应传同一 `-InstallDir`。默认双击入口针对默认安装目录。

## 自动恢复的范围

- 服务启动时读取已保存的账号，继续平台 API 保活、积分任务和自动续期。
- 服务内守护进程每 30 秒检查一次带随机口令的本机健康接口，启动宽限 30 秒，单次超时 5 秒，连续 3 次失败则重启业务进程。业务进程退出后按 5 至 60 秒退避持续重试。
- 守护进程自身异常退出时，由 Windows 服务管理器按 10、30、60 秒恢复。管理员主动停止服务后不会自动拉起。
- 平台断网、账号失效、平台风控不会触发无意义的进程重启；仍由项目自身的登录和网络重试处理，长期失败需要查看面板。
- 保活直接调用 **TeleAgent / 天翼星辰** 的平台接口，不依赖远程桌面长连接，也不是通用 Windows 防休眠工具。
- **如果装在云电脑自身，机器被平台关机、挂起、休眠时，程序不能继续发心跳，更无法自行开机。** 若要求关机后自动拉起，仍需在另一台常开设备上部署外部守护。平台重置系统盘也可能清除程序和数据。
- 平台 API 或登录校验变化会影响保活，需要更新程序；自动化测试不能替代真实账号长期验证。

## 从源码构建

在 Windows PowerShell 执行 `powershell -NoProfile -ExecutionPolicy Bypass -File windows\build.ps1`。首次构建联网下载固定版本 Node.js 与 WinSW，并按 `dependencies.json` 中固定的 SHA256 校验；输出在 `dist`。最终安装包不包含账号、JWT、密钥、测试依赖或现有数据。

GitHub Actions 在 Windows 环境中运行项目测试，并验证 PowerShell 5.1 解析、安装、LocalService 身份、程序终止恢复、服务进程恢复、配置重启持久化、升级、端口冲突处理和卸载数据保留。验证成功后才发布 Windows 预发行包。
