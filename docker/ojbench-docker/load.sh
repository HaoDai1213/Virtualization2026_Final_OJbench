#!/usr/bin/env bash
# 暫用的主機加壓腳本（A 的正式 stress-ng 腳本交付後，改用 A 的版本）
# 用法：bash load.sh cpu [worker 數，預設 2] | bash load.sh stop | bash load.sh status
PIDFILE=/tmp/ojb_stress.pid
case "${1:-}" in
  cpu)
    [[ -f $PIDFILE ]] && kill -0 "$(cat $PIDFILE)" 2>/dev/null && { echo "加壓已在執行中"; exit 0; }
    nohup stress-ng --cpu "${2:-2}" --cpu-method matrixprod --timeout 0 >/tmp/ojb_stress.log 2>&1 &
    echo $! > $PIDFILE
    sleep 2; echo "CPU 加壓已啟動（pid $(cat $PIDFILE)，${2:-2} 個 worker）" ;;
  stop)
    [[ -f $PIDFILE ]] && kill "$(cat $PIDFILE)" 2>/dev/null; rm -f $PIDFILE
    pkill -x stress-ng 2>/dev/null || true
    echo "加壓已停止" ;;
  status)
    pgrep -a stress-ng || echo "沒有加壓在執行" ;;
  *) echo "用法：bash load.sh cpu [N] | stop | status"; exit 1 ;;
esac
