#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MTune · 纯 GitHub REST API 推送（不依赖 git / github.com 传输层）

场景：某些沙箱里 github.com 被阻断但 api.github.com 可达，此时 `git push` 无法使用。
本脚本用 Git Data API（blobs -> trees -> commits -> refs）直接构造一次提交，
效果与 git push 等价，并会正常触发 GitHub Actions 的 on: push。

用法：
  GITHUB_TOKEN=<有 Contents 写权限的 PAT> python3 scripts/push_via_api.py
  MTUNE_REPO=owner/repo python3 scripts/push_via_api.py

权限：classic PAT 需 repo + workflow；fine-grained PAT 需目标仓库
      Contents(read/write) + Actions(read/write)。只读集成 token 会返回
      403 Resource not accessible by integration（脚本会明确报出）。
"""
import base64
import datetime
import json
import os
import sys
import time

try:
    import requests
except ImportError:
    sys.exit("缺少 requests：pip3 install requests")

_SESSION = None


def session():
    """复用 TCP/TLS 连接，避免 200+ 个 blob 逐个握手时被中途断连。"""
    global _SESSION
    if _SESSION is None:
        s = requests.Session()
        adapter = requests.adapters.HTTPAdapter(
            pool_connections=4, pool_maxsize=4, max_retries=0
        )
        s.mount('https://', adapter)
        _SESSION = s
    return _SESSION

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.environ.get('MTUNE_REPO', 'WeiDongTang/MTune-iOS')
BRANCH = os.environ.get('MTUNE_BRANCH', 'main')
MESSAGE = os.environ.get(
    'MTUNE_COMMIT_MESSAGE',
    'feat: MTune v3.3.0 · 改名/下载修复/自建后端 Server/Releases 直发 IPA',
)
TOKEN = os.environ.get('GITHUB_TOKEN') or os.environ.get('GH_TOKEN') or ''
API = 'https://api.github.com'

if not TOKEN:
    token_script = '/root/.codebuddy/skills/github-connector/scripts/get_token.sh'
    if os.path.exists(token_script):
        import subprocess
        out = subprocess.run(['bash', '-c',
                             f'source {token_script} github >/dev/null 2>&1; printf "%s" "$GITHUB_TOKEN"'],
                            capture_output=True, text=True)
        TOKEN = out.stdout.strip()

if not TOKEN:
    sys.exit('错误：需要 GITHUB_TOKEN（有 Contents 写权限的 PAT）')

HEADERS = {
    'Authorization': f'Bearer {TOKEN}',
    'Accept': 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
}

EXCLUDE_DIRS = {'.git', 'build', 'DerivedData', 'MTune.xcodeproj',
                '__pycache__', '.idea', '.vscode', 'xcuserdata',
                # Server 运行时数据与依赖：绝不入库
                'data', 'node_modules', 'venv', '.venv', 'dist', '.pytest_cache'}
EXCLUDE_FILES = {'.DS_Store'}
EXCLUDE_EXT = {'.ipa', '.xcarchive', '.pyc', '.p12', '.pem', '.mobileprovision',
               '.db', '.sqlite', '.sqlite3', '.log'}
# 以点开头的文件默认跳过，但这些示例/配置文件需要随仓库分发
DOTFILE_ALLOWLIST = {'.gitignore', '.env.example', '.dockerignore', '.editorconfig'}


def api(method, path, payload=None):
    """带指数退避重试：GitHub 在大批量 blob 上传时会偶发断连 / 5xx。
    GET 与幂等的 POST(blobs/trees) 均可安全重试；PATCH refs 也幂等（同 sha）。"""
    url = f'https://api.github.com{path}'
    last_exc = None
    for attempt in range(6):
        try:
            r = session().request(
                method, url, headers=HEADERS, json=payload, timeout=60
            )
            if r.status_code in (429, 500, 502, 503, 504):
                wait = min(2 ** attempt, 20)
                print(f'  [重试 {attempt+1}/6] HTTP {r.status_code}，{wait}s 后重试…')
                time.sleep(wait)
                continue
            return r
        except (requests.exceptions.ConnectionError,
                requests.exceptions.Timeout,
                requests.exceptions.ChunkedEncodingError) as e:
            last_exc = e
            wait = min(2 ** attempt, 20)
            print(f'  [重试 {attempt+1}/6] 连接中断 {type(e).__name__}，{wait}s 后重试…')
            time.sleep(wait)
    if last_exc:
        sys.exit(f'错误：{path} 连续 6 次连接失败：{last_exc}')
    return r


def die(r, stage):
    try:
        msg = r.json().get('message', '')
    except Exception:
        msg = r.text[:200]
    hint = ''
    if r.status_code == 403 and 'Resource not accessible by integration' in msg:
        hint = ('\n  → 当前是只读集成 token（OAuth App 未授予写权限）。\n'
               '    请在 WorkBuddy 重新授权 GitHub 连接器，或改用有 Contents 写权限的 PAT。')
    sys.exit(f'错误：{stage} 失败 HTTP {r.status_code}: {msg}{hint}')


def collect_files():
    out = []
    for base, dirs, files in os.walk(ROOT):
        dirs[:] = [d for d in dirs if d not in EXCLUDE_DIRS]
        for name in files:
            if name in EXCLUDE_FILES:
                continue
            if name.startswith('.') and name not in DOTFILE_ALLOWLIST:
                continue
            # 真实密钥文件绝不入库（.env / *.key / 含 credentials 的文件）
            lowered = name.lower()
            if lowered == '.env' or 'credential' in lowered or lowered.endswith('.key'):
                continue
            if os.path.splitext(name)[1].lower() in EXCLUDE_EXT:
                continue
            full = os.path.join(base, name)
            rel = os.path.relpath(full, ROOT).replace(os.sep, '/')
            # 跳过脚本生成的临时产物与凭据
            if rel.startswith(('build/', 'docs/_')):
                continue
            if 'secret' in rel.lower() or 'apikey' in rel.lower():
                continue
            out.append((rel, full))
    return sorted(out)


def main():
    print(f'目标：{REPO} / {BRANCH}')
    user = api('GET', '/user')
    if user.status_code != 200:
        die(user, '身份校验')
    print(f'账号：{user.json().get("login")}')

    repo = api('GET', f'/repos/{REPO}')
    if repo.status_code == 404:
        print('仓库不存在，创建中...')
        name = REPO.split('/')[-1]
        cr = api('POST', '/user/repos', {
            'name': name,
            'description': 'MTune · 自托管多源 iOS 音乐播放器（群晖/飞牛 NAS + 媒体服务器 + 第三方音源 + 自建后端，未签名 IPA 直发 Releases）',
            'private': False, 'auto_init': False,
        })
        if cr.status_code not in (200, 201):
            print('提示：fine-grained PAT 没有账户级建仓权限，无法自动创建仓库。')
            print('      请二选一：① 改用 classic PAT（勾选 repo + workflow）；')
            print('      ② 在 GitHub 网页手动建一个空仓库，然后设置 MTUNE_REPO=owner/repo 重跑。')
            die(cr, '创建仓库')
    elif repo.status_code != 200:
        die(repo, '查询仓库')

    # 现有 HEAD（决定是首次提交还是增量提交）
    # 注：新建的空仓库没有任何 git object，读分支 ref 与创建 blob 都会返回
    # 409 "Git Repository is empty"。此时必须先用 Contents API 放一个占位文件
    # 把仓库激活（Contents API 会自动建首个 commit 与默认分支），之后 Git Data API
    # 才能正常工作。占位 README 随后会被本次提交的真实 README 覆盖。
    ref = api('GET', f'/repos/{REPO}/git/ref/heads/{BRANCH}')
    parent = None
    if ref.status_code == 409:
        print('空仓库（409），用 Contents API 初始化 git 对象库...')
        seed = api('PUT', f'/repos/{REPO}/contents/README.md', {
            'message': 'chore: initialize repository',
            'content': base64.b64encode(b'# MTune\n').decode('ascii'),
        })
        if seed.status_code not in (200, 201):
            die(seed, '初始化空仓库')
        ref = api('GET', f'/repos/{REPO}/git/ref/heads/{BRANCH}')
    if ref.status_code == 200:
        parent = ref.json()['object']['sha']
        print(f'现有 HEAD：{parent[:8]}')
    elif ref.status_code != 404:
        die(ref, '读取分支 ref')

    files = collect_files()
    print(f'待提交文件：{len(files)} 个')

    tree_items = []
    for idx, (rel, full) in enumerate(files, 1):
        with open(full, 'rb') as f:
            data = f.read()
        blob = api('POST', f'/repos/{REPO}/git/blobs', {
            'content': base64.b64encode(data).decode('ascii'),
            'encoding': 'base64',
        })
        if blob.status_code not in (200, 201):
            die(blob, f'创建 blob [{rel}]')
        mode = '100755' if os.access(full, os.X_OK) else '100644'
        tree_items.append({'path': rel, 'mode': mode, 'type': 'blob',
                           'sha': blob.json()['sha']})
        if idx % 10 == 0 or idx == len(files):
            print(f'  blob {idx}/{len(files)}')

    tree = api('POST', f'/repos/{REPO}/git/trees', {'tree': tree_items})
    if tree.status_code not in (200, 201):
        die(tree, '创建 tree')

    now = datetime.datetime.now(datetime.timezone.utc).isoformat().replace('+00:00', 'Z')
    ident = {'name': 'MTune CI Bot', 'email': 'bot@mtune.local', 'date': now}
    commit_payload = {
        'message': MESSAGE,
        'tree': tree.json()['sha'],
        'author': ident, 'committer': ident,
    }
    if parent:
        commit_payload['parents'] = [parent]
    commit = api('POST', f'/repos/{REPO}/git/commits', commit_payload)
    if commit.status_code not in (200, 201):
        die(commit, '创建 commit')
    sha = commit.json()['sha']

    if parent:
        upd = api('PATCH', f'/repos/{REPO}/git/refs/heads/{BRANCH}', {'sha': sha})
    else:
        upd = api('POST', f'/repos/{REPO}/git/refs',
                  {'ref': f'refs/heads/{BRANCH}', 'sha': sha})
    if upd.status_code not in (200, 201):
        die(upd, '更新分支 ref')

    print(f'✅ 已推送：{sha[:8]} → {REPO}@{BRANCH}')
    print('   Actions 的 on: push 会自动触发未签名 IPA 构建')
    print(f'   https://github.com/{REPO}/actions')


if __name__ == '__main__':
    main()
