for d in /sdcard /data/media/0;do f=$(ls -t $d/Download/pn-bring-over*.sh 2>/dev/null|head -1);[ -f "$f" ]&&{ sed -n 's/^#://p' "$f">/data/local/tmp/pnbo.sh;nohup $(command -v setsid) sh /data/local/tmp/pnbo.sh>/dev/null 2>&1&break;};done
echo "[runner] line 2 ran as uid $(id -u), $(date)" >>/sdcard/Download/pn-bring-over-log.txt
echo "[runner] line 3 ran as uid $(id -u), $(date)" >>/data/media/0/Download/pn-bring-over-log.txt
echo "[runner] line 4 ran as uid $(id -u), $(date)" >>/data/local/tmp/pn-bring-over-log.txt
