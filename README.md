# macOS Antigravity CLI 代理

一条命令为 `agy`、OpenMausBot 和 T3 Code 的 Antigravity ACP 配置同一个代理。只需 macOS 自带的 Bash、`osascript` 和 `plutil`。

## 让个人 Agent 安装

把下面整段发给能在目标 Mac 上运行终端命令的 Agent。私有仓库需要该 Agent 具备读取权限。

```text
请在这台 Mac 上安装 Antigravity CLI 代理，让 agy、OpenMausBot 和 T3 Code 的 Antigravity ACP 走同一个代理。

1. 克隆 https://github.com/1754164240/antigravity-cli-proxy-macos 并读 README.md。使用当前已配置的 GitHub 凭据。
2. 检查 PATH 里的 agy。OpenMausBot 如已安装，检查 ~/.openmausbot/tools/antigravity-acp 下激活的 CLI。T3 Code 如已安装，检查 ~/.t3/userdata/settings.json 里的默认 Antigravity 实例。
3. 有 ~/Library/Application Support/antigravity-proxy/config.json 时沿用它。否则查看 scutil --proxy，并确认代理地址和端口可用，再用 README 的格式创建配置。如果找不到可用代理地址，请向我确认。代理账号和密码留在本机配置文件里。
4. 在仓库里运行 ./setup-macos-cli.sh install-all，脚本会自动配置已就绪的入口。只想配置 agy 时运行 ./setup-macos-cli.sh install。OpenMausBot 或 T3 Code 正在运行时，请在本轮工作结束后重启相应应用，使新设置生效。
5. 运行 agy --version 验证原命令。对已配置的 OpenMausBot 或 T3 Code，从其 Antigravity 实例配置读取新入口，执行该路径加 --version 验证。告诉我配置了哪些入口，以及如何恢复。
```

## 让个人 Agent 定时恢复 agy 代理

完成首次安装后，把下面的提示词发给能在目标 Mac 上定时运行终端命令的 Agent。先将其中的两个绝对路径换成该 Mac 上的实际路径。

```text
请在这台 Mac 上建立定时任务「agy 更新后恢复代理」，每小时运行一次。

1. 检查 /绝对路径/agy 的文件开头。如果已有标记「# Antigravity Proxy 的 macOS CLI 入口」，本次静默结束。
2. 如果该路径现在是可执行的 Mach-O 文件，且通过 codesign --verify --strict，先运行该路径加 --version 记录版本，再执行下面的命令。沿用已有的代理配置。
   /bin/bash "/仓库绝对路径/setup-macos-cli.sh" install "/绝对路径/agy"
3. 修复后确认代理入口标记已恢复，并通过原路径运行 --version，确认版本和修复前一致。验证通过后通知我「agy <版本> 已恢复代理入口」。
4. 如果入口缺失、文件类型异常、签名验证失败，或安装后验证失败，通知我具体失败步骤，并隐藏代理凭据。
```

## 手动安装

准备 `~/Library/Application Support/antigravity-proxy/config.json`。将示例地址和端口替换为你的代理监听地址。支持 `socks5` 和 `http`，可选 `username` 和 `password`。端口为 `0` 表示直连。

```json
{
  "proxy": {
    "type": "socks5",
    "host": "127.0.0.1",
    "port": 7890
  }
}
```

同时配置 `agy` 和已就绪的应用时运行以下命令。

```sh
./setup-macos-cli.sh install-all
```

只配置 `agy` 时用 `./setup-macos-cli.sh install`。脚本默认从 PATH 查找 `agy`。可在子命令后依次传入 `agy` 路径和代理配置文件路径。

安装后继续使用原来的 `agy` 或 `agy acp` 命令。脚本在入口旁的隐藏目录保留官方 `agy`。OpenMausBot 使用自定义 CLI 路径，新入口每次都读取它的 `active.json`，以便跟随当前激活的版本。

T3 Code 使用默认 Antigravity 实例的 `binaryPath`，优先执行 `~/.t3/tools/antigravity-acp` 下当前激活的 CLI。尚未安装该运行时时会使用本机的 `agy`。如果脚本未检测到 Antigravity 实例，先在 T3 Code 的提供商设置中添加 Antigravity，再运行安装命令。

代理通过 `HTTP_PROXY`、`HTTPS_PROXY` 等环境变量生效，覆盖读取这些变量的请求。`NO_PROXY` 中的地址直连。

## 恢复

```sh
./setup-macos-cli.sh restore-all
```

只恢复 `agy` 时用 `./setup-macos-cli.sh restore`。如果官方更新覆盖了 `agy` 入口，可以再次运行安装命令。
