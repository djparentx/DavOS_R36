#!/bin/bash
# bt_install.sh - install BT dependencies and system config (no UI)
if [ "$(id -u)" -ne 0 ]; then
    exec sudo -- "$0" "$@"
fi

ARK_UID=$(id -u ark)
PULSE_SOCKET="/run/user/${ARK_UID}/pulse/native"
INSTALLED_FLAG="/home/ark/.bt_manager_installed_v5"
BT_OFF_FLAG="/home/ark/.bt_manager_off"
ES_CONF="/home/ark/.emulationstation/es_settings.cfg"

export TERM=linux
mkdir -p /run/user/${ARK_UID}
chown ark:ark /run/user/${ARK_UID}
chmod 700 /run/user/${ARK_UID}
export XDG_RUNTIME_DIR=/run/user/${ARK_UID}
export PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native
export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus

# -------------------------------------------------------
# Dependency Check
# -------------------------------------------------------
Check_Deps() {
    local REQUIRED_PACKAGES=("bluez" "pulseaudio-module-bluetooth" "pulseaudio" "alsa-utils" "evtest" "libasound2-plugins" "dbus-user-session" "rtkit")
    local MISSING_PACKAGES=()

    for pkg in "${REQUIRED_PACKAGES[@]}"; do
        if ! dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"; then MISSING_PACKAGES+=("$pkg"); fi
    done

    if [[ ${#MISSING_PACKAGES[@]} -gt 0 ]]; then
        if ! ping -c 1 -W 3 8.8.8.8 &>/dev/null; then
            echo "NO_INTERNET: ${MISSING_PACKAGES[*]}"
            return 2
        fi
        apt-get update -y >/dev/null 2>&1
        for pkg in "${MISSING_PACKAGES[@]}"; do
            echo "Installing $pkg"
            DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$pkg" >/dev/null 2>&1
        done
    fi
    return 0
}

# -------------------------------------------------------
# Volume Configuration
# -------------------------------------------------------
Fix_Volume_Script() {
    cat <<EOF | sudo tee /usr/local/bin/bt-volume-monitor.sh > /dev/null
#!/bin/bash
export LC_ALL=C
PA="pactl --server=unix:$PULSE_SOCKET"
SAVE="/var/cache/bt-manager/speaker_volume"
CAP_PCT=50

until MAX_VOL=\$(amixer -c 0 sget Playback 2>/dev/null | awk '/Limits:/{print \$NF; exit}') && [[ "\$MAX_VOL" =~ ^[0-9]+\$ ]] && [ "\$MAX_VOL" -gt 0 ]; do
    sleep 1
done

BT_SINK=""
LAST_RAW=""
LAST_PCT=""
MUTED=""
OWN_T=0

get_hw() {
    amixer -c 0 sget Playback 2>/dev/null | grep -oE '[0-9]+ \[' | head -n1 | tr -dc '0-9'
}

set_hw() {
    amixer -c 0 -q sset Playback "\$1" >/dev/null 2>&1
}

find_sink() {
    BT_SINK=\$(\$PA list short sinks 2>/dev/null | awk '/bluez_sink/{print \$2; exit}')
}

get_bt() {
    \$PA get-sink-volume "\$BT_SINK" 2>/dev/null | grep -oE '[0-9]+%' | head -n1 | tr -d '%'
}

set_bt() {
    local M=0
    [ "\$1" -eq 0 ] && M=1
    \$PA set-sink-volume "\$BT_SINK" "\$1%" >/dev/null 2>&1
    if [ "\$M" != "\$MUTED" ]; then
        \$PA set-sink-mute "\$BT_SINK" "\$M" >/dev/null 2>&1
        MUTED=\$M
    fi
    LAST_PCT=\$1
    OWN_T=\${EPOCHREALTIME/[.,]/}
}

restore_saved() {
    [ -s "\$SAVE" ] || return
    local R=\$(head -n1 "\$SAVE")
    rm -f "\$SAVE"
    [[ "\$R" =~ ^[0-9]+\$ ]] && [ "\$R" -le "\$MAX_VOL" ] || return
    set_hw "\$R"
    LAST_RAW=\$R
}

on_connect() {
    local CUR=\$(get_hw)
    local CAP=\$(( MAX_VOL * CAP_PCT / 100 ))
    MUTED=""
    if ! [[ "\$CUR" =~ ^[0-9]+\$ ]]; then
        set_bt "\$CAP_PCT"
        return
    fi
    [ -s "\$SAVE" ] || echo "\$CUR" > "\$SAVE"
    if [ "\$CUR" -gt "\$CAP" ]; then
        set_hw "\$CAP"
        CUR=\$CAP
    fi
    LAST_RAW=\$CUR
    set_bt \$(( (CUR * 100 + MAX_VOL / 2) / MAX_VOL ))
}

on_disconnect() {
    BT_SINK=""
    LAST_PCT=""
    MUTED=""
    restore_saved
}

restore_saved

while true; do
    until [ -S $PULSE_SOCKET ] && \$PA info >/dev/null 2>&1; do
        sleep 1
    done

    LAST_RAW=\$(get_hw)
    find_sink
    [ -n "\$BT_SINK" ] && on_connect

    while read -r line; do
        case "\$line" in
            PULSE_GONE)
                break
                ;;
            "Event 'new' on sink #"*)
                if [ -z "\$BT_SINK" ]; then
                    find_sink
                    [ -n "\$BT_SINK" ] && on_connect
                fi
                ;;
            "Event 'remove' on sink #"*)
                if [ -n "\$BT_SINK" ]; then
                    find_sink
                    [ -z "\$BT_SINK" ] && on_disconnect
                fi
                ;;
            "Event 'change' on sink #"*)
                [ -z "\$BT_SINK" ] && continue
                (( \${EPOCHREALTIME/[.,]/} - OWN_T < 300000 )) && continue
                V=\$(get_bt)
                [[ "\$V" =~ ^[0-9]+\$ ]] || continue
                [ "\$V" -gt 100 ] && V=100
                D=\$(( V - \${LAST_PCT:-0} ))
                [ "\${D#-}" -le 1 ] && continue
                RAW=\$(( (V * MAX_VOL + 50) / 100 ))
                set_hw "\$RAW"
                LAST_RAW=\$RAW
                LAST_PCT=\$V
                ;;
            "Event "*)
                ;;
            *)
                RAW=\$(get_hw)
                [[ "\$RAW" =~ ^[0-9]+\$ ]] || continue
                [ "\$RAW" = "\$LAST_RAW" ] && continue
                LAST_RAW=\$RAW
                [ -z "\$BT_SINK" ] && continue
                PCT=\$(( (RAW * 100 + MAX_VOL / 2) / MAX_VOL ))
                [ "\$PCT" = "\$LAST_PCT" ] || set_bt "\$PCT"
                ;;
        esac
    done < <(stdbuf -oL alsactl monitor 2>/dev/null & A=\$!; stdbuf -oL \$PA subscribe 2>/dev/null; echo PULSE_GONE; kill \$A 2>/dev/null)

    [ -n "\$BT_SINK" ] && on_disconnect
    sleep 1
