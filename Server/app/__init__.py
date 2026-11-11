"""MTune 自建后端包。

单进程同时承载：
- /beans/*：App 设备上报、反馈、开发者云控契约
- /beans/admin/*：管理后台 JSON 接口（ADMIN_TOKEN 保护）
- /qishui/*：汽水音乐解析代理
- /admin：管理后台静态单页
"""

__version__ = "1.0.0"
