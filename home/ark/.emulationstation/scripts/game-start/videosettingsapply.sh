#!/bin/bash
# ES game-start: apply VIDEO SETTINGS when Kodi or a movie is launched.
# $1 = ROM path passed by ES

VCONF="/home/ark/.config/.videosettings"
PREV="/home/ark/.config/.videosettings.prev"
GCONF="/etc/gamma-settings.conf"
BL="/sys/class/backlight/backlight/brightness"
BLMAX="/sys/class/backlight/backlight/max_brightness"
SHM_GAMMA="/dev/shm/CURRENT_GAMMA"
SHM_TONE="/dev/shm/CURRENT_TONE"

case "$1" in
	*/movies/*|/usr/local/bin/kodi/Kodi.sh) ;;
	*) exit 0 ;;
esac

[ -f "$VCONF" ] || exit 0

ENABLED=0; BRIGHTNESS=""; VGAMMA=""; VTONE=""
while IFS='=' read -r key val || [ -n "$key" ]; do
	case "$key" in
		ENABLED)    ENABLED="$val" ;;
		BRIGHTNESS) BRIGHTNESS="$val" ;;
		GAMMA)      VGAMMA="$val" ;;
		TONE)       VTONE="$val" ;;
	esac
done < "$VCONF"

[ "$ENABLED" = "1" ] || exit 0

GAMMA="1.0"; NIGHT_ENABLED=0; NIGHT_START=1260; NIGHT_END=420; NIGHT_TONE=3400
if [ -f "$GCONF" ]; then
	while IFS='=' read -r key val || [ -n "$key" ]; do
		case "$key" in
			GAMMA)         GAMMA="$val" ;;
			NIGHT_ENABLED) NIGHT_ENABLED="$val" ;;
			NIGHT_START)   NIGHT_START="$val" ;;
			NIGHT_END)     NIGHT_END="$val" ;;
			NIGHT_TONE)    NIGHT_TONE="$val" ;;
		esac
	done < "$GCONF"
fi

# Snapshot pre-launch values once (file survives reboot; ES recovers brightness at startup)
if [ ! -f "$PREV" ]; then
	CUR_GAMMA="$GAMMA"
	[ -s "$SHM_GAMMA" ] && CUR_GAMMA=$(<"$SHM_GAMMA")
	printf 'BRIGHTNESS=%s\nGAMMA=%s\n' "$(<"$BL")" "$CUR_GAMMA" > "$PREV"
fi

# Brightness: percent -> raw, same rounding as ES setBrighness
if [[ "$BRIGHTNESS" =~ ^[0-9]+$ ]] && [ "$BRIGHTNESS" -ge 1 ] && [ "$BRIGHTNESS" -le 100 ]; then
	MAX=$(<"$BLMAX")
	RAW=$(( (BRIGHTNESS * MAX + 50) / 100 ))
	[ "$RAW" -lt 1 ] && RAW=1
	echo "$RAW" > "$BL"
fi

# Tone: night filter wins while its window is active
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

if [ "$ACTIVE" = "1" ]; then TARGET="$NIGHT_TONE"; else TARGET="$VTONE"; fi

[ -n "$VGAMMA" ] && [ -n "$TARGET" ] || exit 0

/usr/local/bin/gamma -s "$VGAMMA" -t "$TARGET" > /dev/null 2>&1 || exit 1
echo "$VGAMMA" > "$SHM_GAMMA" 2>/dev/null
echo "$TARGET" > "$SHM_TONE" 2>/dev/null
