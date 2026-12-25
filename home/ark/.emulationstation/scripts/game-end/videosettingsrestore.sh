#!/bin/bash
# ES game-end: restore pre-launch display values after Kodi or a movie closes.

PREV="/home/ark/.config/.videosettings.prev"
GCONF="/etc/gamma-settings.conf"
BL="/sys/class/backlight/backlight/brightness"
SHM_GAMMA="/dev/shm/CURRENT_GAMMA"
SHM_TONE="/dev/shm/CURRENT_TONE"

[ -f "$PREV" ] || exit 0   # no video session

PBRIGHT=""; PGAMMA=""
while IFS='=' read -r key val || [ -n "$key" ]; do
	case "$key" in
		BRIGHTNESS) PBRIGHT="$val" ;;
		GAMMA)      PGAMMA="$val" ;;
	esac
done < "$PREV"

GAMMA="1.0"; TONE=5500; NIGHT_ENABLED=0; NIGHT_START=1260; NIGHT_END=420; NIGHT_TONE=3400
if [ -f "$GCONF" ]; then
	while IFS='=' read -r key val || [ -n "$key" ]; do
		case "$key" in
			GAMMA)         GAMMA="$val" ;;
			TONE)          TONE="$val" ;;
			NIGHT_ENABLED) NIGHT_ENABLED="$val" ;;
			NIGHT_START)   NIGHT_START="$val" ;;
			NIGHT_END)     NIGHT_END="$val" ;;
			NIGHT_TONE)    NIGHT_TONE="$val" ;;
		esac
	done < "$GCONF"
fi

[ -n "$PGAMMA" ] || PGAMMA="$GAMMA"

# Brightness: snapshot value, ignoring any hotkey change during playback
if [[ "$PBRIGHT" =~ ^[0-9]+$ ]] && [ "$PBRIGHT" -gt 0 ]; then
	echo "$PBRIGHT" > "$BL"
fi

# Tone: recomputed now, the night window may have started/ended during playback
read -r H M < <(date '+%H %M')
NOW=$(( 10#$H * 60 + 10#$M ))

ACTIVE=0
if [ "$NIGHT_ENABLED" = "1" ] && [ "$NIGHT_START" != "$NIGHT_END" ]; then
	if [ "$NIGHT_START" -lt "$NIGHT_END" ]; then
		[ "$NOW" -ge "$NIGHT_START" ] && [ "$NOW" -lt "$NIGHT_END" ] && ACTIVE=1
	else
		{ [ "$NOW" -ge "$NIGHT_START" ] || [ "$NOW" -lt "$NIGHT_END" ]; } && ACTIVE=1
	fi
fi

if [ "$ACTIVE" = "1" ]; then TARGET="$NIGHT_TONE"; else TARGET="$TONE"; fi

/usr/local/bin/gamma -s "$PGAMMA" -t "$TARGET" > /dev/null 2>&1
echo "$PGAMMA" > "$SHM_GAMMA" 2>/dev/null
echo "$TARGET" > "$SHM_TONE" 2>/dev/null

rm -f "$PREV"