done
EOF
    sudo chmod +x /usr/local/bin/bt-volume-monitor.sh
}

# -------------------------------------------------------
# Configure Bluetooth
# -------------------------------------------------------
Fix_Bluetooth_Config() {
    REAL_BT_PATH=$(find /usr -name bluetoothd -type f -executable | head -n 1)

    if [ -n "$REAL_BT_PATH" ]; then
        sudo sed -i "s|^ExecStart=.*|ExecStart=$REAL_BT_PATH --noplugin=sap|" /lib/systemd/system/bluetooth.service
    fi

    # Groups and Permissions
    for u in ark root pulse; do
        sudo usermod -aG pulse-access,audio,bluetooth,input $u 2>/dev/null
    done

    # Config PulseAudio
    cat <<EOF | sudo tee /etc/pulse/default.pa > /dev/null
load-module module-device-restore
load-module module-stream-restore
load-module module-card-restore
load-module module-augment-properties
load-module module-udev-detect
load-module module-native-protocol-unix auth-anonymous=1 socket=${PULSE_SOCKET}
load-module module-rescue-streams
load-module module-always-sink
load-module module-intended-roles
load-module module-suspend-on-idle
load-module module-switch-on-connect
load-module module-bluetooth-policy
load-module module-bluetooth-discover
EOF

    # --- DarkOS: explicit ALSA sink replaces udev-detect ---
    if [ "${ARK_UID}" = "1000" ]; then
         sudo sed -i 's/^load-module module-udev-detect$/load-module module-alsa-sink device=default sink_name=internal_speaker/' /etc/pulse/default.pa
    fi

    # --- Prevent double-loading of modules — system.pa would conflict with default.pa ---
    sudo truncate -s 0 /etc/pulse/system.pa

    cat <<EOF | sudo tee /etc/pulse/daemon.conf > /dev/null
flat-volumes = no
deferred-volume-safety-margin-usec = 1
EOF

    # --- Disable Autospawn ---
    sudo mkdir -p /etc/pulse/client.conf.d
    echo "autospawn = no" | sudo tee /etc/pulse/client.conf.d/90-bt-manager.conf > /dev/null

    # --- PulseAudio Service ---
    cat <<EOF | sudo tee /etc/systemd/system/pulseaudio.service > /dev/null
[Unit]
Description=PulseAudio Sound Daemon
After=bluetooth.service alsa-restore.service user-runtime-dir@${ARK_UID}.service
Requires=user-runtime-dir@${ARK_UID}.service
Before=emulationstation.service
ConditionPathExists=!${BT_OFF_FLAG}

[Service]
TimeoutStopSec=5
Type=simple
User=ark
Environment=PULSE_RUNTIME_PATH=/run/user/${ARK_UID}/pulse
ExecStartPre=/bin/mkdir -p /run/user/${ARK_UID}/pulse
ExecStartPre=/bin/chown ark:ark /run/user/${ARK_UID}/pulse
ExecStartPre=-/bin/rm -f /run/user/${ARK_UID}/pulse/pid
ExecStartPre=-/bin/rm -f $PULSE_SOCKET
ExecStartPre=-/usr/local/bin/reset-alsa.sh direct
ExecStart=/usr/bin/pulseaudio --daemonize=no --exit-idle-time=-1 --no-cpu-limit --disable-shm=false
Restart=always
RestartSec=2
StartLimitIntervalSec=0

[Install]
WantedBy=multi-user.target
EOF

    # --- Service Volume — runs as ark, event3 made accessible via udev rule ---
    cat <<EOF | sudo tee /etc/systemd/system/bt-volume-monitor.service > /dev/null
[Unit]
Description=R36S Volume Buttons Monitor
After=pulseaudio.service

[Service]
TimeoutStopSec=5
Type=simple
ExecStart=/usr/local/bin/bt-volume-monitor.sh
Restart=always
RestartSec=2
User=ark
Nice=-15

[Install]
WantedBy=multi-user.target
EOF

    # --- udev rule to make event3 accessible to ark ---
    echo 'KERNEL=="event3", SUBSYSTEM=="input", MODE="0666"' | sudo tee /etc/udev/rules.d/99-input-event3.rules > /dev/null
    sudo udevadm control --reload-rules

    # --- Service bt-sink-switch ---
    cat <<EOF | sudo tee /etc/systemd/system/bt-sink-switch.service > /dev/null
[Unit]
Description=Bluetooth Audio Sink Auto-Switch
After=pulseaudio.service bluetooth.service
After=sound.target

[Service]
TimeoutStopSec=5
Type=simple
User=ark
Environment=PULSE_RUNTIME_PATH=/run/user/${ARK_UID}/pulse
ExecStart=/usr/local/bin/bt-sink-switch.sh
Restart=always
RestartSec=1

[Install]
WantedBy=multi-user.target
EOF

    # --- detect internal sink name ---
    sleep 2
    INTERNAL_SINK_NAME=$(pactl --server=unix:${PULSE_SOCKET} list short sinks 2>/dev/null | \
        grep -v bluez | grep -v auto_null | awk '{print $2}' | head -n1)
    [ -z "$INTERNAL_SINK_NAME" ] && INTERNAL_SINK_NAME="internal_speaker"

    cat <<EOF | sudo tee /usr/local/bin/bt-sink-switch.sh > /dev/null
#!/bin/bash
PA="pactl --server=unix:$PULSE_SOCKET"

until [ -S $PULSE_SOCKET ] && \$PA info >/dev/null 2>&1; do
    sleep 1
done

LAST_STATE=""

(
    sleep 2
    timeout 12 bluetoothctl devices | awk '{print \$2}' | while read -r mac; do
        if timeout 12 bluetoothctl info "\$mac" | grep -q "Paired: yes"; then
            timeout 12 bluetoothctl connect "\$mac" >/dev/null 2>&1
            if ! timeout 12 bluetoothctl info "\$mac" | grep -q "Connected: yes"; then
                timeout 12 bluetoothctl connect "\$mac" >/dev/null 2>&1
            fi
        fi
    done
) &

while true; do
    CONNECTED=\$(timeout 2 bluetoothctl info 2>/dev/null | grep -c "Connected: yes")
    if [ "\$CONNECTED" -gt 0 ] && [ "\$LAST_STATE" != "connected" ]; then
        ICON=\$(bluetoothctl info 2>/dev/null | grep "Icon:" | awk '{print \$2}')
        [[ "\$ICON" != audio* ]] && { sleep 2; continue; }
        LAST_STATE="connected"
        sleep 1
        CARD=\$(\$PA list short cards 2>/dev/null | grep bluez_card | awk '{print \$2}')
        [ -n "\$CARD" ] && \$PA set-card-profile "\$CARD" a2dp_sink 2>/dev/null
        sleep 1
        BT_SINK=\$(\$PA list short sinks 2>/dev/null | grep bluez_sink | awk '{print \$2}')
        [ -n "\$BT_SINK" ] && \$PA set-default-sink "\$BT_SINK" 2>/dev/null
        [ -n "\$BT_SINK" ] && printf 'pcm.!default {\n    type pulse\n    server unix:$PULSE_SOCKET\n}\nctl.!default {\n    type pulse\n    server unix:$PULSE_SOCKET\n}\n' > /home/ark/.asoundrc.tmp && mv -f /home/ark/.asoundrc.tmp /home/ark/.asoundrc
        for stream in \$(\$PA list short sink-inputs 2>/dev/null | awk '{print \$1}'); do
            \$PA move-sink-input "\$stream" "\$BT_SINK" 2>/dev/null
        done
    elif [ "\$CONNECTED" -eq 0 ] && [ "\$LAST_STATE" != "disconnected" ]; then
        LAST_STATE="disconnected"
        \$PA suspend ${INTERNAL_SINK_NAME} 0 2>/dev/null
        sleep 0.5
        \$PA set-default-sink ${INTERNAL_SINK_NAME} 2>/dev/null
        \$PA set-sink-mute ${INTERNAL_SINK_NAME} 0 2>/dev/null
        \$PA set-sink-volume ${INTERNAL_SINK_NAME} 100% 2>/dev/null
        for stream in \$(\$PA list short sink-inputs 2>/dev/null | awk '{print \$1}'); do
            \$PA move-sink-input "\$stream" ${INTERNAL_SINK_NAME} 2>/dev/null
        done
        /usr/local/bin/reset-alsa.sh
    fi
    sleep 2
done
EOF
    sudo chmod +x /usr/local/bin/bt-sink-switch.sh

    # --- Setting up Bluetooth ---
    sudo chmod 755 /etc/bluetooth
    cat <<EOF | sudo tee /etc/bluetooth/main.conf > /dev/null
[General]
JustWorksRepairing = always
AutoEnable = false
FastConnectable = true
Experimental = true
ReconnectAttempts = 7
ReconnectInterval = 5
EOF

    # --- RetroArch and RetroArch32 Audio Setup ---
    local RA_CONFIGS=("/home/ark/.config/retroarch/retroarch.cfg" "/home/ark/.config/retroarch32/retroarch.cfg")

    for conf in "${RA_CONFIGS[@]}"; do
        if [ -f "$conf" ]; then
            if grep -q "^audio_driver =" "$conf"; then
                sudo sed -i 's/^audio_driver = .*/audio_driver = "alsa"/' "$conf"
            else
                echo 'audio_driver = "alsa"' | sudo tee -a "$conf" > /dev/null
            fi
        fi
    done

    Fix_Volume_Script

    # --- Saved speaker level lives here while a BT device is connected ---
    sudo mkdir -p /var/cache/bt-manager
    sudo chown ark:ark /var/cache/bt-manager

    # --- Pin the ES volume control to the hardware mixer ---
    if [ -f "$ES_CONF" ]; then
        if grep -q '<string name="AudioCard"' "$ES_CONF"; then
            sed -i 's|<string name="AudioCard" value="[^"]*" />|<string name="AudioCard" value="hw:0" />|' "$ES_CONF"
        else
            sed -i '0,/<bool name=/s//<string name="AudioCard" value="hw:0" \/>\n<bool name=/' "$ES_CONF"
        fi
        chown ark:ark "$ES_CONF"
    fi

    grep -q "PULSE_SERVER" /etc/environment 2>/dev/null || \
        echo "PULSE_SERVER=unix:${PULSE_SOCKET}" >> /etc/environment
    grep -q "XDG_RUNTIME_DIR" /etc/environment 2>/dev/null || \
        echo "XDG_RUNTIME_DIR=/run/user/${ARK_UID}" >> /etc/environment
    sudo -u ark XDG_RUNTIME_DIR=/run/user/${ARK_UID} systemctl --user stop pulseaudio.socket pulseaudio.service 2>/dev/null
    sudo systemctl --global mask pulseaudio.socket pulseaudio.service
    sudo mkdir -p /etc/systemd/system/bluetooth.service.d
    printf '[Service]\nTimeoutStopSec=5\n' | sudo tee /etc/systemd/system/bluetooth.service.d/90-bt-manager.conf > /dev/null

    # --- 32-bit Pulse plugins (only these files, not the package and its dependencies) ---
    if dpkg -s libpulse0:armhf >/dev/null 2>&1; then
        local plugin_tmp
        plugin_tmp=$(mktemp -d)
        if (cd "$plugin_tmp" && apt-get download libasound2-plugins:armhf >/dev/null 2>&1 && dpkg-deb -x libasound2-plugins_*_armhf.deb extract); then
            mkdir -p /usr/lib/arm-linux-gnueabihf/alsa-lib
            cp "$plugin_tmp"/extract/usr/lib/arm-linux-gnueabihf/alsa-lib/libasound_module_{conf,ctl,pcm}_pulse.so /usr/lib/arm-linux-gnueabihf/alsa-lib/ 2>/dev/null
        fi
        rm -rf "$plugin_tmp"
    fi

    # --- Keep /run/user/ark mounted from boot so a later login (SSH) cannot hide the Pulse socket ---
    loginctl enable-linger ark

    sudo systemctl daemon-reload
    sudo systemctl unmask bluetooth.service 2>/dev/null
    sudo systemctl enable bluetooth.service
    sudo systemctl enable pulseaudio.service
    sudo systemctl enable bt-volume-monitor.service
    sudo systemctl enable bt-sink-switch.service

    # --- Immediate restart to test ---
    sudo systemctl restart bluetooth.service
    sudo systemctl restart pulseaudio.service
    sudo systemctl restart bt-volume-monitor.service
    sudo systemctl restart bt-sink-switch.service

    # Only load explicit ALSA sink if udev-detect didn't create one
    sleep 2
    if ! pactl --server=unix:${PULSE_SOCKET} list short sinks 2>/dev/null | grep -q "alsa_output"; then
        pactl --server=unix:${PULSE_SOCKET} load-module module-alsa-sink device=default sink_name=internal_speaker >/dev/null 2>&1
    fi

    # --- Default to ALSA sink at boot ---
    sudo tee /etc/systemd/system/reset-alsa.service > /dev/null <<'EOF'
[Unit]
Description=Set ALSA routing at boot
After=pulseaudio.service
Before=emulationstation.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/reset-alsa.sh
RemainAfterExit=yes
User=ark

[Install]
WantedBy=multi-user.target
EOF

    sudo tee /usr/local/bin/reset-alsa.sh > /dev/null <<'EOF'
#!/bin/bash

ASOUNDRC="/home/ark/.asoundrc"
ASOUNDRC_BAK="/home/ark/.asoundrcbak"
BT_OFF_FLAG="/home/ark/.bt_manager_off"
PULSE_SOCKET="/run/user/$(id -u ark)/pulse/native"

# BT enabled: route ALSA through PulseAudio once it answers
# ("direct" arg = pulseaudio ExecStartPre: its own sink must open the direct config)
if [ "$1" != "direct" ] && [ ! -f "$BT_OFF_FLAG" ]; then
    for _ in {1..40}; do
        pactl --server=unix:${PULSE_SOCKET} info >/dev/null 2>&1 && break
        sleep 0.25
    done
    if pactl --server=unix:${PULSE_SOCKET} info >/dev/null 2>&1; then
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
        exit 0
    fi
fi

# Restore .asoundrc to direct ALSA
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
EOF

    sudo chmod +x /usr/local/bin/reset-alsa.sh

    sudo systemctl daemon-reload
    sudo systemctl enable reset-alsa.service
}

# -------------------------------------------------------
# Main
# -------------------------------------------------------
[ -f "$INSTALLED_FLAG" ] && exit 0

Check_Deps || exit $?
Fix_Bluetooth_Config
touch "$INSTALLED_FLAG"
exit 0