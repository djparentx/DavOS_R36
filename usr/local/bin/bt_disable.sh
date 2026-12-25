#!/bin/bash
# bt_disable.sh [audio-internal]
if [ "$(id -u)" -ne 0 ]; then
    exec sudo -- "$0" "$@"
fi

ARK_UID=$(id -u ark)
PULSE_SOCKET="/run/user/${ARK_UID}/pulse/native"
BT_OFF_FLAG="/home/ark/.bt_manager_off"
ASOUNDRC="/home/ark/.asoundrc"
ASOUNDRC_BAK="/home/ark/.asoundrcbak"

export TERM=linux
mkdir -p /run/user/${ARK_UID}
chown ark:ark /run/user/${ARK_UID}
chmod 700 /run/user/${ARK_UID}
export XDG_RUNTIME_DIR=/run/user/${ARK_UID}
export PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native
export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus

Get_Internal_Sink() {
    local sink
    sink=$(pactl --server=unix:${PULSE_SOCKET} list short sinks 2>/dev/null | grep -v bluez | grep -v auto_null | awk '{print $2}' | head -n1)
    echo "${sink:-internal_speaker}"
}

# --- Route ALSA through PulseAudio (for BT audio) ---
Set_Asound_Pulse() {
    cat <<ASOUND > "$ASOUNDRC.tmp"
pcm.!default {
    type pulse
    server unix:$PULSE_SOCKET
}
ctl.!default {
    type pulse
    server unix:$PULSE_SOCKET
}
ASOUND
    chown ark:ark "$ASOUNDRC.tmp"
    mv -f "$ASOUNDRC.tmp" "$ASOUNDRC"
}

# --- Restore ALSA direct routing (for internal speaker) ---
Set_Asound_Direct() {
    if [ ! -f "$BT_OFF_FLAG" ]; then
        Set_Asound_Pulse
        return
    fi
    if [ -f "$ASOUNDRC_BAK" ] && [ -s "$ASOUNDRC_BAK" ]; then
        cp "$ASOUNDRC_BAK" "$ASOUNDRC.tmp"
    else
        cat <<ASOUND > "$ASOUNDRC.tmp"
pcm.!default {
    type plug
    slave.pcm "dmixer"
}
pcm.dmixer {
    type dmix
    ipc_key 1024
    slave {
        pcm "hw:0,0"
        period_time 0
        period_size 1024
        buffer_size 4096
        rate 44100
    }
    bindings {
        0 0
        1 1
    }
}
ctl.!default { type hw card 0 }
ASOUND
    fi
    chown ark:ark "$ASOUNDRC.tmp"
    mv -f "$ASOUNDRC.tmp" "$ASOUNDRC"
}

# --- Route Audio Through Speakers ---
Force_Internal_Audio() {
    local PA_CMD="pactl --server=unix:$PULSE_SOCKET"

    $PA_CMD set-default-sink $(Get_Internal_Sink) >/dev/null 2>&1
    $PA_CMD set-sink-mute $(Get_Internal_Sink) 0 >/dev/null 2>&1
    $PA_CMD set-sink-volume $(Get_Internal_Sink) 100% >/dev/null 2>&1

    # --- Restore ALSA direct routing ---
    Set_Asound_Direct

    # --- The current audio is being moved to the speaker ---
    for stream in $($PA_CMD list short sink-inputs 2>/dev/null | awk '{print $1}'); do
        $PA_CMD move-sink-input "$stream" $(Get_Internal_Sink) >/dev/null 2>&1
    done
}

# --- Disable Bluetooth ---
Disable_BT() {
    touch "$BT_OFF_FLAG"
    (
        timeout 3 bluetoothctl power off > /dev/null 2>&1
        timeout 5 systemctl stop bluetooth > /dev/null 2>&1
        Force_Internal_Audio
        timeout 5 systemctl stop pulseaudio.service > /dev/null 2>&1
        timeout 3 rfkill block bluetooth > /dev/null 2>&1
    ) > /dev/null 2>&1 &

    echo "OFF" > /var/cache/bt_manager_state
}

case "$1" in
    audio-internal) Force_Internal_Audio ;;
    *)              Disable_BT ;;
esac
exit 0