"""FastAPI 入口：单进程同时承载全部路由与静态管理后台。

启动：uvicorn app.main:app --host 0.0.0.0 --port 8080
"""

from __future__ import annotations

import logging
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles

from . import __version__, db
from .admin import AdminUnauthorized, router as admin_router
from .beans import router as beans_router
from .config import UPLOAD_DIR
from .qishui import router as qishui_router

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
logger = logging.getLogger("mtune")

WEB_DIR = Path(__file__).resolve().parent / "web"


# 建表在模块导入时即完成（幂等）：无论 uvicorn 是否走 lifespan、
# 还是被 TestClient / 其它 ASGI 宿主直接加载，表都一定存在。
db.init_db()


@asynccontextmanager
async def lifespan(_: FastAPI):
    logger.info("MTune server %s 已就绪，数据目录：%s", __version__, UPLOAD_DIR.parent)
    yield


app = FastAPI(title="MTune Server", version=__version__,
              docs_url=None, redoc_url=None, lifespan=lifespan)


class _FailOpenMiddleware:
    """纯 ASGI 兜底：捕获任何未处理异常，按路径返回契约内响应。

    相比 exception_handler(Exception)，它位于 ServerErrorMiddleware 内侧，
    捕获后不会重新抛异常（服务器不会刷 traceback / 不会漏出 500），
    且只是包装 send，不影响 StreamingResponse 的音频流式代理。
    """

    def __init__(self, inner_app):
        self.inner_app = inner_app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.inner_app(scope, receive, send)
        started = False

        async def guarded_send(message):
            nonlocal started
            if message["type"] == "http.response.start":
                started = True
            await send(message)

        try:
            await self.inner_app(scope, receive, guarded_send)
        except Exception as exc:
            path = scope.get("path", "")
            logger.exception("未处理异常 %s %s: %s", scope.get("method"), path, exc)
            if started:
                return  # 响应已发出，无法替换
            if path.startswith("/qishui/"):
                content = {"code": 0, "message": "degraded", "data": {}, "trace_id": "fallback"}
            elif path.startswith("/beans/admin/"):
                content = {"ok": False, "message": "server_error"}
            else:
                # /beans/* 兜底必须是中性状态：不拉黑、不锁下载
                content = {"ok": True, "message": "ok", "blocked": False,
                           "download_unlocked": True, "download_global_enabled": True}
            response = JSONResponse(status_code=200, content=content)
            await response(scope, receive, send)


app.add_middleware(_FailOpenMiddleware)

# App 主契约 / 后台接口 / 汽水解析
app.include_router(beans_router)
app.include_router(admin_router)
app.include_router(qishui_router)

# 反馈附件（公开，App 要能直接显示/下载；StaticFiles 自带路径穿越防护）
app.mount("/beans/uploads", StaticFiles(directory=str(UPLOAD_DIR)), name="uploads")
# 管理后台单页（公开静态资源，数据接口由 X-Admin-Token 保护）
app.mount("/admin", StaticFiles(directory=str(WEB_DIR), html=True), name="admin")


@app.get("/")
async def root():
    return RedirectResponse(url="/admin/", status_code=302)


@app.exception_handler(AdminUnauthorized)
async def _admin_unauthorized_handler(request: Request, exc: AdminUnauthorized):
    return JSONResponse(status_code=401, content={"ok": False, "message": "unauthorized"})
