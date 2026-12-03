#!/bin/bash
set -euo pipefail

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

proxy_url() {
    /usr/bin/osascript -l JavaScript - "$1" <<'JXA'
ObjC.import("Foundation");

function ipv6(host) {
    const halves = host.split("::");
    if (halves.length > 2) return false;
    const groups = halves.flatMap(part => part ? part.split(":") : []);
    let words = 0;
    for (const [index, group] of groups.entries()) {
        if (/^[a-f0-9]{1,4}$/i.test(group)) {
            words++;
        } else if (index === groups.length - 1 && /^(\d{1,3}\.){3}\d{1,3}$/.test(group) &&
                   group.split(".").every(octet => Number(octet) <= 255)) {
            if (!host.endsWith(group)) return false;
            words += 2;
        } else {
            return false;
        }
    }
    return halves.length === 2 ? words < 8 : words === 8;
}

function run(argv) {
    let proxy;
    try {
        const contents = $.NSString.stringWithContentsOfFileEncodingError(
            argv[0], $.NSUTF8StringEncoding, null);
        const text = ObjC.unwrap(contents).replace(/^\uFEFF/, "");
        proxy = JSON.parse(text).proxy;
        if (!proxy || typeof proxy !== "object" || Array.isArray(proxy)) throw new Error();
    } catch (_) {
        throw new Error("无法读取代理配置，请检查文件和 JSON 中的 proxy 对象。");
    }

    const port = "port" in proxy ? proxy.port : 7890;
    if (!Number.isInteger(port) || port < 0 || port > 65535)
        throw new Error("proxy.port 必须是 0 到 65535 之间的整数。");
    if (port === 0) return "";

    const readString = (key, fallback) => {
        const value = key in proxy ? proxy[key] : fallback;
        if (typeof value !== "string") throw new Error("proxy." + key + " 必须是字符串。");
        return value;
    };
    const type = readString("type", "socks5").trim().toLowerCase();
    if (type !== "http" && type !== "socks5") throw new Error("proxy.type 必须是 socks5 或 http。");
    let host = readString("host", "127.0.0.1").trim();
    const bracketed = host.startsWith("[") && host.endsWith("]");
    if (bracketed) host = host.slice(1, -1);
    if (bracketed || host.includes(":")) {
        if (!ipv6(host)) throw new Error("proxy.host 必须是有效的 IPv6 地址。");
        host = "[" + host + "]";
    } else if (!/^[a-z0-9._-]+$/i.test(host)) {
        throw new Error("proxy.host 必须是域名或 IP 地址。");
    }
    const user = readString("username" in proxy ? "username" : "user", "");
    const pass = readString("password" in proxy ? "password" : "pass", "");
    if (pass && !user) throw new Error("设置 proxy.password 时也需要填写 proxy.username。");
    const encode = value => encodeURIComponent(value).replace(/[!'()*]/g, c =>
        "%" + c.charCodeAt(0).toString(16).toUpperCase());
    let auth;
    try {
        auth = user ? encode(user) + ":" + encode(pass) + "@" : "";
    } catch (_) {
        throw new Error("代理凭据包含无效的 Unicode 字符。");
    }
    return (type === "socks5" ? "socks5h" : "http") + "://" + auth + host + ":" + port;
}
JXA
}

if [[ "${1:-}" == --config ]]; then
    # 兼容此前安装的入口，原有备份无需迁移。
    [[ $# -ge 5 && "$3" == --target && "$5" == cli ]] || fail '代理入口参数无效。'
    proxy="$(proxy_url "$2")"
    target="$4"
    shift 5
    if [[ -n "$proxy" ]]; then
        export HTTP_PROXY="$proxy" HTTPS_PROXY="$proxy" ALL_PROXY="$proxy"
        export http_proxy="$proxy" https_proxy="$proxy" all_proxy="$proxy"
        exclusions="${NO_PROXY:-${no_proxy:-}}"
        export NO_PROXY="localhost,127.0.0.1,::1${exclusions:+,$exclusions}"
        export no_proxy="$NO_PROXY"
    else
        unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
    fi
    exec -- "$target" "$@"
fi

umask 077

is_proxy_entry() {
    [[ -f "$1" ]] && LC_ALL=C /usr/bin/head -c 128 "$1" |
        /usr/bin/grep -aFxq -- '# Antigravity Proxy 的 macOS CLI 入口'
}

managed_runtime() {
    local platform_dir="$1/darwin-$(/usr/bin/uname -m)"
    local app="$2" fallback="$3"
    local release binary
    if [[ ! -e "$platform_dir/active.json" && -n "$fallback" ]]; then
        binary="$fallback"
        if is_proxy_entry "$fallback"; then
            binary="${fallback%/*}/.agy-antigravity-proxy/agy"
        fi
        [[ -f "$binary" && -x "$binary" ]] || fail "未找到 $app 可用的 agy：$binary"
        printf '%s\n' "$binary"
        return
    fi
    release="$(/usr/bin/plutil -extract releaseId raw -expect string "$platform_dir/active.json")" ||
        fail "无法读取 $app 当前的 Antigravity 版本。"
    [[ "$release" =~ ^[a-f0-9]{64}$ ]] || fail "$app 的 Antigravity 版本 ID 无效。"
    binary="$platform_dir/versions/$release/antigravity"
    [[ -f "$binary" && -x "$binary" ]] || fail "未找到 $app 的 Antigravity：$binary"
    printf '%s\n' "$binary"
}

setup_managed_cli() (
    local operation="$1" app="$2" data_root="$3" settings="$4" provider="$5" field="$6"
    local proxy_config="${7:-}" fallback="${8:-}"
    local tools_dir="$data_root/tools/antigravity-acp"
    local config_key="$provider.config" key="$provider.config.$field"
    local state="$tools_dir/.antigravity-proxy"
    local entry="$state/antigravity" launcher="$state/antigravity-proxy"
    local previous="$state/previous-cli.plist" lock="$state/.lock"
    local stage='' current prior had_config=false

    if [[ "$operation" == restore && ! -f "$previous" ]]; then
        return
    fi
    if [[ "$operation" == check && ! -f "$settings" ]]; then
        return
    fi
    [[ ! -L "$settings" ]] &&
        /usr/bin/plutil -type "$provider" -expect dictionary "$settings" >/dev/null 2>&1 ||
        fail "找不到 $app 的 Antigravity 实例配置：$settings"
    if [[ "$operation" == check ]]; then
        managed_runtime "$tools_dir" "$app" "$fallback" >/dev/null
        return
    fi
    [[ ! -L "$state" ]] || fail "安装目录不能是符号链接：$state"
    mkdir -p -- "$state"
    mkdir -- "$lock" 2>/dev/null || fail "有另一个安装或恢复操作正在使用：$state"
    trap '[[ -z "$stage" ]] || rm -rf -- "$stage"; rmdir -- "$lock"; rmdir -- "$state" 2>/dev/null || true' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    stage="$(mktemp -d "$state/.stage.XXXXXXXX")"
    cp -p -- "$settings" "$stage/baseline.json"
    cp -p -- "$stage/baseline.json" "$stage/settings.json"
    current=''
    if /usr/bin/plutil -type "$config_key" "$stage/baseline.json" >/dev/null 2>&1; then
        /usr/bin/plutil -type "$config_key" -expect dictionary "$stage/baseline.json" >/dev/null
        had_config=true
    fi
    if /usr/bin/plutil -type "$key" "$stage/baseline.json" >/dev/null 2>&1; then
        current="$(/usr/bin/plutil -extract "$key" raw -expect string "$stage/baseline.json")"
    fi

    if [[ "$operation" == install ]]; then
        if [[ "$current" != "$entry" ]]; then
            /usr/bin/plutil -create xml1 "$stage/previous-cli.plist"
            if [[ "$had_config" == false ]]; then
                /usr/bin/plutil -insert createdConfig -bool YES "$stage/previous-cli.plist"
            fi
            if /usr/bin/plutil -type "$key" "$stage/baseline.json" >/dev/null 2>&1; then
                /usr/bin/plutil -insert cli -string "$current" "$stage/previous-cli.plist"
            fi
            mv -f -- "$stage/previous-cli.plist" "$previous"
        else
            [[ -f "$previous" ]] || fail "找不到可恢复的 $app 原入口设置。"
        fi
        /usr/bin/install -m 755 "${BASH_SOURCE[0]}" "$stage/launcher"
        {
            printf '#!/bin/bash\nset -euo pipefail\n'
            declare -f fail is_proxy_entry managed_runtime
            printf '\nbinary="$(managed_runtime %q %q %q)"\n' "$tools_dir" "$app" "$fallback"
            printf 'exec %q --config %q --target "$binary" cli "$@"\n' "$launcher" "$proxy_config"
        } > "$stage/entry"
        chmod 755 "$stage/entry"
        mv -f -- "$stage/launcher" "$launcher"
        mv -f -- "$stage/entry" "$entry"
        if [[ "$had_config" == false ]]; then
            /usr/bin/plutil -insert "$config_key" -json '{}' "$stage/settings.json"
        fi
        /usr/bin/plutil -replace "$key" -string "$entry" "$stage/settings.json"
    elif [[ "$current" == "$entry" ]]; then
        if prior="$(/usr/bin/plutil -extract cli raw -expect string "$previous" 2>/dev/null)"; then
            /usr/bin/plutil -replace "$key" -string "$prior" "$stage/settings.json"
        else
            /usr/bin/plutil -remove "$key" "$stage/settings.json"
            if [[ "$(/usr/bin/plutil -extract createdConfig raw "$previous" 2>/dev/null || true)" == true &&
                "$(/usr/bin/plutil -extract "$config_key" json -o - "$stage/settings.json")" == '{}' ]]; then
                /usr/bin/plutil -remove "$config_key" "$stage/settings.json"
            fi
        fi
    fi

    # 配置服务若已写入新内容，保留它的改动并允许用户重试。
    cmp -s "$settings" "$stage/baseline.json" || fail "$app 配置刚被改动，请重试。"
    if ! cmp -s "$stage/settings.json" "$stage/baseline.json"; then
        chmod "$(/usr/bin/stat -f %Lp "$stage/baseline.json")" "$stage/settings.json"
        mv -f -- "$stage/settings.json" "$settings"
    fi
    if [[ "$operation" == restore ]]; then
        rm -f -- "$previous" "$entry" "$launcher"
        printf '已恢复 %s 入口设置。\n' "$app"
    else
        printf '已为 %s 设置代理入口：%s\n' "$app" "$entry"
    fi
)

setup_openmausbot() {
    local data_root="${ANTIGRAVITY_PROXY_OPENMAUSBOT_DIR:-$HOME/.openmausbot}"
    local settings="$data_root/config.json"
    if [[ "$1" != restore ]]; then
        local manifest="$data_root/tools/antigravity-acp/darwin-$(/usr/bin/uname -m)/active.json"
        if [[ ! -f "$manifest" ]] || ! /usr/bin/plutil -type instances.antigravity -expect dictionary "$settings" >/dev/null 2>&1; then
            return
        fi
    fi
    setup_managed_cli "$1" OpenMausBot "$data_root" "$settings" instances.antigravity cli "${2:-}"
}

setup_t3() {
    local data_root="${ANTIGRAVITY_PROXY_T3_DIR:-$HOME/.t3}"
    local settings="$data_root/userdata/settings.json"
    if [[ "$1" != restore ]] && ! /usr/bin/plutil -type providerInstances.antigravity -expect dictionary "$settings" >/dev/null 2>&1; then
        return
    fi
    setup_managed_cli "$1" 'T3 Code' "$data_root" "$settings" providerInstances.antigravity binaryPath "${2:-}" "${3:-}"
}

action="${1:-}"
case "$action" in
    install-all)
        [[ $# -le 3 ]] || fail "用法：$0 install-all [agy 路径] [配置文件]"
        target="${2:-$(type -P agy || true)}"
        [[ -n "$target" ]] || fail '未找到 agy，请指定安装路径。'
        target="$(cd -P -- "$(/usr/bin/dirname -- "$target")" && pwd)/${target##*/}"
        setup_openmausbot check
        setup_t3 check "" "$target"
        config="${3:-$HOME/Library/Application Support/antigravity-proxy/config.json}"
        config="$(cd -P -- "$(/usr/bin/dirname -- "$config")" && pwd)/${config##*/}"
        /bin/bash "${BASH_SOURCE[0]}" install "$target" "$config"
        setup_openmausbot install "$config"
        setup_t3 install "$config" "$target"
        exit
        ;;
    restore-all)
        [[ $# -le 2 ]] || fail "用法：$0 restore-all [agy 路径]"
        setup_openmausbot restore
        setup_t3 restore
        exec /bin/bash "${BASH_SOURCE[0]}" restore "${2:-}"
        ;;
    install) [[ $# -le 3 ]] || fail "用法：$0 install [agy 路径] [配置文件]" ;;
    restore) [[ $# -le 2 ]] || fail "用法：$0 restore [agy 路径]" ;;
    *) fail "用法：$0 {install|install-all} [agy 路径] [配置文件] 或 {restore|restore-all} [agy 路径]" ;;
esac

target="${2:-$(type -P agy || true)}"
[[ -n "$target" ]] || fail '未找到 agy，请指定安装路径。'
directory="$(cd -P -- "$(/usr/bin/dirname -- "$target")" && pwd)"
[[ "${target##*/}" == agy ]] || fail '请指定文件名为 agy 的 CLI 入口。'
target="$directory/agy"
[[ ! -L "$target" ]] || fail '请指定 agy 符号链接所指向的实际文件。'
[[ ! -e "$target" || ( -f "$target" && -x "$target" ) ]] || fail 'agy 路径不是可执行文件。'

state="$directory/.agy-antigravity-proxy"
original="$state/agy"
launcher="$state/antigravity-proxy"
marker='# Antigravity Proxy 的 macOS CLI 入口'
config="${3:-$HOME/Library/Application Support/antigravity-proxy/config.json}"

if [[ "$action" == install ]]; then
    [[ -x "$target" ]] || fail "未找到可执行的 agy：$target"
    config="$(cd -P -- "$(/usr/bin/dirname -- "$config")" && pwd)/${config##*/}"
    proxy_url "$config" >/dev/null
elif [[ ! -e "$state" && ! -L "$state" ]]; then
    [[ -x "$target" ]] && ! is_proxy_entry "$target" || fail '找不到可恢复的 agy 原程序。'
    printf '当前已是原入口：%s\n' "$target"
    exit 0
fi

[[ ! -L "$state" ]] || fail "安装目录不能是符号链接：$state"
mkdir -p -- "$state"
lock="$state/.lock"
mkdir -- "$lock" 2>/dev/null || fail "有另一个安装或恢复操作正在使用：$state"
stage=''
cleanup() {
    if [[ -n "$stage" ]]; then
        rm -f -- "$stage/agy" "$stage/antigravity-proxy" "$stage/original"
        rmdir -- "$stage"
    fi
    rmdir -- "$lock"
    rmdir -- "$state" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$action" == restore ]]; then
    if [[ -e "$target" ]] && ! is_proxy_entry "$target"; then
        printf '当前路径已是独立的 agy：%s\n' "$target"
        exit 0
    fi
    [[ -f "$original" && -x "$original" && ! -L "$original" ]] || fail '找不到可恢复的 agy 原程序。'
    mv -f -- "$original" "$target"
    rm -f -- "$launcher"
    printf '已恢复原入口：%s\n' "$target"
    exit 0
fi

stage="$(mktemp -d "$state/.stage.XXXXXXXX")"
if is_proxy_entry "$target"; then
    [[ -f "$original" && -x "$original" && ! -L "$original" ]] || fail '找不到已备份的 agy 原程序。'
else
    # 同一文件系统内保留原文件和签名，代理入口则通过重命名一次性就位。
    ln -- "$target" "$stage/original"
    mv -f -- "$stage/original" "$original"
fi

/usr/bin/install -m 755 "${BASH_SOURCE[0]}" "$stage/antigravity-proxy"
{
    printf '#!/bin/bash\n%s\n' "$marker"
    printf 'exec %q --config %q --target %q cli "$@"\n' "$launcher" "$config" "$original"
} > "$stage/agy"
chmod 755 "$stage/agy"
mv -f -- "$stage/antigravity-proxy" "$launcher"
mv -f -- "$stage/agy" "$target"
printf '已安装到原入口：%s\n' "$target"
