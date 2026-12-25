#!/bin/bash
# bt_enable.sh [check-pulse|audio-fix]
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

# --- Set Runtime, Start PulseAudio with Server Check ---
Check_Pulse() {
    export XDG_RUNTIME_DIR=/run/user/${ARK_UID}
    export PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native
    export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus

    if ! sudo -u ark XDG_RUNTIME_DIR=/run/user/${ARK_UID} pactl info >/dev/null 2>&1; then
        systemctl start pulseaudio.service
    fi

    sleep 0.1

    local PA_CMD="pactl --server=unix:$PULSE_SOCKET"
    $PA_CMD list short modules 2>/dev/null | grep -q module-bluetooth-policy || \
        $PA_CMD load-module module-bluetooth-policy > /dev/null 2>&1
    $PA_CMD list short modules 2>/dev/null | grep -q module-bluetooth-discover || \
        $PA_CMD load-module module-bluetooth-discover > /dev/null 2>&1
}

# --- Audio patch ---
Apply_Audio_Fix() {
    local PA_CMD="pactl --server=unix:$PULSE_SOCKET"

    local CARD=""
    local attempts=0
    while [ -z "$CARD" ] && [ $attempts -lt 5 ]; do
        sleep 0.5
        CARD=$($PA_CMD list short cards 2>/dev/null | grep "bluez_card" | awk '{print $2}')
        attempts=$((attempts + 1))
    done
    [ -n "$CARD" ] && $PA_CMD set-card-profile "$CARD" a2dp_sink >/dev/null 2>&1
    sleep 0.8
    local BT_SINK=$($PA_CMD list short sinks 2>/dev/null | grep "bluez_sink" | awk '{print $2}')

    if [ -n "$BT_SINK" ]; then
        $PA_CMD set-default-sink "$BT_SINK" >/dev/null 2>&1

        CARD=$($PA_CMD list short cards 2>/dev/null | grep "bluez_card" | awk '{print $2}')

        # Route ALSA through PulseAudio so SDL2/RetroArch audio goes to BT
        Set_Asound_Pulse
    else
        $PA_CMD set-default-sink $(Get_Internal_Sink) >/dev/null 2>&1
        $PA_CMD set-sink-mute $(Get_Internal_Sink) 0 >/dev/null 2>&1
        Set_Asound_Direct
    fi

    # -- Move all current audio streams to the new output ---
    local DEFAULT_SINK=$($PA_CMD info 2>/dev/null | grep "Default Sink" | awk '{print $3}')
    for stream in $($PA_CMD list short sink-inputs 2>/dev/null | awk '{print $1}'); do
        $PA_CMD move-sink-input "$stream" "$DEFAULT_SINK" >/dev/null 2>&1
    done
}

# --- Enable Bluetooth ---
Enable_BT() {
    local waited=0

    while rfkill list bluetooth | grep -q "Soft blocked: no"; do
        sleep 3
        waited=$((waited + 3))
        [ $waited -ge 15 ] && break
    done

    rm -f "$BT_OFF_FLAG"
    timeout 5 systemctl start pulseaudio.service > /dev/null 2>&1
    for _ in {1..40}; do
        pactl --server=unix:${PULSE_SOCKET} info >/dev/null 2>&1 && break
        sleep 0.25
    done
	pactl --server=unix:${PULSE_SOCKET} info >/dev/null 2>&1 && Set_Asound_Pulse

    timeout 3 rfkill unblock bluetooth > /dev/null 2>&1
    timeout 5 systemctl start bluetooth > /dev/null 2>&1 &
    timeout 3 bluetoothctl power on > /dev/null 2>&1

    Check_Pulse &
    (
        timeout 12 bluetoothctl devices | awk '{print $2}' | while read -r mac; do
            if timeout 12 bluetoothctl info "$mac" | grep -q "Paired: yes"; then
                timeout 12 bluetoothctl connect "$mac" >/dev/null 2>&1
                if ! timeout 12 bluetoothctl info "$mac" | grep -q "Connected: yes"; then
                    timeout 12 bluetoothctl connect "$mac" >/dev/null 2>&1
                fi
            fi
        done
        Apply_Audio_Fix &
    ) >/dev/null 2>&1 &

    echo "ON" > /var/cache/bt_manager_state
}

case "$1" in
    check-pulse) Check_Pulse ;;
    audio-fix)   Apply_Audio_Fix ;;
    *)           Enable_BT ;;
esac
exit 0