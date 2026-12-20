#!/bin/sh
# Starts a model server for Whittle (serve.sh PORT PROGRAM ARGS...), offline:
# it may listen at its own address on this Mac, and reach nothing at all.
# It's llama-server, splash, mlx_lm.server or laya-serve. A key comes in the
# environment (LLAMA_API_KEY, SPLASH_API_KEY or LAYA_API_KEY), which is passed
# on as it is: on the command line, `ps` would show it to anyone.
#
# A model server is someone else's program, so it's kept from your secrets:
#   * it starts with an empty environment, and only the variables named in
#     `pass` below, so no token or key in your shell reaches it;
#   * it can't read .env files anywhere, your shell's startup files, your
#     SSH, cloud, GitHub and other credentials, the keychains, or anything in
#     Whittle's folder but the models, adapters and runtimes it runs, and
#     never Whittle's keys;
#   * it can't write to any of those, nor to what runs when you log in.
port="$1"
shift
case "$port" in *[!0-9]*|"") exit 64 ;; esac
PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
command -v "$1" >/dev/null 2>&1 || exit 127

# The sandbox goes by real paths: /tmp is /private/tmp, and a home may be a link.
real() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s' "$1"; }
home="$(real "$HOME")"
whittle="$(real "${WHITTLE_HOME:-$HOME/.whittle}")"
# A quote or backslash would end the sandbox's strings early.
case "$home$whittle" in *\"*|*\\*) exit 64 ;; esac

# What a server may be given: its key and the settings Whittle sets
# (`Whittle.Engine.env/1`), what any program needs to run, and where your
# downloaded models are, if you moved them. Never HF_TOKEN: it runs offline.
pass="HOME USER LOGNAME LANG LC_ALL LC_CTYPE TMPDIR
LLAMA_API_KEY SPLASH_API_KEY HF_HUB_CACHE HF_HOME LLAMA_CACHE PYTHONDONTWRITEBYTECODE
LAYA_HOST LAYA_PORT LAYA_API_KEY LAYA_EXTRA_MODELS LAYA_MODELS LAYA_DEFAULT_MODEL LAYA_LOG_LEVEL TORCH_DISABLE_NATIVE_JIT"
n=$#
set -- "$@" HF_HUB_OFFLINE=1 "PATH=$PATH"
for name in $pass; do
  eval "given=\${$name+yes}"
  [ "$given" = yes ] && eval "set -- \"\$@\" \"$name=\${$name}\""
done
# The program and its arguments go after the variables.
i=0
while [ $i -lt $n ]; do
  set -- "$@" "$1"
  shift
  i=$((i + 1))
done

secrets="(regex #\"/\\.env(\\.[^/]*)?\$\" #\"/\\.envrc\$\"
  #\"/\\.(netrc|git-credentials|npmrc|pypirc|pgpass|my\\.cnf|vault-token)\$\"
  #\"/id_(rsa|dsa|ecdsa|ed25519)[^/]*\$\" #\"\\.(pem|p12|pfx|jks|keystore|kdbx)\$\"
  #\"^$home/\\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|profile|config/fish/config\\.fish)\$\")
(subpath \"$home/.ssh\") (subpath \"$home/.aws\") (subpath \"$home/.gnupg\")
(subpath \"$home/.azure\") (subpath \"$home/.kube\") (subpath \"$home/.docker\")
(subpath \"$home/.config/gh\") (subpath \"$home/.config/gcloud\") (subpath \"$home/.config/op\")
(subpath \"$home/.password-store\") (subpath \"$home/.cache/huggingface/token\")
(subpath \"$home/.huggingface\") (subpath \"$home/Library/Keychains\")"

exec /usr/bin/sandbox-exec -p "(version 1)(allow default)(deny network*)
(allow network-bind (local ip \"localhost:$port\"))
(allow network-inbound (local ip \"localhost:$port\"))
(deny file-read-data file-write* $secrets)
(deny file-read-data file-write* (subpath \"$whittle\"))
(allow file-read-data (subpath \"$whittle/large\") (subpath \"$whittle/llama.cpp\")
  (subpath \"$whittle/splash\") (subpath \"$whittle/worker\") (subpath \"$whittle/adapters\")
  (subpath \"$whittle/models\") (subpath \"$whittle/orchestrator\") (subpath \"$whittle/decider\"))
(deny file-read-data (literal \"$whittle/engine-key\") (literal \"$whittle/serve-key\")
  (literal \"$whittle/decider/key\"))
(deny file-write* (subpath \"$home/Library/LaunchAgents\"))" \
  /usr/bin/env -i "$@"
