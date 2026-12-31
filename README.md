# Mac mini JupyterLab

在任何 tailnet 裝置打開：**https://<machine>.<tailnet>.ts.net:8443**

類似 Colab：在瀏覽器寫 notebook，程式在這台 Mac mini（M4 / 16 GB）上執行。

## 架構

```
手機/筆電 ──tailnet──▶ tailscale serve :8443 (HTTPS) ──▶ 127.0.0.1:8888 JupyterLab
                                                         └ 以 macOS 使用者 `jupyter` 執行
```

- **獨立使用者 `jupyter`**：隱藏、非管理員、自己的群組（不在 staff），讀不到 `/Users/wangchingkai`，也沒有 sudo。
- **只限本人**：Tailscale Serve 會帶上 `Tailscale-User-Login` header，`jupyter_server_config.py` 只放行 `you@example.com`；其他 tailnet 使用者或分享進來的裝置一律 403。沒有 Funnel，不對外公開。
- **登入密碼**：只有密碼、沒有帳號。連續輸錯 5 次整個網站鎖定（已登入的瀏覽器也不能用），要在 Mac 上重啟服務才會解鎖；輸入正確會把次數歸零。密碼只存 hash，在 `/Users/jupyter/.jupyter/password_hash`（root 擁有）。
- **開機自動啟動**：LaunchDaemon `com.wangchingkai.jupyterlab`（KeepAlive）。

| 項目 | 位置 |
|---|---|
| Notebooks | `/Users/jupyter/notebooks` |
| Python venv | `/Users/jupyter/venv`（Python 3.12，notebook 裡用 `%pip install` 裝套件） |
| 設定檔（root 擁有，jupyter 不能改） | `/Users/jupyter/.jupyter/jupyter_server_config.py` |
| LaunchDaemon | `/Library/LaunchDaemons/com.wangchingkai.jupyterlab.plist` |
| Log | `/Library/Logs/jupyterlab/server.log` |

## 安裝前要改的設定

`setup.sh` 開頭的兩個值是範例，請換成自己的：

- `ALLOWED_LOGINS`：你的 Tailscale 登入帳號
- `PUBLIC_ORIGIN`：這台 Mac 的 tailnet 網址

## 常用指令

```bash
# 被鎖定後解鎖（= 重啟）
sudo launchctl kickstart -k system/com.wangchingkai.jupyterlab
# 改密碼（會登出所有裝置）
sudo ./set-password.sh
# 看 log
tail -f /Library/Logs/jupyterlab/server.log
# 改了這個資料夾的設定 / 更新 JupyterLab：重跑安裝（不會動到 notebooks）
sudo ./setup.sh
# 停用
sudo launchctl bootout system/com.wangchingkai.jupyterlab
/Applications/Tailscale.app/Contents/MacOS/Tailscale serve --https=8443 off
```

## GPU

沒有 CUDA；PyTorch 用 `device="mps"`，或用 Apple 的 MLX（`%pip install mlx`）。範例見 `Welcome.ipynb`。
