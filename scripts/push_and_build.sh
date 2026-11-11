#!/usr/bin/env bash
# NasTune · 一键推送到 GitHub 并触发「未签名 IPA」构建
#
# 用法：
#   GITHUB_TOKEN=<有 repo 写权限的 PAT> ./scripts/push_and_build.sh
#   NASTUNE_REPO=owner/repo ./scripts/push_and_build.sh
#
# 说明：本仓库在沙箱里使用的 GitHub 连接器 OAuth token 是「只读集成 token」
#       （建仓 / 改名 / fork / git push / Contents API 均被 403 拒绝），
#       因此需要一个有 repo 写权限的 PAT 才能完成推送。授权后运行本脚本即可。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

REPO="${NASTUNE_REPO:-WeiDongTang/NasTune-iOS}"
BRANCH="${NASTUNE_BRANCH:-main}"
TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"

if [ -z "$TOKEN" ] && [ -f /root/.codebuddy/skills/github-connector/scripts/get_token.sh ]; then
  # shellcheck disable=SC1091
  source /root/.codebuddy/skills/github-connector/scripts/get_token.sh github >/dev/null 2>&1 || true
  TOKEN="${GITHUB_TOKEN:-}"
fi

if [ -z "$TOKEN" ]; then
  cat >&2 <<'EOF'
错误：未找到可用的 GitHub Token。

请提供「有仓库写权限」的凭据后重跑：
  GITHUB_TOKEN=ghp_xxx ./scripts/push_and_build.sh

创建 PAT：GitHub → Settings → Developer settings → Personal access tokens
  · classic PAT 需勾选 repo + workflow
  · fine-grained PAT 需对该仓库授予 Contents(read/write) + Actions(read/write)
EOF
  exit 1
fi

API="https://api.github.com"
AUTH=(-H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json")

echo "==> ⓪ 检查 github.com 连通性（git push 依赖它）"
if ! curl -sS --max-time 10 -o /dev/null https://github.com/ 2>/dev/null; then
  echo "    警告：当前环境无法直连 github.com。"
  echo "    api.github.com 可用但 git 传输层不通，推送可能失败。"
  echo "    请在可访问 github.com 的网络（例如你的 Mac）上运行本脚本。"
fi

echo "==> ① 校验身份"
LOGIN=$(curl -fsS "${AUTH[@]}" "$API/user" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("login",""))')
if [ -z "$LOGIN" ]; then echo "错误：token 无效" >&2; exit 1; fi
echo "    账号：$LOGIN"

echo "==> ② 确认目标仓库 $REPO"
STATUS=$(curl -s -o /tmp/nt_repo.json -w '%{http_code}' "${AUTH[@]}" "$API/repos/$REPO")
case "$STATUS" in
  200) echo "    仓库已存在" ;;
  404)
    echo "    仓库不存在，尝试创建..."
    NAME="${REPO##*/}"
    CREATED=$(curl -s -X POST "${AUTH[@]}" "$API/user/repos" \
      -d "{\"name\":\"$NAME\",\"description\":\"NasTune · 群晖 NAS + 第三方音源双源音乐播放器 (iOS/iPadOS, SwiftUI)\",\"private\":false,\"auto_init\":false}")
    if ! echo "$CREATED" | python3 -c 'import sys,json;sys.exit(0 if json.load(sys.stdin).get("full_name") else 1)' 2>/dev/null; then
      echo "错误：创建仓库失败（token 可能缺 CreateRepository 权限）。" >&2
      echo "请先在 GitHub 网页手动建一个空仓库，再设置 NASTUNE_REPO=owner/repo 重跑。" >&2
      echo "$CREATED" | python3 -c 'import sys,json;print("   ",json.load(sys.stdin).get("message",""))' 2>/dev/null || true
      exit 1
    fi
    echo "    已创建：$REPO"
    ;;
  *)
    echo "错误：查询仓库返回 HTTP $STATUS" >&2; exit 1 ;;
esac

echo "==> ③ 提交并推送"
if [ ! -d .git ]; then
  git init -q -b "$BRANCH"
  git config user.name  "${GIT_AUTHOR_NAME:-NasTune CI Bot}"
  git config user.email "${GIT_AUTHOR_EMAIL:-bot@nastune.local}"
fi
git add -A
if ! git diff --cached --quiet; then
  git commit -qm "feat: NasTune iOS 工程骨架 + 未签名 IPA 构建工作流"
else
  echo "    无新变更"
fi

REMOTE="https://x-access-token:${TOKEN}@github.com/${REPO}.git"
if git remote get-url origin >/dev/null 2>&1; then
  git remote set-url origin "$REMOTE"
else
  git remote add origin "$REMOTE"
fi

git remote set-url origin "https://github.com/${REPO}.git"
if PUSH_OUT=$(GIT_TERMINAL_PROMPT=0 git push -u origin "$BRANCH" 2>&1); then
  echo "    已通过 git 推送：$REPO@$BRANCH"
else
  echo "    git push 不可用（github.com 传输层或权限），切换到纯 API 通道..."
  echo "$PUSH_OUT" | sed -E 's#x-access-token:[^@]*@#x-access-token:***@#g' | head -8 >&2
  if python3 scripts/push_via_api.py; then
    echo "    已通过 Git Data API 推送：$REPO@$BRANCH"
  else
    echo "" >&2
    echo "错误：两种推送通道都失败。" >&2
    echo "  若提示 403 / Resource not accessible by integration，说明是只读集成 token。" >&2
    echo "  请重新授权 GitHub 连接器，或改用有 Contents 写权限的 PAT 后重跑。" >&2
    exit 1
  fi
fi

echo "==> ④ 等待 Actions 构建（push 已自动触发）"
RUN_ID=""
for _ in $(seq 1 40); do
  RUNS=$(curl -fsS "${AUTH[@]}" "$API/repos/$REPO/actions/runs?per_page=5" 2>/dev/null || echo '{"workflow_runs":[]}')
  RUN_ID=$(echo "$RUNS" | python3 -c '
import sys, json
d = json.load(sys.stdin)
for r in d.get("workflow_runs", []):
    if "Build Unsigned IPA" in (r.get("name") or "") or (r.get("path") or "").endswith("build-unsigned-ipa.yml"):
        print(r["id"]); break
' 2>/dev/null || true)
  [ -n "$RUN_ID" ] && break
  sleep 3
done

if [ -z "$RUN_ID" ]; then
  echo "    暂未查到 run，请手动查看：https://github.com/$REPO/actions"
  exit 0
fi
echo "    Run ID：$RUN_ID"

for _ in $(seq 1 120); do
  STATE=$(curl -fsS "${AUTH[@]}" "$API/repos/$REPO/actions/runs/$RUN_ID" \
    | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("status","")+"/"+str(d.get("conclusion","")))' 2>/dev/null || echo "unknown/")
  case "$STATE" in
    completed/success)
      echo "    ✅ 构建成功"
      echo "    产物下载：gh run download $RUN_ID --repo $REPO --name NasTune-unsigned-ipa-Release"
      echo "    或访问：https://github.com/$REPO/actions/runs/$RUN_ID"
      exit 0 ;;
    completed/*)
      echo "    ❌ 构建失败（$STATE）"
      echo "    日志：https://github.com/$REPO/actions/runs/$RUN_ID"
      echo "    快速取错误：gh run view $RUN_ID --repo $REPO --log-failed | grep -E 'error:|ARCHIVE FAILED'"
      exit 1 ;;
  esac
  sleep 5
done

echo "    构建仍在进行中：https://github.com/$REPO/actions/runs/$RUN_ID"
