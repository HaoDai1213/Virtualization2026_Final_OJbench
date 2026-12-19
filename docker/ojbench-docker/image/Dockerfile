# 最小映像：只有 cgwrap，沒有 shell，減少啟動時間與記憶體雜訊。
# 受測程式（必須是 -static 編譯）在執行時以唯讀方式掛載到 /bench。
FROM scratch
COPY cgwrap /cgwrap
COPY tmp/ /tmp/
WORKDIR /tmp
